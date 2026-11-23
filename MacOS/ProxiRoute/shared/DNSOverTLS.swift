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
            // an address with a port of its own is still the address of the
            // resolver: the port of tls is the port of tls
            let address = host.split(separator: ":").first.map(String.init) ?? host
            guard let name = DNSOverTLS.known[address] else { continue }
            if out.contains(where: { $0.address == address }) { continue }
            out.append(Endpoint(address: address, name: name, port: DNSOverTLS.port))
        }
        return out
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
        private let lock = NSLock()
        private var inUse = false
        private var dead = false
        private var lastUsed: TimeInterval = Date().timeIntervalSince1970

        init(endpoint: Endpoint, connection: NWConnection) {
            self.endpoint = endpoint
            self.connection = connection
        }

        /// whether the connection is free to take
        var isFree: Bool {
            lock.lock(); defer { lock.unlock() }
            return !inUse && !dead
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
            if connection.state != .ready {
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

    // takes a connection that is kept open, when there is one
    private static func takeKept(_ endpoint: Endpoint) -> KeptConnection? {
        poolLock.lock()
        var list = pool[endpoint.address] ?? []
        var found: KeptConnection?
        var stale: [KeptConnection] = []
        var index = 0
        while index < list.count {
            let candidate = list[index]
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
                    shouldStop: (() -> Bool)? = nil) -> Data? {
        let mark0 = Date()
        if let kept = takeKept(endpoint) {
            switch run(kept.connection, alreadyOpen: true, query: query,
                       timeout: timeout, shouldStop: shouldStop, mark0: mark0) {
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
                let left = timeout - Date().timeIntervalSince(mark0)
                guard left > 0.1 else { return nil }
                return askOnNew(query: query, endpoint: endpoint, timeout: left,
                                shouldStop: shouldStop, mark0: mark0)
            case .timedOut:
                kept.kill()
                return nil
            }
        }
        return askOnNew(query: query, endpoint: endpoint, timeout: timeout,
                        shouldStop: shouldStop, mark0: mark0)
    }

    // Asks one resolver on a connection that has to be opened first.
    private static func askOnNew(query: Data, endpoint: Endpoint, timeout: TimeInterval,
                                  shouldStop: (() -> Bool)?, mark0: Date) -> Data? {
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

        switch run(connection, alreadyOpen: false, query: query,
                   timeout: timeout, shouldStop: shouldStop, mark0: mark0) {
        case .answered(let data):
            // the connection has paid its handshake: it is kept for the next
            // question
            giveBack(KeptConnection(endpoint: endpoint, connection: connection))
            return data
        case .dropped:
            // another resolver answered first, but the answer of this one
            // was read: the connection is open and clean, and it is of no
            // use to throw it away: the next question goes on it
            giveBack(KeptConnection(endpoint: endpoint, connection: connection))
            return nil
        case .unused:
            // the question was of no use any more and it was never put on
            // the connection: the connection is open and clean, and the
            // handshake is paid
            giveBack(KeptConnection(endpoint: endpoint, connection: connection))
            return nil
        case .broken, .timedOut:
            connection.cancel()
            return nil
        }
    }

    // The question on a connection, and what came out of it.
    private static func run(_ connection: NWConnection, alreadyOpen: Bool, query: Data,
                            timeout: TimeInterval, shouldStop: (() -> Bool)?,
                            mark0: Date) -> Outcome {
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
                                   answer: answer, finished: finished)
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
                opened.mark(Date().timeIntervalSince(mark0))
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
        // what the three parts of this question cost, in milliseconds
        //
        // A connection that never said that it was open is not in the list of
        // the openings: it would be there as no time at all, and the middle of
        // the list would then say "0 ms" half the time.
        DNSCosts.shared.note(opening: alreadyOpen ? 0 : (opened.never ? -1 : opened.value),
                             waiting: mark2.timeIntervalSince(mark1),
                             closing: 0,
                             limit: timeout, kept: alreadyOpen)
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
    static func noteRoadClosed(now: TimeInterval = Date().timeIntervalSince1970) {
        roadLock.lock()
        road.noteClosed(now: now)
        let changed = roadAnswered
        roadAnswered = false
        let hook = roadStateHook
        roadLock.unlock()
        if changed { hook?(false) }
    }

    // The road answered: it is open.
    static func noteRoadOpen(now: TimeInterval = Date().timeIntervalSince1970) {
        roadLock.lock()
        road.noteOpen(now: now)
        let changed = !roadAnswered
        roadAnswered = true
        let hook = roadStateHook
        roadLock.unlock()
        if changed { hook?(true) }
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
    static func forgetTheRoad() {
        poolLock.lock()
        let all = pool.values.flatMap { $0 }
        pool.removeAll()
        poolLock.unlock()
        all.forEach { $0.kill() }
        roadLock.lock()
        road.forget()
        roadLock.unlock()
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
    static func startRoadProbe(query: Data, endpoints: [Endpoint]) {
        startRoadProbe(
            query: query,
            endpoints: endpoints,
            asking: { endpoint, budget in
                DNSOverTLS.ask(query: query, endpoint: endpoint, timeout: budget)
            },
            comingBackAfter: { seconds, body in
                probeQueue.asyncAfter(deadline: .now() + seconds) { body() }
            })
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
                               comingBackAfter: @escaping (TimeInterval, @escaping () -> Void) -> Void) {
        guard !endpoints.isEmpty else { return }
        startRoadProbe(
            askingTheRoad: {
                guard let first = endpoints.first else { return false }
                return asking(first, 1.2) != nil
            },
            comingBackAfter: comingBackAfter)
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
                               rounds: Int = 400) {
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
                    noteRoadOpen()
                    return true
                }
                noteRoadClosed()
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
                         untilAllGiveUp: Bool = false) -> (answer: Data, endpoint: Endpoint)? {
        askFirst(query: query, endpoints: endpoints, timeout: timeout,
                 restTimeout: DNSOverTLS.restBudget,
                 untilAllGiveUp: untilAllGiveUp,
                 askOne: { endpoint, budget in
                     DNSOverTLS.ask(query: query, endpoint: endpoint, timeout: budget)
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
                                 answer: Answer, finished: DispatchSemaphore) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65535) { data, _, isComplete, error in
            var buffer = carried
            if let data, !data.isEmpty {
                buffer.append(data)
            }
            if buffer.count >= 2 {
                let start = buffer.startIndex
                let length = (Int(buffer[start]) << 8) | Int(buffer[start + 1])
                if buffer.count >= 2 + length {
                    answer.set(Data(buffer[(start + 2)..<(start + 2 + length)]))
                    finished.signal()
                    return
                }
            }
            if error != nil || isComplete {
                finished.signal()
                return
            }
            DNSOverTLS.receive(connection: connection, into: buffer,
                                      answer: answer, finished: finished)
        }
    }

    // The moment the connection was open.
    //
    // It is written by the queue of the connection and read by the thread
    // that waits for the answer, so it has a lock of its own.
    private final class Opened {
        private let lock = NSLock()
        private var at: TimeInterval = -1

        // the moment the connection was open, in seconds since the question
        // began. -1 when it never was.
        func mark(_ moment: TimeInterval) {
            lock.lock()
            if at < 0 { at = moment }
            lock.unlock()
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
    // how many of the last questions are kept
    private let limit = 200

    private init() {}

    func note(opening: TimeInterval, waiting: TimeInterval, closing: TimeInterval,
              limit given: TimeInterval, kept onKeptConnection: Bool) {
        lock.lock()
        // an opening of less than zero is an opening that never was: it is
        // counted apart, and it does not go into the list of the openings
        if opening >= 0 {
            openings.append(opening * 1000)
            if openings.count > limit {
                openings.removeFirst()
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
