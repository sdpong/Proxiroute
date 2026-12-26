import Foundation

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
               let text = ipv6Host(of: addr) {
                let lower = text.lowercased()
                if !text.contains("%"), text != "::1", text != "::",
                   !lower.hasPrefix("fe8"), !lower.hasPrefix("fe9"),
                   !lower.hasPrefix("fea"), !lower.hasPrefix("feb"),
                   !lower.hasPrefix("ff") {
                    out.append(Entry(address: text, name: String(cString: ifa.ifa_name)))
                }
            }
            current = ifa.ifa_next
        }
        return out
    }

    // WP14: the ipv6 address of one interface, when it has a usable one.
    static func addressV6(ofInterface name: String) -> String? {
        return allV6().first(where: { $0.name == name })?.address
    }
}
