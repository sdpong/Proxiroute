package com.sdpong.proxiroute.packet

import java.net.InetAddress

/**
 * One ip packet that came out of the tunnel.
 *
 * The tunnel hands over the bytes of a packet; everything else is worked out
 * from them. The packet is the only description of a flow that the machine
 * gives: the address of the client, the address it wants to reach, the port,
 * and the bytes.
 */
class IpPacket private constructor(
    val bytes: ByteArray,
    val version: Int,
    /** The length of the ip header, the part that says where the rest starts. */
    val headerLength: Int,
    val protocol: Int,
    val source: ByteArray,
    val destination: ByteArray,
    /** Where the tcp or udp header starts inside the packet. */
    val transportOffset: Int,
    /** How many bytes the tcp or udp part takes. */
    val transportLength: Int
) {

    val sourceAddress: InetAddress = InetAddress.getByAddress(source)
    val destinationAddress: InetAddress = InetAddress.getByAddress(destination)

    val sourcePort: Int = readPort(bytes, transportOffset)
    val destinationPort: Int = readPort(bytes, transportOffset + 2)

    /** The length of the tcp header, options included. Zero for udp. */
    val tcpHeaderLength: Int =
        if (protocol == PROTOCOL_TCP && transportOffset + 13 <= bytes.size) {
            val claimed = ((bytes[transportOffset + 12].toInt() and 0xF0) shr 4) * 4
            // a header that claims more than the packet carries is broken:
            // only what is really there can be read
            minOf(claimed, transportLength)
        } else {
            0
        }

    /**
     * The flags of the tcp header. Zero for udp.
     *
     * All eight of them are in the thirteenth byte of the header: the
     * twelfth holds the length of the header and the bits that are not used.
     */
    val flags: Int =
        if (protocol == PROTOCOL_TCP && transportOffset + 13 <= bytes.size) {
            bytes[transportOffset + 13].toInt() and 0xFF
        } else {
            0
        }

    /** The number of the first byte of the tcp packet. */
    val sequence: Long =
        if (protocol == PROTOCOL_TCP && transportOffset + 8 <= bytes.size) {
            readLong(bytes, transportOffset + 4)
        } else {
            0L
        }

    /** The number the tcp packet says it expects next. */
    val acknowledgment: Long =
        if (protocol == PROTOCOL_TCP && transportOffset + 12 <= bytes.size) {
            readLong(bytes, transportOffset + 8)
        } else {
            0L
        }

    /** The bytes of the tcp or udp packet that are not its header. */
    val payload: ByteArray by lazy {
        val start = when (protocol) {
            PROTOCOL_TCP -> transportOffset + tcpHeaderLength
            PROTOCOL_UDP -> transportOffset + 8
            else -> transportOffset
        }
        val end = minOf(bytes.size, transportOffset + transportLength)
        if (start >= end) ByteArray(0) else bytes.copyOfRange(start, end)
    }

    /** Whether this packet carries a tcp segment. */
    val isTcp: Boolean get() = protocol == PROTOCOL_TCP

    /** Whether this packet carries a udp datagram. */
    val isUdp: Boolean get() = protocol == PROTOCOL_UDP

    /**
     * The options of the tcp header, in the order the other end sent them.
     *
     * The answer to a handshake has to carry the same options back, so they
     * have to be readable from the packet the tunnel was given.
     */
    val tcpOptions: List<TcpOption> by lazy {
        if (!isTcp || tcpHeaderLength < 20) {
            emptyList()
        } else {
            TcpOptions.parse(bytes, transportOffset + 20, tcpHeaderLength - 20)
        }
    }

    /** The words that tell one flow from another. */
    val flowKey: String
        get() = "$protocol|$sourceAddress:$sourcePort|$destinationAddress:$destinationPort"

    companion object {
        const val PROTOCOL_TCP = 6
        const val PROTOCOL_UDP = 17

        /**
         * Read a packet out of the bytes the tunnel gave.
         *
         * Returns null when the bytes are not a packet this machine can make
         * sense of: a truncated one, or one of a shape that is not used here.
         */
        fun parse(bytes: ByteArray): IpPacket? {
            if (bytes.size < 20) return null
            return when ((bytes[0].toInt() and 0xF0) shr 4) {
                4 -> parseIpv4(bytes)
                6 -> parseIpv6(bytes)
                else -> null
            }
        }

        private fun parseIpv4(bytes: ByteArray): IpPacket? {
            val headerLength = (bytes[0].toInt() and 0x0F) * 4
            if (headerLength < 20 || bytes.size < headerLength) return null
            val totalLength = ((bytes[2].toInt() and 0xFF) shl 8) or (bytes[3].toInt() and 0xFF)
            val end = if (totalLength in 1..bytes.size) totalLength else bytes.size
            val protocol = bytes[9].toInt() and 0xFF
            if (protocol != PROTOCOL_TCP && protocol != PROTOCOL_UDP) return null
            val source = bytes.copyOfRange(12, 16)
            val destination = bytes.copyOfRange(16, 20)
            val transportLength = end - headerLength
            if (transportLength < 8) return null
            return IpPacket(
                bytes = bytes,
                version = 4,
                headerLength = headerLength,
                protocol = protocol,
                source = source,
                destination = destination,
                transportOffset = headerLength,
                transportLength = transportLength
            )
        }

        private fun parseIpv6(bytes: ByteArray): IpPacket? {
            if (bytes.size < 40) return null
            var protocol = bytes[6].toInt() and 0xFF
            var offset = 40
            var guard = 0
            // The chain of the extension headers says where the tcp or udp
            // header starts. Every one of them says how long it is.
            while (guard < 8) {
                when (protocol) {
                    0, 43, 60 -> {
                        if (offset + 2 > bytes.size) return null
                        val length = (bytes[offset + 1].toInt() and 0xFF) + 1
                        protocol = bytes[offset].toInt() and 0xFF
                        offset += length * 8
                    }
                    44 -> {
                        if (offset + 8 > bytes.size) return null
                        protocol = bytes[offset].toInt() and 0xFF
                        offset += 8
                    }
                    51 -> {
                        if (offset + 2 > bytes.size) return null
                        val length = (bytes[offset + 1].toInt() and 0xFF) + 2
                        protocol = bytes[offset].toInt() and 0xFF
                        offset += length * 4
                    }
                    else -> {
                        guard = 8
                        continue
                    }
                }
                guard++
            }
            if (protocol != PROTOCOL_TCP && protocol != PROTOCOL_UDP) return null
            val payloadLength = ((bytes[4].toInt() and 0xFF) shl 8) or (bytes[5].toInt() and 0xFF)
            val end = if (payloadLength > 0 && 40 + payloadLength <= bytes.size) {
                40 + payloadLength
            } else {
                bytes.size
            }
            if (offset + 8 > end) return null
            return IpPacket(
                bytes = bytes,
                version = 6,
                headerLength = 40,
                protocol = protocol,
                source = bytes.copyOfRange(8, 24),
                destination = bytes.copyOfRange(24, 40),
                transportOffset = offset,
                transportLength = end - offset
            )
        }

        private fun readPort(bytes: ByteArray, offset: Int): Int =
            ((bytes[offset].toInt() and 0xFF) shl 8) or (bytes[offset + 1].toInt() and 0xFF)

        private fun readLong(bytes: ByteArray, offset: Int): Long {
            var value = 0L
            for (index in 0 until 4) {
                value = (value shl 8) or (bytes[offset + index].toLong() and 0xFF)
            }
            return value
        }
    }
}
