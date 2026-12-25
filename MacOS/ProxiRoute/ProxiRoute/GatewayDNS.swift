import Foundation

// The dns of the clients of the gateway.
//
// A client of the network asks a resolver for a name and gets an address
// back. Its traffic comes into the gateway as that address and nothing else:
// the client says nothing about the name it wanted, and the filter does not
// know it either. A rule that names a host has therefore nothing to match
// against, and the gateway mode would answer every flow of the network the
// same way.
//
// The answer of the resolver is the one place where the name and the address
// are said together. The gateway mode reads that answer as it goes by, and
// remembers which address belonged to which name. The traffic that comes
// later is then matched against the name as well as against the address, and
// the proxy server is asked for the name - so that the proxy server on the
// other side of the world is the one that resolves it, and the traffic of
// the client looks like it comes from there.
//
// The map is the one the dns proxy of the extension fills. The two live in
// two processes, and each one has a map of its own.
enum GatewayDNS {

    // The port a query for a name goes to.
    static let port = 53

    // How long the name of an address is worth.
    //
    // The name of an address is the name of that address for as long as the
    // answer that said it is fresh. Five minutes, the same age the windows
    // app gives a name.
    static let nameMaxAge: TimeInterval = 300

    // Whether a flow is a flow of dns.
    static func isDNS(port: Int) -> Bool {
        return port == GatewayDNS.port
    }

    // The names an address is known by, the freshest first.
    //
    // The freshest name says how fresh the rest are: they were said by
    // answers that came in around the same time. A name that is not fresh
    // any more is of no use, and it is worse than no name at all - a proxy
    // server asked for a name that means something else by now would take
    // the traffic to the wrong place.
    static func names(for address: String) -> [String] {
        guard !address.isEmpty else { return [] }
        let key = DNSParser.canonicalAddress(address) ?? address
        let known = DNSMapStore.shared.domains(forIP: key)
        guard !known.isEmpty else { return [] }
        guard DNSMapStore.shared.latestDomain(forIP: key, maxAge: GatewayDNS.nameMaxAge) != nil else {
            return []
        }
        return known.filter { DNSMapStore.isSafeHostname($0) }
    }

    // The name the proxy server is asked for.
    //
    // It is the freshest name of the address, and it is the only one: the
    // others are there for the rules to match against, and a proxy server
    // asked for one of them might well answer with a different place.
    static func proxyName(for address: String) -> String? {
        guard !address.isEmpty else { return nil }
        let key = DNSParser.canonicalAddress(address) ?? address
        return DNSMapStore.shared.latestDomain(forIP: key, maxAge: GatewayDNS.nameMaxAge)
    }

    // A dns answer comes back: the name and the addresses it stands for.
    //
    // The answer is remembered, because it is the only place the name is
    // said. A resolver that says nothing useful - an answer with no
    // address in it - is not remembered.
    @discardableResult
    static func record(answer: Data) -> (domain: String, ips: [String])? {
        guard let parsed = DNSParser.parse(answer) else { return nil }
        // An ipv6 address is written in more than one way, and the answer of
        // a resolver and the address a socket names have to be the same key
        // for the traffic of an ipv6 client to find its name.
        let addresses = parsed.ips.map { DNSParser.canonicalAddress($0) ?? $0 }
        DNSMapStore.shared.record(domain: parsed.domain, ips: addresses)
        remember(name: parsed.domain, addresses: addresses)
        GatewayDNS.say("\(parsed.domain) is \(addresses.joined(separator: ", "))")
        return (parsed.domain, addresses)
    }

    // MARK: - the address the clients are given

    // The address the clients are given instead of the address a name stands
    // for.
    //
    // The clients of the network are given the address of this machine, so
    // that the filter of the system only has to change the port of the
    // traffic and not its address. That is not a matter of taste: a filter
    // that changes an address of a packet leaves the checksum of the
    // transport wrong, and the machine throws the packet away without a
    // word - the packet never reaches the program that should take it in.
    // The port is not part of that checksum, so the port may be changed.
    //
    // The address is empty when the gateway mode is off, and then the
    // clients are given the addresses they asked for.
    private static let addressLock = NSLock()
    private static var givenAddress: String?
    private static var givenAddressV6: String?

    // The address the clients are given.
    static var addressGivenToClients: String? {
        addressLock.lock()
        defer { addressLock.unlock() }
        return givenAddress
    }

    // WP14: the ipv6 address the ipv6 clients are given, when the app waits
    // on one. Nil leaves the aaaa records out of the answers, and the ipv6
    // clients of the network fall back to the a records.
    static var addressV6GivenToClients: String? {
        addressLock.lock()
        defer { addressLock.unlock() }
        return givenAddressV6
    }

    // The clients of the network are given the address of this machine.
    static func giveAddressToClients(_ address: String?) {
        addressLock.lock()
        givenAddress = address
        if address == nil { givenAddressV6 = nil }
        addressLock.unlock()
    }

    // WP14: the clients of the network are given the two addresses of this
    // machine, one for each family. The ipv6 address is nil when the app does
    // not wait on one.
    static func giveAddressesToClients(_ address: String?, _ addressV6: String?) {
        addressLock.lock()
        givenAddress = address
        givenAddressV6 = addressV6
        addressLock.unlock()
    }

    // An answer with the addresses of this machine in it.
    //
    // WP14: the a records get the ipv4 address the app waits on and the aaaa
    // records get its ipv6 address. A family that the app does not wait on
    // is left out of the answer, and the client falls back to the other one.
    static func rewriteAnswer(_ data: Data) -> Data? {
        let v4 = addressGivenToClients
        let v6 = addressV6GivenToClients
        guard v4 != nil || v6 != nil else { return nil }
        return DNSParser.rewriteAddresses(data, toIPv4: v4, toIPv6: v6)
    }

    // MARK: - the names and the addresses they stood for

    // The addresses a name stood for.
    //
    // The map is kept in the app and not in the store of the extension: the
    // two live in two processes, and only this one needs to know which
    // address a name stood for. The map is bounded, because the names a
    // client asks for are many, and the ones that are old are of no use: a
    // name that is asked again is answered again, and the answer is
    // remembered then.
    private static let nameLimit = 2048
    private static var addressesByName: [String: [String]] = [:]
    private static var nameOrder: [String] = []
    private static let nameLock = NSLock()

    // Remembers the addresses a name stood for.
    static func remember(name: String, addresses: [String]) {
        let key = name.lowercased()
        guard !key.isEmpty, !addresses.isEmpty else { return }

        nameLock.lock()
        if addressesByName[key] == nil {
            nameOrder.append(key)
            if nameOrder.count > nameLimit {
                // a batch at a time, so the removal is not paid for every name
                let overflow = nameOrder.count - nameLimit + 64
                for evicted in nameOrder.prefix(overflow) { addressesByName[evicted] = nil }
                nameOrder.removeFirst(min(overflow, nameOrder.count))
            }
        }
        addressesByName[key] = addresses
        nameLock.unlock()
    }

    // The addresses a name stood for.
    //
    // A name that is not in the map is resolved again, because the client
    // may have asked for it before the gateway mode was on, or long enough
    // ago that the name has been left out of the map.
    static func addresses(for name: String) -> [String] {
        let key = name.lowercased()
        nameLock.lock()
        let known = addressesByName[key]
        nameLock.unlock()
        if let known, !known.isEmpty { return known }
        return resolve(name)
    }

    // The addresses of a name, asked of the system.
    //
    // WP14: both families are asked for. The ipv4 addresses come first, so
    // the way the ipv4 traffic was sent before is the way it is sent now; the
    // ipv6 addresses follow it for the traffic of the ipv6 clients.
    private static func resolve(_ name: String) -> [String] {
        var hints = addrinfo(
            ai_flags: AI_ADDRCONFIG,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &result) == 0, let first = result else { return [] }
        defer { freeaddrinfo(result) }

        var out: [String] = []
        var item: UnsafeMutablePointer<addrinfo>? = first
        while let current = item {
            if let place = current.pointee.ai_addr {
                var text: String?
                if current.pointee.ai_family == AF_INET {
                    var raw = place.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &raw, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                        text = String(cString: buffer)
                    }
                } else if current.pointee.ai_family == AF_INET6 {
                    var raw = place.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                    var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    if inet_ntop(AF_INET6, &raw, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil {
                        text = String(cString: buffer)
                    }
                }
                if let text, !out.contains(text) { out.append(text) }
            }
            item = current.pointee.ai_next
        }
        if !out.isEmpty {
            remember(name: name, addresses: out)
        }
        return out
    }

    // What the log says about the names that were learned.
    //
    // A person who watches a phone and wonders why a rule did not match it
    // has to see whether the name of the place was ever learned at all.
    static var logHandler: ((String, String) -> Void)?
    // How many names are said out loud.
    //
    // The names come and go with every answer, and the log of the app is
    // not a place for all of them.
    private static let sayLimit = 50
    private static var said = 0
    private static let sayLock = NSLock()

    private static func say(_ message: String) {
        sayLock.lock()
        let count = said
        said += 1
        sayLock.unlock()
        guard count < GatewayDNS.sayLimit else { return }
        logHandler?("The name of a place of the network was learned: \(message)", "INFO")
    }

    // A resolver that the app cannot ask is said once, and not on every
    // question.
    //
    // The file of the system is read for every question of a terminal, and a
    // line that is said for every one of them is a wall of the same line.
    private static let notedLock = NSLock()
    private static var noted: Set<String> = []

    // The note about a resolver that the app cannot ask.
    //
    // It is not a name that was learned, and it does not say so: a line that
    // says "the name of a place of the network was learned" and then says
    // that a resolver is not asked is a line that lies about itself.
    static func noteResolverNotAsked(_ address: String) {
        notedLock.lock()
        let fresh = !noted.contains(address)
        if fresh { noted.insert(address) }
        notedLock.unlock()
        guard fresh else { return }
        logHandler?("The resolver \(address) is not asked: the app cannot ask it", "INFO")
    }

    // The resolver of this machine.
    //
    // A client that asks this machine for a name cannot be answered by this
    // machine: the query would come back to where it started, for ever. The
    // resolver of the system is asked instead, and it is the one the machine
    // itself uses.
    static func systemResolver() -> String? {
        return GatewayDNS.resolvers().first
    }

    // The resolvers the system was given.
    //
    // The file of the system is the one that says it. The system does not
    // read that file for its own resolving - it asks scutil for that - but
    // the file holds the same addresses, and anybody may read it.
    static func resolvers() -> [String] {
        guard let text = try? String(contentsOfFile: GatewayDNS.resolvConfPath, encoding: .utf8) else {
            return []
        }
        let named = GatewayDNS.resolverAddresses(in: text)
        let usable = named.filter { GatewayDNS.resolverIsUsable($0) }
        for address in named where !usable.contains(address) {
            GatewayDNS.noteResolverNotAsked(address)
        }
        return usable
    }

    // The resolvers a file of the system names.
    //
    // The file says one resolver per line, and the line says the word and
    // the address. The rest of the file is about other things.
    static func resolvers(in text: String) -> [String] {
        return GatewayDNS.resolverAddresses(in: text).filter { GatewayDNS.resolverIsUsable($0) }
    }

    // The addresses of the resolvers a file of the system names.
    //
    // Every one of them is named, and the ones the app cannot ask are left to
    // the one that decides which of them are used.
    static func resolverAddresses(in text: String) -> [String] {
        var out: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("nameserver") else { continue }
            let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2 else { continue }
            let address = String(parts[1])
            guard !address.isEmpty, !out.contains(address) else { continue }
            out.append(address)
        }
        return out
    }

    // Whether the app can ask this resolver.
    //
    // An address of v6 that carries a scope - "fe80::1%en0" - names a place
    // and not only an address: the scope says which card of the machine the
    // place is on. The socket of the app asks the system for the address, and
    // the system gives back the address without the scope, because the scope
    // is not a part of the address and the card is not chosen by the address.
    // A datagram to such an address has nowhere to go.
    //
    // It was measured on this machine: the file of the system names the link
    // local address of the router first, and every question to it timed out -
    // with the scope and without it - while the resolver of the same file
    // that is a plain address answered every question at once.
    //
    // A resolver that is left out is not a hole: the question of a terminal
    // goes to the next one of the list.
    static func resolverIsUsable(_ address: String) -> Bool {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        // a scope is the name of a card after a percent sign
        if trimmed.contains("%") { return false }
        return true
    }

    // Where the system says its resolvers are.
    //
    // The path can be given from the outside with the environment variable
    // PROXIRoute_RESOLV_CONF. That is for the tests: the test of the file of
    // the system has to be able to feed the app a file of its own - an empty
    // one, a broken one, one written in a way the app does not understand -
    // and the app has to behave the same way for all of them. Without that,
    // the test can only read the file of the machine, and a machine whose
    // file is broken is a machine the test says nothing about.
    //
    // The shape of the variable is the one of the map of the names
    // (PROXIRoute_DNSMAP_FILE in shared/DNSMapStore.swift): the variable
    // when it is there and not empty, the path of the machine when it is not.
    // The app of the machine behaves exactly as it did before.
    static var resolvConfPath: String {
        if let given = ProcessInfo.processInfo.environment["PROXIRoute_RESOLV_CONF"], !given.isEmpty {
            return given
        }
        return "/etc/resolv.conf"
    }
}
