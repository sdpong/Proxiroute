package com.sdpong.proxiroute.core

import com.sdpong.proxiroute.packet.IpPacket
import com.sdpong.proxiroute.packet.PacketBuilder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

/**
 * The udp flow, carried out against a server that is right here.
 *
 * The client of the flow is spoken for by the test: the test writes the
 * datagrams the client would write and reads the datagrams the tunnel would
 * hand back. The destination is a real udp socket on this machine, so the
 * bytes really travel.
 */
class UdpFlowTest {

    private val client = InetAddress.getByName("10.77.0.2")
    private val remote = InetAddress.getByName("127.0.0.1")

    @Test
    fun theFirstDatagramIsSentAndTheAnswerComesBack() {
        val server = DatagramSocket(0, remote)
        server.soTimeout = 5000
        val captured = ByteArrayOutputStream()
        val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
        val flow = UdpFlow(
            writer = TunnelWriter(captured),
            clientAddress = client,
            clientPort = CLIENT_PORT,
            remoteAddress = remote,
            remotePort = server.localPort,
            choice = EgressChoice(),
            opener = LocalDatagramOpener(),
            scope = scope
        )

        try {
            flow.onPacket(clientDatagram(server.localPort, "first-query"))

            val received = DatagramPacket(ByteArray(1024), 1024)
            server.receive(received)
            assertEquals("first-query".length, received.length)
            assertEquals("first-query", String(received.data, 0, received.length))

            val answer = "answer".toByteArray()
            server.send(DatagramPacket(answer, answer.size, received.socketAddress))

            val reply = waitFor { packets(captured).firstOrNull { it.payload.isNotEmpty() } }
            assertNotNull("答案没有回到客户端", reply)
            assertEquals("answer", String(reply!!.payload))
            assertEquals(remote, reply.sourceAddress)
            assertEquals(client, reply.destinationAddress)
            assertEquals(server.localPort, reply.sourcePort)
            assertEquals(CLIENT_PORT, reply.destinationPort)
        } finally {
            flow.close()
            server.close()
        }
    }

    @Test
    fun datagramsThatArriveWhileTheSocketOpensAreNotDropped() {
        val server = DatagramSocket(0, remote)
        server.soTimeout = 5000
        val captured = ByteArrayOutputStream()
        val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
        val flow = UdpFlow(
            writer = TunnelWriter(captured),
            clientAddress = client,
            clientPort = CLIENT_PORT,
            remoteAddress = remote,
            remotePort = server.localPort,
            choice = EgressChoice(),
            opener = LocalDatagramOpener(delayMillis = 150),
            scope = scope
        )

        try {
            flow.onPacket(clientDatagram(server.localPort, "one"))
            flow.onPacket(clientDatagram(server.localPort, "two"))

            val received = mutableListOf<String>()
            repeat(2) {
                val packet = DatagramPacket(ByteArray(1024), 1024)
                server.receive(packet)
                received.add(String(packet.data, 0, packet.length))
            }
            assertEquals(listOf("one", "two"), received)
        } finally {
            flow.close()
            server.close()
        }
    }

    private fun clientDatagram(serverPort: Int, payload: String): IpPacket =
        IpPacket.parse(
            PacketBuilder.udp(
                source = client,
                destination = remote,
                sourcePort = CLIENT_PORT,
                destinationPort = serverPort,
                payload = payload.toByteArray()
            )
        )!!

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

    private class LocalDatagramOpener(private val delayMillis: Long = 0) : FlowOpener {
        override suspend fun open(
            exit: Exit,
            remote: InetAddress,
            remotePort: Int,
            choice: EgressChoice
        ): Socket = throw UnsupportedOperationException("udp flow does not open streams")

        override suspend fun openDatagram(
            choice: EgressChoice,
            host: String,
            port: Int
        ): Pair<DatagramSocket, InetAddress> {
            if (delayMillis > 0) delay(delayMillis)
            val address = InetAddress.getByName(host)
            val socket = DatagramSocket()
            socket.connect(InetSocketAddress(address, port))
            return socket to address
        }
    }

    private companion object {
        const val CLIENT_PORT = 51000
    }
}
