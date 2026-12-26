package com.sdpong.proxiroute.core

import com.sdpong.proxiroute.engine.DnsPolicy
import com.sdpong.proxiroute.packet.IpPacket
import com.sdpong.proxiroute.packet.PacketBuilder
import com.sdpong.proxiroute.probe.OwnerAnswer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.util.concurrent.ConcurrentHashMap

/**
 * One flow as the window shows it.
 */
data class FlowRecord(
    val key: String,
    val remote: String,
    val port: Int,
    val transport: String,
    val exit: String,
    val owner: String,
    /** The card this flow leaves by, when it is known. */
    val card: String,
    val startedAt: Long
)

/**
 * The flows of the machine.
 *
 * A flow is found by the four things that make it: the protocol, the address
 * and the port of the client, and the address and the port it is going to.
 *
 * The question of who owns a flow is asked once, when the flow begins, and
 * not for every packet: the answer comes from the kernel and it is not free.
 * The question is asked on a thread of its own, because the answer comes
 * from the kernel and the thread that reads the tunnel should not stand
 * still while it waits.
 */
class FlowTable(
    private val writer: TunnelWriter,
    private val opener: FlowOpener,
    private val scope: CoroutineScope,
    /** Who opened the connection, as the machine says. */
    private val ownerOf: (IpPacket) -> OwnerAnswer,
    /** Where the flow goes, as the rules say. */
    private val decide: (IpPacket, OwnerAnswer) -> FlowPlan,
    /** Which card each way out goes by. */
    private val choiceOf: () -> EgressChoice,
    /** WP15: the DNS policy of the gateway, read when a flow starts. */
    private val dnsPolicyOf: () -> DnsPolicy = { DnsPolicy() },
    private val onNote: (String) -> Unit = {}
) {

    private sealed class Flow {
        class Tcp(val flow: TcpFlow) : Flow()
        class Udp(val flow: UdpFlow) : Flow()
    }

    private val flows = ConcurrentHashMap<String, Flow>()

    /** Whether the table was closed and must not start new flows. */
    @Volatile
    private var closed = false

    /** The flows that are being started, so a second handshake does not start
     *  a second one. */
    private val starting = ConcurrentHashMap.newKeySet<String>()

    private val _records = MutableStateFlow<List<FlowRecord>>(emptyList())
    val records: StateFlow<List<FlowRecord>> = _records.asStateFlow()

    /** A packet came out of the tunnel. */
    fun onPacket(packet: IpPacket) {
        if (closed) return
        val key = packet.flowKey
        val existing = flows[key]
        if (existing != null) {
            when (existing) {
                is Flow.Tcp -> existing.flow.onPacket(packet)
                is Flow.Udp -> existing.flow.onPacket(packet)
            }
            return
        }

        // a tcp conversation starts with a handshake; anything else is the
        // tail of a conversation whose beginning was missed
        if (packet.isTcp && packet.flags and PacketBuilder.FLAG_SYN == 0) return
        if (starting.contains(key)) return
        starting.add(key)

        scope.launch {
            try {
                val owner = ownerOf(packet)
                val plan = decide(packet, owner)
                val exit = plan.exit
                // 程序被指了卡，这条流就从那张卡出去：直连和代理都是。
                val choice = choiceOf().forCard(plan.card)
                when (exit) {
                    is Exit.Blocked -> {
                        onNote(
                            "拦下了 ${packet.destinationAddress.hostAddress}:${packet.destinationPort}"
                        )
                        return@launch
                    }
                    else -> Unit
                }

                val flow = if (packet.isTcp) {
                    Flow.Tcp(
                        TcpFlow(
                            writer = writer,
                            clientAddress = packet.sourceAddress,
                            clientPort = packet.sourcePort,
                            remoteAddress = packet.destinationAddress,
                            remotePort = packet.destinationPort,
                            exit = exit,
                            choice = choice,
                            opener = opener,
                            scope = scope,
                            onNote = onNote
                        )
                    )
                } else {
                    Flow.Udp(
                        UdpFlow(
                            writer = writer,
                            clientAddress = packet.sourceAddress,
                            clientPort = packet.sourcePort,
                            remoteAddress = packet.destinationAddress,
                            remotePort = packet.destinationPort,
                            choice = choice,
                            opener = opener,
                            scope = scope,
                            dnsPolicy = dnsPolicyOf(),
                            onNote = onNote
                        )
                    )
                }
                flows[key] = flow
                publish(key, packet, plan, owner)

                if (closed) {
                    when (flow) {
                        is Flow.Tcp -> flow.flow.close()
                        is Flow.Udp -> flow.flow.close()
                    }
                    flows.remove(key)
                    return@launch
                }
                when (flow) {
                    is Flow.Tcp -> flow.flow.onPacket(packet)
                    is Flow.Udp -> flow.flow.onPacket(packet)
                }
            } finally {
                starting.remove(key)
            }
        }
    }

    /** Write down a flow, so the window can show it. */
    private fun publish(key: String, packet: IpPacket, plan: FlowPlan, owner: OwnerAnswer) {
        val who = when (owner) {
            is OwnerAnswer.Known -> owner.packages.joinToString(",")
            else -> "不知道"
        }
        val record = FlowRecord(
            key = key,
            remote = packet.destinationAddress.hostAddress ?: "",
            port = packet.destinationPort,
            transport = if (packet.isTcp) "TCP" else "UDP",
            exit = plan.exit.label,
            owner = who,
            card = plan.card?.toString() ?: "默认",
            startedAt = System.currentTimeMillis()
        )
        _records.value = (_records.value + record).takeLast(MAX_RECORDS)
    }

    /** The flows that have been quiet for too long are let go. */
    fun sweep() {
        flows.entries.toList().forEach { (key, flow) ->
            val expired = when (flow) {
                is Flow.Tcp -> flow.flow.idleFor(IDLE_MILLIS)
                is Flow.Udp -> flow.flow.idleFor(IDLE_MILLIS)
            }
            if (expired) {
                when (flow) {
                    is Flow.Tcp -> flow.flow.close()
                    is Flow.Udp -> flow.flow.close()
                }
                flows.remove(key)
            }
        }
        // a flow that is gone stays in the list for a while, so the window
        // does not empty itself under the eyes of the person reading it
        _records.value = _records.value.filter { record ->
            flows.containsKey(record.key) ||
                System.currentTimeMillis() - record.startedAt < RECORD_KEEP_MILLIS
        }
    }

    /**
     * WP15: terminate one flow, not the process behind it.
     *
     * The socket of the flow is closed and the flow is taken out of the
     * table; the program keeps running and opens a new flow if it asks again.
     * Returns true when the flow was there and was closed.
     */
    fun killFlow(key: String): Boolean {
        val flow = flows.remove(key) ?: return false
        val record = _records.value.firstOrNull { it.key == key }
        when (flow) {
            is Flow.Tcp -> flow.flow.close()
            is Flow.Udp -> flow.flow.close()
        }
        _records.value = _records.value.filterNot { it.key == key }
        val label = record?.let { "${it.transport} ${it.remote}:${it.port}" } ?: key
        onNote("已终止流 $label")
        return true
    }

    /** Every flow is let go. */
    fun closeAll() {
        closed = true
        flows.values.forEach { flow ->
            when (flow) {
                is Flow.Tcp -> flow.flow.close()
                is Flow.Udp -> flow.flow.close()
            }
        }
        flows.clear()
        _records.value = emptyList()
    }

    private companion object {
        const val MAX_RECORDS = 200
        const val IDLE_MILLIS = 120_000L
        const val RECORD_KEEP_MILLIS = 60_000L
    }
}
