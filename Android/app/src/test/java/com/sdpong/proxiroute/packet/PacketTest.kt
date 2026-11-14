package com.sdpong.proxiroute.packet

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress

class PacketTest {

    private val client = InetAddress.getByAddress(byteArrayOf(10, 77, 0, 2))
    private val remote = InetAddress.getByAddress(byteArrayOf(93, 184.toByte(), 216.toByte(), 34))

    @Test
    fun aTcpPacketIsReadBackTheWayItWasWritten() {
        val payload = "hello".toByteArray()
        val packet = PacketBuilder.tcp(
            source = remote,
            destination = client,
            sourcePort = 443,
            destinationPort = 51000,
            sequence = 0x22334455L,
            acknowledgment = 0x66778899L,
            flags = PacketBuilder.FLAG_SYN or PacketBuilder.FLAG_ACK,
            payload = payload
        )

        val parsed = IpPacket.parse(packet)
        assertNotNull(parsed)
        parsed!!

        assertEquals(4, parsed.version)
        assertEquals(IpPacket.PROTOCOL_TCP, parsed.protocol)
        assertEquals(remote, parsed.sourceAddress)
        assertEquals(client, parsed.destinationAddress)
        assertEquals(443, parsed.sourcePort)
        assertEquals(51000, parsed.destinationPort)
        assertEquals(0x22334455L, parsed.sequence)
        assertEquals(0x66778899L, parsed.acknowledgment)
        assertEquals(PacketBuilder.FLAG_SYN or PacketBuilder.FLAG_ACK, parsed.flags)
        assertArrayEquals(payload, parsed.payload)
    }

    @Test
    fun theHeaderOfThePacketCarriesItsChecksum() {
        val packet = PacketBuilder.tcp(
            source = remote,
            destination = client,
            sourcePort = 443,
            destinationPort = 51000,
            sequence = 1L,
            acknowledgment = 2L,
            flags = PacketBuilder.FLAG_ACK,
            payload = ByteArray(0)
        )
        // a header that carries its own checksum folds to zero
        assertEquals(0, InternetChecksum.of(packet, 0, 20))
    }

    @Test
    fun theTcpPartCarriesItsChecksum() {
        val payload = ByteArray(64) { it.toByte() }
        val packet = PacketBuilder.tcp(
            source = remote,
            destination = client,
            sourcePort = 443,
            destinationPort = 51000,
            sequence = 7L,
            acknowledgment = 9L,
            flags = PacketBuilder.FLAG_ACK,
            payload = payload
        )
        val checksum = InternetChecksum.ofTransport(
            source = remote.address,
            destination = client.address,
            protocol = IpPacket.PROTOCOL_TCP,
            transport = packet,
            transportOffset = 20,
            transportLength = packet.size - 20
        )
        assertEquals(0, checksum)
    }

    @Test
    fun anIpv6PacketIsReadBackTheWayItWasWritten() {
        val source = InetAddress.getByAddress(
            ByteArray(16).also { it[0] = 0x20; it[1] = 0x01; it[15] = 0x09 }
        )
        val destination = InetAddress.getByAddress(
            ByteArray(16).also { it[0] = 0x20; it[1] = 0x01; it[15] = 0x0A }
        )
        val packet = PacketBuilder.tcp(
            source = source,
            destination = destination,
            sourcePort = 8443,
            destinationPort = 51001,
            sequence = 11L,
            acknowledgment = 13L,
            flags = PacketBuilder.FLAG_ACK,
            payload = "six".toByteArray()
        )
        val parsed = IpPacket.parse(packet)
        assertNotNull(parsed)
        parsed!!
        assertEquals(6, parsed.version)
        assertEquals(source, parsed.sourceAddress)
        assertEquals(destination, parsed.destinationAddress)
        assertEquals(8443, parsed.sourcePort)
        assertEquals("six", String(parsed.payload))
    }

    @Test
    fun aUdpDatagramIsReadBackTheWayItWasWritten() {
        val payload = byteArrayOf(0x12, 0x34, 0x00, 0x01)
        val packet = PacketBuilder.udp(
            source = remote,
            destination = client,
            sourcePort = 53,
            destinationPort = 51002,
            payload = payload
        )
        val parsed = IpPacket.parse(packet)
        assertNotNull(parsed)
        parsed!!
        assertEquals(IpPacket.PROTOCOL_UDP, parsed.protocol)
        assertEquals(53, parsed.sourcePort)
        assertEquals(51002, parsed.destinationPort)
        assertArrayEquals(payload, parsed.payload)
    }

    @Test
    fun whatIsNotAPacketIsNotAPacket() {
        assertNull(IpPacket.parse(ByteArray(0)))
        assertNull(IpPacket.parse(ByteArray(19)))
        // the version of the packet says what it is, and 7 is not a version
        val unknown = ByteArray(40).also { it[0] = 0x70 }
        assertNull(IpPacket.parse(unknown))
    }

    @Test
    fun theWordsOfAFlowTellOneFlowFromAnother() {
        val one = PacketBuilder.tcp(
            source = remote, destination = client,
            sourcePort = 443, destinationPort = 51000,
            sequence = 1L, acknowledgment = 2L, flags = 0, payload = ByteArray(0)
        )
        val other = PacketBuilder.tcp(
            source = remote, destination = client,
            sourcePort = 443, destinationPort = 51001,
            sequence = 1L, acknowledgment = 2L, flags = 0, payload = ByteArray(0)
        )
        val first = IpPacket.parse(one)!!
        val second = IpPacket.parse(other)!!
        assertTrue(first.flowKey != second.flowKey)
    }
}
