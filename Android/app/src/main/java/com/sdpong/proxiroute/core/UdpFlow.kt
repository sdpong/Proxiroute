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

    /** Guards the socket, the opener state and the datagrams waiting for it. */
    private val lock = Any()

    private var socket: DatagramSocket? = null

    /** Whether a socket is being opened right now. */
    private var opening = false

    /** Datagrams that arrived before there was a socket to send them on. */
    private val pending = ArrayDeque<ByteArray>()

    private var closedFlag = false

    private val lastSeen = AtomicLong(System.currentTimeMillis())

    @Volatile
    var bytesToClient: Long = 0L
        private set

    @Volatile
    var bytesToServer: Long = 0L
        private set

    val closed: Boolean
        get() = synchronized(lock) { closedFlag || (socket == null && !opening) }

    /** A datagram from the client arrived. */
    fun onPacket(packet: IpPacket) {
        val payload = packet.payload
        if (payload.isEmpty()) return
        lastSeen.set(System.currentTimeMillis())
        bytesToServer += payload.size

        var start = false
        synchronized(lock) {
            if (closedFlag) return
            val current = socket
            if (current != null) {
                send(current, targetAddress, targetPort, payload)
                return
            }
            if (!opening) {
                val target = dnsTarget(payload)
                targetAddress = target.first
                targetPort = target.second
                opening = true
                start = true
            }
            pending.addLast(payload)
        }
        if (start) {
            scope.launch { openSocket() }
        }
    }

    /**
     * Open the socket and send every datagram that waited for it.
     *
     * The first datagram of a flow arrives before there is a socket to carry
     * it. It is held in [pending] until the socket is open and sent then,
     * instead of being dropped while the socket is being opened.
     */
    private suspend fun openSocket() {
        val opened = try {
            val (created, _) = opener.openDatagram(
                choice,
                targetAddress.hostAddress ?: "",
                targetPort
            )
            created
        } catch (failure: Throwable) {
            synchronized(lock) {
                opening = false
                pending.clear()
            }
            onNote(
                "udp 出不去：${targetAddress.hostAddress ?: "?"}:$targetPort " +
                    "(${(failure.message ?: failure.javaClass.simpleName)})"
            )
            return
        }

        val kept = synchronized(lock) {
            if (closedFlag) {
                false
            } else {
                socket = opened
                opening = false
                while (pending.isNotEmpty()) {
                    send(opened, targetAddress, targetPort, pending.removeFirst())
                }
                true
            }
        }
        if (!kept) {
            runCatching { opened.close() }
            return
        }
        readLoop(opened)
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
        try {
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
        } finally {
            synchronized(lock) {
                if (socket === opened) socket = null
            }
        }
    }

    /** The conversation is over. */
    fun close() {
        val current: DatagramSocket?
        synchronized(lock) {
            closedFlag = true
            current = socket
            socket = null
            opening = false
            pending.clear()
        }
        runCatching { current?.close() }
    }

    /** Whether the flow has been quiet for too long. */
    fun idleFor(milliseconds: Long): Boolean =
        System.currentTimeMillis() - lastSeen.get() > milliseconds

    private companion object {
        const val BUFFER_SIZE = 64 * 1024
    }
}
