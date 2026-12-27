import Foundation

// The addresses of this machine, in the form the rules of the filter want.
//
// The rules say "the traffic from this network" and "the traffic of this
// machine", and both of those are read from the interface itself. Reading
// them at the moment the gateway is turned on means the rules always
// describe the network as it is then, and not as it was when the app was
// written.

enum GatewayNetwork {

    // The loopback.
    //
    // The traffic of the network is redirected to it, and it is not an
    // address of this machine on the network: the rules that keep the traffic
    // meant for this machine out of the redirect do not name it, and the
    // packet that was just redirected is not let go by them.
    static let loopback = "127.0.0.1"

    // What is known about one interface.
    struct Info {
        // the address of this machine on that interface
        let address: String
        // the network the clients are on, e.g. "192.168.254.0/24"
        let subnet: String
        // WP14: the ipv6 address of this machine on the same interface and
        // the ipv6 network of the clients, when the interface has a usable
        // one. The link local addresses are left out: a link local address
        // needs a scope to be written down, and a rule of the filter cannot
        // name one.
        let addressV6: String?
        let subnetV6: String?

        init(address: String, subnet: String,
             addressV6: String? = nil, subnetV6: String? = nil) {
            self.address = address
            self.subnet = subnet
            self.addressV6 = addressV6
            self.subnetV6 = subnetV6
        }
    }

    // What the interface looks like right now.
    //
    // The address and the mask are read from the system, and the network is
    // made of them: the address of the machine with the bits of the mask
    // that are set. That is the network the clients are on.
    static func info(interface: String) -> Info? {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return nil }
        defer { freeifaddrs(pointer) }

        var address: String?
        var mask: String?
        var addressV6: String?
        var maskV6: String?

        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let ifa = entry.pointee
            let name = String(cString: ifa.ifa_name)
            if name == interface, ifa.ifa_addr.pointee.sa_family == UInt8(AF_INET) {
                address = host(of: ifa.ifa_addr)
                if let netmask = ifa.ifa_netmask {
                    mask = host(of: netmask)
                }
            }
            if name == interface, ifa.ifa_addr.pointee.sa_family == UInt8(AF_INET6),
               addressV6 == nil {
                if let found = ipv6Host(of: ifa.ifa_addr), isUsableIPv6(found) {
                    addressV6 = found
                    if let netmask = ifa.ifa_netmask {
                        maskV6 = ipv6Host(of: netmask)
                    }
                }
            }
            current = ifa.ifa_next
        }

        guard let address, let mask else { return nil }
        guard let subnet = subnet(address: address, mask: mask) else { return nil }
        var subnetV6: String?
        if let addressV6, let maskV6 {
            subnetV6 = GatewayNetwork.subnetV6(address: addressV6, mask: maskV6)
        }
        return Info(address: address, subnet: subnet,
                    addressV6: subnetV6 == nil ? nil : addressV6,
                    subnetV6: subnetV6)
    }

    // Every address of one interface.
    //
    // The gateway has to know which addresses the card of the clients has
    // now: the rules of the filter point at one of them, and a rule that
    // points at an address the card does not have any more sends the traffic
    // of the clients nowhere.
    static func addresses(ofInterface name: String) -> [String] {
        var out: [String] = []
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return out }
        defer { freeifaddrs(pointer) }

        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let ifa = entry.pointee
            let interface = String(cString: ifa.ifa_name)
            if interface == name, ifa.ifa_addr.pointee.sa_family == UInt8(AF_INET),
               let address = host(of: ifa.ifa_addr), address != loopback {
                out.append(address)
            }
            current = ifa.ifa_next
        }

        // the same address may be there twice
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    // Every address of this machine.
    //
    // The rules of the gateway have to keep the traffic of this machine out
    // of the redirect, and this machine may have more than one address: a
    // second card on the network of the clients, or an address that was
    // added by hand. A guard that names one address leaves the others open,
    // so every address gets a rule of its own.
    //
    // The loopback is not one of them: the traffic of the loopback never
    // comes in through the interface of the clients.
    //
    // WP14: the ipv6 addresses of this machine are in the list as well, and
    // the rules of the filter keep the traffic of this machine out of the
    // redirect for both families. The link local addresses are left out:
    // they cannot be written in a rule without a scope.
    static func addresses() -> [String] {
        var out: [String] = []
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return out }
        defer { freeifaddrs(pointer) }

        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let ifa = entry.pointee
            if ifa.ifa_addr.pointee.sa_family == UInt8(AF_INET) {
                if let address = host(of: ifa.ifa_addr), address != "127.0.0.1" {
                    out.append(address)
                }
            } else if ifa.ifa_addr.pointee.sa_family == UInt8(AF_INET6) {
                if let address = ipv6Host(of: ifa.ifa_addr), isUsableIPv6(address) {
                    out.append(address)
                }
            }
            current = ifa.ifa_next
        }

        // the same address may be on two cards, and a rule that names it
        // twice is a rule that is read twice
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }.sorted()
    }

    // The first usable ipv6 address of one interface.
    //
    // The gateway follows the card of the clients: the ipv6 address of the
    // card is the place the traffic of the ipv6 clients is redirected to.
    static func ipv6Address(ofInterface name: String) -> String? {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return nil }
        defer { freeifaddrs(pointer) }

        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let ifa = entry.pointee
            let interface = String(cString: ifa.ifa_name)
            if interface == name, ifa.ifa_addr.pointee.sa_family == UInt8(AF_INET6),
               let address = ipv6Host(of: ifa.ifa_addr), isUsableIPv6(address) {
                return address
            }
            current = ifa.ifa_next
        }
        return nil
    }

    // The link-local ipv6 address of one interface.
    //
    // The Router Advertisement is sent from this address: RFC 4861 requires
    // the source of a Router Advertisement to be a link-local address of the
    // router, and the clients learn the default router by this address. The
    // global addresses of the interface are not used as the source.
    static func linkLocalIPv6(ofInterface name: String) -> String? {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return nil }
        defer { freeifaddrs(pointer) }

        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let ifa = entry.pointee
            let interface = String(cString: ifa.ifa_name)
            if interface == name, ifa.ifa_addr.pointee.sa_family == UInt8(AF_INET6),
               let address = ipv6Host(of: ifa.ifa_addr),
               let bytes = ipv6Bytes(address),
               bytes[0] == 0xfe, (bytes[1] & 0xc0) == 0x80 {
                return address
            }
            current = ifa.ifa_next
        }
        return nil
    }

    // The link-layer (MAC) address of one interface, six bytes.
    //
    // The Source Link-Layer Address option of the Router Advertisement tells
    // a client the MAC address of this machine, so that the client does not
    // have to ask for it with a Neighbor Solicitation before it can send a
    // packet to the default router.
    static func linkLayerAddress(ofInterface name: String) -> [UInt8]? {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return nil }
        defer { freeifaddrs(pointer) }

        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let ifa = entry.pointee
            let interface = String(cString: ifa.ifa_name)
            if interface == name, let address = ifa.ifa_addr,
               address.pointee.sa_family == UInt8(AF_LINK) {
                let base = UnsafeRawPointer(address)
                let link = base.assumingMemoryBound(to: sockaddr_dl.self).pointee
                if Int(link.sdl_alen) == 6 {
                    let dataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) ?? 8
                    let start = dataOffset + Int(link.sdl_nlen)
                    let bytes = (0..<6).map { base.load(fromByteOffset: start + $0, as: UInt8.self) }
                    return bytes
                }
            }
            current = ifa.ifa_next
        }
        return nil
    }

    // The text of an ipv6 address of an interface.
    private static func ipv6Host(of address: UnsafeMutablePointer<sockaddr>) -> String? {
        let storage = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in6.self).pointee
        var bytes = storage.sin6_addr
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &bytes, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
            return nil
        }
        return String(cString: buffer)
    }

    // Whether an ipv6 address can be written in a rule of the filter.
    //
    // The loopback, the wildcard, the link local addresses and the multicast
    // addresses are not addresses of the network of the clients: a link
    // local address needs the name of the card after a percent sign, and a
    // rule of the filter cannot carry one.
    private static func isUsableIPv6(_ text: String) -> Bool {
        guard let bytes = ipv6Bytes(text) else { return false }
        // the wildcard and the loopback
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && (bytes[15] == 0 || bytes[15] == 1) { return false }
        // the link local addresses: fe80::/10
        if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return false }
        // the multicast addresses: ff00::/8
        if bytes[0] == 0xff { return false }
        return true
    }

    // The text of an address.
    private static func host(of address: UnsafeMutablePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let length = socklen_t(address.pointee.sa_len)
        let ok = withUnsafePointer(to: address.pointee) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                getnameinfo(generic, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
        }
        guard ok == 0 else { return nil }
        return String(cString: host)
    }

    // The network of an address and a mask.
    //
    // "192.168.254.205" and "255.255.255.0" make "192.168.254.0/24".
    static func subnet(address: String, mask: String) -> String? {
        guard let addressValue = number(address), let maskValue = number(mask) else { return nil }
        let network = addressValue & maskValue

        // the number of the bits that are not the mask
        var bits = 0
        var bit = UInt32(maskValue)
        while bit != 0 {
            if bit & 1 == 1 { bits += 1 }
            bit >>= 1
        }
        // a mask that is not one of the usual ones still has a number of bits
        // that is the number of ones in it, and the text says how many bits
        // are the network
        return "\(text(network))/\(bits)"
    }

    // The number of an address, in the order of the network.
    //
    // It is the number the kernel keeps the address in: the four bytes as
    // they are on the wire, so 192.168.254.205 is the number whose first
    // byte is 192. The text of a number is the other way around, and the
    // two are not the same number read the other way.
    static func number(_ address: String) -> UInt32? {
        var storage = in_addr()
        guard inet_pton(AF_INET, address, &storage) == 1 else { return nil }
        return UInt32(storage.s_addr)
    }

    // The text of a number that is in the order of the network.
    static func text(_ value: UInt32) -> String {
        var storage = in_addr(s_addr: in_addr_t(value))
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &storage, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return "0.0.0.0"
        }
        return String(cString: buffer)
    }

    // MARK: - the ipv6 addresses

    // Whether a text is an IPv4 address.
    static func isIPv4Address(_ text: String) -> Bool {
        return number(text) != nil
    }

    // Whether a text is an IPv6 address.
    static func isIPv6Address(_ text: String) -> Bool {
        return ipv6Bytes(text) != nil
    }

    // Whether a text is an address of either family.
    static func isAddress(_ text: String) -> Bool {
        return isIPv4Address(text) || isIPv6Address(text)
    }

    // The sixteen bytes of an ipv6 address.
    static func ipv6Bytes(_ address: String) -> [UInt8]? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("%") else { return nil }
        var storage = in6_addr()
        guard trimmed.withCString({ inet_pton(AF_INET6, $0, &storage) }) == 1 else { return nil }
        return withUnsafeBytes(of: &storage) { Array($0) }
    }

    // The text of sixteen bytes of an ipv6 address.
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

    // The ipv6 network of an address and a netmask.
    //
    // "2001:db8:1::5" and "ffff:ffff:ffff:ffff::" make "2001:db8:1::/64".
    static func subnetV6(address: String, mask: String) -> String? {
        guard ipv6Bytes(address) != nil,
              let maskBytes = ipv6Bytes(mask),
              let prefix = prefixLengthV6(maskBytes) else { return nil }
        return subnetV6(address: address, prefix: prefix)
    }

    // The ipv6 network of an address and a prefix length.
    static func subnetV6(address: String, prefix: Int) -> String? {
        guard prefix >= 0, prefix <= 128, let bytes = ipv6Bytes(address) else { return nil }
        var masked = bytes
        for index in 0..<masked.count {
            let start = index * 8
            if start >= prefix {
                masked[index] = 0
            } else if start + 8 > prefix {
                let keep = prefix - start
                let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - keep))
                masked[index] &= mask
            }
        }
        guard let text = ipv6Text(masked) else { return nil }
        return "\(text)/\(prefix)"
    }

    // The number of the leading bits that are set in an ipv6 netmask.
    static func prefixLengthV6(_ mask: [UInt8]) -> Int? {
        guard mask.count == 16 else { return nil }
        var bits = 0
        var sawZero = false
        for byte in mask {
            for shift in stride(from: 7, through: 0, by: -1) {
                let set = (byte >> UInt8(shift)) & 1 == 1
                if set {
                    if sawZero { return nil }
                    bits += 1
                } else {
                    sawZero = true
                }
            }
        }
        return bits
    }
}
