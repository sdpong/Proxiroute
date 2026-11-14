package com.sdpong.proxiroute.packet

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress

/**
 * The options of a handshake, and the answer to them.
 *
 * The options are what the two ends agree on before the conversation
 * starts. The answer has to carry the same ones back, otherwise the client
 * does not take the answer for what it is.
 */
class TcpOptionsTest {

    private val client = InetAddress.getByAddress(byteArrayOf(10, 77, 0, 2))
    private val remote = InetAddress.getByAddress(byteArrayOf(93, 184.toByte(), 216.toByte(), 34))

    @Test
    fun theOptionsOfAHandshakeAreReadBack() {
        val bytes = clientOptions()
        val options = TcpOptions.parse(bytes, 0, bytes.size)
        assertEquals(4, options.size)

        assertEquals(TcpOptions.KIND_MAXIMUM_SEGMENT, options[0].kind)
        assertEquals(1460, mssOf(options[0]))

        assertEquals(TcpOptions.KIND_SACK_PERMITTED, options[1].kind)

        assertEquals(TcpOptions.KIND_TIMESTAMP, options[2].kind)
        assertEquals(123456L, TcpOptions.timestampOf(options))

        assertEquals(TcpOptions.KIND_WINDOW_SCALE, options[3].kind)
    }

    @Test
    fun theAnswerCarriesTheSameOptionsBack() {
        val bytes = clientOptions()
        val options = TcpOptions.parse(bytes, 0, bytes.size)
        val answer = TcpOptions.answer(options, timestamp = 999L, echoedTimestamp = 123456L)
        val parsed = TcpOptions.parse(answer, 0, answer.size)

        assertEquals(
            listOf(
                TcpOptions.KIND_MAXIMUM_SEGMENT,
                TcpOptions.KIND_SACK_PERMITTED,
                TcpOptions.KIND_TIMESTAMP,
                TcpOptions.KIND_WINDOW_SCALE
            ),
            parsed.map { it.kind }
        )
        // the clock of the answer is ours, and the clock of the client is echoed
        assertEquals(999L, TcpOptions.timestampOf(parsed))
        assertEquals(123456L, timestampEchoOf(parsed))
    }

    @Test
    fun aPacketWithOptionsHasItsLengthWrittenDown() {
        val bytes = clientOptions()
        val options = TcpOptions.answer(
            TcpOptions.parse(bytes, 0, bytes.size),
            timestamp = 999L,
            echoedTimestamp = 123456L
        )
        val packet = PacketBuilder.tcp(
            source = remote,
            destination = client,
            sourcePort = 443,
            destinationPort = 51000,
            sequence = 1L,
            acknowledgment = 2L,
            flags = PacketBuilder.FLAG_SYN or PacketBuilder.FLAG_ACK,
            options = options,
            payload = ByteArray(0)
        )
        val parsed = IpPacket.parse(packet)
        assertNotNull(parsed)
        parsed!!

        // the header is longer than the twenty bytes it always takes: the
        // options are in steps of four bytes, and there were twenty of them
        assertEquals(40, parsed.tcpHeaderLength)
        assertEquals(4, parsed.tcpOptions.size)
        // and the checksum covers the options as well
        assertEquals(
            0,
            InternetChecksum.ofTransport(
                source = remote.address,
                destination = client.address,
                protocol = IpPacket.PROTOCOL_TCP,
                transport = packet,
                transportOffset = 20,
                transportLength = packet.size - 20
            )
        )
    }

    @Test
    fun optionsThatDoNotFillTheHeaderArePadded() {
        // three bytes of options cannot be written in the half byte the length
        // of the header has: the rest is filled with the option that means
        // nothing at all
        val packet = PacketBuilder.tcp(
            source = remote,
            destination = client,
            sourcePort = 443,
            destinationPort = 51000,
            sequence = 1L,
            acknowledgment = 2L,
            flags = PacketBuilder.FLAG_SYN,
            options = byteArrayOf(2, 4, 0x05),
            payload = ByteArray(0)
        )
        val parsed = IpPacket.parse(packet)!!
        assertEquals(24, parsed.tcpHeaderLength)
        assertTrue(parsed.payload.isEmpty())
    }

    /**
     * The options a real client sends in its handshake: how big a segment it
     * takes, whether missing pieces may be asked for again, its clock, and
     * how fast the window may grow.
     */
    private fun clientOptions(): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        // the biggest segment the client can take
        out.write(byteArrayOf(2, 4, 0x05, 0xB4.toByte()))
        // missing pieces may be asked for again
        out.write(byteArrayOf(4, 2))
        // the clock of the client
        out.write(byteArrayOf(8, 10))
        out.write(byteArrayOf(0x00, 0x01, 0xE2.toByte(), 0x40))
        out.write(byteArrayOf(0x00, 0x00, 0x00, 0x00))
        // a byte that means nothing at all
        out.write(byteArrayOf(1))
        // how fast the window may grow
        out.write(byteArrayOf(3, 3, 7))
        return out.toByteArray()
    }

    private fun timestampEchoOf(options: List<TcpOption>): Long {
        val option = options.first { it.kind == TcpOptions.KIND_TIMESTAMP }
        var value = 0L
        for (index in 6..9) {
            value = (value shl 8) or (option.bytes[index].toLong() and 0xFF)
        }
        return value
    }

    private fun mssOf(option: TcpOption): Int {
        var value = 0
        for (index in 2..3) {
            value = (value shl 8) or (option.bytes[index].toInt() and 0xFF)
        }
        return value
    }
}
