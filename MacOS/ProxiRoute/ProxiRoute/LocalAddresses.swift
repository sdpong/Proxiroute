import Foundation
import Darwin

// The addresses of this machine.
//
// The server can listen on one of them, and then it is only reachable
// through the network that address belongs to. That is how a Mac that is
// plugged in and also on a wireless network offers its proxy on the wired
// side only.
enum LocalAddresses {

    struct Entry: Identifiable {
        let address: String
        let name: String
        var id: String { address }
    }

    // The text of an IPv4 address.
    //
    // The pointer of the interface list is used as it is. Copying the generic
    // sockaddr out of it truncates every family whose address does not fit in
    // the 16 bytes of sockaddr - sockaddr_in6 is 28 bytes - and the last bytes
    // of the address are read from whatever the stack holds.
    private static func ipv4Host(of address: UnsafeMutablePointer<sockaddr>) -> String? {
        let storage = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee
        var raw = storage.sin_addr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &raw, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return String(cString: buffer)
    }

    // The text of an IPv6 address.
    private static func ipv6Host(of address: UnsafeMutablePointer<sockaddr>) -> String? {
        let storage = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in6.self).pointee
        var raw = storage.sin6_addr
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &raw, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
        return String(cString: buffer)
    }

    // every address that is of use: the ones of the interfaces that are up,
    // and not the loopback
    static func all() -> [Entry] {
        var out: [Entry] = []
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return out }
        defer { freeifaddrs(pointer) }

        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let ifa = entry.pointee
            if let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               let text = ipv4Host(of: addr), text != "127.0.0.1" {
                let name = String(cString: ifa.ifa_name)
                out.append(Entry(address: text, name: name))
            }
            current = ifa.ifa_next
        }
        return out
    }

    // the address of one interface
    //
    // The gateway mode needs the address of the card it is the gateway of:
    // the traffic of the network is redirected to that address, and not to
    // the loopback. The answer of the filter has to come from the same
    // place the traffic was sent to, or the kernel does not recognise it as
    // the answer of the traffic it redirected.
    static func address(ofInterface name: String) -> String? {
        return all().first(where: { $0.name == name })?.address
    }

    // WP14: every usable ipv6 address of this machine.
    //
    // The loopback, the link local addresses and the multicast addresses are
    // left out: they are not addresses of the network of the clients, and a
    // link local address cannot be written in a rule of the filter without a
    // scope.
    static func allV6() -> [Entry] {
        var out: [Entry] = []
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return out }
        defer { freeifaddrs(pointer) }

        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let ifa = entry.pointee
            if let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET6),
               let text = ipv6Host(of: addr), isUsableIPv6(text) {
                out.append(Entry(address: text, name: String(cString: ifa.ifa_name)))
            }
            current = ifa.ifa_next
        }
        return out
    }

    // Whether an ipv6 address can be used for the gateway: the loopback, the
    // wildcard, the link-local and the multicast addresses are left out.
    private static func isUsableIPv6(_ text: String) -> Bool {
        let lower = text.lowercased()
        return !text.contains("%") && text != "::1" && text != "::" &&
            !lower.hasPrefix("fe8") && !lower.hasPrefix("fe9") &&
            !lower.hasPrefix("fea") && !lower.hasPrefix("feb") &&
            !lower.hasPrefix("ff")
    }

    // WP14: the ipv6 address of one interface, when it has a usable one.
    //
    // The first address of the card is not always the current one: after a
    // prefix change the deprecated address of the old prefix can still come
    // first. An address that is deprecated, tentative or duplicated is left
    // out, and a global unicast address is preferred over a unique local or
    // a temporary one.
    static func addressV6(ofInterface name: String) -> String? {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return nil }
        defer { freeifaddrs(pointer) }

        var candidates: [IPv6Candidate] = []
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let ifa = entry.pointee
            if String(cString: ifa.ifa_name) == name,
               ifa.ifa_addr.pointee.sa_family == UInt8(AF_INET6),
               let text = ipv6Host(of: ifa.ifa_addr), isUsableIPv6(text) {
                let flags = ipv6AddressFlags(of: text, on: name) ?? 0
                candidates.append(IPv6Candidate(address: text, flags: flags))
            }
            current = ifa.ifa_next
        }
        return preferredIPv6(candidates)
    }

    struct IPv6Candidate: Equatable {
        let address: String
        let flags: UInt32
    }

    // The best ipv6 address of the candidates: deprecated, tentative and
    // duplicated addresses are left out; global unicast is preferred over
    // unique local, stable over temporary and secured over unsecured.
    static func preferredIPv6(_ candidates: [IPv6Candidate]) -> String? {
        let deprecated: UInt32 = 0x0010
        let tentative: UInt32 = 0x0002
        let duplicated: UInt32 = 0x0004
        var best: String? = nil
        var bestScore = -1
        for candidate in candidates {
            guard isUsableIPv6(candidate.address), let bytes = ipv6Bytes(candidate.address) else {
                continue
            }
            if candidate.flags & (deprecated | tentative | duplicated) != 0 { continue }
            var score = 0
            let first = bytes[0]
            if first & 0xe0 == 0x20 {
                score += 1000
            } else if first & 0xfe == 0xfc {
                score += 100
            } else {
                score += 10
            }
            if candidate.flags & 0x0080 == 0 { score += 100 }
            if candidate.flags & 0x0400 != 0 { score += 20 }
            if candidate.flags & 0x0100 == 0 { score += 5 }
            if score > bestScore {
                bestScore = score
                best = candidate.address
            }
        }
        return best
    }

    private static func ipv6Bytes(_ text: String) -> [UInt8]? {
        guard !text.contains("%") else { return nil }
        var storage = in6_addr()
        guard text.withCString({ inet_pton(AF_INET6, $0, &storage) }) == 1 else { return nil }
        return withUnsafeBytes(of: &storage) { Array($0) }
    }

    // The flags of one ipv6 address of a card (SIOCGIFAFLAG_IN6). The C
    // macro is not imported by Swift, so the request number is built the way
    // the header builds it.
    private static func ipv6AddressFlags(of address: String, on interface: String) -> UInt32? {
        var storage = in6_addr()
        guard address.withCString({ inet_pton(AF_INET6, $0, &storage) }) == 1 else { return nil }
        let fd = socket(AF_INET6, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var request = in6_ifreq()
        withUnsafeMutableBytes(of: &request) { raw in
            let name = interface.utf8CString
            for index in 0..<min(16, max(0, name.count - 1)) {
                raw[index] = UInt8(bitPattern: name[index])
            }
        }
        request.ifr_ifru.ifru_addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        request.ifr_ifru.ifru_addr.sin6_family = sa_family_t(AF_INET6)
        request.ifr_ifru.ifru_addr.sin6_addr = storage
        let sizeBits = UInt(MemoryLayout<in6_ifreq>.size) << 16
        let groupBits = UInt(UInt8(ascii: "i")) << 8
        let code = UInt(0xC0000000) | sizeBits | groupBits | UInt(73)
        guard ioctl(fd, code, &request) == 0 else { return nil }
        return UInt32(bitPattern: request.ifr_ifru.ifru_flags6)
    }
}
