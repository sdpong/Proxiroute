package com.sdpong.proxiroute.core

import com.sdpong.proxiroute.engine.DnsPolicy
import com.sdpong.proxiroute.packet.PacketBuilder
import com.sdpong.proxiroute.probe.OwnerAnswer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.Socket

/** WP15: killFlow terminates one flow and leaves the rest of the process alone. */
class FlowKillTest {

    private class FakeOpener : FlowOpener {
        override suspend fun open(
            exit: Exit,
            remote: InetAddress,
            remotePort: Int,
            choice: EgressChoice
        ): Socket = throw UnsupportedOperationException("tcp is not used in this test")

        override suspend fun openDatagram(
            choice: EgressChoice,
            host: String,
            port: Int
        ): Pair<DatagramSocket, InetAddress> {
            val socket = DatagramSocket()
            return socket to InetAddress.getByName(host)
        }
    }

    @Test
    fun killFlowClosesOneFlowAndRemovesItsRecord() {
        val notes = mutableListOf<String>()
        val scope = CoroutineScope(Dispatchers.IO)
        val table = FlowTable(
            writer = TunnelWriter(ByteArrayOutputStream()),
            opener = FakeOpener(),
            scope = scope,
            ownerOf = { OwnerAnswer.Unknown },
            decide = { _, _ -> FlowPlan(Exit.Direct, null) },
            choiceOf = { EgressChoice() },
            dnsPolicyOf = { DnsPolicy() },
            onNote = { notes.add(it) }
        )
        try {
            val packet = PacketBuilder.udp(
                source = InetAddress.getByName("10.77.0.2"),
                destination = InetAddress.getByName("127.0.0.1"),
                sourcePort = 41000,
                destinationPort = 5353,
                payload = byteArrayOf(1, 2, 3, 4)
            )
            val parsed = com.sdpong.proxiroute.packet.IpPacket.parse(packet)
            requireNotNull(parsed)
            table.onPacket(parsed)

            val deadline = System.currentTimeMillis() + 5000
            while (table.records.value.isEmpty() && System.currentTimeMillis() < deadline) {
                Thread.sleep(20)
            }
            val record = table.records.value.firstOrNull()
            requireNotNull(record)

            assertTrue(table.killFlow(record.key))
            assertTrue(table.records.value.isEmpty())
            assertFalse(table.killFlow(record.key))
            assertEquals(1, notes.count { it.startsWith("已终止流 ") })
        } finally {
            table.closeAll()
            scope.cancel()
        }
    }
}
