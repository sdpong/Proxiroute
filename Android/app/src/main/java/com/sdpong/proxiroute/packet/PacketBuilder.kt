package com.sdpong.proxiroute.packet

import java.net.InetAddress

/**
 * The packets that go back into the tunnel.
 *
 * The tunnel is a device with two ends. The packets that come out of it are
 * the ones the machine sends, and the packets that go into it are the ones
 * the machine receives. When the tunnel hands a packet to the machine, the
 * machine believes it came from the other end of the wire, so the source of
 * the packet has to be the address the client was talking to.
 */
object PacketBuilder {

    const val FLAG_FIN = 0x01
    const val FLAG_SYN = 0x02
    const val FLAG_RST = 0x04
    const val FLAG_PSH = 0x08
    const val FLAG_ACK = 0x10

    private const val TCP_HEADER_LENGTH = 20
    private const val UDP_HEADER_LENGTH = 8
    private const val IPV4_HEADER_LENGTH = 20
    private const val IPV6_HEADER_LENGTH = 40
    private const val DEFAULT_WINDOW = 65535
    private const val TIME_TO_LIVE = 64

    /** The options of a tcp header cannot take more room than this. */
    private const val MAX_OPTION_LENGTH = 40

    /**
     * A tcp packet, with the ip header it needs to travel.
     *
     * The source and the destination are the addresses of the two ends, the
     * way the machine sees them.
     */
    fun tcp(
        source: InetAddress,
        destination: InetAddress,
        sourcePort: Int,
        destinationPort: Int,
        sequence: Long,
        acknowledgment: Long,
        flags: Int,
        window: Int = DEFAULT_WINDOW,
        options: ByteArray = ByteArray(0),
        payload: ByteArray = ByteArray(0)
    ): ByteArray {
        val sourceBytes = source.address
        val destinationBytes = destination.address
        val ipv6 = sourceBytes.size == 16

        val headerOptions = fitOptions(options)
        val headerLength = TCP_HEADER_LENGTH + headerOptions.size
        val transport = ByteArray(headerLength + payload.size)
        writePort(transport, 0, sourcePort)
        writePort(transport, 2, destinationPort)
        writeLong(transport, 4, sequence)
        writeLong(transport, 8, acknowledgment)
        transport[12] = ((headerLength / 4) shl 4).toByte()
        transport[13] = flags.toByte()
        writePort(transport, 14, window)
        writePort(transport, 18, 0)
        System.arraycopy(headerOptions, 0, transport, TCP_HEADER_LENGTH, headerOptions.size)
        System.arraycopy(payload, 0, transport, headerLength, payload.size)

        val checksum = InternetChecksum.ofTransport(
            source = sourceBytes,
            destination = destinationBytes,
            protocol = IpPacket.PROTOCOL_TCP,
            transport = transport,
            transportOffset = 0,
            transportLength = transport.size
        )
        writePort(transport, 16, checksum)

        return if (ipv6) {
            ipv6(sourceBytes, destinationBytes, transport)
        } else {
            ipv4(sourceBytes, destinationBytes, transport)
        }
    }

    /**
     * A udp datagram, with the ip header it needs to travel.
     *
     * The address the client sent to is the one that goes back out: the
     * client is waiting for the answer of that address and would drop an
     * answer that came from anywhere else.
     */
    fun udp(
        source: InetAddress,
        destination: InetAddress,
        sourcePort: Int,
        destinationPort: Int,
        payload: ByteArray
    ): ByteArray {
        val sourceBytes = source.address
        val destinationBytes = destination.address
        val ipv6 = sourceBytes.size == 16

        val transport = ByteArray(UDP_HEADER_LENGTH + payload.size)
        writePort(transport, 0, sourcePort)
        writePort(transport, 2, destinationPort)
        writePort(transport, 4, transport.size)
        System.arraycopy(payload, 0, transport, UDP_HEADER_LENGTH, payload.size)

        val checksum = InternetChecksum.ofTransport(
            source = sourceBytes,
            destination = destinationBytes,
            protocol = IpPacket.PROTOCOL_UDP,
            transport = transport,
            transportOffset = 0,
            transportLength = transport.size
        )
        // a checksum of zero means "there is none" for udp over ipv4
        writePort(transport, 6, if (checksum == 0 && !ipv6) 0 else checksum)

        return if (ipv6) {
            ipv6(sourceBytes, destinationBytes, transport, IpPacket.PROTOCOL_UDP)
        } else {
            ipv4(sourceBytes, destinationBytes, transport, IpPacket.PROTOCOL_UDP)
        }
    }

    private fun ipv4(source: ByteArray, destination: ByteArray, transport: ByteArray, protocol: Int = IpPacket.PROTOCOL_TCP): ByteArray {
        val packet = ByteArray(IPV4_HEADER_LENGTH + transport.size)
        packet[0] = 0x45
        writePort(packet, 2, packet.size)
        writePort(packet, 4, 0)
        // do not fragment: the machine is right there
        writePort(packet, 6, 0x4000)
        packet[8] = TIME_TO_LIVE.toByte()
        packet[9] = protocol.toByte()
        System.arraycopy(source, 0, packet, 12, 4)
        System.arraycopy(destination, 0, packet, 16, 4)
        writePort(packet, 10, InternetChecksum.of(packet, 0, IPV4_HEADER_LENGTH))
        System.arraycopy(transport, 0, packet, IPV4_HEADER_LENGTH, transport.size)
        return packet
    }

    private fun ipv6(source: ByteArray, destination: ByteArray, transport: ByteArray, protocol: Int = IpPacket.PROTOCOL_TCP): ByteArray {
        val packet = ByteArray(IPV6_HEADER_LENGTH + transport.size)
        // the version, the class of the traffic and the label are all zero
        packet[0] = 0x60
        writePort(packet, 4, transport.size)
        packet[6] = protocol.toByte()
        packet[7] = TIME_TO_LIVE.toByte()
        System.arraycopy(source, 0, packet, 8, 16)
        System.arraycopy(destination, 0, packet, 24, 16)
        System.arraycopy(transport, 0, packet, IPV6_HEADER_LENGTH, transport.size)
        return packet
    }

    private fun writePort(bytes: ByteArray, offset: Int, value: Int) {
        bytes[offset] = ((value shr 8) and 0xFF).toByte()
        bytes[offset + 1] = (value and 0xFF).toByte()
    }

    /**
     * The options have to fill the header in whole steps of four bytes.
     *
     * The length of the header is written in half of a byte, in steps of four
     * bytes, so options that do not end on such a step would make the length
     * of the header point to the wrong place. The rest is filled with the
     * option that means nothing at all.
     */
    private fun fitOptions(options: ByteArray): ByteArray {
        val keep = minOf(options.size, MAX_OPTION_LENGTH)
        if (keep % 4 == 0) return options.copyOf(keep)
        val padded = options.copyOf(keep + (4 - keep % 4))
        for (index in keep until padded.size) {
            padded[index] = TcpOptions.KIND_NOOP.toByte()
        }
        return padded
    }

    /**
     * Write a number of four bytes.
     *
     * The numbers of tcp are four bytes long and they turn over: a flow that
     * sends more than four gigabytes starts counting again from zero.
     */
    private fun writeLong(bytes: ByteArray, offset: Int, value: Long) {
        val number = value and 0xFFFFFFFFL
        for (index in 0 until 4) {
            bytes[offset + index] = ((number shr (24 - index * 8)) and 0xFF).toByte()
        }
    }
}
