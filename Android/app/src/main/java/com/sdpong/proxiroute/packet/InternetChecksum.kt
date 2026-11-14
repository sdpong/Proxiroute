package com.sdpong.proxiroute.packet

/**
 * The checksum of the internet.
 *
 * It is the one's complement of the one's complement sum of the words. The
 * same sum is used for the header of an ip packet and for the header of a
 * tcp or udp packet with the addresses of the two ends put in front of it.
 *
 * The kernel of the machine checks what we write into the tunnel, so a
 * checksum that is wrong is a packet that never arrives.
 */
object InternetChecksum {

    /** The sum of the words of the piece of memory, ready to be folded. */
    fun sum(data: ByteArray, offset: Int = 0, length: Int = data.size - offset): Int {
        var total = 0
        var index = offset
        val end = offset + length
        while (index + 1 < end) {
            total += ((data[index].toInt() and 0xFF) shl 8) or (data[index + 1].toInt() and 0xFF)
            index += 2
        }
        // an odd byte is the high half of a word
        if (index < end) {
            total += (data[index].toInt() and 0xFF) shl 8
        }
        return total
    }

    /** The sum of two pieces of memory, as if they were one. */
    fun sum(first: ByteArray, second: ByteArray): Int = sum(first) + sum(second)

    /** Fold the carries down and take the ones complement of what is left. */
    fun fold(total: Int): Int {
        var value = total
        while (value shr 16 != 0) {
            value = (value and 0xFFFF) + (value shr 16)
        }
        return value.inv() and 0xFFFF
    }

    /** The checksum of a piece of memory. */
    fun of(data: ByteArray, offset: Int = 0, length: Int = data.size - offset): Int =
        fold(sum(data, offset, length))

    /**
     * The checksum of a tcp or udp packet.
     *
     * The addresses of the two ends and the length of the packet are put in
     * front of the packet itself, and the checksum is taken over all of it.
     * The field of the checksum itself has to be empty while it is computed,
     * so the caller writes the answer into it afterwards.
     */
    fun ofTransport(
        source: ByteArray,
        destination: ByteArray,
        protocol: Int,
        transport: ByteArray,
        transportOffset: Int,
        transportLength: Int
    ): Int {
        var total = sum(source) + sum(destination)
        // The pseudo header in front of the packet: a zero and the protocol
        // make one word, and the length of the packet is the word after it.
        // The two of them are words of their own — put them together in one
        // word and the sum is not the sum the other end makes.
        total += protocol and 0xFF
        total += transportLength and 0xFFFF
        total += sum(transport, transportOffset, transportLength)
        return fold(total)
    }
}
