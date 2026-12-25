import Foundation
import Darwin

// The dns of this app, for the terminals of the network.
//
// A terminal of the network asks a resolver for a name, and the answer it gets
// decides where its traffic goes. The answer of the resolver of the network is
// an answer that was made for someone else: a name that the network blocks
// comes back with an address that is of no use anywhere, and the traffic of
// the terminal goes nowhere. The rules of the app cannot help with that, for
// the name is not in the answer.
//
// So the query of a terminal is not handed to the resolver of the network. It
// is asked of the resolvers that the policy names, and they are reached
// through the proxy: the network of the machine never sees the name, and the
// answer is one that the traffic of the terminal can be routed by. The name is
// remembered with the addresses it stood for, so that the traffic that follows
// is matched against the name and not only against the address.
//
// This is the same thing the extension does for the names of this machine,
// and it is done here for the names of the terminals: the policy is the
// policy, the resolvers are the resolvers, and they are reached through the
// same servers.
//
// When the policy does not ask for it, or when nothing answers, the query goes
// to the resolver the terminal asked, the way it went before. A network that
// has no dns of ours still has a dns.
enum GatewayDNSChannel {

    // The name the window shows for the traffic that went this way.
    //
    // It is not a proxy of the app and it is not a direct connection: the
    // answer came from the dns of this app.
    static let label = "DNS"

    // How long the answer of one resolver is waited for.
    //
    // The resolvers of the policy are asked one after the other, and not all
    // at once: two questions on one socket of a proxy are two questions that
    // the proxy does not answer (the extension found this out the hard way,
    // and the comment in its relay says so). The wait is therefore the time
    // one resolver is given, and the next one is asked when it is over.
    //
    // The number is measured: a resolver that answers through a local proxy
    // answers in about 440 milliseconds. The wait is well above that, so that
    // the next resolver is not asked while the first one is still answering.
    static let resolverWait: TimeInterval = 0.7

    // How long the way out of the channel may take to open.
    //
    // The handshake of a proxy somewhere else can take a moment, and a
    // terminal waits for its answer.
    static let openWait: TimeInterval = 3

    // How long the way out to the channel may take to open.
    //
    // A terminal waits for the answer of a name, and it asks again when the
    // answer does not come: it was measured on this machine, where the first
    // question of a terminal was asked again ten seconds later. The way out
    // is opened by trying the servers of the policy one after the other, and
    // every one of them is given a moment. Twenty-four servers and three
    // seconds each are seventy-two seconds, and the question of the terminal
    // goes to the resolver of the network only after all of them have been
    // tried - long after the terminal has asked again.
    //
    // The way out is therefore given a budget, and the servers that are left
    // when the budget is gone are not tried: the question goes to the
    // resolver of the network, the way it went before. The budget and the
    // wait of the resolvers are together less than the time a terminal
    // waits.
    static let openBudget: TimeInterval = 4

    // How long one server of the policy may be given.
    //
    // The wait of a server is the wait that is left of the budget: a server
    // that is given more would take the question past the time the terminal
    // waits for the answer.
    static func waitForServer(budgetLeft: TimeInterval) -> TimeInterval {
        guard budgetLeft > 0 else { return 0 }
        return min(openWait, budgetLeft)
    }

    // The policy and the servers, as the window has them.
    private static let lock = NSLock()
    private static var policy = DNSPolicySettings()
    private static var relays: [ProxyEndpoint] = []

    /// Takes the policy of the window and the servers that can carry a datagram.
    ///
    /// The policy says where a name is resolved, and the servers are the ones
    /// that carry the question there: an http proxy has no way of carrying a
    /// datagram, so it is of no use for a question that goes out as one.
    static func apply(policy: DNSPolicySettings?, proxies: [ProxyEndpoint]) {
        lock.lock()
        GatewayDNSChannel.policy = policy ?? DNSPolicySettings()
        GatewayDNSChannel.relays = proxies.filter { $0.type.lowercased() == "socks5" }
        let mode = GatewayDNSChannel.policy.mode.rawValue
        let resolvers = GatewayDNSChannel.resolvers(of: GatewayDNSChannel.policy)
        let relays = GatewayDNSChannel.relays
        lock.unlock()
        let encrypted = GatewayDNSChannel.tlsEndpoints()
        GatewayDNSChannel.say("The dns of this app: resolution \(mode), \(resolvers.count) resolver(s), "
            + "\(relays.count) server(s) that can carry a datagram, "
            + "\(encrypted.count) resolver(s) that speak tls: "
            + (encrypted.isEmpty ? "none" : encrypted.map { $0.label }.joined(separator: ", ")))
    }

    // What the log says.
    //
    // A person who watches a phone and wonders why its names are answered by
    // the network has to see which way the question went.
    static var logHandler: ((String, String) -> Void)?

    private static let sayLock = NSLock()
    private static var said = 0
    private static let sayLimit = 50

    // The lines that are always said, however many lines were said before.
    //
    // The limit above is there because the names come and go with every
    // question of a terminal, and a line for every one of them is a wall of
    // the same line. But the reason why the channel does not answer is not
    // such a line: it is the reason why the names of the terminals go out in
    // plain text, and it must be seen every time it is there.
    private static let alwaysLimit = 500

    // The counter of the lines that are always said.
    //
    // It is a counter of its own. It was the counter of both before, and the
    // fifty lines of the ordinary ones used it up: on the twentieth of
    // November 2026 the channel was silent from half past seven in the
    // evening, and the door of the encrypted way was closed three hours
    // later without a word in the log. A failure that says nothing is a
    // failure without a witness.
    private static var alwaysSaid = 0

    static func say(_ message: String, _ level: String = "INFO") {
        sayLock.lock()
        let count = said
        said += 1
        sayLock.unlock()
        guard count < GatewayDNSChannel.sayLimit else { return }
        GatewayDNSChannel.logHandler?(message, level)
    }

    // A line that says why the channel did not do its work.
    //
    // It is said every time, and not only for the first fifty lines: a
    // person who sees the names of the terminals go out in plain text needs
    // to see why the channel did not keep them in.
    static func sayAlways(_ message: String, _ level: String = "WARN") {
        sayLock.lock()
        let count = alwaysSaid
        alwaysSaid += 1
        sayLock.unlock()
        guard count < GatewayDNSChannel.alwaysLimit else { return }
        GatewayDNSChannel.logHandler?(message, level)
    }

    /// Whether the channel answers a name.
    ///
    /// A name is answered by the channel when the policy says that the names
    /// are resolved from somewhere else, and when the name is not one of the
    /// names that must never leave the network.
    static func answers(name: String?) -> Bool {
        lock.lock()
        let policy = GatewayDNSChannel.policy
        let relays = GatewayDNSChannel.relays
        lock.unlock()

        // The remote mode is the one that says the proxy server resolves the
        // names. The other two say that a resolver of this machine answers,
        // and the query goes the way it went before.
        guard policy.mode == .remote else {
            GatewayDNSChannel.sayAlways("The dns of this app does not answer: the policy resolves names \(policy.mode.rawValue)")
            return false
        }
        // An excluded name is answered by the resolver of the network: it must
        // never become a proxy destination, and the names of the local network
        // are only known there.
        if let name, !name.isEmpty, policy.isExcluded(name) {
            GatewayDNSChannel.sayAlways("The dns of this app does not answer \(name): the name is on the exclusion list")
            return false
        }
        guard !GatewayDNSChannel.resolvers(of: policy).isEmpty else {
            GatewayDNSChannel.sayAlways("The dns of this app does not answer: the policy names no resolver")
            return false
        }
        // There is no way out without a server that can carry the question.
        guard !relays.isEmpty else {
            GatewayDNSChannel.sayAlways("The dns of this app does not answer: there is no server that can carry a datagram")
            return false
        }
        return true
    }

    /// The resolvers that are asked, as a host and a port.
    ///
    /// They are the ones of the policy. A list that was emptied by hand is not
    /// a list of no resolvers: that would mean that no name can be resolved
    /// from somewhere else at all, and the ones of the app are used instead.
    static func resolvers(of policy: DNSPolicySettings) -> [(host: String, port: Int)] {
        let list = policy.remoteResolvers.isEmpty
            ? DNSPolicySettings.defaultRemoteResolvers
            : policy.remoteResolvers
        return list.compactMap { raw -> (host: String, port: Int)? in
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            // WP14: an ipv6 literal may be written in brackets with a port
            // of its own: [2001:db8::1]:5353. Without the brackets the colons
            // belong to the address, and the port is the port of dns.
            if trimmed.hasPrefix("[") {
                guard let close = trimmed.firstIndex(of: "]") else { return nil }
                let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
                guard !host.isEmpty else { return nil }
                let rest = trimmed[trimmed.index(after: close)...]
                if rest.isEmpty { return (host, 53) }
                guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()), port > 0 else { return nil }
                return (host, port)
            }
            // an ipv4 address or a name may carry a port after one colon
            if let colon = trimmed.lastIndex(of: ":"), trimmed.filter({ $0 == ":" }).count == 1 {
                let host = String(trimmed[trimmed.startIndex..<colon])
                guard !host.isEmpty, let port = Int(trimmed[trimmed.index(after: colon)...]), port > 0 else { return nil }
                return (host, port)
            }
            return (trimmed, 53)
        }
    }

    // The resolvers of the policy that speak tls.
    //
    // These are the ones a question of a terminal can be asked of without the
    // name going out in plain text: the name is inside the encrypted part
    // from the first byte to the last.
    //
    // The endpoints can be put in by hand, and a test does that when it needs
    // a road that does not answer. On a machine where the road of the network
    // is open, the question of a terminal is answered over tls before it
    // reaches the tunnel, and the test of the tunnel is not a test of the
    // tunnel any more. The value is nil in the program itself.
    static var tlsEndpointsForTest: [DNSOverTLS.Endpoint]?

    static func tlsEndpoints() -> [DNSOverTLS.Endpoint] {
        if let putInByHand = GatewayDNSChannel.tlsEndpointsForTest { return putInByHand }
        lock.lock()
        let policy = GatewayDNSChannel.policy
        lock.unlock()
        let hosts = GatewayDNSChannel.resolvers(of: policy).map { $0.host }
        // The resolvers that can be reached from here. The ones that can only
        // be reached through the proxy are asked through the proxy, and
        // asking them from here opened connections that could never answer.
        return DNSOverTLS.roadFromHere(hosts)
    }

    // The way out of the channel.
    //
    // The association of the proxy carries the question, and every resolver
    // has a header of its own: the question goes to the resolvers one after
    // the other, and the answer that comes first is the answer.
    //
    // The headers are all here, and the flow asks one of them at a time.
    struct Way {
        let association: LocalProxyDialer.UDPAssociation
        let headers: [Data]
        // the server that gave the relay
        let server: ProxyEndpoint
    }

    /// Opens the way out of the channel.
    ///
    /// Nothing when there is no server that can carry the question, or when no
    /// server answers the greeting. The caller then goes the way it went
    /// before.
    ///
    /// The budget is the time the way out may take to open. The channel gives
    /// it four seconds, because a terminal asks again when the answer does not
    /// come. The door of the app gives it less: the door has a road of its own
    /// behind it, and the client waits for the answer of the door and not for
    /// the door.
    ///
    /// The door asks its own questions and keeps its own count of them, so it
    /// asks for the quiet way: the lines of the channel are few, and the door
    /// would eat all of them with the questions it asks.
    static func open(budget: TimeInterval = GatewayDNSChannel.openBudget,
                     quiet: Bool = false) -> Way? {
        lock.lock()
        let policy = GatewayDNSChannel.policy
        let relays = GatewayDNSChannel.relays
        lock.unlock()

        let resolvers = GatewayDNSChannel.resolvers(of: policy)
        guard !resolvers.isEmpty else {
            GatewayDNSChannel.sayAlways("The dns of this app cannot answer: the policy names no resolver")
            return nil
        }
        if !quiet {
            GatewayDNSChannel.say("The dns of this app opens its way out through \(relays.count) server(s)")
        }

        // the way out is given a budget: a terminal does not wait for a minute
        let deadline = Date().addingTimeInterval(budget)

        for endpoint in GatewayDNSChannel.candidates(relays) {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else {
                GatewayDNSChannel.sayAlways("The dns of this app did not open its way out in time: the question goes to the resolver of the network")
                break
            }
            let name = UpstreamHealth.name(of: endpoint.host, port: endpoint.port)
            let opened = LocalProxyDialer.udpAssociate(endpoint: endpoint,
                                                       timeout: GatewayDNSChannel.waitForServer(budgetLeft: left))
            guard let association = opened.association else {
                let failure = opened.failure ?? .notThere
                // the three of them are told apart: a server that refuses is
                // not there, a server whose handshake does not go through is
                // there and broken, and a server that gives no relay is there
                // and does not do this
                GatewayDNSChannel.sayAlways("The dns of this app cannot answer: the proxy \(endpoint.id): \(failure.words)")
                if failure.isTheServerGone {
                    // the server is not there: it is not asked again for a
                    // while, so that it does not cost every question
                    UpstreamHealth.shared.noteGone(name)
                }
                continue
            }
            let headers = resolvers.map { LocalProxyDialer.udpHeader(host: $0.host, port: $0.port) }
            UpstreamHealth.shared.noteReached(name)
            if !quiet {
                GatewayDNSChannel.say("The dns of this app answers through the proxy \(endpoint.id): the question goes to \(resolvers.map { $0.host }.joined(separator: ", "))")
            }
            return Way(association: association, headers: headers, server: endpoint)
        }
        return nil
    }

    // The ways out of the channel, one for every resolver.
    //
    // Every resolver gets an association of its own, and they all go through
    // the same server. A proxy that gets two questions at once on one socket
    // does not answer either of them: that was measured on this machine, and
    // the four resolvers asked at the same time on one association gave two
    // answers out of four.
    //
    // With an association of its own, every resolver can be asked at the same
    // time, and the answer that comes first is the answer. The extension does
    // it this way, and the four of them answer in about a hundred and eighty
    // milliseconds where one after the other takes about four hundred and
    // fifty.
    //
    // The associations are opened one after the other: a handshake on this
    // machine takes about a millisecond, and four of them are four
    // milliseconds, which is little next to the answer they wait for.
    struct Racing {
        // one way out: the association and the resolver that is asked on it
        struct Leg {
            let association: LocalProxyDialer.UDPAssociation
            let header: Data
        }
        let server: ProxyEndpoint
        let legs: [Leg]

        // The ways out are closed again.
        //
        // The connection that holds the association open goes with them: a
        // proxy that sees it closed takes the association away.
        func close() {
            for leg in legs {
                Darwin.close(leg.association.socket)
                Darwin.close(leg.association.control)
            }
        }
    }

    /// Opens the ways out of the channel, one for every resolver.
    ///
    /// Nothing when there is no server that can carry the question, or when no
    /// server answers the greeting. The legs that could be opened are the ones
    /// that are returned: a server that gives one relay gives another one.
    static func openRacing(budget: TimeInterval) -> Racing? {
        let mark0 = Date()
        guard let way = GatewayDNSChannel.open(budget: budget, quiet: true) else { return nil }
        var legs: [Racing.Leg] = []
        for (index, header) in way.headers.enumerated() {
            if index == 0 {
                legs.append(Racing.Leg(association: way.association, header: header))
                continue
            }
            // the rest of the ways out are opened with what is left of the
            // budget: a question that is already too old is not waited for
            let left = budget - Date().timeIntervalSince(mark0)
            guard left > 0.05 else { break }
            let opened = LocalProxyDialer.udpAssociate(endpoint: way.server,
                                                       timeout: min(0.5, left))
            guard let association = opened.association else {
                // the server gave one relay and not the next one: it is there,
                // and it may be asked again at once
                if let failure = opened.failure, !failure.isTheServerGone {
                    UpstreamHealth.shared.noteThereButNoRelay(
                        UpstreamHealth.name(of: way.server.host, port: way.server.port))
                }
                break
            }
            legs.append(Racing.Leg(association: association, header: header))
        }
        return Racing(server: way.server, legs: legs)
    }

    // The order the servers are asked in.
    //
    // The servers that are on this machine come first: they open at once,
    // while a server somewhere else takes a timeout to say that it is not
    // there, and a timeout is paid by every question.
    static func order(_ relays: [ProxyEndpoint]) -> [ProxyEndpoint] {
        return relays.sorted { lhs, rhs in
            let left = GatewayDNSChannel.isOnThisMachine(lhs.host)
            let right = GatewayDNSChannel.isOnThisMachine(rhs.host)
            if left != right { return left && !right }
            return lhs.label < rhs.label
        }
    }

    // The servers in the order they are asked.
    //
    // The servers that are on this machine come first, and the servers that
    // gave a relay the last time come before the ones that were never
    // reached: a server that is not there costs a timeout every time it is
    // asked, and that timeout is paid by every question.
    //
    // The servers that are not there are also left alone for a while: they
    // are not asked at all, unless every server of the list is left alone -
    // a question that is not asked of anybody is a question that is not
    // answered.
    private static func candidates(_ relays: [ProxyEndpoint]) -> [ProxyEndpoint] {
        let list = GatewayDNSChannel.order(relays)
        let health = UpstreamHealth.shared
        let names = list.map { UpstreamHealth.name(of: $0.host, port: $0.port) }
        let asked = health.asked(names)
        let byName = Dictionary(list.map {
            (UpstreamHealth.name(of: $0.host, port: $0.port), $0)
        }, uniquingKeysWith: { first, _ in first })
        return asked.compactMap { byName[$0] }
    }

    // Whether a server is on this machine.
    static func isOnThisMachine(_ host: String) -> Bool {
        let name = host.lowercased()
        return name == "127.0.0.1" || name == "localhost" || name == "::1" || name == "0.0.0.0"
    }
}
