import Foundation
import Network
import Security

// A name that is asked of a resolver over tls.
//
// The names of the terminals of the network must not go out in plain text, and
// neither must the names that the programs of this machine ask about. A
// question that is asked of the resolver of the network leaves the machine
// with the name in it, and the network sees it: every name is a name the
// network knows.
//
// The question is therefore asked of the resolvers of the policy over tls. The
// name is inside the encrypted part from the first byte to the last, and the
// only thing the network sees is a connection to a resolver.
//
// A resolver that speaks tls is told by the name its certificate carries, and
// the name is the one that is said in the handshake. The table below says
// which name belongs to which address.
//
// The name matters in more than one way: a resolver that is asked under a
// name its certificate does not carry refuses the question. It was measured
// on this machine on the 20th of November 2026 - the resolver of AliDNS
// answers under "dns.alidns.com" and refuses every question that is asked
// under "dot.alidns.com", with the same address and the same port.
enum DNSOverTLS {

    // One resolver that can be asked over tls.
    struct Endpoint {
        // where the connection goes
        let address: String
        // the name the certificate of the resolver carries, and the name the
        // resolver is asked under
        let name: String
        let port: Int

        var label: String { "\(name) (\(address):\(port))" }
    }

    // The port of dns over tls.
    static let port = 853

    // The resolvers that are known to speak dns over tls.
    //
    // The name is the one the certificate carries. It is not the name of the
    // address, and it is not always the name the service is usually called
    // by: the resolvers of AliDNS answer under "dns.alidns.com".
    private static let known: [String: String] = [
        "223.5.5.5": "dns.alidns.com",
        "223.6.6.6": "dns.alidns.com",
        "1.12.12.12": "dot.pub",
        "1.12.12.13": "dot.pub",
        "119.29.29.29": "dot.pub",
        "8.8.8.8": "dns.google",
        "8.8.4.4": "dns.google",
        "1.1.1.1": "cloudflare-dns.com",
        "1.0.0.1": "cloudflare-dns.com",
        "9.9.9.9": "dns.quad9.net",
        "149.112.112.112": "dns.quad9.net",
        // WP14: the ipv6 endpoints of the same resolvers, so that a policy
        // that names an ipv6 resolver of dns over tls is asked over tls as
        // well.
        "2606:4700:4700::1111": "cloudflare-dns.com",
        "2606:4700:4700::1001": "cloudflare-dns.com",
        "2001:4860:4860::8888": "dns.google",
        "2001:4860:4860::8844": "dns.google",
        "2620:fe::fe": "dns.quad9.net",
        "2620:fe::9": "dns.quad9.net",
        "2400:3200::1": "dns.alidns.com",
        "2400:3200:baba::1": "dns.alidns.com",
        "2402:4e00::": "dot.pub",
    ]

    // The resolvers that can be asked over tls and are reachable without a
    // proxy.
    //
    // They are the ones that can hold the place of the resolver of the
    // network: the question goes out encrypted, and the answer comes back
    // encrypted, and the network sees nothing but a connection to a resolver.
    //
    // Measured on this machine on the 20th of November 2026, with the name of
    // the certificate in the handshake:
    //
    //   223.5.5.5   dns.alidns.com    answers in about 9 ms
    //   223.6.6.6   dns.alidns.com    answers in about 5 ms
    //   1.12.12.12  dot.pub            answers in about 30 ms
    //
    // 8.8.8.8, 9.9.9.9 and 1.1.1.1 are in the table of the names above, but
    // they are not reachable from this machine without a proxy: they are the
    // resolvers that are asked through the proxy, not the ones that are asked
    // from here.
    static let direct = ["223.5.5.5", "223.6.6.6", "1.12.12.12"]

    // The resolvers of the policy that can be asked over tls.
    //
    // A resolver that is not in the table is left out: it cannot be asked
    // under a name that is not known, and a name that is not checked is a
    // name that is not worth anything.
    static func endpoints(for resolvers: [String]) -> [Endpoint] {
        var out: [Endpoint] = []
        for resolver in resolvers {
            let host = resolver.trimmingCharacters(in: .whitespaces)
            guard !host.isEmpty else { continue }
            // WP14: the address of the resolver may be an ipv6 literal, with
            // a port after a colon or in brackets. The port of tls is the
            // port of tls, and the colons of the address are part of it.
            let address = DNSOverTLS.addressPart(of: host)
            guard !address.isEmpty, let name = DNSOverTLS.known[address] else { continue }
            if out.contains(where: { $0.address == address }) { continue }
            out.append(Endpoint(address: address, name: name, port: DNSOverTLS.port))
        }
        return out
    }

    // The address of a resolver without the port that may follow it.
    //
    // A resolver written as "1.1.1.1:853" and one written as "[2001:db8::1]:853"
    // name the same kind of place; an address written as "2001:db8::1" has no
    // port of its own and its colons belong to the address.
    static func addressPart(of host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("[") {
            guard let close = trimmed.firstIndex(of: "]") else { return "" }
            return String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
        }
        if let colon = trimmed.lastIndex(of: ":"), trimmed.filter({ $0 == ":" }).count == 1 {
            return String(trimmed[trimmed.startIndex..<colon])
        }
        return trimmed
    }

    // What came out of a question that was put on a connection.
    //
    // The outcome says also whether the connection is of use again: a
    // connection with a question on it that nobody waits for any more is
    // not of use, because the answer of that question is still to come and
    // the next question that goes on that connection reads it.
    private enum Outcome {
        // the resolver answered
        case answered(Data)
        // the connection broke: the other side had closed it, or the
        // question could not be put on it
        case broken
        // nobody answered in the time that was given
        case timedOut
        // another resolver answered first: this answer is of no use. The
        // answer was read, so there is no question left on the connection.
        case dropped
        // the question was never put on the connection: it is open and
        // nothing is on it
        case unused
    }

    // A connection that is kept open and used again.
    //
    // A question that opens a new connection pays a handshake first, and that
    // handshake is most of the wait of the question. Measured on the network
    // of the machine of the twenty first of November 2026: a fresh
    // connection to the resolver of AliDNS took about ninety milliseconds
    // and the question itself about ten, while the connections to the
    // resolvers abroad took more than two hundred milliseconds.
    //
    // The resolvers keep the connection open: they answer more than one
    // question on it. So the connection of the resolver that answered is
    // kept, and the next question goes on it.
    //
    // A connection that the other side has closed is found out when the
    // question is put on it, and the question goes on a new connection then,
    // with the time that is left.
    private final class KeptConnection {
        let endpoint: Endpoint
        let connection: NWConnection
        // The name of this connection.
        //
        // It is a number of its own and not a moment: two connections of one
        // generation have to be told apart, and a connection of a generation
        // that is over has to be told apart from one of the generation that
        // is going on.
        let id: UInt64
        // The generation this connection belongs to.
        //
        // A connection of a generation that is over is not used any more: it
        // is bound to a run of the provider that is over, and the question
        // that is put on it is answered by nothing.
        let generation: UInt64
        // When it was made.
        let createdAt: Date
        // Whether the connection is to be taken as if it were open.
        //
        // A connection of the network is only taken when it is ready, and a
        // connection that was never opened is never ready. The rule of the
        // generation of the road is about the pool and not about the network,
        // and it cannot be proved with a connection that was never opened.
        // So a connection made for a test is taken as if it were open.
        //
        // It is false everywhere else: the only place that says true is the
        // place that makes a connection for a test.
        let isReadyForTheTest: Bool
        private let lock = NSLock()
        private var inUse = false
        private var dead = false
        private var lastUsed: TimeInterval = Date().timeIntervalSince1970

        init(endpoint: Endpoint, connection: NWConnection,
             id: UInt64, generation: UInt64,
             isReadyForTheTest: Bool = false) {
            self.endpoint = endpoint
            self.connection = connection
            self.id = id
            self.generation = generation
            self.createdAt = Date()
            self.isReadyForTheTest = isReadyForTheTest
        }

        /// whether the connection is free to take
        var isFree: Bool {
            lock.lock(); defer { lock.unlock() }
            return !inUse && !dead
        }

        /// whether the connection is of no use any more
        //
        // The pool throws connections away and kills them, and a test has to
        // be able to see that a connection that was thrown away is dead and
        // not only that it is not in the pool any more.
        var isDead: Bool {
            lock.lock(); defer { lock.unlock() }
            return dead
        }

        /// how long nobody has used the connection
        var idleFor: TimeInterval {
            lock.lock(); defer { lock.unlock() }
            return Date().timeIntervalSince1970 - lastUsed
        }

        /// takes the connection for a question
        func take() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if inUse || dead { return false }
            if !isReadyForTheTest && connection.state != .ready {
                dead = true
                return false
            }
            inUse = true
            return true
        }

        /// gives the connection back to the pool
        func giveBack() {
            lock.lock()
            inUse = false
            lastUsed = Date().timeIntervalSince1970
            lock.unlock()
        }

        /// the connection is of no use any more
        func kill() {
            lock.lock()
            dead = true
            inUse = false
            lock.unlock()
            connection.cancel()
        }
    }

    // The connections that are kept, by the address of the resolver.
    private static let poolLock = NSLock()
    private static var pool: [String: [KeptConnection]] = [:]

    // how many connections are kept for one resolver
    private static let poolSize = 2

    // how long a connection is kept when nobody asks anything on it
    private static let poolIdle: TimeInterval = 300

    // The places where the connections may be opened.
    //
    // Why there is a number of places at all:
    //
    // Every new connection makes the network framework walk the path of the
    // network again, and the walk goes over every connection the process has
    // open. The state that says "the connection is open" comes on that same
    // lane, so it waits for the walk to be done. When many questions come at
    // the same time they open their connections at the same time as well, the
    // walks are behind one another, and the connections say that they are
    // open a long time after they are.
    //
    // A question that wants a new connection waits for a place, and the place
    // is given back when the question is done with the connection. The wait is
    // part of the opening of the question: the question began at mark0 and the
    // connection is open at the end of it, so the wait is in the opening and it
    // hides nowhere.
    private static let places = OpeningPlaces()

    // The places of the openings.
    //
    // A place is a permission to open one connection. It is taken before the
    // connection is made and given back when the question that made it is done
    // with the connection.
    private final class OpeningPlaces {
        private let condition = NSCondition()
        // how many questions hold a place right now
        private var holders = 0

        // takes a place, waiting until the deadline
        //
        // false when no place came free in time: the question has nowhere to
        // open its connection, and it is not asked of anybody.
        func take(until deadline: Date) -> Bool {
            condition.lock()
            while true {
                let limit = DNSOverTLSPlaces.limitNow()
                if holders < limit {
                    holders += 1
                    condition.unlock()
                    return true
                }
                let now = Date()
                if now >= deadline {
                    condition.unlock()
                    return false
                }
                // the wait is in slices, so that a limit that is written down
                // while the question is waiting is seen by it
                let slice = min(deadline, now.addingTimeInterval(0.05))
                condition.wait(until: slice)
            }
        }

        // the place is given back
        func giveBack() {
            condition.lock()
            if holders > 0 { holders -= 1 }
            condition.broadcast()
            condition.unlock()
        }
    }

    // The generation of the road.
    //
    // Every set of connections that the road of the resolvers that speak tls
    // uses belongs to one generation, and a generation is over when the
    // provider is started again.
    //
    // The number goes up first and the connections of the generation that is
    // over are thrown away after it: a task of the run that is over that
    // gives its connection back sees a number that is not the current one,
    // and that connection is not put back into the pool.
    //
    // It is guarded by the lock of the pool, and the lock of the pool is
    // taken before the lock of the road everywhere it is taken with it: the
    // number of the generation, the pool and the belief of the road are read
    // and written in one order, and never in another one.
    private static var generation: UInt64 = 0

    // The number of the connections that were made.
    //
    // It is a number of its own and not a moment: two connections made in
    // the same microsecond have to be told apart.
    private static var connectionsMade: UInt64 = 0

    // The generation that is going on right now.
    static func currentGeneration() -> UInt64 {
        poolLock.lock(); defer { poolLock.unlock() }
        return generation
    }

    // A new generation of the road begins.
    //
    // The connections of the generation that is over are thrown away, and the
    // belief that the road is there is forgotten with them: the road of a
    // provider that has just started is not there until it answers.
    //
    // The number of the generation goes up first, and the pool is emptied in
    // the same critical section, so that a task that is still running sees
    // one number and one pool and never a mixture of the two.
    //
    // The belief of the road is forgotten in the same critical section as
    // well: a task of the generation that is over that finishes after this
    // must not be able to say that the road of the new generation is there.
    //
    // The whole of it is in the order of the clock of the roads, the same
    // order the looks of the state of the road are in.
    //
    // The looks of the state read the number of the generation, and they say
    // what they read to the hook after they have let go of the locks. A
    // rollover that came in between would let a look of the generation that
    // is over say that the road of the generation that is going on is there.
    // The order of the clock keeps them apart: a rollover and a look are
    // never in between each other.
    static func beginAGeneration() -> UInt64 {
        var number: UInt64 = 0
        DNSRoadClock.shared.serialize {
            poolLock.lock()
            generation &+= 1
            number = generation
            let all = pool.values.flatMap { $0 }
            pool.removeAll()
            roadLock.lock()
            roadAnswered = false
            road.forget()
            roadLock.unlock()
            poolLock.unlock()
            all.forEach { $0.kill() }
        }
        return number
    }

    // The name of a connection that is made now.
    private static func nextConnectionId() -> UInt64 {
        poolLock.lock(); defer { poolLock.unlock() }
        connectionsMade &+= 1
        return connectionsMade
    }

    // The connections that are in the pool, for a test.
    //
    // The pool is private, and the rules of the generation of the road are
    // about it: a connection of a generation that is over must not be taken
    // out of it, and a connection that is given back late must not go into
    // it.
    static func thePoolForTheTest() -> [(id: UInt64, generation: UInt64)] {
        poolLock.lock(); defer { poolLock.unlock() }
        return pool.values.flatMap { $0 }.map { (id: $0.id, generation: $0.generation) }
    }

    // A connection of a generation is put into the pool, for a test.
    //
    // The connection is never opened: the test is about the pool and about
    // the generation, and not about the network.
    //
    // The connection is kept, so that the test can look at it after the pool
    // has thrown it away: a connection that is not in the pool any more must
    // also be dead, and not only be somewhere else.
    static func putAConnectionIntoThePoolForTheTest(id: UInt64, generation: UInt64) {
        let kept = aConnectionForTheTest(id: id, generation: generation)
        theConnectionOfTheTest = kept
        poolLock.lock()
        var list = pool[kept.endpoint.address] ?? []
        list.append(kept)
        pool[kept.endpoint.address] = list
        poolLock.unlock()
    }

    // The connection the test put into the pool is of no use any more.
    static func isTheConnectionOfTheTestDeadForTheTest() -> Bool {
        theConnectionOfTheTest?.isDead ?? false
    }

    // The connection the test made, so that the test can look at it.
    private static var theConnectionOfTheTest: KeptConnection?

    // A connection of a generation is given back to the pool, for a test.
    //
    // It says whether the connection is of no use any more: a connection of a
    // generation that is over does not go back into the pool, and it is of no
    // use any more.
    static func giveBackAConnectionForTheTest(id: UInt64, generation: UInt64) -> Bool {
        let kept = aConnectionForTheTest(id: id, generation: generation)
        theConnectionOfTheTest = kept
        giveBack(kept)
        return kept.isDead
    }

    // A connection of a generation is taken out of the pool, for a test.
    //
    // The generation is the one of the question: a question only ever goes
    // on a connection of its own generation.
    static func takeAConnectionFromThePoolForTheTest(generation: UInt64) -> (id: UInt64, generation: UInt64)? {
        let endpoint = Endpoint(address: "127.0.0.1", name: "test.invalid", port: 1)
        guard let kept = takeKept(endpoint, generation: generation) else { return nil }
        let out = (id: kept.id, generation: kept.generation)
        kept.kill()
        return out
    }

    // A connection of a generation that is never opened, for a test.
    private static func aConnectionForTheTest(id: UInt64, generation: UInt64) -> KeptConnection {
        let endpoint = Endpoint(address: "127.0.0.1", name: "test.invalid", port: 1)
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.address),
                                      port: NWEndpoint.Port(rawValue: UInt16(endpoint.port))!,
                                      using: .tcp)
        return KeptConnection(endpoint: endpoint, connection: connection,
                              id: id, generation: generation,
                              isReadyForTheTest: true)
    }

    // takes a connection that is kept open, when there is one
    //
    // The generation is the one of the question that asks for it: a question
    // goes on a connection of its own generation and on no other one.
    private static func takeKept(_ endpoint: Endpoint, generation: UInt64) -> KeptConnection? {
        poolLock.lock()
        var list = pool[endpoint.address] ?? []
        var found: KeptConnection?
        var stale: [KeptConnection] = []
        var index = 0
        while index < list.count {
            let candidate = list[index]
            if candidate.generation != generation {
                // The connection is not of the generation of the question: it
                // is not used again, and it is thrown away.
                //
                // The rule is the same in both directions, and that is known:
                // a question of a generation that is over throws away a
                // connection of the generation that is going on as well. The
                // question only wants a connection of its own generation.
                list.remove(at: index)
                stale.append(candidate)
                continue
            }
            if candidate.idleFor > poolIdle {
                // nobody has used it for a long time: the other side has
                // probably closed it
                list.remove(at: index)
                stale.append(candidate)
                continue
            }
            if candidate.take() {
                found = candidate
                list.remove(at: index)
                break
            }
            if candidate.connection.state != .ready {
                // the other side has closed it: it goes
                list.remove(at: index)
                stale.append(candidate)
                continue
            }
            index += 1
        }
        pool[endpoint.address] = list
        poolLock.unlock()
        stale.forEach { $0.kill() }
        return found
    }

    // keeps a connection open for the next question
    private static func giveBack(_ kept: KeptConnection) {
        kept.giveBack()
        poolLock.lock()
        // A connection of a generation that is over does not go back into the
        // pool: the next question must not find it, and it is bound to a run
        // of the provider that is over.
        if kept.generation != generation {
            poolLock.unlock()
            kept.kill()
            return
        }
        var list = pool[kept.endpoint.address] ?? []
        if list.count >= poolSize {
            poolLock.unlock()
            kept.kill()
            return
        }
        list.append(kept)
        pool[kept.endpoint.address] = list
        poolLock.unlock()
    }

    // Asks one resolver one question over tls.
    //
    // The answer is nil when the resolver did not answer in time, or when the
    // tls of the handshake did not go through. Nothing is asked of the
    // resolver of the network when this is nil: the caller decides what to
    // do, and the name must not go out in plain text on the way.
    //
    // The stop is asked once in a while: when several resolvers are asked at
    // the same time, the one that is left out is of no use once another one
    // has answered, and the connection of it is taken back.
    //
    // The connection that is kept open is used first: a question on it pays
    // the question and nothing else, and the handshake is most of what a
    // question costs.
    static func ask(query: Data, endpoint: Endpoint, timeout: TimeInterval,
                    shouldStop: (() -> Bool)? = nil,
                    isProbe: Bool = false,
                    generation: UInt64? = nil) -> Data? {
        let mark0 = Date()
        // The run of the provider this question was asked in.
        let session = DNSRoadClock.shared.sessionToken()
        // The generation of the road this question belongs to.
        //
        // It is taken here, before anything is asked and before anything is
        // dispatched, and it is not taken again: a question of a generation
        // that is over is a question of that generation, whatever becomes of
        // it later.
        let theGeneration = generation ?? currentGeneration()
        // The connection that is taken is of the generation of the question.
        //
        // A question of a generation that is over does not go on a connection
        // of the generation that is going on: the answer of that connection
        // would be the answer of another generation, and the log would say
        // that it belongs to the generation that is going on.
        if let kept = takeKept(endpoint, generation: theGeneration) {
            // A connection that was kept open may be dead without saying so:
            // the other side closed it and this machine did not hear it.
            //
            // A question that is put on it and never answered is a question
            // that is lost, while the resolver itself may be answering
            // everybody else. So the question gets only the first part of its
            // time here, and the rest of the time is for a new connection.
            let share = DNSOverTLSKept.firstShare(ofBudget: timeout)
            switch run(kept.connection, alreadyOpen: true, query: query,
                       timeout: share, limit: timeout,
                       shouldStop: shouldStop, mark0: mark0, isProbe: isProbe,
                       session: session,
                       connectionId: kept.id, generation: kept.generation) {
            case .answered(let data):
                // the connection is good: it is kept for the next question
                giveBack(kept)
                return data
            case .dropped:
                // another resolver answered first, but the answer of this one
                // was read and the connection is clean
                giveBack(kept)
                return nil
            case .unused:
                // the question was of no use any more and it was never put
                // on the connection: the connection is open and clean
                giveBack(kept)
                return nil
            case .broken:
                // the other side had closed the connection: the question goes
                // on a new one, with the time that is left
                DNSCosts.shared.noteBrokeKept()
                kept.kill()
                switch DNSOverTLSKept.nextAfterSilence(budget: timeout,
                                                       waited: Date().timeIntervalSince(mark0)) {
                case .askOnNewConnection(let left):
                    return askOnNew(query: query, endpoint: endpoint, timeout: left,
                                    shouldStop: shouldStop, mark0: mark0, isProbe: isProbe,
                                    session: session, generation: theGeneration)
                case .giveUp:
                    return nil
                }
            case .timedOut:
                // The old connection stayed silent: it is thrown away, and
                // the question goes on a new one with the time that is left.
                //
                // This is the account of the round 67 (30.67.11): "the old
                // connection that timed out is not asked again on a new
                // connection" - the question was lost, and the resolver was
                // there all the time.
                kept.kill()
                guard shouldStop?() != true else { return nil }
                switch DNSOverTLSKept.nextAfterSilence(budget: timeout,
                                                       waited: Date().timeIntervalSince(mark0)) {
                case .askOnNewConnection(let left):
                    return askOnNew(query: query, endpoint: endpoint, timeout: left,
                                    shouldStop: shouldStop, mark0: mark0, isProbe: isProbe,
                                    session: session, generation: theGeneration)
                case .giveUp:
                    return nil
                }
            }
        }
        return askOnNew(query: query, endpoint: endpoint, timeout: timeout,
                        shouldStop: shouldStop, mark0: mark0, isProbe: isProbe,
                        session: session, generation: theGeneration)
    }

    // Asks one resolver on a connection that has to be opened first.
    private static func askOnNew(query: Data, endpoint: Endpoint, timeout: TimeInterval,
                                  shouldStop: (() -> Bool)?, mark0: Date,
                                  isProbe: Bool = false,
                                  session: UInt64 = 0,
                                  generation: UInt64 = 0) -> Data? {
        // The place of the opening.
        //
        // The question waits for one before the connection is made, and the
        // wait is part of the opening: the question began at mark0 and the
        // connection is open at the end of it.
        //
        // A check of the road does not wait for a place: it is one question in
        // the background, and a check that does not get a place would say that
        // the road is closed, which is another thing altogether.
        let markPlace = Date()
        if !isProbe {
            guard places.take(until: Date().addingTimeInterval(timeout)) else {
                // No place came free in the time the question had: the
                // question is not asked of anybody, and the resolver is told
                // that it did not answer.
                DNSCosts.shared.noteNowhereToOpen()
                return nil
            }
            DNSCosts.shared.notePlaceWait(Date().timeIntervalSince(markPlace))
        }
        defer { if !isProbe { places.giveBack() } }
        // what is left of the time of the question after the wait for a place
        let left = isProbe ? timeout : max(0.05, timeout - Date().timeIntervalSince(markPlace))
        let tls = NWProtocolTLS.Options()
        // The name the resolver is asked under. The certificate is checked
        // against it, and a resolver that is asked under another name refuses
        // the question.
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, endpoint.name)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())

        let host = NWEndpoint.Host(endpoint.address)
        guard let port = NWEndpoint.Port(rawValue: UInt16(endpoint.port)) else { return nil }
        let connection = NWConnection(host: host, port: port, using: parameters)

        // The name of this connection, and the generation it belongs to.
        //
        // The name is given out here, where the connection is made, and it is
        // written down at once: a connection that is made after the road was
        // thrown away is a connection of the new generation, and that is what
        // the log has to say.
        let id = nextConnectionId()
        connectionHookLock.lock()
        let hook = connectionHook
        connectionHookLock.unlock()
        hook?(id, generation, "\(endpoint.name):\(endpoint.port)")

        switch run(connection, alreadyOpen: false, query: query,
                   timeout: left, limit: timeout, shouldStop: shouldStop,
                   mark0: mark0,
                   isProbe: isProbe, session: session,
                   connectionId: id, generation: generation) {
        case .answered(let data):
            // the connection has paid its handshake: it is kept for the next
            // question
            giveBack(KeptConnection(endpoint: endpoint, connection: connection,
                                    id: id, generation: generation))
            return data
        case .dropped:
            // another resolver answered first, but the answer of this one
            // was read: the connection is open and clean, and it is of no
            // use to throw it away: the next question goes on it
            giveBack(KeptConnection(endpoint: endpoint, connection: connection,
                                    id: id, generation: generation))
            return nil
        case .unused:
            // the question was of no use any more and it was never put on
            // the connection: the connection is open and clean, and the
            // handshake is paid
            giveBack(KeptConnection(endpoint: endpoint, connection: connection,
                                    id: id, generation: generation))
            return nil
        case .broken, .timedOut:
            connection.cancel()
            return nil
        }
    }

    // The question on a connection, and what came out of it.
    //
    // The timeout is how long the question may wait on this connection, and
    // the limit is how long the question had in all: they are two numbers
    // when the question is put on a connection that was kept open, because
    // that connection only gets the first part of the time and the rest is
    // for a new connection.
    private static func run(_ connection: NWConnection, alreadyOpen: Bool, query: Data,
                            timeout: TimeInterval, limit: TimeInterval? = nil,
                            shouldStop: (() -> Bool)?,
                            mark0: Date, isProbe: Bool = false,
                            session: UInt64 = 0,
                            connectionId: UInt64 = 0,
                            generation: UInt64 = 0) -> Outcome {
        let answer = Answer()
        let finished = DispatchSemaphore(value: 0)
        let sendLock = NSLock()
        // whether the question has been put on the connection
        var sent = false
        // whether the question is of no use any more: another resolver has
        // answered already
        var stopped = false

        // The question goes out once, whether it is started by the state of
        // the connection or by the fact that the connection is open already.
        //
        // The question only goes out while it is still wanted. A question
        // that goes out on a connection that nobody waits for any more
        // leaves its answer on that connection, and the question that goes
        // on it next reads that answer instead of its own. That was measured
        // on the twenty first of November 2026, on the connections that were
        // kept open: two questions were put on the same connection before
        // the answer of the first one had come, every answer was one
        // question late, and the last question of a connection waited for an
        // answer that was never going to come.
        //
        // So the question that is of no use any more is not put on the
        // connection at all: the connection stays clean, and it can be used
        // for the next question.
        let send = {
            sendLock.lock()
            if sent {
                sendLock.unlock()
                return
            }
            if shouldStop?() == true {
                // the question is of no use: it does not go on the connection
                stopped = true
                sendLock.unlock()
                finished.signal()
                return
            }
            sent = true
            sendLock.unlock()
            // the question, with its two byte length in front: that is
            // what dns over tcp is, and dns over tls is the same inside
            // the tls
            var framed = Data()
            framed.append(UInt8((query.count >> 8) & 0xFF))
            framed.append(UInt8(query.count & 0xFF))
            framed.append(query)
            connection.send(content: framed, completion: .contentProcessed { error in
                if error != nil {
                    finished.signal()
                    return
                }
                DNSOverTLS.receive(connection: connection, into: Data(),
                                   answer: answer, finished: finished,
                                   query: query, isProbe: isProbe,
                                   session: session,
                                   connectionId: connectionId,
                                   generation: generation)
            })
        }

        // when the connection was open, and ready to carry the question
        //
        // The handshake of tls is most of the wait of a question that opens a
        // connection, and it was not measured at all: the number that was
        // called "opening" was the time before the connection was even
        // started, and it was always zero. It is this one now.
        let opened = Opened()

        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                // the connection is open: the question goes out now, if it is
                // still wanted
                let now = Date()
                opened.mark(now.timeIntervalSince(mark0), on: now)
                send()
            case .failed, .cancelled:
                finished.signal()
            default:
                break
            }
        }

        let mark1 = Date()
        if alreadyOpen {
            // the connection is open: the question goes out at once, and
            // there is no opening to wait for
            if connection.state != .ready {
                DNSCosts.shared.note(opening: 0, waiting: 0, closing: 0,
                                     limit: timeout, kept: true)
                return .broken
            }
            send()
        } else {
            // The connection lives on the queue of the whole program, and not
            // on a queue of its own.
            //
            // A queue of its own for every question is a queue of its own for
            // every question, and every one of them wants a thread of its own.
            // Measured on the twentieth of November 2026: the questions that
            // found the road of the resolvers that speak tls closed waited a
            // quarter of a second and then spent about a hundred and forty
            // milliseconds more on a connection that was opened and thrown
            // away again.
            connection.start(queue: DNSOverTLS.tlsQueue)
        }

        let waited = finished.wait(timeout: .now() + timeout)
        let mark2 = Date()
        // The opening of the connection on its own: from the moment the
        // connection was started to the moment it said that it was open.
        //
        // It is told apart from the wait for a place on purpose: the wait is
        // before the connection is made, the walk of the path of the network
        // is after it, and only the second one is what the places are for.
        let handshake = opened.readyDate.map { $0.timeIntervalSince(mark1) } ?? -1
        // what the three parts of this question cost, in milliseconds
        //
        // A connection that never said that it was open is not in the list of
        // the openings: it would be there as no time at all, and the middle of
        // the list would then say "0 ms" half the time.
        DNSCosts.shared.note(opening: alreadyOpen ? 0 : (opened.never ? -1 : opened.value),
                             waiting: mark2.timeIntervalSince(mark1),
                             closing: 0,
                             limit: limit ?? timeout, kept: alreadyOpen,
                             handshake: alreadyOpen ? -1 : handshake)
        if !alreadyOpen && opened.never {
            // The connection never said that it was open.
            //
            // The question goes out when that state comes, and the state
            // comes on the walk of the path of the network, which goes over
            // every connection the process has open. If it does not come in
            // time, the question is never put on the connection, and the
            // resolver is told that it did not answer.
            //
            // It was measured on the twenty third of November 2026, with the
            // capture of the wire: the handshake was over on the wire and the
            // question was never on it.
            //
            // The number of the opening said "0 ms", and it said that because
            // the opening that never was was counted as no time at all. That
            // is a number that lies, and a number that lies is worse than no
            // number.
            DNSCosts.shared.noteNeverOpened()
        }
        sendLock.lock()
        let wasStopped = stopped
        sendLock.unlock()
        if wasStopped {
            // the question was of no use any more and it was never put on
            // the connection: the connection is open and there is nothing on
            // it, so it is of use for the next question
            return .unused
        }
        guard waited == .success else { return .timedOut }
        // The answer of a resolver that was asked after another one had
        // answered is dropped: the first answer is the answer.
        //
        // The answer was read, so there is no question left on the
        // connection: the connection is clean and it is kept.
        if shouldStop?() == true { return .dropped }
        guard let value = answer.value else { return .broken }
        return .answered(value)
    }

    // The queue the tls connections live on.
    //
    // It is one queue for the whole program, and it takes many connections at
    // the same time. The connections of the questions that are asked at the
    // same time are told apart by the connection itself, not by the queue.
    private static let tlsQueue = DispatchQueue(label: "com.sdpong.proxiroute.gateway.dns.tls",
                                                qos: .utility,
                                                attributes: .concurrent)

    // The moment the road of the resolvers that speak tls was found closed.
    //
    // A road that is closed stays closed for a while, and every question that
    // waits for it to be found closed all over again is a question that waits
    // for nothing: two seconds for the first resolver, and another eight
    // tenths for the rest of them.
    //
    // So the moment the road was found closed is remembered, and the questions
    // that follow do not wait for it again: they give it a quarter of a second
    // and go to the road of the other side of the world.
    //
    // The memory is short. A road that opens again has to be found open again
    // quickly, and the quarter of a second is enough for the resolver of
    // AliDNS, which answers in about a hundred milliseconds.
    //
    // The memory alone was not enough, and the reason was measured: the
    // questions of a machine come about ten seconds apart, and a memory of ten
    // seconds was over before the next question came. So the memory is kept
    // fresh by a check that goes on in the background, and the questions
    // themselves never pay for the check.
    private static let roadLock = NSLock()

    // The memory of the road: what is remembered about it, and for how long
    // it is believed to be closed.
    //
    // The book of the memory is a value of its own, so that it can be proved
    // on its own: the rule that a failure does not push the window of a road
    // that is closed already further is the rule that a waking machine does
    // not lose its names for ever, and it is proved there.
    private static var road = DNSRoadBook()

    // The road did not answer: it is closed, or it is broken.
    static func noteRoadClosed(now: TimeInterval = Date().timeIntervalSince1970,
                                session: UInt64? = nil,
                                generation: UInt64? = nil) {
        // The observer is told before the change and after it.
        //
        // Before, so that a belief that ended by itself is seen: the memory of
        // the road is over after ten seconds, and a road that is found dark
        // again after that is a new stretch of darkness - and not the same one
        // that went on without anybody looking at it.
        //
        // The look before, the change and the look after are one order: a
        // change that came in between the two looks would put the look
        // before one change together with the look after another one.
        //
        // The observer is called outside of the lock of the road: it asks the
        // road what it believes, and that is the lock that is held here.
        DNSRoadClock.shared.serialize {
            roadLock.lock()
            let observer = roadStateObserver
            roadLock.unlock()
            let run = session ?? DNSRoadClock.shared.sessionToken()
            // A task of a run that is over does not change the state of the
            // road: the state is what the run that is going on believes, and
            // a task of the old run must not make it believe something.
            let live = DNSRoadClock.shared.isCurrent(run)
            observer?(.before, run)
            // The work of a generation that is over does not change the state
            // of the road of the generation that is going on, and it does not
            // say anything about it either.
            //
            // The number of the generation and the belief of the road are
            // read and written in one critical section, so that a rollover of
            // the generation and a change of the belief cannot come apart:
            // the lock of the pool is taken before the lock of the road, and
            // that is the one order.
            poolLock.lock()
            let mine = generation == nil || generation == DNSOverTLS.generation
            roadLock.lock()
            if live && mine { road.noteClosed(now: now) }
            let changed = roadAnswered
            if live && mine { roadAnswered = false }
            let hook = roadStateHook
            roadLock.unlock()
            poolLock.unlock()
            // The hook is quiet for the work of a run that is over and for
            // the work of a generation that is over: it says what the road
            // of the run that is going on is like, and the app believes it.
            if changed && live && mine { hook?(false) }
            observer?(.after, run)
        }
    }

    // The road answered: it is open.
    static func noteRoadOpen(now: TimeInterval = Date().timeIntervalSince1970,
                              session: UInt64? = nil,
                              generation: UInt64? = nil) {
        DNSRoadClock.shared.serialize {
            roadLock.lock()
            let observer = roadStateObserver
            roadLock.unlock()
            let run = session ?? DNSRoadClock.shared.sessionToken()
            // A task of a run that is over does not change the state of the
            // road: the state is what the run that is going on believes, and
            // a task of the old run must not make it believe something.
            let live = DNSRoadClock.shared.isCurrent(run)
            observer?(.before, run)
            // The work of a generation that is over does not open the road of
            // the generation that is going on, and it does not say that it is
            // open either.
            //
            // The number of the generation and the belief of the road are
            // read and written in one critical section, so that a rollover of
            // the generation and a change of the belief cannot come apart:
            // the lock of the pool is taken before the lock of the road, and
            // that is the one order.
            poolLock.lock()
            let mine = generation == nil || generation == DNSOverTLS.generation
            roadLock.lock()
            if live && mine { road.noteOpen(now: now) }
            let changed = !roadAnswered
            if live && mine { roadAnswered = true }
            let hook = roadStateHook
            roadLock.unlock()
            poolLock.unlock()
            // The hook is quiet for the work of a run that is over and for
            // the work of a generation that is over: it says what the road
            // of the run that is going on is like, and the app believes it.
            if changed && live && mine { hook?(true) }
            observer?(.after, run)
        }
    }

    // Whether the road answered the last time it was asked.
    //
    // The memory says whether the road is *believed* to be closed, and that is
    // a different thing: a road that is believed to be closed is not asked for
    // ten seconds, and it may well be open all that time. What is wanted here
    // is the last thing that was seen.
    //
    // It is what the app asks about, because the app has to let the machine go
    // as soon as the road is there, and the memory would keep it waiting for
    // the end of the ten seconds.
    static func theRoadIsOpen() -> Bool {
        roadLock.lock()
        defer { roadLock.unlock() }
        return roadAnswered
    }

    // Whether the road answered the last time it was asked.
    private static var roadAnswered = false

    // Told when the road opens, and when it is found closed again.
    //
    // The extension sets it, so that the app hears about the road from the
    // extension itself and does not have to wait for its own question to find
    // out that the road is there.
    //
    // It is called outside of the lock: what it does is not known here, and it
    // may well ask the road a question of its own.
    private static var roadStateHook: ((Bool) -> Void)?

    // Who is told when the state of the road changes.
    //
    // The app does not set it: the app has its own road of its own, and the
    // state of that one is not the state of the road of the extension.
    static func setRoadStateHook(_ hook: ((Bool) -> Void)?) {
        roadLock.lock()
        roadStateHook = hook
        roadLock.unlock()
    }

    // When the state of the road is looked at.
    //
    // The extension sets it, so that the clock of the roads can write down the
    // moment the two roads are dark together. It is called before a change of
    // the state and after it, and not only when a question comes in: the
    // check of the road goes on in the background, and the state can change
    // between two questions without anybody asking.
    enum RoadChange {
        // the state is looked at before the change
        case before
        // the state is looked at after the change
        case after
    }

    // The observer is told which run the change belongs to.
    //
    // A change that a task of an earlier run makes must not open a stretch
    // of darkness in the run that came after it: the task is still running,
    // and the run it belongs to is over.
    private static var roadStateObserver: ((RoadChange, UInt64) -> Void)?

    static func setRoadStateObserver(_ observer: ((RoadChange, UInt64) -> Void)?) {
        roadLock.lock()
        roadStateObserver = observer
        roadLock.unlock()
    }

    // An answer that came in from this road.
    //
    // The extension sets it, so that every answer that comes in is written
    // down and not only the one that wins. A late answer is an answer too,
    // and the answer of the check of the road is an answer as well: a window
    // that says "no answer came in" has to mean it.
    //
    // verified says whether the answer was checked against the question it
    // answers. The id of a dns message is what says so.
    struct Arrival {
        let verified: Bool
        let probe: Bool
        // The run of the provider the question was asked in.
        //
        // The answer of a question of a run that is over must not be written
        // down in the run that came after it, and the answer knows the run it
        // belongs to because the question was asked in it.
        let session: UInt64
        // The name of the connection the answer came on.
        //
        // It is what says whether the answer came on a connection of the
        // generation that is going on: a connection that was made before the
        // road was thrown away is a connection of the generation that is
        // over.
        let connection: UInt64
        // The generation the question was asked in.
        let generation: UInt64
    }

    private static var answerObserver: ((Arrival) -> Void)?

    // Told when a connection of the road is made.
    //
    // The extension sets it, so that the log says which connection every
    // answer came on: a connection that is made after the road was thrown
    // away is a connection of the new generation, and the log has to say so.
    private static var connectionHook: ((UInt64, UInt64, String) -> Void)?

    static func setConnectionHook(_ hook: ((UInt64, UInt64, String) -> Void)?) {
        connectionHookLock.lock()
        connectionHook = hook
        connectionHookLock.unlock()
    }

    private static let connectionHookLock = NSLock()

    static func setAnswerObserver(_ observer: ((Arrival) -> Void)?) {
        answerObserverLock.lock()
        answerObserver = observer
        answerObserverLock.unlock()
    }

    private static let answerObserverLock = NSLock()

    // Whether the road is believed to be closed.
    static func roadIsClosed(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        roadLock.lock()
        defer { roadLock.unlock() }
        return road.isClosed(now: now)
    }

    // How long the road has been believed closed, in seconds.
    static func roadClosedSeconds(now: TimeInterval = Date().timeIntervalSince1970) -> TimeInterval {
        roadLock.lock()
        defer { roadLock.unlock() }
        return road.secondsClosed(now: now)
    }

    // The road of the resolvers that speaks tls is not the road it was.
    //
    // The network of the machine is a new one, and the connections that are
    // kept open are bound to the network that is not there any more. They
    // look open until they are used, and then the question waits for an
    // answer that is never going to come.
    //
    // So they are thrown away here, and the road is asked again at once: the
    // next question opens a new connection instead of waiting on a dead one
    // for a timeout.
    //
    // It is called when the machine wakes up and when the network of the
    // machine changes.
    //
    // It does not begin a new generation of the road: the number of the
    // generation stays the same, and the connections that are thrown away
    // here are of the generation that is going on.
    //
    // A new generation is begun when the provider is started again, and only
    // then: the network changing and the provider being started are two
    // different things, and only the second one changes the run.
    static func forgetTheRoad(session: UInt64? = nil) {
        poolLock.lock()
        let all = pool.values.flatMap { $0 }
        pool.removeAll()
        poolLock.unlock()
        all.forEach { $0.kill() }
        DNSRoadClock.shared.serialize {
            roadLock.lock()
            let observer = roadStateObserver
            roadLock.unlock()
            observer?(.before, session ?? DNSRoadClock.shared.sessionToken())
            roadLock.lock()
            road.forget()
            roadLock.unlock()
            observer?(.after, session ?? DNSRoadClock.shared.sessionToken())
        }
    }

    // The check of the road that goes on in the background.
    //
    // The question that finds the road closed must not pay for the finding
    // again, and again, and again. So the check goes on in the background:
    // the question that follows finds the answer of the check waiting for it,
    // and the road is either known to be closed or known to be open.
    //
    // Only one check goes on at a time. A second one would ask the same
    // question of the same resolvers and learn nothing new, and the road is
    // the same for everybody on this machine.
    private static let probeLock = NSLock()
    private static var probeRunning = false

    // The queue the check goes on. It is a queue of its own: the check waits
    // for answers, and a queue that waits is not a queue that carries other
    // questions at the same time.
    private static let probeQueue = DispatchQueue(label: "com.sdpong.proxiroute.gateway.dns.road.probe",
                                                   qos: .utility)

    // Starts the check of the road in the background.
    //
    // The question is asked again, with the time of a resolver that is there.
    // The answer of that question is not used - the question at hand was
    // answered already - only the state of the road matters here: the road is
    // either open, and the questions go to it, or it is closed, and the
    // questions go to the road of the other side of the world.
    static func startRoadProbe(query: Data, endpoints: [Endpoint], session: UInt64? = nil,
                               generation: UInt64? = nil) {
        // The generation of the road this check belongs to.
        //
        // It is taken here, before the check goes on, and it is not taken
        // again: a check of a generation that is over does not say anything
        // about the road of the generation that is going on, and the question
        // it asks is a question of that generation and not of this one.
        //
        // The check goes on for a long time, and the provider can be started
        // again while it goes on. The question of the check and the state the
        // check says about the road must be of one generation: if the question
        // took the generation that is going on while the state kept the one
        // that is over, the answer of the check would be written down as the
        // answer of the generation that is going on, and it would be the
        // answer of a check that belongs to the run that is over.
        //
        // The one that is given is the one of the question that began the
        // check: the check belongs to that question and not to the moment it
        // is started in.
        let theGeneration = generation ?? currentGeneration()
        startRoadProbe(
            query: query,
            endpoints: endpoints,
            asking: { endpoint, budget in
                // The answer of the check is an answer of the road: it is
                // written down as one, so that a window in which the road
                // came back is a window in which the road was not dark.
                DNSOverTLS.ask(query: query, endpoint: endpoint, timeout: budget,
                               isProbe: true, generation: theGeneration)
            },
            comingBackAfter: { seconds, body in
                probeQueue.asyncAfter(deadline: .now() + seconds) { body() }
            },
            session: session,
            generation: theGeneration)
    }

    // The check asks one resolver, and not all of them.
    //
    // Every new connection makes the network framework walk its path again,
    // and the walk goes over every connection the process has open. The
    // state that says "the connection is open" is delivered on that walk, so
    // the more connections there are, the later that state comes - and a
    // question that is put on the connection too late never goes out at all.
    // It was measured on the twenty third of November 2026, with the capture
    // of the wire: the handshake was over on the wire and the question was
    // never on it.
    //
    // The check has to know one thing: whether the road is there. One
    // resolver says it, and one connection is enough.
    static func startRoadProbe(query: Data,
                               endpoints: [Endpoint],
                               asking: @escaping (Endpoint, TimeInterval) -> Data?,
                               comingBackAfter: @escaping (TimeInterval, @escaping () -> Void) -> Void,
                               session: UInt64? = nil,
                               generation: UInt64? = nil) {
        guard !endpoints.isEmpty else { return }
        startRoadProbe(
            askingTheRoad: {
                guard let first = endpoints.first else { return false }
                return asking(first, 1.2) != nil
            },
            comingBackAfter: comingBackAfter,
            session: session,
            generation: generation)
    }

    // The check of the road, with the question and the clock given to it.
    //
    // The question and the clock are given to it so that the check can be
    // walked through without a network: the tests give it a road of their own
    // and a clock that does not wait.
    //
    // The check goes on until the road answers. It used to go on until the
    // memory of a closed road was over, and that memory lasts ten seconds: a
    // road that woke up after that was not looked for again until the next
    // question of the machine came.
    //
    // It is measured on this machine on the twenty third of November 2026:
    // the road of the extension was still closed eighty one seconds after the
    // network of the machine came back.
    static func startRoadProbe(askingTheRoad: @escaping () -> Bool,
                               comingBackAfter: @escaping (TimeInterval, @escaping () -> Void) -> Void,
                               isOpen: @escaping () -> Bool = { theRoadIsOpen() },
                               rounds: Int = 400,
                               session: UInt64? = nil,
                               generation: UInt64? = nil) {
        // The generation of the road this check belongs to.
        //
        // It is taken here, before the check goes on, and it is not taken
        // again: a check of a generation that is over does not say anything
        // about the road of the generation that is going on.
        //
        // The one that is given is the one the check was begun with: the
        // question of the check and the state the check says about the road
        // must be of one generation and not of two.
        let theGeneration = generation ?? currentGeneration()
        probeLock.lock()
        if probeRunning {
            probeLock.unlock()
            return
        }
        probeRunning = true
        probeLock.unlock()

        runTheProbeChain(
            ask: {
                if askingTheRoad() {
                    noteRoadOpen(session: session, generation: theGeneration)
                    return true
                }
                noteRoadClosed(session: session, generation: theGeneration)
                return false
            },
            isOpen: isOpen,
            comeBackAfter: comingBackAfter,
            interval: probeInterval,
            rounds: rounds,
            finished: {
                probeLock.lock()
                probeRunning = false
                probeLock.unlock()
            })
    }

    // The chain of the check of the road.
    //
    // It is a function of its own pieces, so that it can be proved without a
    // network: the tests give it their own road, their own clock and their
    // own questions.
    //
    // ask: asks the road once, and says whether it answered.
    // isOpen: says whether the road is known to be open. The chain stops
    //   then: somebody else has found the thing the chain is looking for.
    // comeBackAfter: waits the time that is given, and runs the body.
    // interval: how long the chain waits between two of its rounds.
    // rounds: how many rounds the chain asks at most. It is the end of a chain
    //   that never finds the road.
    // finished: runs when the chain is over.
    static func runTheProbeChain(ask: @escaping () -> Bool,
                                 isOpen: @escaping () -> Bool,
                                 comeBackAfter: @escaping (TimeInterval, @escaping () -> Void) -> Void,
                                 interval: TimeInterval,
                                 rounds: Int = 400,
                                 finished: @escaping () -> Void = {}) {
        var asked = 0
        func askAgain() {
            if asked >= rounds { finished(); return }
            asked += 1
            if isOpen() { finished(); return }
            if ask() { finished(); return }
            comeBackAfter(interval) { askAgain() }
        }
        askAgain()
    }

    // How long the check of the road waits before it looks again.
    //
    // Three seconds: the road of the machine was measured to be awake two
    // and a half seconds after the network of the machine came back on the
    // twenty third of November 2026, and a check that comes back in three
    // seconds finds it while it is still warm.
    static let probeInterval: TimeInterval = 3

    // The queue the resolvers are asked on when they are asked at the same
    // time. It is one queue for the whole program: a queue for every question
    // would be a queue for every question.
    private static let parallelQueue = DispatchQueue(label: "com.sdpong.proxiroute.gateway.dns.tls.parallel",
                                                      qos: .utility, attributes: .concurrent)

    // Asks several resolvers at the same time and takes the answer of the
    // first one that answers.
    //
    // Asking one after the other is slow when the road is closed: six
    // resolvers with a second and a half each are nine seconds of waiting
    // before it is certain that nobody answers. Asked at the same time, the
    // wait is the time of one of them.
    //
    // The answer that comes first is the answer, and the connections of the
    // others are taken back as soon as it is here.
    //
    // The wait is the timeout and the margin of it. The margin is paid even
    // when every connection has given up long before that: the connections
    // give up at the timeout, and the wait goes on for the margin after it.
    // A road that is closed costs a timeout and a margin.
    //
    // When the wait is until every resolver has given up, the wait ends with
    // the last connection and not a moment later, and the margin is not paid
    // at all. The timeout and the margin are still the ceiling of it, so a
    // connection that does not give up cannot hold the question for ever.
    //
    // The extension asks its road with the first way, and the app with the
    // second one: the question of the app is the one that has to wait for
    // the answer of everybody when the road is closed, and it is the one that
    // pays the margin.
    static func askFirst(query: Data, endpoints: [Endpoint],
                         timeout: TimeInterval,
                         untilAllGiveUp: Bool = false,
                         generation: UInt64? = nil) -> (answer: Data, endpoint: Endpoint)? {
        // The generation of the road this question belongs to.
        //
        // It is taken here, before the question is handed to another lane,
        // and it is not taken again: a question of a generation that is over
        // is a question of that generation, whatever becomes of it later.
        let theGeneration = generation ?? currentGeneration()
        return askFirst(query: query, endpoints: endpoints, timeout: timeout,
                 restTimeout: DNSOverTLS.restBudget,
                 untilAllGiveUp: untilAllGiveUp,
                 askOne: { endpoint, budget in
                     DNSOverTLS.ask(query: query, endpoint: endpoint, timeout: budget,
                                    generation: theGeneration)
                 })
    }

    // The road is walked one resolver at a time.
    //
    // The first resolver is asked alone, with the whole time. The others are
    // asked at the same time, with a shorter time, and only when the first
    // one did not answer.
    //
    // The road was walked all at once: every question opened a connection to
    // every resolver at the same time, six of them. It was measured on the
    // twenty third of November 2026, on this machine, with the capture of
    // the wire: ten thousand eight hundred and forty connections in two and
    // a half minutes, seventy two of them every second, and seventy three
    // per cent of them to the three resolvers that this machine cannot
    // reach at all.
    //
    // That load is not free. Every new connection makes the network framework
    // walk its path again, and the walk goes over every connection the
    // process has open. The state that says "the connection is open" is
    // delivered on the same lane, so it waits for the walk to be done. The
    // answer of the resolver came after the budget of the question was over:
    // the tls handshake was over on the wire, the question was never put on
    // the connection, and the resolver was told that it did not answer.
    //
    // So the road is walked one resolver at a time. A question that the road
    // answers costs one connection and not six.
    //
    // The door for the asker is there for the tests: they count the
    // resolvers that are asked and say when the road answers, without a
    // network and without a resolver.
    static func askFirst(query: Data, endpoints: [Endpoint],
                         timeout: TimeInterval,
                         restTimeout: TimeInterval,
                         untilAllGiveUp: Bool,
                         askOne: @escaping (Endpoint, TimeInterval) -> Data?) -> (answer: Data, endpoint: Endpoint)? {
        guard let first = endpoints.first else { return nil }
        // the first one alone
        if let got = askOne(first, timeout) { return (got, first) }
        let rest = Array(endpoints.dropFirst())
        guard !rest.isEmpty else { return nil }
        // the others at the same time, and only now
        let box = FirstAnswer(expected: rest.count, untilAllGiveUp: untilAllGiveUp)
        for endpoint in rest {
            DNSOverTLS.parallelQueue.async {
                let got = askOne(endpoint, restTimeout)
                if let got {
                    box.set(got, endpoint)
                } else {
                    box.noteGaveUp()
                }
            }
        }
        // the wait is for the first answer, not for all of them: the ones that
        // are left out give up on their own and take their connections back
        _ = box.signal.wait(timeout: .now() + restTimeout + 0.2)
        return box.value
    }

    // How long the resolvers that are asked after the first one are given.
    //
    // The first one is asked alone and gets the whole time of the question.
    // The others are only asked when it did not answer, and they are asked at
    // the same time, so a shorter time is enough for them: the road is
    // closed, or it is not, and the answer of the road is the same either
    // way.
    static let restBudget: TimeInterval = 0.8

    // The resolvers that speak tls and can only be reached through a proxy.
    //
    // They are asked through the proxy, by the relay of the other side of
    // the world. Asked from here as well, every question of the machine
    // opened three more connections that could never answer, and the walk of
    // the path of the network got longer for every one of them.
    private static let onlyThroughTheProxy: Set<String> = [
        "8.8.8.8", "8.8.4.4", "1.1.1.1", "1.0.0.1", "9.9.9.9", "149.112.112.112",
        "2606:4700:4700::1111", "2606:4700:4700::1001",
        "2001:4860:4860::8888", "2001:4860:4860::8844",
        "2620:fe::fe", "2620:fe::9",
    ]

    // The resolvers that are asked over tls from here.
    //
    // The ones that can only be reached through a proxy are not on this road.
    static func roadFromHere(_ wanted: [String]) -> [Endpoint] {
        endpoints(for: wanted.filter { !onlyThroughTheProxy.contains($0) })
    }

    // The answer comes in.
    //
    // It comes in pieces, and the two bytes in front say how long the whole
    // of it is: the pieces are put together until there are enough of them.
    private static func receive(connection: NWConnection, into carried: Data,
                                 answer: Answer, finished: DispatchSemaphore,
                                 query: Data, isProbe: Bool,
                                 session: UInt64,
                                 connectionId: UInt64 = 0,
                                 generation: UInt64 = 0) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65535) { data, _, isComplete, error in
            var buffer = carried
            if let data, !data.isEmpty {
                buffer.append(data)
            }
            if buffer.count >= 2 {
                let start = buffer.startIndex
                let length = (Int(buffer[start]) << 8) | Int(buffer[start + 1])
                if buffer.count >= 2 + length {
                    let message = Data(buffer[(start + 2)..<(start + 2 + length)])
                    // The answer is written down before it is used.
                    //
                    // An answer that is late and is thrown away is an answer
                    // all the same, and so is the answer of the check of the
                    // road: a window that says "no answer came in" has to
                    // mean it.
                    //
                    // The message is checked against the question it answers.
                    // A message that cannot be checked is not the answer of
                    // the question, and a window in which one came in cannot
                    // be used to say that the road was quiet.
                    answerObserverLock.lock()
                    let observer = answerObserver
                    answerObserverLock.unlock()
                    observer?(Arrival(verified: DNSRoadClock.isTheAnswer(of: query, message),
                                      probe: isProbe, session: session,
                                      connection: connectionId, generation: generation))
                    answer.set(message)
                    finished.signal()
                    return
                }
            }
            if error != nil || isComplete {
                finished.signal()
                return
            }
            DNSOverTLS.receive(connection: connection, into: buffer,
                                      answer: answer, finished: finished,
                                      query: query, isProbe: isProbe,
                                      session: session,
                                      connectionId: connectionId,
                                      generation: generation)
        }
    }

    // The moment the connection was open.
    //
    // It is written by the queue of the connection and read by the thread
    // that waits for the answer, so it has a lock of its own.
    private final class Opened {
        private let lock = NSLock()
        private var at: TimeInterval = -1
        // the moment the connection was open, as a moment of the clock.
        //
        // It is kept beside the time since the question began, so that the
        // opening of the connection on its own can be told apart from the wait
        // for a place: the wait is before the connection is made, the opening
        // on its own is after it.
        private var date: Date?

        // the moment the connection was open, in seconds since the question
        // began. -1 when it never was.
        func mark(_ moment: TimeInterval, on when: Date) {
            lock.lock()
            if at < 0 { at = moment; date = when }
            lock.unlock()
        }

        // the moment the connection was open, as a moment of the clock
        var readyDate: Date? {
            lock.lock()
            defer { lock.unlock() }
            return date
        }

        var value: TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return at < 0 ? 0 : at
        }

        // Whether the connection ever said that it was open.
        var never: Bool {
            lock.lock()
            defer { lock.unlock() }
            return at < 0
        }
    }

    // The answer of one resolver.
    //
    // The first answer is the answer: a question that is asked of several
    // resolvers gets several answers, and the first one that comes is the one
    // that is used.
    private final class Answer {
        private let lock = NSLock()
        private var stored: Data?

        func set(_ data: Data) {
            lock.lock()
            if stored == nil { stored = data }
            lock.unlock()
        }

        var value: Data? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    // The answer of the first resolver that answers, and the name of it.
    //
    // It is also the sign for the ones that are left out: they see that
    // somebody has answered already and they take their connections back.
    private final class FirstAnswer {
        private let lock = NSLock()
        private var stored: Data?
        private var who: Endpoint?
        // how many resolvers are being asked
        private let expected: Int
        // how many of them have given up
        private var gaveUp = 0
        // whether the wait ends with the last connection and not a moment later
        private let untilAllGiveUp: Bool
        let signal = DispatchSemaphore(value: 0)

        init(expected: Int, untilAllGiveUp: Bool) {
            self.expected = expected
            self.untilAllGiveUp = untilAllGiveUp
        }

        var filled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stored != nil
        }

        func set(_ data: Data, _ endpoint: Endpoint) {
            lock.lock()
            let first = stored == nil
            if first {
                stored = data
                who = endpoint
            }
            lock.unlock()
            if first { signal.signal() }
        }

        // A resolver has given up: it will not answer any more.
        //
        // The wait can end with the last one of them and not a moment later,
        // but only when the one who waits asked for that. Otherwise the wait
        // is the timeout and the margin of it, and this is nothing to it.
        func noteGaveUp() {
            lock.lock()
            gaveUp += 1
            let all = gaveUp >= expected
            lock.unlock()
            if all && untilAllGiveUp { signal.signal() }
        }

        var value: (answer: Data, endpoint: Endpoint)? {
            lock.lock()
            defer { lock.unlock() }
            guard let stored, let who else { return nil }
            return (stored, who)
        }
    }
}

// What one question over tls cost, part by part.
//
// A question that costs a lot is not always a question that waited a lot:
// the connection that is opened and thrown away again costs as much as the
// waiting does. The three parts are told apart so that the two are not
// mistaken for one another.
//
// Measured on the twentieth of November 2026, with the build of round 48
// (app 36, extension 50): a question that found the road of the resolvers
// that speak tls closed waited a quarter of a second and then spent about a
// hundred and forty milliseconds more on the opening and the closing of a
// connection that was never going to answer.
// The places where the connections may be opened.
//
// Why the number of places is a rule of its own:
//
// Every new connection makes the network framework walk the path of the
// network again, and the walk goes over every connection the process has
// open. The state that says "the connection is open" comes on that same lane,
// so it waits for the walk to be done. When many questions come at the same
// time they open their connections at the same time as well, the walks are
// behind one another, and the connections say that they are open a long time
// after they are.
//
// So the openings are given a number of places: a question that wants a new
// connection waits for a place, and the place is given back when the question
// is done with the connection. The wait is part of the opening of the
// question: the question began at mark0 and the connection is open at the end
// of it, so the wait is in the opening and it hides nowhere.
//
// It is a type of its own, so that the rule can be proved on its own, the way
// the other rules of the road are.
enum DNSOverTLSPlaces {
    // the number of places that means "no limit"
    static let noLimit = 100000

    // The file that says how many places there are.
    //
    // It is read every time a place is taken, so that one program can be
    // measured with many places and with few, without being built twice.
    static let path = "/private/tmp/proxiroute-dot-places"

    // The number of places that a text says.
    //
    // A text that is not there, or a text that says something that is not a
    // number, or a number that is not a number of places, means that there is
    // no limit.
    static func limit(in text: String?) -> Int {
        guard let text else { return noLimit }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = Int(trimmed), number >= 0 else { return noLimit }
        return number
    }

    // The number of places that the file says right now.
    static func limitNow() -> Int {
        let text = try? String(contentsOfFile: path, encoding: .utf8)
        return limit(in: text)
    }
}

final class DNSCosts {
    static let shared = DNSCosts()

    private let lock = NSLock()
    private var openings: [Double] = []
    private var waitings: [Double] = []
    private var closings: [Double] = []
    // the limits that were given, and how much the wait went past them
    private var limits: [Double] = []
    private var overshoots: [Double] = []
    // how many questions went on a connection that was open already, and how
    // many had to open one
    private var kept = 0
    private var fresh = 0
    // how many questions found a connection that was open already, but that
    // the other side had closed in the meantime
    private var brokeKept = 0
    // how many questions were never put on the connection, because the
    // connection never said that it was open
    private var neverOpened = 0
    // how long the questions waited for a place to open a connection, and how
    // many of them found no place at all
    private var placeWaits: [Double] = []
    private var noPlace = 0
    // how long the opening of a connection took on its own: from the moment
    // the connection was started to the moment it said that it was open
    private var handshakes: [Double] = []
    // how many of the last questions are kept
    private let limit = 200

    private init() {}

    func note(opening: TimeInterval, waiting: TimeInterval, closing: TimeInterval,
              limit given: TimeInterval, kept onKeptConnection: Bool,
              handshake: TimeInterval = -1) {
        lock.lock()
        // an opening of less than zero is an opening that never was: it is
        // counted apart, and it does not go into the list of the openings
        if opening >= 0 {
            openings.append(opening * 1000)
            if openings.count > limit {
                openings.removeFirst()
            }
        }
        // the opening of the connection on its own is told apart from the
        // opening of the question: the first one is the walk of the path of
        // the network, the second one is that walk and the wait for a place
        if handshake >= 0 {
            handshakes.append(handshake * 1000)
            if handshakes.count > limit {
                handshakes.removeFirst()
            }
        }
        waitings.append(waiting * 1000)
        closings.append(closing * 1000)
        limits.append(given * 1000)
        overshoots.append((waiting - given) * 1000)
        if onKeptConnection { kept += 1 } else { fresh += 1 }
        if waitings.count > limit {
            waitings.removeFirst()
            closings.removeFirst()
            limits.removeFirst()
            overshoots.removeFirst()
        }
        lock.unlock()
    }

    // A question found a connection that was open already, but that the
    // other side had closed in the meantime: the question had to go on a
    // new connection, and the handshake was paid twice.
    func noteBrokeKept() {
        lock.lock()
        brokeKept += 1
        lock.unlock()
    }

    // How long a question waited for a place to open a connection.
    func notePlaceWait(_ seconds: TimeInterval) {
        lock.lock()
        placeWaits.append(seconds * 1000)
        if placeWaits.count > limit {
            placeWaits.removeFirst()
        }
        lock.unlock()
    }

    // A question that found no place at all: it was not asked of anybody.
    func noteNowhereToOpen() {
        lock.lock()
        noPlace += 1
        lock.unlock()
    }

    // A connection that never said that it was open: the question was never
    // put on it, and the resolver was told that it did not answer.
    func noteNeverOpened() {
        lock.lock()
        neverOpened += 1
        lock.unlock()
    }

    // What the three parts cost, said the way the provider says the rest.
    //
    // The limit and what it cost to wait are said together: a wait that goes
    // past its own limit is not a wait that was given too much time, it is a
    // wait that was not given the time it needed.
    //
    // The connections that are kept open are counted as well: the number says
    // how many questions paid a handshake and how many did not.
    func summary() -> String {
        lock.lock()
        defer { lock.unlock() }
        return "opening " + DNSCosts.describe(openings)
            + ", waiting " + DNSCosts.describe(waitings)
            + ", closing " + DNSCosts.describe(closings)
            + ", " + DNSCosts.describe(limits) + " was given, the wait went past it by "
            + DNSCosts.describe(overshoots)
            + ", " + String(DNSCosts.countPast(overshoots)) + " went past it"
            + ", " + String(kept) + " went on a connection that was open already, "
            + String(fresh) + " opened one"
            + ", " + String(brokeKept) + " found a connection that had been closed"
            + ", " + String(neverOpened) + " never saw the connection open"
    }

    // What the places of the openings cost, said the way the provider says the
    // rest.
    //
    // The wait for a place and the opening of the connection on its own are
    // told apart: the wait is before the connection is made, the opening is
    // after it, and only the second one is what the walk of the path of the
    // network costs.
    func placesSummary() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(placeWaits.count) + " question(s) waited for a place"
            + ", the wait for a place: " + DNSCosts.describe(placeWaits)
            + ", " + String(noPlace) + " found no place at all"
            + ", the opening of the connection on its own: " + DNSCosts.describe(handshakes)
    }

    // How many of the waits went past the limit that was given for them.
    private static func countPast(_ values: [Double]) -> Int {
        values.filter { $0 > 0 }.count
    }
    private static func describe(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "no question yet" }
        let sorted = values.sorted()
        return "\(values.count) question(s), \(Int(sorted[sorted.count / 2])) ms at the middle, \(Int(sorted.last ?? 0)) ms at the most"
    }
}
