import Foundation
import Darwin

// The packet side of the user-space IPv6 forwarder.
//
// macOS pf changes the destination address of an IPv6 packet without fixing
// the checksum of the transport. The kernel throws such a packet away before
// it reaches the port of the gateway, so the wildcard redirect of the
// gateway mode cannot carry the web traffic of an IPv6 client.
//
// The helper catches the packet from the interface before the filter, changes
// the destination to the address of this machine and the port to the port of
// the gateway, fixes the checksum, and puts the result back into the kernel
// through a utun interface. The rules of the filter still hold the wildcard
// redirect: they make the state by which the answer of the gateway is
// translated back to the place the client asked for. The answer is a rewrite
// of the source address, and pf fixes the checksum of that direction.
//
// This file is the pure part: the checksum, the reading of the Ethernet and
// IPv6 headers, the rewrite and the lists of clients of the access policy.
// It can be tried without root and without a socket.

enum IPv6WebPacketRewriter {

    // The two kinds of the transport that the gateway takes in.
    static let tcpNextHeader: UInt8 = 6
    static let udpNextHeader: UInt8 = 17
    static let ethernetHeaderLength = 14
    static let ipv6HeaderLength = 40
    static let webPorts: Set<Int> = [80, 443]

    // A piece of an IPv6 network with its prefix, for the source lists of
    // the access policy and for the subnet of the clients.
    struct IPv6CIDR: Equatable, Hashable {
        let bytes: [UInt8]
        let prefix: Int

        init?(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 1 || parts.count == 2 else { return nil }
            let host = String(parts[0])
            guard !host.contains("%") else { return nil }
            let prefixLength: Int
            if parts.count == 2 {
                guard let value = Int(parts[1]), value >= 0, value <= 128 else { return nil }
                prefixLength = value
            } else {
                prefixLength = 128
            }
            var storage = in6_addr()
            guard host.withCString({ inet_pton(AF_INET6, $0, &storage) }) == 1 else { return nil }
            var raw = withUnsafeBytes(of: &storage) { Array($0) }
            for index in 0..<raw.count {
                let start = index * 8
                if start >= prefixLength {
                    raw[index] = 0
                } else if start + 8 > prefixLength {
                    let keep = prefixLength - start
                    let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - keep))
                    raw[index] &= mask
                }
            }
            self.bytes = raw
            self.prefix = prefixLength
        }

        // The bytes of the network prefix that can be compared as whole
        // bytes. Used to limit what the packet filter of the system hands to
        // the user-space forwarder.
        var prefixBytes: [UInt8] {
            return Array(bytes.prefix(prefix / 8))
        }

        func matches(_ address: [UInt8]) -> Bool {
            guard address.count == 16 else { return false }
            let full = prefix / 8
            if full > 0 && bytes[0..<full] != address[0..<full] {
                return false
            }
            let remainder = prefix % 8
            if remainder > 0 {
                let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - remainder))
                if (bytes[full] & mask) != (address[full] & mask) {
                    return false
                }
            }
            return true
        }
    }

    struct Addresses: Equatable {
        let source: String
        let destination: String
        let sourceBytes: [UInt8]
        let destinationBytes: [UInt8]
        let nextHeader: UInt8
    }

    struct PacketInfo: Equatable {
        let source: String
        let destination: String
        let sourceBytes: [UInt8]
        let destinationBytes: [UInt8]
        let sourcePort: Int
        let destinationPort: Int
        let nextHeader: UInt8
    }

    // The client lists of the access policy, in the shape the rules of the
    // filter use them: only IPv6 entries, normalized, in order, no duplicates.
    static func normalizedIPv6CIDRs(_ rules: [AccessClientRule]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for rule in rules {
            guard let normalized = rule.normalized, rule.isIPv6CIDR else { continue }
            if seen.insert(normalized.cidr).inserted {
                out.append(normalized.cidr)
            }
        }
        return out
    }

    // The IPv6 sources that the wildcard redirect of the gateway takes in.
    // The same decision as the rules of the filter: an active access policy
    // with the default deny takes in only the trusted clients that are not
    // denied, and a denied range is kept out in every case.
    static func policySourcesV6(subnetV6: String,
                                policy: GatewayAccessControl?) -> (allowed: [IPv6CIDR], denied: [IPv6CIDR]) {
        guard let subnet = IPv6CIDR(subnetV6) else { return ([], []) }
        let active = (policy?.enabled == true) ? policy : nil
        let deniedTexts = normalizedIPv6CIDRs(active?.deniedClients ?? [])
        let denied = deniedTexts.compactMap { IPv6CIDR($0) }
        var allowed: [IPv6CIDR] = [subnet]
        if let active, active.defaultPolicy == .deny {
            let trusted = normalizedIPv6CIDRs(active.trustedClients)
                .filter { !deniedTexts.contains($0) }
            allowed = trusted.compactMap { IPv6CIDR($0) }
        }
        return (allowed, denied)
    }

    static func sourceIsAllowed(_ source: [UInt8],
                                allowed: [IPv6CIDR],
                                denied: [IPv6CIDR]) -> Bool {
        guard allowed.contains(where: { $0.matches(source) }) else { return false }
        if denied.contains(where: { $0.matches(source) }) { return false }
        return true
    }

    // Whether the destination is outside the network of the clients and is
    // not one of the addresses of this machine. The traffic to this machine
    // is already carried by the redirect that changes only the port, and a
    // second copy would be taken in twice.
    static func destinationNeedsUserForwarder(_ destination: [UInt8],
                                              subnet: IPv6CIDR?,
                                              ownAddresses: [[UInt8]],
                                              proxyAddresses: [[UInt8]] = []) -> Bool {
        guard destination.count == 16 else { return false }
        if let subnet, subnet.matches(destination) { return false }
        if ownAddresses.contains(destination) { return false }
        if proxyAddresses.contains(destination) { return false }
        // the wildcard redirect of the filter does not name a link-local or
        // a multicast address: those are not places of the web
        if destination[0] == 0xff { return false }
        if destination[0] == 0xfe && (destination[1] & 0xc0) == 0x80 { return false }
        if destination[0..<15].allSatisfy({ $0 == 0 }) && (destination[15] == 0 || destination[15] == 1) {
            return false
        }
        return true
    }

    // MARK: - the bytes of the headers

    static func ipv6Bytes(_ text: String) -> [UInt8]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("%") else { return nil }
        var storage = in6_addr()
        guard trimmed.withCString({ inet_pton(AF_INET6, $0, &storage) }) == 1 else { return nil }
        return withUnsafeBytes(of: &storage) { Array($0) }
    }

    static func ipv6Text(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 16 else { return nil }
        var storage = in6_addr()
        withUnsafeMutableBytes(of: &storage) { raw in
            for index in 0..<16 { raw[index] = bytes[index] }
        }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let shown = withUnsafePointer(to: &storage) { pointer in
            buffer.withUnsafeMutableBufferPointer { out in
                inet_ntop(AF_INET6, pointer, out.baseAddress, socklen_t(out.count))
            }
        }
        guard shown != nil else { return nil }
        return String(cString: buffer)
    }

    static func ethernetSourceMAC(from frame: [UInt8]) -> String? {
        guard frame.count >= ethernetHeaderLength else { return nil }
        return frame[6..<12].map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    // The IPv6 packet of an Ethernet frame. The Ethernet header is left out,
    // and the packet is cut at the length the IPv6 header says.
    static func ethernetIPv6Packet(from frame: [UInt8]) -> [UInt8]? {
        guard frame.count >= ethernetHeaderLength + ipv6HeaderLength else { return nil }
        guard frame[12] == 0x86, frame[13] == 0xdd else { return nil }
        let start = ethernetHeaderLength
        let version = frame[start] >> 4
        guard version == 6 else { return nil }
        let payloadLength = Int(frame[start + 4]) << 8 | Int(frame[start + 5])
        let total = ipv6HeaderLength + payloadLength
        guard frame.count >= start + total else { return nil }
        return Array(frame[start..<(start + total)])
    }

    static func addresses(of packet: [UInt8]) -> Addresses? {
        guard packet.count >= ipv6HeaderLength else { return nil }
        guard packet[0] >> 4 == 6 else { return nil }
        let payloadLength = Int(packet[4]) << 8 | Int(packet[5])
        guard payloadLength > 0, packet.count >= ipv6HeaderLength + payloadLength else { return nil }
        let sourceBytes = Array(packet[8..<24])
        let destinationBytes = Array(packet[24..<40])
        guard let source = ipv6Text(sourceBytes), let destination = ipv6Text(destinationBytes) else {
            return nil
        }
        return Addresses(source: source, destination: destination,
                         sourceBytes: sourceBytes, destinationBytes: destinationBytes,
                         nextHeader: packet[6])
    }

    static func packetInfo(of packet: [UInt8]) -> PacketInfo? {
        guard let header = addresses(of: packet) else { return nil }
        guard header.nextHeader == tcpNextHeader || header.nextHeader == udpNextHeader else {
            return nil
        }
        let payloadLength = Int(packet[4]) << 8 | Int(packet[5])
        let minimum = header.nextHeader == tcpNextHeader ? 20 : 8
        guard payloadLength >= minimum else { return nil }
        let sourcePort = Int(packet[40]) << 8 | Int(packet[41])
        let destinationPort = Int(packet[42]) << 8 | Int(packet[43])
        return PacketInfo(source: header.source,
                          destination: header.destination,
                          sourceBytes: header.sourceBytes,
                          destinationBytes: header.destinationBytes,
                          sourcePort: sourcePort,
                          destinationPort: destinationPort,
                          nextHeader: header.nextHeader)
    }

    static func isWebDestination(nextHeader: UInt8, destinationPort: Int) -> Bool {
        if nextHeader == tcpNextHeader {
            return destinationPort == 80 || destinationPort == 443
        }
        if nextHeader == udpNextHeader {
            return destinationPort == 443
        }
        return false
    }

    // MARK: - the checksum and the rewrite

    // The one's complement checksum of a TCP or UDP segment over an IPv6
    // pseudo-header. The checksum field of the segment is expected to be
    // zero, and the result is the value that goes into that field.
    static func checksum(source: [UInt8], destination: [UInt8],
                         segment: [UInt8], nextHeader: UInt8) -> UInt16? {
        guard source.count == 16, destination.count == 16 else { return nil }
        var sum: UInt32 = 0
        func add(_ bytes: [UInt8]) {
            var index = 0
            while index + 1 < bytes.count {
                sum += (UInt32(bytes[index]) << 8) | UInt32(bytes[index + 1])
                sum = (sum & 0xffff) + (sum >> 16)
                index += 2
            }
            if index < bytes.count {
                sum += UInt32(bytes[index]) << 8
                sum = (sum & 0xffff) + (sum >> 16)
            }
        }
        add(source)
        add(destination)
        let length = segment.count
        var upper = [UInt8](repeating: 0, count: 8)
        upper[0] = UInt8((length >> 24) & 0xff)
        upper[1] = UInt8((length >> 16) & 0xff)
        upper[2] = UInt8((length >> 8) & 0xff)
        upper[3] = UInt8(length & 0xff)
        upper[7] = nextHeader
        add(upper)
        add(segment)
        while sum > 0xffff { sum = (sum & 0xffff) + (sum >> 16) }
        return UInt16(~sum & 0xffff)
    }

    // A copy of the web packet with the destination of this machine and the
    // port of the gateway. The source and the payload stay what they were,
    // and the checksum of the transport is written again.
    static func rewriteForRedirect(packet: [UInt8],
                                   redirectAddress: [UInt8],
                                   redirectPort: UInt16) -> [UInt8]? {
        guard redirectAddress.count == 16,
              let info = packetInfo(of: packet),
              isWebDestination(nextHeader: info.nextHeader, destinationPort: info.destinationPort) else {
            return nil
        }
        let payloadLength = Int(packet[4]) << 8 | Int(packet[5])
        let total = ipv6HeaderLength + payloadLength
        var out = Array(packet[0..<total])
        let source = Array(out[8..<24])
        out.replaceSubrange(24..<40, with: redirectAddress)
        out[42] = UInt8((redirectPort >> 8) & 0xff)
        out[43] = UInt8(redirectPort & 0xff)
        var checksumOffset = 0
        if info.nextHeader == tcpNextHeader {
            checksumOffset = 40 + 16
        } else {
            checksumOffset = 40 + 6
        }
        guard checksumOffset + 1 < out.count else { return nil }
        out[checksumOffset] = 0
        out[checksumOffset + 1] = 0
        let segment = Array(out[40..<total])
        guard let value = checksum(source: source, destination: redirectAddress,
                                   segment: segment, nextHeader: info.nextHeader) else {
            return nil
        }
        let stored = (info.nextHeader == udpNextHeader && value == 0) ? UInt16(0xffff) : value
        out[checksumOffset] = UInt8((stored >> 8) & 0xff)
        out[checksumOffset + 1] = UInt8(stored & 0xff)
        return out
    }
}
