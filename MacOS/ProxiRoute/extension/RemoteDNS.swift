import Foundation

// A name that the resolver of this Mac cannot answer is asked again, this time
// from a resolver that is reached through the proxy.
//
// The reason is that the resolvers of a network only answer for the names they
// know. A resolver inside China answers "no such name" for a name that a
// resolver outside can see, and the app gives up before it ever opens a
// connection - the browser says the name does not exist.
//
// The proxy server is somewhere else, so a resolver that is reached through it
// sees the name. The query travels as udp over the proxy's own connection: the
// network of this machine never sees the query, and never sees the answer.
//
// The server that carries the query has to be one that can carry udp. A socks5
// proxy can, an http proxy cannot.
//
// There is usually more than one proxy in the list, and most of them are not
// there at all - the list of a profile holds every proxy it ever knew. They
// are therefore asked at the same time, and the first one that answers is the
// one that is used. The server that answered last is asked first the next
// time, so that the answer comes as fast as it can.
enum RemoteDNS {
    private static let lock = NSLock()
    // the relays that are open, one per server
    private static var relays: [Socks5RelayEndpoint: Socks5UDPRelay] = [:]
    // the server that answered last
    private static var preferred: Socks5RelayEndpoint?
    // a server that did not answer is not asked again for a while, so that a
    // dead proxy does not add a timeout to every query
    private static var pausedUntil: [Socks5RelayEndpoint: TimeInterval] = [:]
    private static let pause: TimeInterval = 30

    // how many servers are asked at the same time
    private static let parallel = 6
    // how long a server has to open its relay
    private static let openWait: TimeInterval = 0.8
    // how long the answer of a resolver is waited for
    private static let answerWait: TimeInterval = 1.2
    // how often the same thing is said in the log
    private static let sayInterval: TimeInterval = 30
    // how many relays are kept open at the same time
    private static let maxRelays = 64

    // The queue the servers are asked on.
    private static let queue = DispatchQueue(label: "com.sdpong.proxiroute.dns.relay", qos: .utility, attributes: .concurrent)

    // The first answer that comes in wins.
    private final class AnswerBox {
        private let lock = NSLock()
        private var stored: Data?
        private var winner: Socks5RelayEndpoint?

        func setFirst(_ data: Data, from endpoint: Socks5RelayEndpoint) {
            lock.lock()
            if stored == nil {
                stored = data
                winner = endpoint
            }
            lock.unlock()
        }

        var value: Data? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        var server: Socks5RelayEndpoint? {
            lock.lock()
            defer { lock.unlock() }
            return winner
        }
    }

    // Asks the name again and returns the answer of the resolver that was
    // reached through the proxy. nil when there is no way to ask.
    static func answer(query: Data, name: String, policy: DNSPolicy) -> Data? {
        let resolvers = policy.remoteResolverAddresses
        guard !resolvers.isEmpty else { return nil }
        let endpoints = DNSRelayStore.shared.endpoints
        guard !endpoints.isEmpty else {
            ProviderDiagnostics.note("DNS remote: no server can carry the question")
            return nil
        }

        // the server that answered last is asked first
        lock.lock()
        let last = preferred
        lock.unlock()
        var ordered = endpoints
        if let last {
            ordered = [last] + endpoints.filter { $0 != last }
        }
        let batch = Array(ordered.prefix(RemoteDNS.parallel))
        // The line is not written every time: the names that no resolver
        // answers are asked again and again, and a line for every attempt
        // fills the log with the same sentence.
        ProviderDiagnostics.note("DNS remote: asking \(name) through \(batch.map { $0.label }.joined(separator: ", "))",
                                 atMostEvery: RemoteDNS.sayInterval, key: "ask:\(name)")

        let box = AnswerBox()
        let group = DispatchGroup()
        for endpoint in batch {
            group.enter()
            queue.async {
                defer { group.leave() }
                guard let answer = RemoteDNS.ask(query: query, through: endpoint, resolvers: resolvers) else { return }
                box.setFirst(answer, from: endpoint)
            }
        }
        // the answer is waited for with a limit: the program that asked must
        // not wait for ever
        let deadline = Date().addingTimeInterval(RemoteDNS.openWait + RemoteDNS.answerWait + 0.5)
        while group.wait(timeout: .now() + 0.05) == .timedOut, Date() < deadline {
            if box.value != nil { break }
        }
        guard let answer = box.value else { return nil }
        if let server = box.server {
            lock.lock()
            preferred = server
            lock.unlock()
        }
        return answer
    }

    // Asks one server. The relay is opened when it is not open yet.
    private static func ask(query: Data, through endpoint: Socks5RelayEndpoint, resolvers: [(host: String, port: UInt16)]) -> Data? {
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        if let until = pausedUntil[endpoint], until > now {
            lock.unlock()
            return nil
        }
        lock.unlock()

        guard let relay = relay(for: endpoint) else { return nil }
        for resolver in resolvers {
            if let answer = relay.exchange(query: query,
                                          destination: resolver.host,
                                          port: resolver.port,
                                          timeout: RemoteDNS.answerWait) {
                return answer
            }
        }
        // the server did not answer for any of the resolvers: it is not asked
        // again for a while
        pause(endpoint)
        return nil
    }

    // The relay of a server, opened when it is not open yet.
    private static func relay(for endpoint: Socks5RelayEndpoint) -> Socks5UDPRelay? {
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        if let until = pausedUntil[endpoint], until > now {
            lock.unlock()
            return nil
        }
        if let existing = relays[endpoint], existing.isOpen {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let fresh = Socks5UDPRelay(endpoint: endpoint)
        guard fresh.open(timeout: RemoteDNS.openWait) else {
            lock.lock()
            pausedUntil[endpoint] = now + pause
            lock.unlock()
            return nil
        }
        lock.lock()
        // Two questions that are asked at the same time both open a relay for
        // the same server: the one that was open first is the one that is
        // kept, and the one that was made second is closed again.
        //
        // A relay holds a socket of its own, and a relay that is left behind
        // holds it for ever: the sockets of the extension would then grow with
        // every question that was asked twice at the same time.
        if let existing = relays[endpoint], existing.isOpen {
            lock.unlock()
            fresh.close()
            return existing
        }
        // The relays are kept within a bound: a profile may hold a lot of
        // servers, and they must not all be opened at once and kept for ever.
        if relays.count >= RemoteDNS.maxRelays {
            if let oldest = relays.min(by: { $0.value.openedAt < $1.value.openedAt }) {
                oldest.value.close()
                relays.removeValue(forKey: oldest.key)
            }
        }
        relays[endpoint] = fresh
        lock.unlock()
        return fresh
    }

    // A server that did not answer is not asked again for a while.
    private static func pause(_ endpoint: Socks5RelayEndpoint) {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        pausedUntil[endpoint] = now + pause
        relays[endpoint]?.close()
        relays[endpoint] = nil
    }

    // Forgets everything. It is called when the tunnel stops.
    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        for relay in relays.values { relay.close() }
        relays.removeAll()
        pausedUntil.removeAll()
        preferred = nil
    }
}
