package com.sdpong.proxiroute.core

import com.sdpong.proxiroute.packet.IpPacket
import com.sdpong.proxiroute.packet.PacketBuilder
import com.sdpong.proxiroute.packet.TcpOptions
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.InputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketException

/**
 * The tcp flow, carried out against a server that is right here.
 *
 * The client of the flow is the machine, and it is spoken for by the test:
 * the test writes the packets the client would write and reads the packets
 * the tunnel would hand back. The destination is a real server on this
 * machine, so the bytes really travel.
 */
class TcpFlowTest {

    private val client = InetAddress.getByName("10.77.0.2")
    private val remote = InetAddress.getByName("127.0.0.1")

    @Test
    fun aConversationIsCarriedOut() {
        val server = ServerSocket(0, 1, remote)
        server.soTimeout = 5000
        val captured = ByteArrayOutputStream()
        val scope = CoroutineScope(Dispatchers.IO)
        val flow = TcpFlow(
            writer = TunnelWriter(captured),
            clientAddress = client,
            clientPort = CLIENT_PORT,
            remoteAddress = remote,
            remotePort = server.localPort,
            exit = Exit.Direct,
            choice = EgressChoice(),
            opener = LocalOpener(),
            scope = scope
        )

        try {
            // the handshake of the client
            flow.onPacket(
                packetFromClient(
                    sequence = 1000L,
                    acknowledgment = 0L,
                    flags = PacketBuilder.FLAG_SYN,
                    remotePort = server.localPort
                )
            )

            val answer = waitFor { packets(captured).firstOrNull { it.flags and PacketBuilder.FLAG_SYN != 0 } }
            assertNotNull("隧道没有回答握手", answer)
            assertEquals(PacketBuilder.FLAG_SYN or PacketBuilder.FLAG_ACK, answer!!.flags)
            // the answer acknowledges the number after the one the client used
            assertEquals(1001L, answer.acknowledgment)

            // the server is waiting for the connection
            val socket = server.accept()
            socket.soTimeout = 5000

            // the client says hello
            flow.onPacket(
                packetFromClient(
                    sequence = 1001L,
                    acknowledgment = answer.sequence + 1,
                    flags = PacketBuilder.FLAG_ACK or PacketBuilder.FLAG_PSH,
                    remotePort = server.localPort,
                    payload = "ping".toByteArray()
                )
            )
            assertEquals("ping", readExactly(socket.getInputStream(), 4))

            // the server answers
            socket.getOutputStream().write("pong".toByteArray())
            socket.getOutputStream().flush()
            val reply = waitFor { packets(captured).firstOrNull { it.payload.isNotEmpty() } }
            assertNotNull("答案没有回到客户端", reply)
            assertEquals("pong", String(reply!!.payload))
            // the answer comes from the address the client asked for
            assertEquals(remote, reply.sourceAddress)
            assertEquals(client, reply.destinationAddress)
        } finally {
            flow.close()
            server.close()
        }
    }

    @Test
    fun aDestinationThatCannotBeReachedIsRefusedAtOnce() {
        val captured = ByteArrayOutputStream()
        val scope = CoroutineScope(Dispatchers.IO)
        // nothing is listening on this port
        val dead = ServerSocket(0, 1, remote)
        val port = dead.localPort
        dead.close()

        val flow = TcpFlow(
            writer = TunnelWriter(captured),
            clientAddress = client,
            clientPort = CLIENT_PORT,
            remoteAddress = remote,
            remotePort = port,
            exit = Exit.Direct,
            choice = EgressChoice(),
            opener = LocalOpener(),
            scope = scope
        )

        try {
            flow.onPacket(
                packetFromClient(
                    sequence = 2000L,
                    acknowledgment = 0L,
                    flags = PacketBuilder.FLAG_SYN,
                    remotePort = port
                )
            )
            val reset = waitFor { packets(captured).firstOrNull { it.flags and PacketBuilder.FLAG_RST != 0 } }
            assertNotNull("到不了的地方没有被拒绝", reset)
            // the reset answers the handshake that was made
            assertEquals(2001L, reset!!.acknowledgment)
        } finally {
            flow.close()
        }
    }

    @Test
    fun theAnswerToAHandshakeCarriesTheOptionsBack() {
        val server = ServerSocket(0, 1, remote)
        server.soTimeout = 5000
        val captured = ByteArrayOutputStream()
        val scope = CoroutineScope(Dispatchers.IO)
        val flow = TcpFlow(
            writer = TunnelWriter(captured),
            clientAddress = client,
            clientPort = CLIENT_PORT,
            remoteAddress = remote,
            remotePort = server.localPort,
            exit = Exit.Direct,
            choice = EgressChoice(),
            opener = LocalOpener(),
            scope = scope
        )

        try {
            flow.onPacket(
                packetFromClient(
                    sequence = 3000L,
                    acknowledgment = 0L,
                    flags = PacketBuilder.FLAG_SYN,
                    remotePort = server.localPort,
                    options = clientOptions()
                )
            )
            val answer = waitFor { packets(captured).firstOrNull { it.flags and PacketBuilder.FLAG_SYN != 0 } }
            assertNotNull("隧道没有回答握手", answer)
            val kinds = answer!!.tcpOptions.map { it.kind }
            // a client that asked for the clock has to be answered with it,
            // or it drops the answer and the handshake never finishes
            assertTrue("选项没有回带：$kinds", kinds.contains(TcpOptions.KIND_TIMESTAMP))
            assertTrue("选项没有回带：$kinds", kinds.contains(TcpOptions.KIND_MAXIMUM_SEGMENT))
            // the answer carries them in the header: twenty bytes of options
            // on top of the twenty the header always takes
            assertEquals(40, answer.tcpHeaderLength)
        } finally {
            flow.close()
            server.close()
        }
    }

    /**
     * A socket that is already closed must not take the flow down with it.
     *
     * The flow opens a socket and two pumps read and write it. When the
     * socket is closed while the pumps are starting, the pumps throw
     * "Socket is closed" — and an exception that leaves a coroutine ends
     * the process, which would take the whole gateway down with it, for the
     * most ordinary thing that can happen to a connection.
     *
     * The scope here has an exception handler that remembers, so the failure
     * is visible instead of killing the test run.
     */
    @Test
    fun aSocketThatIsAlreadyClosedDoesNotBringTheFlowDown() {
        val escaped = java.util.concurrent.atomic.AtomicReference<Throwable?>(null)
        val scope = CoroutineScope(
            Dispatchers.IO + kotlinx.coroutines.SupervisorJob() +
                kotlinx.coroutines.CoroutineExceptionHandler { _, failure -> escaped.set(failure) }
        )
        val captured = ByteArrayOutputStream()
        val flow = TcpFlow(
            writer = TunnelWriter(captured),
            clientAddress = client,
            clientPort = CLIENT_PORT,
            remoteAddress = remote,
            remotePort = 9,
            exit = Exit.Direct,
            choice = EgressChoice(),
            opener = ClosedSocketOpener(),
            scope = scope
        )

        try {
            flow.onPacket(
                packetFromClient(
                    sequence = 4000L,
                    acknowledgment = 0L,
                    flags = PacketBuilder.FLAG_SYN,
                    remotePort = 9
                )
            )
            // 给两个泵一点时间去撞上那个已经关掉的 socket
            Thread.sleep(500)
            assertNull(
                "一条流死了却把整个 App 带走了：${escaped.get()}",
                escaped.get()
            )
        } finally {
            flow.close()
        }
    }

    /**
     * The options a real client sends in its handshake.
     */
    private fun clientOptions(): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(2, 4, 0x05, 0xB4.toByte()))
        out.write(byteArrayOf(4, 2))
        out.write(byteArrayOf(8, 10))
        out.write(byteArrayOf(0x00, 0x01, 0xE2.toByte(), 0x40))
        out.write(byteArrayOf(0x00, 0x00, 0x00, 0x00))
        out.write(byteArrayOf(1))
        out.write(byteArrayOf(3, 3, 7))
        return out.toByteArray()
    }

    // what the client says, as a packet the tunnel would see
    private fun packetFromClient(
        sequence: Long,
        acknowledgment: Long,
        flags: Int,
        remotePort: Int,
        options: ByteArray = ByteArray(0),
        payload: ByteArray = ByteArray(0)
    ): IpPacket = IpPacket.parse(
        PacketBuilder.tcp(
            source = client,
            destination = remote,
            sourcePort = CLIENT_PORT,
            destinationPort = remotePort,
            sequence = sequence,
            acknowledgment = acknowledgment,
            flags = flags,
            options = options,
            payload = payload
        )
    )!!

    // the packets that went back into the tunnel
    private fun packets(captured: ByteArrayOutputStream): List<IpPacket> {
        val bytes = synchronized(captured) { captured.toByteArray() }
        val out = mutableListOf<IpPacket>()
        var offset = 0
        while (offset < bytes.size) {
            val version = (bytes[offset].toInt() and 0xF0) shr 4
            val total = if (version == 4) {
                ((bytes[offset + 2].toInt() and 0xFF) shl 8) or (bytes[offset + 3].toInt() and 0xFF)
            } else {
                40 + (((bytes[offset + 4].toInt() and 0xFF) shl 8) or (bytes[offset + 5].toInt() and 0xFF))
            }
            if (total <= 0 || offset + total > bytes.size) break
            IpPacket.parse(bytes.copyOfRange(offset, offset + total))?.let { out.add(it) }
            offset += total
        }
        return out
    }

    private fun waitFor(what: () -> IpPacket?): IpPacket? {
        val until = System.currentTimeMillis() + 5000
        while (System.currentTimeMillis() < until) {
            val found = what()
            if (found != null) return found
            Thread.sleep(20)
        }
        return null
    }

    private fun readExactly(input: InputStream, count: Int): String {
        val data = DataInputStream(input)
        val buffer = ByteArray(count)
        data.readFully(buffer)
        return String(buffer)
    }

    /**
     * The opener that puts the flow on the machine it is running on.
     */
    private class LocalOpener : FlowOpener {
        override suspend fun open(
            exit: Exit,
            remote: InetAddress,
            remotePort: Int,
            choice: EgressChoice
        ): Socket {
            val socket = Socket()
            try {
                socket.connect(InetSocketAddress(remote, remotePort), 3000)
                return socket
            } catch (failure: SocketException) {
                socket.close()
                throw failure
            }
        }

        override suspend fun openDatagram(
            choice: EgressChoice,
            host: String,
            port: Int
        ): Pair<java.net.DatagramSocket, InetAddress> {
            val socket = java.net.DatagramSocket()
            socket.connect(InetSocketAddress(InetAddress.getByName(host), port))
            return socket to InetAddress.getByName(host)
        }
    }

    /**
     * The opener that hands back a socket that is already closed.
     */
    private class ClosedSocketOpener : FlowOpener {
        override suspend fun open(
            exit: Exit,
            remote: InetAddress,
            remotePort: Int,
            choice: EgressChoice
        ): Socket {
            val socket = Socket()
            socket.close()
            return socket
        }

        override suspend fun openDatagram(
            choice: EgressChoice,
            host: String,
            port: Int
        ): Pair<java.net.DatagramSocket, InetAddress> {
            val socket = java.net.DatagramSocket()
            socket.connect(InetSocketAddress(InetAddress.getByName(host), port))
            return socket to InetAddress.getByName(host)
        }
    }

    private companion object {
        const val CLIENT_PORT = 50000
    }
}
