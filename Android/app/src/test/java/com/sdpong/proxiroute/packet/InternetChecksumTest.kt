package com.sdpong.proxiroute.packet

import org.junit.Assert.assertEquals
import org.junit.Test

class InternetChecksumTest {

    /**
     * The header of a ping that is on the wire, with the checksum the
     * machine put on it. The checksum field is the one thing that is not
     * zero, so the sum of the whole header has to fold to the ones
     * complement of that.
     */
    @Test
    fun theChecksumOfAKnownHeader() {
        val header = byteArrayOf(
            0x45, 0x00, 0x00, 0x73, 0x00, 0x00, 0x40, 0x00,
            0x40, 0x11, 0xB8.toByte(), 0x61,
            0xC0.toByte(), 0xA8.toByte(), 0x00, 0x01,
            0xC0.toByte(), 0xA8.toByte(), 0x00, 0xC7.toByte()
        )
        // the checksum of a header that already has its checksum is zero
        assertEquals(0, InternetChecksum.of(header))
    }

    @Test
    fun theChecksumOfTheSameHeaderWithoutItsChecksum() {
        val header = byteArrayOf(
            0x45, 0x00, 0x00, 0x73, 0x00, 0x00, 0x40, 0x00,
            0x40, 0x11, 0x00, 0x00,
            0xC0.toByte(), 0xA8.toByte(), 0x00, 0x01,
            0xC0.toByte(), 0xA8.toByte(), 0x00, 0xC7.toByte()
        )
        assertEquals(0xB861, InternetChecksum.of(header))
    }

    @Test
    fun anOddByteIsTheHighHalfOfAWord() {
        val three = byteArrayOf(0x01, 0x02, 0x03)
        // 0x0102 + 0x0300
        assertEquals(0xFFFF - 0x0402, InternetChecksum.of(three))
    }

    /**
     * The checksum of a handshake the machine made.
     *
     * This is a real packet that was on the wire: the machine asked for a
     * website and the kernel of the machine wrote the checksum itself. The
     * sum of the packet with its own checksum in it has to fold to zero,
     * and it only does when the addresses and the length are put in front of
     * it the way the kernel puts them there.
     */
    @Test
    fun theChecksumOfAHandshakeTheMachineMade() {
        val packet = bytes(
            "4500 003c 16fc 4000 4006 31c3 0a4d 0002",
            "b465 3349 b2b2 0050 5457 d026 0000 0000",
            "a002 ffff 14ff 0000 0204 05b4 0402 080a",
            "4db9 1bcb 0000 0000 0103 0306"
        )
        assertEquals(
            0,
            InternetChecksum.ofTransport(
                source = packet.copyOfRange(12, 16),
                destination = packet.copyOfRange(16, 20),
                protocol = IpPacket.PROTOCOL_TCP,
                transport = packet,
                transportOffset = 20,
                transportLength = packet.size - 20
            )
        )
    }

    /**
     * The same handshake, and the checksum this code puts on it.
     *
     * The answer of the machine to a handshake has to carry a checksum the
     * machine is willing to accept, so the checksum this code writes is
     * compared with the one the machine wrote on a packet of its own.
     */
    @Test
    fun theChecksumThisCodeWritesIsTheOneTheMachineWouldWrite() {
        val machine = bytes(
            "4500 003c 16fc 4000 4006 31c3 0a4d 0002",
            "b465 3349 b2b2 0050 5457 d026 0000 0000",
            "a002 ffff 14ff 0000 0204 05b4 0402 080a",
            "4db9 1bcb 0000 0000 0103 0306"
        )
        // the same packet with the checksum taken out: the field of the
        // checksum is the sixteenth and seventeenth byte of the tcp part
        val bare = machine.copyOf()
        bare[36] = 0
        bare[37] = 0
        val written = InternetChecksum.ofTransport(
            source = bare.copyOfRange(12, 16),
            destination = bare.copyOfRange(16, 20),
            protocol = IpPacket.PROTOCOL_TCP,
            transport = bare,
            transportOffset = 20,
            transportLength = bare.size - 20
        )
        assertEquals(0x14FF, written)
    }

    /** The words of a packet, as they are on the wire. */
    private fun bytes(vararg lines: String): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        for (line in lines) {
            for (word in line.split(" ")) {
                if (word.isNotEmpty()) {
                    val value = word.toInt(16)
                    out.write((value shr 8) and 0xFF)
                    out.write(value and 0xFF)
                }
            }
        }
        return out.toByteArray()
    }
}
