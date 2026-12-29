import Foundation
import Darwin

// The packet side of the user-space IPv4 forwarder.
//
// The wildcard redirect of the gateway changes the destination of a web
// packet of a client to the address of this machine. A filter that changes
// the destination address of a packet leaves the checksum of the transport
// wrong, and the kernel throws the packet away without a word. A client
// whose name was answered by the DNS of this machine is given the address of
// this machine, so its traffic only has its port changed; a client that uses
// its own resolver (HTTPDNS, DoH, a hard-coded address) sends to the real
// address and needs the address change.
//
// The helper catches the packet before the filter, changes the destination
// to the address of this machine and the port to the port of the gateway,
// fixes the IPv4 header checksum and the TCP/UDP checksum, and puts the
// result back into the kernel through the utun interface. The wildcard
// redirect in the filter still creates the state by which the answer of the
// gateway is translated back to the real destination.
//
// This file is the pure part: it can be tried without root and without a
// socket.
enum IPv4WebPacketRewriter {

    static let tcpProtocol: UInt8 = 6
    static let udpProtocol: UInt8 = 17
    static let ethernetHeaderLength = 14
    static let minimumHeaderLength = 20

    // A piece of an IPv4 network with its prefix.
    struct IPv4CIDR: Equatable, Hashable {
        let bytes: [UInt8]
        let prefix: Int

        init?(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 1 || parts.count == 2 else { return nil }
            let host = String(parts[0])
            let prefixLength: Int
            if parts.count == 2 {
                guard let value = Int(parts[1]), value >= 0, value <= 32 else { return nil }
                prefixLength = value
            } else {
                prefixLength = 32
            }
            guard let raw = IPv4WebPacketRewriter.ipv4Bytes(host) else { return nil }
            var masked = raw
            for index in 0..<masked.count {
                let start = index * 8
                if start >= prefixLength {
                    masked[index] = 0
                } else if start + 8 > prefixLength {
                    let keep = prefixLength - start
                    let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - keep))
                    masked[index] &= mask
                }
            }
            self.bytes = masked
            self.prefix = prefixLength
        }

        // The bytes of the network prefix that can be compared as whole
        // bytes. Used to limit what the packet filter of the system hands to
        // the user-space forwarder.
        var prefixBytes: [UInt8] {
            return Array(bytes.prefix(prefix / 8))
        }

        func matches(_ address: [UInt8]) -> Bool {
            guard address.count == 4 else { return false }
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
        let protocolNumber: UInt8
        let headerLength: Int
        let totalLength: Int
    }

    struct PacketInfo: Equatable {
        let source: String
        let destination: String
        let sourceBytes: [UInt8]
        let destinationBytes: [UInt8]
        let sourcePort: Int
        let destinationPort: Int
        let protocolNumber: UInt8
        let headerLength: Int
    }

    // The client lists of the access policy, in the shape the rules of the
    // filter use them: only IPv4 entries, normalized, in order, no duplicates.
    static func normalizedIPv4CIDRs(_ rules: [AccessClientRule]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for rule in rules {
            guard let normalized = rule.normalized, rule.isIPv4CIDR else { continue }
            if seen.insert(normalized.cidr).inserted {
                out.append(normalized.cidr)
            }
        }
        return out
    }

    // The IPv4 sources that the wildcard redirect of the gateway takes in.
    static func policySourcesV4(subnetV4: String,
                                policy: GatewayAccessControl?) -> (allowed: [IPv4CIDR], denied: [IPv4CIDR]) {
        guard let subnet = IPv4CIDR(subnetV4) else { return ([], []) }
        let active = (policy?.enabled == true) ? policy : nil
        let deniedTexts = normalizedIPv4CIDRs(active?.deniedClients ?? [])
        let denied = deniedTexts.compactMap { IPv4CIDR($0) }
        var allowed: [IPv4CIDR] = [subnet]
        if let active, active.defaultPolicy == .deny {
            let trusted = normalizedIPv4CIDRs(active.trustedClients)
                .filter { !deniedTexts.contains($0) }
            allowed = trusted.compactMap { IPv4CIDR($0) }
        }
        return (allowed, denied)
    }

    static func sourceIsAllowed(_ source: [UInt8],
                                allowed: [IPv4CIDR],
                                denied: [IPv4CIDR]) -> Bool {
        guard allowed.contains(where: { $0.matches(source) }) else { return false }
        if denied.contains(where: { $0.matches(source) }) { return false }
        return true
    }

    // Whether the destination is outside the network of the clients, is not
    // one of the addresses of this machine and is not the address of a proxy.
    // Those destinations are carried by other rules of the filter, and a
    // second copy would be taken in twice or would make a proxy talk to
    // itself.
    static func destinationNeedsUserForwarder(_ destination: [UInt8],
                                              subnet: IPv4CIDR?,
                                              ownAddresses: [[UInt8]],
                                              proxyAddresses: [[UInt8]]) -> Bool {
        guard destination.count == 4 else { return false }
        if let subnet, subnet.matches(destination) { return false }
        if ownAddresses.contains(destination) { return false }
        if proxyAddresses.contains(destination) { return false }
        let first = destination[0]
        // 0.0.0.0/8
        if first == 0 { return false }
        // 127.0.0.0/8
        if first == 127 { return false }
        // 169.254.0.0/16
        if first == 169 && destination[1] == 254 { return false }
        // 224.0.0.0/4 and 240.0.0.0/4 (multicast and reserved/broadcast)
        if (first & 0xf0) == 0xe0 || (first & 0xf0) == 0xf0 { return false }
        return true
    }

    // MARK: - the bytes of the headers

    static func ipv4Bytes(_ text: String) -> [UInt8]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var storage = in_addr()
        guard trimmed.withCString({ inet_pton(AF_INET, $0, &storage) }) == 1 else { return nil }
        return withUnsafeBytes(of: &storage) { Array($0) }
    }

    static func ipv4Text(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 4 else { return nil }
        var storage = in_addr()
        withUnsafeMutableBytes(of: &storage) { raw in
            for index in 0..<4 { raw[index] = bytes[index] }
        }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        let shown = withUnsafePointer(to: &storage) { pointer in
            buffer.withUnsafeMutableBufferPointer { out in
                inet_ntop(AF_INET, pointer, out.baseAddress, socklen_t(out.count))
            }
        }
        guard shown != nil else { return nil }
        return String(cString: buffer)
    }

    // The IPv4 packet of an Ethernet frame. The Ethernet header is left out,
    // and the packet is cut at the length the IPv4 header says.
    static func ethernetIPv4Packet(from frame: [UInt8]) -> [UInt8]? {
        guard frame.count >= ethernetHeaderLength + minimumHeaderLength else { return nil }
        guard frame[12] == 0x08, frame[13] == 0x00 else { return nil }
        let start = ethernetHeaderLength
        guard frame[start] >> 4 == 4 else { return nil }
        let headerLength = Int(frame[start] & 0x0f) * 4
        guard headerLength >= minimumHeaderLength else { return nil }
        let totalLength = Int(frame[start + 2]) << 8 | Int(frame[start + 3])
        guard totalLength >= headerLength, frame.count >= start + totalLength else { return nil }
        return Array(frame[start..<(start + totalLength)])
    }

    static func addresses(of packet: [UInt8]) -> Addresses? {
        guard packet.count >= minimumHeaderLength else { return nil }
        guard packet[0] >> 4 == 4 else { return nil }
        let headerLength = Int(packet[0] & 0x0f) * 4
        guard headerLength >= minimumHeaderLength, packet.count >= headerLength else { return nil }
        let totalLength = Int(packet[2]) << 8 | Int(packet[3])
        guard totalLength >= headerLength, packet.count >= totalLength else { return nil }
        let sourceBytes = Array(packet[12..<16])
        let destinationBytes = Array(packet[16..<20])
        guard let source = ipv4Text(sourceBytes), let destination = ipv4Text(destinationBytes) else {
            return nil
        }
        return Addresses(source: source, destination: destination,
                         sourceBytes: sourceBytes, destinationBytes: destinationBytes,
                         protocolNumber: packet[9],
                         headerLength: headerLength,
                         totalLength: totalLength)
    }

    static func packetInfo(of packet: [UInt8]) -> PacketInfo? {
        guard let header = addresses(of: packet) else { return nil }
        guard header.protocolNumber == tcpProtocol || header.protocolNumber == udpProtocol else {
            return nil
        }
        // A fragment carries only a part of the transport header, and a
        // checksum written over it would be wrong. Only whole packets are
        // rewritten.
        let flagsAndOffset = Int(packet[6]) << 8 | Int(packet[7])
        guard flagsAndOffset & 0x3fff == 0 else { return nil }
        let payloadLength = header.totalLength - header.headerLength
        let minimum = header.protocolNumber == tcpProtocol ? 20 : 8
        guard payloadLength >= minimum else { return nil }
        let sourcePort = Int(packet[header.headerLength]) << 8 | Int(packet[header.headerLength + 1])
        let destinationPort = Int(packet[header.headerLength + 2]) << 8 | Int(packet[header.headerLength + 3])
        return PacketInfo(source: header.source,
                          destination: header.destination,
                          sourceBytes: header.sourceBytes,
                          destinationBytes: header.destinationBytes,
                          sourcePort: sourcePort,
                          destinationPort: destinationPort,
                          protocolNumber: header.protocolNumber,
                          headerLength: header.headerLength)
    }

    static func isWebDestination(protocolNumber: UInt8, destinationPort: Int) -> Bool {
        if protocolNumber == tcpProtocol {
            return destinationPort == 80 || destinationPort == 443
        }
        if protocolNumber == udpProtocol {
            return destinationPort == 443
        }
        return false
    }

    // The ePDG datagrams of Wi-Fi Calling: UDP 500 (IKE) and UDP 4500
    // (NAT-T). They are carried by the same user-space forwarder because the
    // filter does not fix the checksum when it changes the destination
    // address of the wildcard redirect.
    static func isWifiCallingDestination(protocolNumber: UInt8, destinationPort: Int) -> Bool {
        return protocolNumber == udpProtocol && (destinationPort == 500 || destinationPort == 4500)
    }

    // MARK: - the checksums and the rewrite

    // The one's complement checksum of a TCP or UDP segment over the IPv4
    // pseudo-header. The checksum field of the segment is expected to be
    // zero, and the result is the value that goes into that field.
    static func checksum(source: [UInt8], destination: [UInt8],
                         segment: [UInt8], protocolNumber: UInt8) -> UInt16? {
        guard source.count == 4, destination.count == 4 else { return nil }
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
        let upper: [UInt8] = [0, protocolNumber,
                              UInt8((length >> 8) & 0xff), UInt8(length & 0xff)]
        add(upper)
        add(segment)
        while sum > 0xffff { sum = (sum & 0xffff) + (sum >> 16) }
        return UInt16(~sum & 0xffff)
    }

    // The checksum of the IPv4 header. The checksum field must be zero in
    // the bytes that are given.
    static func headerChecksum(_ header: [UInt8]) -> UInt16? {
        guard header.count >= minimumHeaderLength, header.count % 2 == 0 else { return nil }
        var sum: UInt32 = 0
        var index = 0
        while index < header.count {
            sum += (UInt32(header[index]) << 8) | UInt32(header[index + 1])
            sum = (sum & 0xffff) + (sum >> 16)
            index += 2
        }
        while sum > 0xffff { sum = (sum & 0xffff) + (sum >> 16) }
        return UInt16(~sum & 0xffff)
    }

    // A copy of the web packet with the destination of this machine and the
    // port of the gateway. The source, the IPv4 options and the payload stay
    // what they were, and both checksums are written again.
    static func rewriteForRedirect(packet: [UInt8],
                                   redirectAddress: [UInt8],
                                   redirectPort: UInt16,
                                   wifiCalling: Bool = false) -> [UInt8]? {
        guard redirectAddress.count == 4,
              let info = packetInfo(of: packet),
              wifiCalling
                ? isWifiCallingDestination(protocolNumber: info.protocolNumber,
                                           destinationPort: info.destinationPort)
                : isWebDestination(protocolNumber: info.protocolNumber,
                                   destinationPort: info.destinationPort),
              let header = addresses(of: packet) else { return nil }
        let headerLength = header.headerLength
        let total = header.totalLength
        var out = Array(packet[0..<total])
        let source = Array(out[12..<16])
        out.replaceSubrange(16..<20, with: redirectAddress)
        out[headerLength + 2] = UInt8((redirectPort >> 8) & 0xff)
        out[headerLength + 3] = UInt8(redirectPort & 0xff)
        out[10] = 0
        out[11] = 0
        guard let ipChecksum = headerChecksum(Array(out[0..<headerLength])) else { return nil }
        out[10] = UInt8((ipChecksum >> 8) & 0xff)
        out[11] = UInt8(ipChecksum & 0xff)
        let checksumOffset = headerLength + (info.protocolNumber == tcpProtocol ? 16 : 6)
        guard checksumOffset + 1 < out.count else { return nil }
        out[checksumOffset] = 0
        out[checksumOffset + 1] = 0
        let segment = Array(out[headerLength..<total])
        guard let value = checksum(source: source, destination: redirectAddress,
                                   segment: segment, protocolNumber: info.protocolNumber) else {
            return nil
        }
        let stored = (info.protocolNumber == udpProtocol && value == 0) ? UInt16(0xffff) : value
        out[checksumOffset] = UInt8((stored >> 8) & 0xff)
        out[checksumOffset + 1] = UInt8(stored & 0xff)
        return out
    }
}
