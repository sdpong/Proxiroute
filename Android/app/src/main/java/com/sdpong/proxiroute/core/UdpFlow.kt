package com.sdpong.proxiroute.core

import com.sdpong.proxiroute.engine.DnsDecision
import com.sdpong.proxiroute.engine.DnsPolicy
import com.sdpong.proxiroute.engine.DnsQuery
import com.sdpong.proxiroute.packet.IpPacket
import com.sdpong.proxiroute.packet.PacketBuilder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.util.concurrent.atomic.AtomicLong

/**
 * One udp conversation.
 *
 * A datagram has no handshake and no close, so there is much less to keep
 * straight here than in a tcp flow. What is left is the pairing: the answer
 * has to go back to the address the client sent to, and the client will
 * drop an answer that comes from anywhere else.
 *
 * The socket of the flow lives as long as the flow does. A datagram that
 * comes in after a quiet time starts a new one.
 */
class UdpFlow(
    private val writer: TunnelWriter,
    private val clientAddress: InetAddress,
    private val clientPort: Int,
    private val remoteAddress: InetAddress,
    private val remotePort: Int,
    private val choice: EgressChoice,
    private val opener: FlowOpener,
    private val scope: CoroutineScope,
    /** WP15: the DNS policy used for queries to port 53. */
    private val dnsPolicy: DnsPolicy = DnsPolicy(),
    private val onNote: (String) -> Unit = {}
) {

    private var socket: DatagramSocket? = null
    private var reader: kotlinx.coroutines.Job? = null

    private val lastSeen = AtomicLong(System.currentTimeMillis())

    @Volatile
    var bytesToClient: Long = 0L
        private set

    @Volatile
    var bytesToServer: Long = 0L
        private set

    val closed: Boolean get() = socket == null

    /** A datagram from the client arrived. */
    fun onPacket(packet: IpPacket) {
        val payload = packet.payload
        if (payload.isEmpty()) return
        lastSeen.set(System.currentTimeMillis())
        bytesToServer += payload.size

        val current = socket
        if (current == null) {
            val target = dnsTarget(payload)
            targetAddress = target.first
            targetPort = target.second
            scope.launch {
                try {
                    val (opened, _) = opener.openDatagram(
                        choice,
                        targetAddress.hostAddress ?: "",
                        targetPort
                    )
                    socket = opened
                    readLoop(opened)
                } catch (failure: Throwable) {
                    onNote(
                        "udp 出不去：${targetAddress.hostAddress ?: "?"}:$targetPort " +
                            "(${(failure.message ?: failure.javaClass.simpleName)})"
                    )
                }
            }
            return
        }
        send(current, targetAddress, targetPort, payload)
    }

    /**
     * WP15: where a datagram leaves by.
     *
     * Only a DNS query on port 53 is looked at by the policy. An excluded
     * name keeps the original system resolver; a forward decision asks the
     * configured upstream resolver when there is one, otherwise the system
     * resolver. Other UDP traffic keeps its destination.
     */
    private fun dnsTarget(payload: ByteArray): Pair<InetAddress, Int> {
        if (remotePort != 53) return remoteAddress to remotePort
        val name = DnsQuery.questionName(payload) ?: return remoteAddress to remotePort
        return when (val decision = dnsPolicy.decision(name)) {
            is DnsDecision.Forward -> {
                val resolver = decision.resolver
                if (resolver == null) {
                    remoteAddress to remotePort
                } else {
                    runCatching { InetAddress.getByName(resolver.host) to resolver.port }
                        .getOrElse { remoteAddress to remotePort }
                }
            }
            is DnsDecision.Excluded -> remoteAddress to remotePort
        }
    }

    private var targetAddress: InetAddress = remoteAddress
    private var targetPort: Int = remotePort

    /** Put the datagram on the wire. */
    private fun send(socket: DatagramSocket, target: InetAddress, port: Int, payload: ByteArray) {
        runCatching {
            socket.send(DatagramPacket(payload, payload.size, target, port))
        }
    }

    /** The answers that come back, on their way to the client. */
    private suspend fun readLoop(opened: DatagramSocket) {
        val buffer = ByteArray(BUFFER_SIZE)
        while (true) {
            val packet = DatagramPacket(buffer, buffer.size)
            try {
                opened.receive(packet)
            } catch (failure: IOException) {
                break
            }
            val length = packet.length
            if (length <= 0) continue
            bytesToClient += length
            val reply = PacketBuilder.udp(
                source = remoteAddress,
                destination = clientAddress,
                sourcePort = remotePort,
                destinationPort = clientPort,
                payload = buffer.copyOf(length)
            )
            writer.write(reply)
        }
        socket = null
    }

    /** The conversation is over. */
    fun close() {
        reader?.cancel()
        runCatching { socket?.close() }
        socket = null
    }

    /** Whether the flow has been quiet for too long. */
    fun idleFor(milliseconds: Long): Boolean =
        System.currentTimeMillis() - lastSeen.get() > milliseconds

    private companion object {
        const val BUFFER_SIZE = 64 * 1024
    }
}
