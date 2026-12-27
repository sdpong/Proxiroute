import Foundation
import Darwin

// The IPv6 Router Advertisement service of the gateway mode.
//
// The gateway mode makes this machine the gateway of the network for IPv4.
// A client takes this machine as its IPv6 default gateway only when it is
// told so by a Router Advertisement (RFC 4861) with this machine as the
// router; a client that has the router of the network as its IPv6 default
// gateway sends its IPv6 traffic straight to the router and never comes
// through this machine.
//
// The Router Advertisements of this service are sent to one client at a time
// (unicast to the link-local address of the client), never to the all-nodes
// multicast address ff02::1. This machine is not the router of the whole
// link: an advertisement to every host of the link would move the IPv6
// default route of every device of the network, and the gateway mode may
// only affect the clients the person asked for.
//
// The advertisement offers a default route only. It carries no prefix
// information and no RDNSS option: the client keeps the addresses and the
// DNS servers it already has, and only its IPv6 default gateway is moved to
// this machine.
//
// This file holds the pure parts: the client list, the packet and the
// checksum. The socket and the neighbour table live in the helper, which is
// the program of root that sends the packets.

enum IPv6RouterAdvertisement {

    // The preference of a default router (RFC 4191, the two high bits of
    // the flags octet). A high preference makes a client choose this machine
    // over the router of the network, which advertises medium.
    enum Preference: UInt8 {
        case medium = 0
        case high = 1
        case low = 3

        // The two bits of the flags octet of the Router Advertisement.
        var flags: UInt8 { return (rawValue & 0x03) << 3 }
    }

    // One client of the Router Advertisement service.
    //
    // A client is named by its MAC address, its IPv4 address or its IPv6
    // link-local address. The helper resolves the first two to the link-local
    // address of the client on the interface of the gateway.
    enum Client: Equatable, Hashable {
        case mac(String)
        case ipv4(String)
        case linkLocal(String)
    }

    // The timing and the shape of the advertisement.
    //
    // A router lifetime of a minute is short on purpose: when the helper is
    // gone and no goodbye is sent, the clients drop the default route through
    // this machine within a minute and go back to the router of the network.
    static let defaultRouterLifetime: UInt16 = 60
    static let defaultInterval: TimeInterval = 5
    static let defaultHopLimit: UInt8 = 64
    static let defaultPreference: Preference = .high

    static let routerAdvertisementType: UInt8 = 134
    static let icmpv6NextHeader: UInt8 = 58
    static let sourceLinkLayerAddressOption: UInt8 = 1

    // MARK: - clients

    // A MAC address as lower-case pairs separated by colons, or nil when the
    // text is not a MAC address. One-digit parts are accepted, because the
    // neighbour tables of the system print them that way.
    static func normalizeMAC(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let unified = trimmed.replacingOccurrences(of: "-", with: ":")
        let parts = unified.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        var out: [String] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 2, part.allSatisfy({ $0.isHexDigit }) else { return nil }
            let value = UInt8(part, radix: 16) ?? 0
            out.append(String(format: "%02x", value))
        }
        return out.joined(separator: ":")
    }

    static func macBytes(_ text: String) -> [UInt8]? {
        guard let normalized = normalizeMAC(text) else { return nil }
        let bytes = normalized.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        return bytes.count == 6 ? bytes : nil
    }

    static func normalizeIPv4(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/") else { return nil }
        var address = in_addr()
        guard trimmed.withCString({ inet_pton(AF_INET, $0, &address) }) == 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return String(cString: buffer)
    }

    static func isLinkLocal(_ bytes: [UInt8]) -> Bool {
        return bytes.count == 16 && bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80
    }

    // The sixteen bytes of a link-local IPv6 address, or nil when the text
    // is not one. A zone suffix such as %en0 is accepted and left out: the
    // interface of the gateway is known to the helper.
    static func linkLocalBytes(_ text: String) -> [UInt8]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let host: String
        if let percent = trimmed.firstIndex(of: "%") {
            host = String(trimmed[..<percent])
        } else {
            host = trimmed
        }
        guard !host.isEmpty else { return nil }
        var address = in6_addr()
        guard host.withCString({ inet_pton(AF_INET6, $0, &address) }) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: &address) { Array($0) }
        return isLinkLocal(bytes) ? bytes : nil
    }

    static func ipv6Text(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 16 else { return nil }
        var address = in6_addr()
        withUnsafeMutableBytes(of: &address) { raw in
            for index in 0..<16 { raw[index] = bytes[index] }
        }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let shown = withUnsafePointer(to: &address) { pointer in
            buffer.withUnsafeMutableBufferPointer { out in
                inet_ntop(AF_INET6, pointer, out.baseAddress, socklen_t(out.count))
            }
        }
        guard shown != nil else { return nil }
        return String(cString: buffer)
    }

    static func parseClient(_ raw: String) -> Client? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let ipv4 = normalizeIPv4(trimmed) { return .ipv4(ipv4) }
        if let bytes = linkLocalBytes(trimmed), let text = ipv6Text(bytes) { return .linkLocal(text) }
        if let mac = normalizeMAC(trimmed) { return .mac(mac) }
        return nil
    }

    // The pieces of the text of the clients: one per line, separated by
    // commas or semicolons as well, with the empty pieces left out.
    private static func clientPieces(_ text: String) -> [String] {
        return text.components(separatedBy: CharacterSet(charactersIn: "\n\r,;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func parseClients(_ text: String) -> [Client] {
        var out: [Client] = []
        for piece in clientPieces(text) {
            guard let client = parseClient(piece), !out.contains(client) else { continue }
            out.append(client)
        }
        return out
    }

    // The pieces of the text that are not a client. The window shows them
    // so that a line that was typed wrong is not dropped without a word.
    static func invalidClientTexts(_ text: String) -> [String] {
        return clientPieces(text).filter { parseClient($0) == nil }
    }

    static func formatClient(_ client: Client) -> String {
        switch client {
        case .mac(let value): return value
        case .ipv4(let value): return value
        case .linkLocal(let value): return value
        }
    }

    static func formatClients(_ clients: [Client]) -> String {
        return clients.map { formatClient($0) }.joined(separator: "\n")
    }

    // The valid clients of a text, as normalized text, in the order they
    // were written and without duplicates. This is what the settings of the
    // machine keep.
    static func clientTexts(from text: String) -> [String] {
        return parseClients(text).map { formatClient($0) }
    }

    // MARK: - packet

    // The one's complement checksum of an ICMPv6 message (RFC 4443): the
    // IPv6 pseudo-header of the source and the destination, the length of
    // the message, the next-header number 58, and the message itself with
    // the checksum field zero.
    static func checksum(source: [UInt8], destination: [UInt8], message: [UInt8]) -> UInt16? {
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
        var upper = [UInt8](repeating: 0, count: 8)
        let length = message.count
        upper[0] = UInt8((length >> 24) & 0xff)
        upper[1] = UInt8((length >> 16) & 0xff)
        upper[2] = UInt8((length >> 8) & 0xff)
        upper[3] = UInt8(length & 0xff)
        upper[7] = icmpv6NextHeader
        add(upper)
        add(message)
        while sum > 0xffff { sum = (sum & 0xffff) + (sum >> 16) }
        return UInt16(~sum & 0xffff)
    }

    // The 24 bytes of a Router Advertisement: the 16-byte header and the
    // Source Link-Layer Address option of this machine. The checksum is
    // filled in for the source and the destination of the packet.
    //
    // Only a link-local source and a link-local unicast destination are
    // accepted: a Router Advertisement of RFC 4861 is sent from a link-local
    // address, and this service never sends one to a multicast address.
    static func message(source: [UInt8],
                        destination: [UInt8],
                        linkLayerAddress: [UInt8],
                        routerLifetime: UInt16 = defaultRouterLifetime,
                        preference: Preference = defaultPreference,
                        hopLimit: UInt8 = defaultHopLimit) -> [UInt8]? {
        guard source.count == 16, destination.count == 16,
              linkLayerAddress.count == 6,
              isLinkLocal(source), isLinkLocal(destination) else { return nil }
        var packet = [UInt8](repeating: 0, count: 24)
        packet[0] = routerAdvertisementType
        packet[1] = 0
        // bytes 2 and 3 are the checksum, filled in below
        packet[4] = hopLimit
        packet[5] = preference.flags
        packet[6] = UInt8((routerLifetime >> 8) & 0xff)
        packet[7] = UInt8(routerLifetime & 0xff)
        // reachable time and retrans timer stay zero: this machine is not
        // asking the clients to use its timers
        packet[16] = sourceLinkLayerAddressOption
        packet[17] = 1
        for index in 0..<6 { packet[18 + index] = linkLayerAddress[index] }
        guard let sum = checksum(source: source, destination: destination, message: packet) else { return nil }
        packet[2] = UInt8((sum >> 8) & 0xff)
        packet[3] = UInt8(sum & 0xff)
        return packet
    }
}
