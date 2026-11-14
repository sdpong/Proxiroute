package com.sdpong.proxiroute.core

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
    /** Where the names are asked, when the gateway has its own. */
    private val nameserver: String? = null,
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

        val target = nameserver?.let { host ->
            runCatching { InetAddress.getByName(host) }.getOrNull()
        } ?: remoteAddress
        val port = if (nameserver != null) remotePort else remotePort

        val current = socket
        if (current == null) {
            scope.launch {
                try {
                    val (opened, _) = opener.openDatagram(choice, target.hostAddress ?: "", port)
                    socket = opened
                    readLoop(opened)
                } catch (failure: Throwable) {
                    onNote(
                        "udp 出不去：${target.hostAddress ?: "?"}:$port " +
                            "(${(failure.message ?: failure.javaClass.simpleName)})"
                    )
                }
            }
            return
        }
        send(current, target, port, payload)
    }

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
