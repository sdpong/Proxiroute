import Foundation

// A server of the list with a resolver of the policy.
//
// The pair is the thing that answers or does not answer. A tunnel that answers
// for one resolver does not answer for another one - and which pairs answer
// changes when the node behind the tunnel changes, so the book of the pairs is
// a book of what is true now and not of what was true once.
struct DNSPair: Hashable {
    let server: Socks5RelayEndpoint
    let host: String
    let port: UInt16

    // what the log says about it
    //
    // The server is named by its id and the resolver by its address: a
    // resolver is a resolver and not a proxy of the person who reads the
    // log.
    var safeLabel: String { "\(server.safeLabel) -> \(host):\(port)" }
}

// The book of the pairs.
//
// The pair that answered last is asked first, and the pair that did not
// answer goes to the back of the line.
//
// The score is the difference between the answers and the misses of a pair: a
// pair that answers gets one more and a pair that does not get one less. The
// order of the pairs is the order of the score.
//
// The score is held between eight and minus eight, so that a pair that was
// good for a long time does not stay in the first place for ever: four misses
// in a row put it behind the pairs that were never asked.
//
// The book is why the extension does not ask every pair of every name. Eight
// pairs were asked at the same time for every name, and the road loses
// packets when many questions are in the air at the same time - measured on
// this machine with the budget of the extension: a tenth of the questions are
// lost when one of them is in the air, and a quarter of them when eight are.
enum DNSPairBook {
    private static let lock = NSLock()
    // the score of every pair that was asked
    private static var scores: [DNSPair: Int] = [:]
    // the order in which the pairs answered for the last time
    //
    // It is a counter and not a moment of the clock: two pairs that answered
    // in the same instant are told apart by the order they answered in, and
    // the tests do not have to wait for the clock to move.
    private static var lastAnswer: [DNSPair: Int] = [:]
    // how many answers there have been
    private static var tick = 0
    // the best score a pair can have
    private static let best = 8
    // the worst score a pair can have
    private static let worst = -8

    // What happened to a pair.
    static func note(_ pair: DNSPair, answered: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let score = scores[pair] ?? 0
        if answered {
            scores[pair] = min(score + 1, best)
            tick += 1
            lastAnswer[pair] = tick
        } else {
            scores[pair] = max(score - 2, worst)
        }
    }

    // The score of a pair.
    static func score(_ pair: DNSPair) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return scores[pair] ?? 0
    }

    // The order the pairs are asked in.
    //
    // The score comes first and the moment of the last answer breaks the
    // tie: the pair that answered last is the one that is asked first. The
    // pairs that are the same are left in the order they came in.
    static func order(_ pairs: [DNSPair]) -> [DNSPair] {
        lock.lock()
        defer { lock.unlock() }
        let ranked = pairs.enumerated().sorted { lhs, rhs in
            let left = scores[lhs.element] ?? 0
            let right = scores[rhs.element] ?? 0
            if left != right { return left > right }
            let leftAt = lastAnswer[lhs.element] ?? 0
            let rightAt = lastAnswer[rhs.element] ?? 0
            if leftAt != rightAt { return leftAt > rightAt }
            return lhs.offset < rhs.offset
        }
        return ranked.map { $0.element }
    }

    // The book is emptied. The tests need a book that is empty.
    static func reset() {
        lock.lock()
        scores.removeAll()
        lastAnswer.removeAll()
        lock.unlock()
    }
}

// The road an answer came in on.
//
// The names of the other side of the world are answered by two roads: the udp
// road of the relay and the tcp road of the relay. The log said only "DNS
// answer from the proxy" and could not say which of the two roads had answered
// the name - and there was no line anywhere that said that the tcp road had
// answered at all.
//
// So the answer carries the road it came in on, and the road is said out loud
// with the name that it answered.
enum DNSRoad: String {
    case udp
    case tcp
    // how the road is named in the log
    var label: String { self == .udp ? "over udp" : "over tcp" }
}

// The book of the wait of the questions.
//
// The provider hands a question out and waits three seconds for it. The
// question waits in a queue before it is really asked, and the wait is the
// reason a name does not answer: when the wait is longer than the three
// seconds, the program has been given the answer of the resolver of this
// machine already, and the question is work for nothing.
//
// The wait was measured from the log of the machine after the fact, which is
// the worst way to measure a thing that has to be watched: the numbers are
// only there when somebody looks for them. The book counts it while it
// happens.
//
// Measured on the twenty fourth of November 2026, over fifteen minutes of a
// busy machine: the questions waited 0.00 seconds at the middle when the
// machine was healthy, and 36.55 seconds at the middle when it was sick - and
// 99% of the names went out after the three seconds of the provider were
// long gone.
//
// There are two waits, and they are kept apart: the wait in the queue of the
// provider (the question waits there before the extension takes it up) and
// the wait in the queue of the relay (the question waits there before it
// really goes out). Which one of them is the disease is not a guess - it is
// the whole point of the book.
final class DNSQueueBook {
    static let shared = DNSQueueBook()

    // The budget of the provider: how long it waits for an answer.
    //
    // A question that has waited longer than this is already too late: the
    // provider has given up and the program has been given the answer of
    // the resolver of this machine. The number is the budget of the provider
    // and it is used by both - the provider waits this long, and the
    // extension does not ask a question that has already waited this long.
    static let budget: TimeInterval = 3

    private let lock = NSLock()
    // how many questions went out
    private var picked = 0
    // how many of them were already too late when they would have gone out
    private var tooLate = 0
    // how long they waited, in the queue of the provider
    private var providerWaits: [Double] = []
    // how long they waited, in the queue of the relay
    private var relayWaits: [Double] = []
    // how long they waited, in both of the queues together
    private var waits: [Double] = []
    // how many of the last waits are kept
    private let limit = 200

    private init() {}

    // A question that was taken up, and how long it had waited.
    //
    // The wait of the provider is the time the question lay in the queue of
    // the provider, and the wait of the relay is the time it lay in the queue
    // of the relay after that. The two are said apart, because a queue that
    // is blocked and a relay that is slow are two different diseases.
    func note(waited: TimeInterval, providerWait: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        picked += 1
        waits.append(waited)
        if waits.count > limit { waits.removeFirst() }
        providerWaits.append(providerWait)
        if providerWaits.count > limit { providerWaits.removeFirst() }
        relayWaits.append(max(0, waited - providerWait))
        if relayWaits.count > limit { relayWaits.removeFirst() }
    }

    // The question was already too late when it would have gone out.
    func noteTooLate() {
        lock.lock()
        tooLate += 1
        lock.unlock()
    }

    // The book is emptied. The tests need a book that is empty.
    func reset() {
        lock.lock()
        picked = 0
        tooLate = 0
        providerWaits.removeAll()
        relayWaits.removeAll()
        waits.removeAll()
        lock.unlock()
    }

    // The middle of the waits, in milliseconds.
    //
    // The seconds are turned into milliseconds here, and the cast is made
    // there: a line that does both at once is the old way of making a time of
    // milliseconds, and the rule of the program says that it is not used.
    private func middle(of times: [Double]) -> Int {
        return DNSQueuePercent.middle(of: times)
    }

    // The most of the waits, in milliseconds.
    private func most(of times: [Double]) -> Int {
        return DNSQueuePercent.most(of: times)
    }

    // The ninetieth of the waits, in milliseconds.
    private func atNinety(of times: [Double]) -> Int {
        return DNSQueuePercent.atNinety(of: times)
    }

    // What the wait of the questions was.
    //
    // The count of the questions that were already too late is the one that
    // matters: those are the questions that were work for nothing.
    func summary() -> String {
        lock.lock()
        defer { lock.unlock() }
        var out = "\(picked) question(s) went out"
        if !waits.isEmpty {
            out += ", they waited \(middle(of: waits)) ms in the middle, \(atNinety(of: waits)) ms at the 90th and \(most(of: waits)) ms at the most"
        }
        out += ", \(tooLate) of them were already too late"
        if !providerWaits.isEmpty {
            out += "; the wait in the queue of the provider: \(middle(of: providerWaits)) ms in the middle, \(atNinety(of: providerWaits)) ms at the 90th and \(most(of: providerWaits)) ms at the most"
        }
        if !relayWaits.isEmpty {
            out += "; the wait in the queue of the relay: \(middle(of: relayWaits)) ms in the middle, \(atNinety(of: relayWaits)) ms at the 90th and \(most(of: relayWaits)) ms at the most"
        }
        return out
    }
}

// The times of the answers.
//
// Two numbers are kept apart, because they are two different things:
// the time a name waited for its answer (the time the program really waited)
// and the time a pair was in the air (one relay and one resolver, asked on
// its own).
//
// They are written down one by one, and not only as a middle: the middle of a
// hundred questions says less than the hundred themselves. Before this book
// existed, the product said how many questions went out and how many were
// answered, and nothing about how long they took - so every measurement of
// "how much did the name wait" had to be made from outside, with a ruler of
// its own. The book is what the product can say about itself.
//
// The last times are kept: a hundred of them is enough to read, and the book
// does not grow without end.
final class DNSAnswerTimes {
    static let shared = DNSAnswerTimes()

    private let lock = NSLock()
    // how long the names waited for their answer
    private var waits: [Int] = []
    // how long each pair was in the air, and whether it answered
    private var pairs: [(pair: String, milliseconds: Int, answered: Bool)] = []
    // how many of the last ones are kept
    private let limit = 200

    private init() {}

    // A pair was asked: how long it was in the air, and whether it answered.
    //
    // It is written down before the answer is put in the box: the thread that
    // waits for the answer is woken by that, and it may read the book before
    // the thread that asked has written anything else.
    func notePair(pair: String, milliseconds: Int, answered: Bool) {
        lock.lock()
        defer { lock.unlock() }
        pairs.append((pair: pair, milliseconds: milliseconds, answered: answered))
        if pairs.count > limit { pairs.removeFirst() }
    }

    // A name was answered: how long the program waited for it.
    func noteNameWait(milliseconds: Int) {
        lock.lock()
        defer { lock.unlock() }
        waits.append(milliseconds)
        if waits.count > limit { waits.removeFirst() }
    }

    // The book is emptied. The tests need a book that is empty.
    func reset() {
        lock.lock()
        waits.removeAll()
        pairs.removeAll()
        lock.unlock()
    }

    // The waits of the names, in the order they came.
    func nameWaits() -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        return waits
    }

    // The times of the pairs, in the order they came.
    func pairTimes() -> [(pair: String, milliseconds: Int, answered: Bool)] {
        lock.lock()
        defer { lock.unlock() }
        return pairs
    }
}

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
    // the servers whose relay could be opened.
    //
    // They are there: they are just not answering right now. They are asked
    // before the ones that were never reached, because a server that is not
    // there costs a timeout every single time.
    private static var reachable: Set<Socks5RelayEndpoint> = []
    // a server that did not answer is not asked again for a while, so that a
    // dead proxy does not add a timeout to every query
    private static var pausedUntil: [Socks5RelayEndpoint: TimeInterval] = [:]
    // how many times in a row a server was not reached
    private static var failures: [Socks5RelayEndpoint: Int] = [:]
    private static let pause: TimeInterval = 30

    // How many pairs are asked at the same time.
    //
    // A pair is a server and a resolver. Every name was asked of every
    // resolver of every server at the same time: eight datagrams in the air
    // for one name, and more for the names that come together.
    //
    // The road does not like that many questions at once. Measured on this
    // machine with the budget of the extension: a tenth of the questions are
    // lost when one of them is in the air, a fifth of them when four are, and
    // a quarter of them when eight are. The forty one per cent that the
    // extension counted was that, and not a broken road.
    //
    // Two pairs are asked at a time now, and the pair that answered last is
    // asked first - so the name is answered by the first pair, and the other
    // six pairs are not asked at all.
    private static let pairsAtOnce = 2
    // How long a round waits before the next pair is asked.
    //
    // The round does not wait for the whole of its questions: a pair that has
    // not answered in this time is not waited for any longer, and the next
    // pairs are asked. The question of the pair that was left out is not lost:
    // it goes on, and its answer is taken when it comes.
    private static let pairSlice: TimeInterval = 0.6
    // how long a server has to open its relay
    private static let openWait: TimeInterval = 0.8
    // how long the answer of a resolver is waited for
    private static let answerWait: TimeInterval = 1.2
    // The whole budget of a name.
    //
    // It is the same number it was before: the time to open the relay, the
    // time to wait for the answer, and half a second of slack.
    private static let nameBudget: TimeInterval =
        RemoteDNS.openWait + RemoteDNS.answerWait + 0.5
    // The window of the road over udp.
    //
    // A pair of the road over udp is waited for one and a fifth of a second
    // at the most, and the question is sent again in the middle of that time.
    // A pair that had the whole of that and no answer has failed.
    //
    // So the road over udp is given exactly the budget of one of its pairs,
    // and no more: after that the road over tcp is asked, and it has what is
    // left of the budget of the name.
    //
    // Before, the road over tcp was asked half a second after the question
    // went out, while the road over udp was still waiting, so the two roads
    // ran at the same time. Measured on this machine over fifteen minutes:
    // fifty six questions went over tcp, forty two of them were answered, and
    // only two names came from them - the other forty answers arrived after
    // the road over udp had answered, and were thrown away.
    private static let udpWindow: TimeInterval = RemoteDNS.answerWait
    // How long the road over tcp is given, after the window of the road over
    // udp is over.
    //
    // It is what is left of the budget of the name. The road over tcp is the
    // slow one - it needs four to five hundred milliseconds where the road
    // over udp needs a hundred and forty - so it is given everything that is
    // left, and it is given it only when the road over udp has failed.
    private static let tcpBudget: TimeInterval = RemoteDNS.nameBudget - RemoteDNS.udpWindow
    // how often the same thing is said in the log
    private static let sayInterval: TimeInterval = 30

    // The queue the servers are asked on.
    private static let queue = DispatchQueue(label: "com.sdpong.proxiroute.dns.relay", qos: .utility, attributes: .concurrent)

    // The first answer that comes in wins.
    private final class AnswerBox {
        private let lock = NSLock()
        private var stored: Data?
        private var winner: Socks5RelayEndpoint?
        // the moment the answer came in: the moment the thread that waits for
        // it noticed it is a different moment, and the difference between the
        // two is the time the answer lay there waiting to be seen
        private var arrived: Date?
        // The road the answer came in on
        private var cameBy: DNSRoad?
        // the answer wakes the thread that waits for it
        let signal = DispatchSemaphore(value: 0)
        // the wait of the question has been said
        //
        // The pairs of a name are asked at the same time and the wait of the
        // name is one number: the first pair that goes out says it, and it
        // says it once.
        private var waitNoted = false
        // the question was already too late to be of any use
        private var tooLate = false

        // It says whether this answer was the first one: the name is answered
        // by the first answer, and the time the name waited is the time of
        // that one.
        @discardableResult
        func setFirst(_ data: Data, from endpoint: Socks5RelayEndpoint, road: DNSRoad) -> Bool {
            lock.lock()
            let first = stored == nil
            if first {
                stored = data
                winner = endpoint
                arrived = Date()
                cameBy = road
            }
            lock.unlock()
            // the thread that waits for the answer is woken by it
            if first { signal.signal() }
            return first
        }

        // The wait of the question, said once.
        //
        // It says whether the question is too late as well: the wait of the
        // provider is three seconds, and a question that has waited longer
        // than that is a question whose answer the program will never get.
        //
        // It says true only for the first pair that goes out.
        @discardableResult
        func noteWait(_ waited: TimeInterval) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if waitNoted { return false }
            waitNoted = true
            if waited > DNSQueueBook.budget { tooLate = true }
            return true
        }

        // Whether the question is already too late to be of any use.
        var isTooLate: Bool {
            lock.lock()
            defer { lock.unlock() }
            return tooLate
        }

        var value: Data? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        // when the answer came in
        var arrivedAt: Date? {
            lock.lock()
            defer { lock.unlock() }
            return arrived
        }

        var server: Socks5RelayEndpoint? {
            lock.lock()
            defer { lock.unlock() }
            return winner
        }

        // The road the answer came in on.
        //
        // It is nil when there is no answer at all: a name that no road
        // answered has no road.
        var road: DNSRoad? {
            lock.lock()
            defer { lock.unlock() }
            return cameBy
        }
    }

    // What happened to one server that was asked.
    //
    // Whether the server is known to be gone is told apart from whether there
    // was an answer. A server that got the question and had no answer for it
    // is there: it simply does not know the name. Only a server that could
    // not be reached at all is one that is gone, and only a gone server is
    // left alone for a while.
    private final class ServerOutcome {
        private let lock = NSLock()
        private var gone = false

        func markGone() {
            lock.lock()
            gone = true
            lock.unlock()
        }

        var isGone: Bool {
            lock.lock()
            defer { lock.unlock() }
            return gone
        }
    }

    // How a pair is said to have done.
    //
    // The wording is in one place, so that the line is said the same way every
    // time and so that the tests can read it. A pair that answered and a pair
    // that did not are said apart: "did not answer" is not "answered slowly".
    static func pairOutcome(milliseconds: Int, answered: Bool) -> String {
        return answered ? "answered in \(milliseconds) ms" : "did not answer in \(milliseconds) ms"
    }

    // Asks the name again and returns the answer of the resolver that was
    // reached through the proxy. nil when there is no way to ask.
    //
    // The road that answered is told to the caller: the answer of the udp
    // road and the answer of the tcp road are both an answer, and before
    // there was no way to tell which of the two it was.
    //
    // The road is told and nothing more: the name is not counted here. See
    // roadSaid.
    //
    // The moment the question was handed out is given with it, when the
    // caller knows it: the wait of the question is counted from that moment,
    // and a question that has already waited longer than the budget of the
    // provider is not asked at all. See DNSQueueBook.
    static func answer(query: Data, name: String, policy: DNSPolicy,
                       dispatchedAt: Date? = nil,
                       onTheRoad: ((DNSRoad) -> Void)? = nil) -> Data? {
        let configured = policy.remoteResolverAddresses
        guard !configured.isEmpty else {
            // A name that cannot be asked is not the same as a name that was
            // asked and got no answer. Before, this was silent.
            ProviderDiagnostics.note("DNS remote: no resolver is configured to ask \(name)",
                                     level: .warning,
                                     about: name,
                                     atMostEvery: RemoteDNS.sayInterval, key: "noresolver:\(name)")
            return nil
        }
        // The road over udp asks every resolver of the policy.
        //
        // The ones that can be reached from this machine are not left out of
        // that road. What that is worth depends on the name, and the two were
        // measured on this machine on the eleventh of December 2026, through
        // the relay of 127.0.0.1:9991, over udp, one destination at a time,
        // fifteen times each:
        //   - a name the resolver has in front of it (example.com and ten
        //     real ones): 223.5.5.5 answered every time, 12.5 and 14.3
        //     milliseconds by the middle (10.8 to 30.5) - the fastest of the
        //     group (8.8.8.8 43.5 and 47.0, 1.1.1.1 42.7 and 44.8);
        //   - a name the resolver has to look up (one that does not exist):
        //     223.5.5.5 answered every time as well, 174.7 milliseconds by
        //     the middle (156.2 to 238.6) - the slowest of them by the middle
        //     (8.8.8.8 54.2, 1.1.1.1 52.7).
        // The road asks two pairs at a time and takes the first answer, so a
        // slow pair does not make a name slow - it is asked in the air beside
        // the others (measured: 2 to 5 milliseconds more for the name that is
        // looked up, and 13 to 15 milliseconds less for the name that is in
        // the resolver's cache).
        // They are left out of the road over tcp only. See resolversOverTCP.
        let resolvers = configured
        let endpoints = DNSRelayStore.shared.endpoints
        guard !endpoints.isEmpty else {
            ProviderDiagnostics.note("DNS remote: no server can carry the question", level: .warning)
            return nil
        }
        // Every server that is left alone for a moment cannot be asked. When
        // that is all of them, the name is not asked at all, and the answer of
        // the network is what the program gets. It is worth saying, because
        // the wait is the reason and the wait is short now.
        let asked = endpoints.filter { !RemoteDNS.isPaused($0) }
        guard !asked.isEmpty else {
            ProviderDiagnostics.note("DNS remote: every server is left alone for a moment, \(name) was not asked",
                                     level: .warning,
                                     about: name,
                                     atMostEvery: RemoteDNS.sayInterval, key: "allpaused:\(name)")
            return nil
        }

        // The wait of the question in the queue of the provider.
        //
        // The question was handed out and the provider is waiting for it. The
        // time it lay in the queue of the provider is the time before this
        // moment, and it is the first half of the wait of the question.
        let pickedUpAt = Date()
        let providerWait = dispatchedAt.map { pickedUpAt.timeIntervalSince($0) } ?? 0

        // The pairs that can carry the question.
        //
        // The servers are ordered as they always were: the one that answered
        // last, then the ones that were reached before, then the rest. The
        // pairs are then ordered by the book, so that the pair that answered
        // last is asked first.
        let (known, unknown) = order(endpoints)
        let pairs = DNSPairBook.order(RemoteDNS.pairs(known: known, unknown: unknown,
                                                       resolvers: resolvers))
        let box = AnswerBox()
        // The whole of the budget of the name.
        let started = Date()
        let deadline = started.addingTimeInterval(RemoteDNS.nameBudget)
        // The window of the udp road.
        //
        // The road over udp is given the budget of one of its pairs and no
        // more, so that the road over tcp is asked when the road over udp has
        // failed and not while it is still waiting.
        let udpDeadline = started.addingTimeInterval(RemoteDNS.udpWindow)
        // what happened to every server that was asked
        var outcomes: [Socks5RelayEndpoint: ServerOutcome] = [:]
        for endpoint in endpoints { outcomes[endpoint] = ServerOutcome() }

        // The pairs are asked two at a time, and the next pair is asked when
        // the pair before it has had its slice of time.
        //
        // Before, every resolver of every server was asked at the same time
        // for every name, and the round waited for the whole of them. The
        // name was answered by the luckiest of the eight, and the seven
        // others were seven questions in the air that made the road lose
        // more of the next ones.
        var index = 0
        while index < pairs.count {
            let batch = Array(pairs[index..<min(index + RemoteDNS.pairsAtOnce, pairs.count)])
            index += batch.count
            // The line is not written every time: the names that no resolver
            // answers are asked again and again, and a line for every attempt
            // fills the log with the same sentence.
            //
            // The kind of the question is written down with it, so that the
            // log can tell an ipv6 question from an ipv4 one.
            ProviderDiagnostics.note("DNS remote: asking \(name) [\(DNSParser.questionTypeName(query))] through \(batch.map { $0.safeLabel }.joined(separator: ", "))",
                                     level: .debug,
                                     about: name,
                                     atMostEvery: RemoteDNS.sayInterval, key: "ask:\(name)")
            let group = DispatchGroup()
            // Every resolver of every server is asked at the same time.
            //
            // A resolver that is reached through a proxy does not always
            // answer: one of them can be quiet for a second and more
            // while the other has the answer ready. Asked one after the
            // other, the name would wait for the quiet one, and the
            // answer that was ready all along would come late.
            for pair in batch {
                group.enter()
                // The question goes into the queue of the relay, and the queue
                // is counted: how many were in it, and how long this one waited
                // there before a thread took it up.
                //
                // The queue has a width: a question that does not fit in it is
                // not asked at all. The name is then answered by the other
                // pairs, or by nobody.
                guard let queuedAt = DNSQueueGate.relay.enter() else {
                    group.leave()
                    ProviderDiagnostics.note("DNS remote: the queue of the relay is full: \(name) was not asked of \(pair.safeLabel)",
                                             level: .warning,
                                             about: name,
                                             atMostEvery: RemoteDNS.sayInterval, key: "full:\(name)")
                    continue
                }
                queue.async {
                    DNSQueueGate.relay.start(at: queuedAt)
                    defer { DNSQueueGate.relay.leave() }
                    defer { group.leave() }
                    // The question is too late to be of any use.
                    //
                    // The provider handed the question out and gave up three
                    // seconds later. An answer that comes after that is an
                    // answer the program never got: it was given the answer of
                    // the resolver of this machine already, which is the leak
                    // the remote mode is there to prevent. Asking a question
                    // that is already too late is work for nothing - and when
                    // the machine is busy, there is a great deal of that work.
                    //
                    // The check is here, where the question would really go
                    // out, because this is the first moment at which the
                    // whole of the wait is known: the wait in the queue of the
                    // provider and the wait in the queue of the relay.
                    if let dispatchedAt = dispatchedAt {
                        let waited = Date().timeIntervalSince(dispatchedAt)
                        if box.noteWait(waited) {
                            DNSQueueBook.shared.note(waited: waited, providerWait: providerWait)
                            if box.isTooLate {
                                DNSQueueBook.shared.noteTooLate()
                                // The milliseconds are made here and the cast is
                                // made there: a line that does both at once is
                                // the old way of making a time of milliseconds.
                                let waitedMs = waited * 1000
                                let budgetMs = DNSQueueBook.budget * 1000
                                ProviderDiagnostics.note("DNS remote: \(name) was not asked: it had already waited \(Int(waitedMs.rounded())) ms and the provider gives up after \(Int(budgetMs.rounded())) ms",
                                                         level: .warning,
                                                         about: name,
                                                         atMostEvery: RemoteDNS.sayInterval, key: "toolate:\(name)")
                            }
                        }
                        if box.isTooLate { return }
                    }
                    // The time this pair was in the air.
                    //
                    // The pair is one relay and one resolver, and the time it
                    // was in the air is its own time - it is not the time of
                    // the name: the pairs of a name are asked two at a time
                    // and the first answer is the answer, so a slow pair does
                    // not make a name slow.
                    let askedAt = Date()
                    let result = RemoteDNS.ask(query: query,
                                                through: pair.server,
                                                resolver: (pair.host, pair.port),
                                                deadline: udpDeadline)
                    let pairSeconds = Date().timeIntervalSince(askedAt)
                    let pairMs = pairSeconds * 1000
                    let pairMilliseconds = Int(pairMs.rounded())
                    let pairAnswered = result.answer != nil
                    // The time of the pair is written down before the answer is
                    // put in the box: the thread that waits for the answer is
                    // woken by that, and it may read the book before this
                    // thread has written the rest of it.
                    DNSAnswerTimes.shared.notePair(pair: pair.safeLabel,
                                                   milliseconds: pairMilliseconds,
                                                   answered: pairAnswered)
                    // The book learns who answers: the pair that answered is
                    // asked first the next time, and the pair that did not is
                    // asked last.
                    DNSPairBook.note(pair, answered: result.answer != nil)
                    if result.serverIsGone { outcomes[pair.server]?.markGone() }
                    // The time the name waited for its answer.
                    //
                    // It is counted from the moment the budget of the name
                    // began, and it ends when the answer lands: that is the
                    // time the program really waited, and it is the number
                    // that says how much a name was made to wait. Only the
                    // pair that answered the name has one: the name was
                    // answered by the first answer, and the other pairs were
                    // asked beside it.
                    var nameMilliseconds = 0
                    var won = false
                    if let answer = result.answer {
                        won = box.setFirst(answer, from: pair.server, road: .udp)
                        if won {
                            let nameSeconds = Date().timeIntervalSince(started)
                            let nameMs = nameSeconds * 1000
                            nameMilliseconds = Int(nameMs.rounded())
                            DNSAnswerTimes.shared.noteNameWait(milliseconds: nameMilliseconds)
                        }
                    }
                    // The line of the pair: how long it was in the air, and
                    // whether it answered.
                    ProviderDiagnostics.note("DNS remote: \(name) through \(pair.safeLabel) \(RemoteDNS.pairOutcome(milliseconds: pairMilliseconds, answered: pairAnswered))",
                                             level: .debug,
                                             about: name)
                    if won {
                        // The line of the name: how long the program waited for
                        // it, and which pair answered it.
                        ProviderDiagnostics.note("DNS remote: \(name) was answered in \(nameMilliseconds) ms through \(pair.safeLabel)",
                                                 level: .debug,
                                                 about: name)
                    }
                }
            }
            // The answer is waited for with a limit: the program that asked
            // must not wait for ever.
            //
            // The answer wakes the thread that waits for it. The wait used to
            // be a poll of every twenty milliseconds, and an answer that came
            // in between two polls lay there until the poll came round: ten
            // milliseconds in the middle, forty at the most. The signal is
            // what the answer sends as it goes into the box, and the waiting
            // thread is asleep on it - so the answer is seen the moment it is
            // there.
            //
            // The wait of the round is the slice of the pair and not the
            // whole of its question: a pair that has not answered by then is
            // not waited for, and the next pair is asked. The question of the
            // pair that was left out goes on by itself, and its answer is
            // taken when it comes.
            //
            // The wait never goes past the window of the udp road: the tcp
            // road is asked when that window is over, and at that moment
            // there is no question of the udp road in the air any more.
            let slice = min(Date().addingTimeInterval(RemoteDNS.pairSlice), udpDeadline)
            // Every way out of the wait below has a signal: an answer by
            // setFirst, and the end of this batch of pairs by the notify.
            // The wait sleeps to the deadline of the slice and wakes on a
            // signal, instead of waking every twenty milliseconds to look.
            group.notify(queue: .global()) { box.signal.signal() }
            while true {
                if box.value != nil { break }
                if Date() >= slice { break }
                // everything of this round is done: nothing more will come
                if group.wait(timeout: .now()) == .success { break }
                // the answer arrives, the batch is over, or the slice is over
                let remaining = slice.timeIntervalSinceNow
                if remaining <= 0 { break }
                _ = box.signal.wait(timeout: .now() + remaining)
            }
            if box.value != nil { break }
            // The question is already too late: the pairs that are left are
            // work for nothing, and the tcp road is not asked either.
            if box.isTooLate { break }
            // The servers that could not be reached at all are left alone for
            // a while, so that they do not add a timeout to every name.
            //
            // The servers that got the question and had no answer for it are
            // not left alone: they are there, they simply do not know the
            // name. Such a name is the usual answer for the names of a local
            // network, and it must not cost the servers that do answer a
            // timeout of their own.
            for (endpoint, outcome) in outcomes where outcome.isGone {
                RemoteDNS.pause(endpoint)
            }
            // there is no time left for another pair: the window of the udp
            // road is over
            if Date() >= udpDeadline { break }
        }
        guard let answer = box.value else {
            // The question is already too late: the tcp road is not asked
            // either, because its answer would be thrown away as well.
            if box.isTooLate || RemoteDNS.isTooLate(dispatchedAt) { return nil }
            // The udp road said nothing at all: now the tcp road is asked.
            //
            // This is the only place where the tcp road is asked now. Before,
            // the same question was asked over tcp half a second after it went
            // out over udp, while the udp road was still waiting for its
            // answer - so the tcp road was asked for almost every name, and
            // almost every one of its answers was thrown away.
            //
            // Now the tcp road is asked only for the names that the udp road
            // gave up on, and it is asked with the time that was kept for it.
            //
            // A name that gets no answer is answered by the resolver of this
            // machine, and that is the leak the remote mode is there to
            // prevent - so the name is not given up while there
            // is a road left that works.
            // The road over tcp leaves the resolvers that are answered from
            // here out.
            //
            // The ones that can be reached from this machine are on the road
            // from here, over tls, whatever the policy names, and the road
            // from here asks them with the ones of the policy. Asking them
            // through the relay over tcp as well is a second road to the same
            // resolvers, and that road does not answer.
            //
            // Measured on this machine on the tenth of December 2026:
            // through the relay of 127.0.0.1:9991, asked over tcp,
            // 223.5.5.5, 223.6.6.6 and 1.12.12.12 answered none of four
            // questions each - while the same three answered three questions
            // out of three from here over tls, in 48 to 168 milliseconds. The
            // counts of the program said the same on the eleventh of
            // December 2026: seventeen hours of the old build, 241 questions
            // of 223.5.5.5 over tcp through 9991, and not one answer.
            //
            // ⚠ The road over udp is not touched by that. Through the same
            // relay, over udp, 223.5.5.5 answers, and it answers fast for a
            // name the resolver has and slow for a name it has to look up
            // (12.5 and 14.3 milliseconds by the middle against 174.7,
            // measured on the eleventh of December 2026). That road is the one
            // that is asked first, and it is the one that keeps them.
            //
            // ⚠ And it was one relay that was measured: through the other
            // relay of this machine, 127.0.0.1:7991, 223.5.5.5 over udp
            // answered one question out of two - the first one waited the
            // whole of three seconds and the second one answered in 227
            // milliseconds.
            let (tcpResolvers, leftOut) = RemoteDNS.resolversOverTCP(configured)
            if !leftOut.isEmpty {
                ProviderDiagnostics.note("DNS remote: \(leftOut.joined(separator: ", ")) is not asked over tcp through the relay",
                                         level: .debug,
                                         atMostEvery: RemoteDNS.sayInterval, key: "leftout")
            }
            RemoteDNS.askOverTCP(query: query,
                                 name: name,
                                 resolvers: tcpResolvers,
                                 endpoints: endpoints,
                                 box: box,
                                 started: started,
                                 deadline: deadline)
            // The tcp road may have answered in the meantime, and then the
            // answer is an answer of the tcp road and is said so.
            RemoteDNS.roadSaid(box: box, onTheRoad: onTheRoad)
            return box.value
        }
        // The road that answered is said out loud, and the name is counted for
        // the road that answered it.
        RemoteDNS.roadSaid(box: box, onTheRoad: onTheRoad)
        // The answer was there, and the thread that waits for it did not know
        // it yet. The difference between the two moments is the time the
        // answer lay there waiting to be seen: the wait is woken by the
        // signal of the answer, and the time is how long the wake took to be
        // run after the answer landed in the box.
        if let arrived = box.arrivedAt {
            DNSTunnelCosts.shared.noteDetection(Date().timeIntervalSince(arrived))
        }
        if let server = box.server {
            lock.lock()
            preferred = server
            lock.unlock()
            // the server answered: it is there, and the next failure is a new
            // one. The wait of the last failure is over, and the count of the
            // failures starts again.
            RemoteDNS.forgive(server)
        }
        return answer
    }

    // Whether the question is already too late to be of any use.
    //
    // The provider handed the question out and gave up three seconds later.
    // An answer that comes after that is an answer the program never got: it
    // was given the answer of the resolver of this machine already, which is
    // the leak the remote mode is there to prevent.
    //
    // A question that was not handed out by the provider - the tests ask
    // questions themselves - is never too late.
    private static func isTooLate(_ dispatchedAt: Date?) -> Bool {
        guard let dispatchedAt = dispatchedAt else { return false }
        return Date().timeIntervalSince(dispatchedAt) > DNSQueueBook.budget
    }

    // The road that answered, said to the caller.
    //
    // The name is NOT counted here any more.
    //
    // The extension cannot know whether the program that asked got the
    // answer: the provider waits three seconds for this function to come
    // back, and an answer that arrives after that is an answer the program
    // never got - it was given the answer of the resolver of this machine,
    // which is the leak the remote mode is there to prevent. Measured on the
    // twenty fourth of November 2026, over fifteen minutes of a busy
    // machine, ninety names were counted that the program never received,
    // twenty five of them over tcp.
    //
    // The one that hands the answer to the program is the one that knows the
    // program got it, and it is the one that counts it.
    private static func roadSaid(box: AnswerBox, onTheRoad: ((DNSRoad) -> Void)?) {
        guard let road = box.road else { return }
        onTheRoad?(road)
    }

    // The order the servers are asked in, and the ones that are known to be
    // there apart from the ones that are not.
    //
    // The list of the servers comes out of a dictionary, and the order of a
    // dictionary is the order of nothing: it is different from one run of the
    // program to the next. The server that is asked first must not be a
    // matter of luck - the list of a profile holds every proxy it ever knew,
    // most of them are not there at all, and the one that is there can be the
    // last of them.
    //
    // So the order is made here:
    //
    //   1. the server that answered last
    //   2. the servers whose relay was opened before - they are there, they
    //      are just not answering right now
    //   3. the servers that are on this machine: they open at once, while a
    //      server somewhere else takes a timeout to say that it is not there
    //   4. the rest, in the same order every time
    private static func order(_ endpoints: [Socks5RelayEndpoint]) -> (known: [Socks5RelayEndpoint], unknown: [Socks5RelayEndpoint]) {
        lock.lock()
        let last = preferred
        let opened = reachable
        lock.unlock()

        var known: [Socks5RelayEndpoint] = []
        var seen = Set<Socks5RelayEndpoint>()
        if let last, endpoints.contains(last) {
            known.append(last)
            seen.insert(last)
        }
        for endpoint in endpoints.sorted(by: { $0.address < $1.address }) where opened.contains(endpoint) && !seen.contains(endpoint) {
            known.append(endpoint)
            seen.insert(endpoint)
        }

        let rest = endpoints
            .filter { !seen.contains($0) }
            .sorted { lhs, rhs in
                let localLeft = RemoteDNS.isOnThisMachine(lhs.host)
                let localRight = RemoteDNS.isOnThisMachine(rhs.host)
                if localLeft != localRight { return localLeft && !localRight }
                return lhs.address < rhs.address
            }
        return (known, rest)
    }

    // Whether a server is on this machine.
    //
    // A server on this machine opens at once. A server somewhere else has to
    // be waited for until it says that it is not there, and that is a timeout
    // that every question would pay for.
    private static func isOnThisMachine(_ host: String) -> Bool {
        let name = host.lowercased()
        return name == "127.0.0.1" || name == "localhost" || name == "::1" || name == "0.0.0.0"
    }

    // The resolvers of the policy that the road over tcp asks through the relay.
    //
    // The ones that can be reached from this machine are on the road from
    // here, over tls, whatever the policy names: they are the ones of
    // DNSOverTLS.direct, and the road from here asks them with the ones of the
    // policy. Asking them through the relay over tcp as well is a second road
    // to the same resolvers, and it is a road that does not answer.
    //
    // Measured on this machine on the 10th of December 2026: through the relay
    // of 127.0.0.1:9991, asked over tcp, 223.5.5.5, 223.6.6.6 and 1.12.12.12
    // answered none of four questions each: three of them waited the whole of
    // the budget of three seconds, and the fourth had ten seconds and was
    // closed at five or six seconds - while the same three answered three
    // questions out of three from here over tls, in 48 to 168 milliseconds.
    //
    // ⚠ The road over udp is the other way round, and it was measured on the
    // eleventh of December 2026, through the relay of 127.0.0.1:9991, over
    // udp, one destination at a time, fifteen times each:
    //   - a name the resolver has in front of it (example.com and ten real
    //     ones): 223.5.5.5 answered every time, 12.5 and 14.3 milliseconds by
    //     the middle (10.8 to 30.5), the fastest of the group (8.8.8.8 43.5
    //     and 47.0, 1.1.1.1 42.7 and 44.8);
    //   - a name the resolver has to look up (one that does not exist):
    //     223.5.5.5 answered every time as well, 174.7 milliseconds by the
    //     middle (156.2 to 238.6), the slowest of them by the middle (8.8.8.8
    //     54.2, 1.1.1.1 52.7).
    // The note this file carried before said 15 to 46 milliseconds and did not
    // say which name that was: it was the first kind, the one the resolver had
    // in front of it.
    //
    // The road over udp asks two pairs at a time and takes the first answer,
    // so a slow pair does not make a name slow - it is asked in the air beside
    // the others (measured: 2 to 5 milliseconds more for the name that is
    // looked up, and 13 to 15 milliseconds less for the name that is in the
    // resolver's cache).
    //
    // So the ones of this kind are left out of the road over tcp, and they are
    // asked on the road over udp, which is the road that is asked first.
    //
    // ⚠ And it was one relay that was measured: through the other relay of
    // this machine, 127.0.0.1:7991, 223.5.5.5 over udp answered one question
    // out of two - the first one waited the whole of three seconds and the
    // second one answered in 227 milliseconds. "It does not answer" is a
    // thing that was measured on one relay and not on all of them.
    //
    // It is the other half of roadFromHere: that one leaves the resolvers
    // that can only be reached through the proxy out of the road from here,
    // and this one leaves the resolvers that can be reached from here out of
    // the road over tcp through the relay.
    //
    // The relay is asked over tcp only when the road over udp was asked or
    // was found closed, and it is not asked at all when the policy does not
    // resolve names remotely (see answerRemotely). So the resolvers that are
    // left out here were asked from here a moment ago, or cannot be.
    //
    // Only the port 53 is left out: nothing was measured about another port,
    // and a pair that may answer is not crossed out.
    //
    // A list that would be emptied is not emptied: a policy that names nothing
    // but resolvers of this kind keeps the road over tcp, because a road that
    // may answer is better than no road at all.
    //
    // What is not known: a relay whose server is on a network that can reach
    // these three would have answered over tcp as well. That was not
    // measured, and the pairs are left out there as well - this is a rule of
    // the list, and not a judgment of the moment.
    static func resolversOverTCP(_ configured: [(host: String, port: UInt16)])
        -> (asked: [(host: String, port: UInt16)], leftOut: [String]) {
        var asked: [(host: String, port: UInt16)] = []
        var leftOut: [String] = []
        for resolver in configured {
            if resolver.port == 53, DNSOverTLS.direct.contains(resolver.host) {
                leftOut.append(resolver.host)
            } else {
                asked.append(resolver)
            }
        }
        if asked.isEmpty { return (configured, []) }
        return (asked, leftOut)
    }

    // The pairs of the servers and the resolvers.
    //
    // The order of the servers is the order they came in: the server that
    // answered last, then the ones that were reached before, then the rest.
    // The order of the pairs among themselves is left to the book.
    private static func pairs(known: [Socks5RelayEndpoint], unknown: [Socks5RelayEndpoint],
                               resolvers: [(host: String, port: UInt16)]) -> [DNSPair] {
        var out: [DNSPair] = []
        for server in known + unknown {
            for resolver in resolvers {
                out.append(DNSPair(server: server, host: resolver.host, port: resolver.port))
            }
        }
        return out
    }

    // Asks one server of one resolver. The relay is opened when it is not
    // open yet.
    //
    // The deadline is the moment the whole question has to be over. It is
    // passed in, because one question is asked of many servers at the same
    // time and the last of them must not answer after the question is gone.
    private static func ask(query: Data,
                            through endpoint: Socks5RelayEndpoint,
                            resolver: (host: String, port: UInt16),
                            deadline: Date) -> (answer: Data?, serverIsGone: Bool) {
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        if let until = pausedUntil[endpoint], until > now {
            lock.unlock()
            // the server is already left alone: it is not left alone for
            // longer because of this
            return (nil, false)
        }
        lock.unlock()

        // the relay could not be opened: the server is not there
        guard let relay = relay(for: endpoint) else { return (nil, true) }
        // What is left of the time is what the answer is waited for: a
        // question that is already too old is not waited for again.
        let left = deadline.timeIntervalSinceNow
        guard left > 0.05 else { return (nil, false) }
        return relay.exchange(query: query,
                              destination: resolver.host,
                              port: resolver.port,
                              timeout: min(RemoteDNS.answerWait, left))
    }

    // Asks the same question again, over tcp.
    //
    // This is the fallback of the road over udp, and it is the only place
    // where the road over tcp is asked: it is asked when the window of the
    // udp road is over and nothing came back.
    //
    // The question goes through the server that answered last, and every
    // resolver is asked at the same time: the answer that comes first is the
    // answer. A question over tcp is a tunnel of its own, and it is closed
    // again as soon as the answer is there.
    //
    // The servers are asked one after the other. The road over tcp is the
    // last one: the udp road is asked first, and this one is there for the
    // names that the udp road does not answer. A server that is not there
    // must not eat the name - the question goes to the next server, and the
    // one that is not there is left alone for a while, so that the next name
    // does not pay a timeout for it again.
    //
    // The answer goes into the same box as the answers of the udp road, so
    // that the road which answers first is the one that wins - whichever of
    // the two it is. The window of the udp road is over by now, so there is
    // nothing of the udp road in the air to beat it.
    //
    // The times of this road are written down as well: how long each pair was
    // in the air and whether it answered, and how long the name waited for
    // the answer that came here. Before, the road over udp said those things
    // and this one said nothing - so the names that the udp road gave up on
    // were the ones with no time written down at all, and there was no way to
    // tell from the product whether this road answers or not.
    private static func askOverTCP(query: Data,
                                   name: String,
                                   resolvers: [(host: String, port: UInt16)],
                                   endpoints: [Socks5RelayEndpoint],
                                   box: AnswerBox,
                                   started: Date,
                                   deadline: Date) {
        let left = deadline.timeIntervalSinceNow
        // there has to be time for a tunnel to be opened and for an answer to
        // come back
        guard left > 0.2, !resolvers.isEmpty else { return }
        // The road is started as the fallback of the udp road.
        //
        // The count is what says how many names the udp road gave up on: the
        // number of the questions of the road over tcp is not that number,
        // because one fallback asks every resolver of every server.
        DNSTCPBook.shared.noteFallback()
        let (known, unknown) = order(endpoints)
        for server in known + unknown {
            // the answer is there: there is nothing left to ask
            if box.value != nil { return }
            if Date() >= deadline { return }
            // the server is left alone for a moment: it is not asked
            if RemoteDNS.isPaused(server) { continue }
            ProviderDiagnostics.note("DNS remote: asking \(name) over tcp through \(server.safeLabel)",
                                     level: .debug,
                                     about: name,
                                     atMostEvery: RemoteDNS.sayInterval, key: "asktcp:\(name)")
            // what happened to this server: a server that cannot be reached
            // is not there, and the next name has to know it
            let outcome = ServerOutcome()
            let client = Socks5DNSOverTCP(endpoint: server) {
                outcome.markGone()
                // a server that is not there is a way out of the wait below:
                // the pause of it is taken up as soon as the wait wakes
                box.signal.signal()
            }
            let group = DispatchGroup()
            let leftForThisServer = deadline.timeIntervalSinceNow
            for resolver in resolvers {
                group.enter()
                // The queue of the relay has a width, and the question that
                // does not fit in it is not asked at all.
                guard let queuedAt = DNSQueueGate.relay.enter() else {
                    group.leave()
                    ProviderDiagnostics.note("DNS remote: the queue of the relay is full: \(name) was not asked of \(server.safeLabel)",
                                             level: .warning,
                                             about: name,
                                             atMostEvery: RemoteDNS.sayInterval, key: "full:\(name)")
                    continue
                }
                queue.async {
                    DNSQueueGate.relay.start(at: queuedAt)
                    defer { DNSQueueGate.relay.leave() }
                    defer { group.leave() }
                    // The pair of this road: one relay and one resolver, the
                    // same kind of pair as the road over udp has.
                    //
                    // The label says which road it is, because the same pair
                    // is on both roads: the road over udp asks every resolver
                    // of the policy, and the road over tcp asks the ones that
                    // are not answered from here.
                    let pair = DNSPair(server: server, host: resolver.host, port: resolver.port)
                    let label = "\(pair.safeLabel) over tcp"
                    // The time this pair was in the air.
                    //
                    // It is the time of the whole road of this pair: the
                    // tunnel is opened here, and the question goes through it.
                    // The road over udp has its tunnel open already, so its
                    // numbers are shorter - **the two roads are not the same
                    // thing and their numbers must not be read as one**.
                    let askedAt = Date()
                    let answer = client.ask(query: query,
                                            destination: resolver.host,
                                            port: resolver.port,
                                            timeout: min(RemoteDNS.tcpBudget, leftForThisServer))
                    let pairSeconds = Date().timeIntervalSince(askedAt)
                    let pairMs = pairSeconds * 1000
                    let pairMilliseconds = Int(pairMs.rounded())
                    let pairAnswered = answer != nil
                    // The time of the pair is written down before the answer is
                    // put in the box: the thread that waits for the answer is
                    // woken by that, and it may read the book before this
                    // thread has written the rest of it.
                    DNSAnswerTimes.shared.notePair(pair: label,
                                                   milliseconds: pairMilliseconds,
                                                   answered: pairAnswered)
                    // The line of the pair: how long it was in the air, and
                    // whether it answered.
                    ProviderDiagnostics.note("DNS remote: \(name) through \(label) \(RemoteDNS.pairOutcome(milliseconds: pairMilliseconds, answered: pairAnswered))",
                                             level: .debug,
                                             about: name)
                    guard let answer else { return }
                    let won = box.setFirst(answer, from: server, road: .tcp)
                    if won {
                        // The line of the name: how long the program waited
                        // for it, and which pair answered it.
                        //
                        // The wait is counted from the moment the budget of the
                        // name began, so it holds the road over udp as well:
                        // the name waited for that road before this one was
                        // asked. It is the same number the road over udp would
                        // have written, had that road answered.
                        let nameSeconds = Date().timeIntervalSince(started)
                        let nameMs = nameSeconds * 1000
                        let nameMilliseconds = Int(nameMs.rounded())
                        DNSAnswerTimes.shared.noteNameWait(milliseconds: nameMilliseconds)
                        ProviderDiagnostics.note("DNS remote: \(name) was answered in \(nameMilliseconds) ms through \(label)",
                                                 level: .debug,
                                                 about: name)
                    }
                }
            }
            // The answer is waited for, but the wait ends as soon as there is one:
            // the udp road may have answered in the meantime, and that answer is
            // as good as this one
            // The end of the tasks of this server wakes the wait as well, and
            // a server that is not there wakes it through box.signal in the
            // failure closure. The wait sleeps to the deadline and wakes on a
            // signal, instead of waking every twenty milliseconds to look.
            //
            // The old poll this replaces was written like this:
            // while group.wait(timeout: .now() + 0.02) == .timedOut {
            group.notify(queue: .global()) { box.signal.signal() }
            while group.wait(timeout: .now()) != .success {
                // The server is not there: it is left alone for a while, and
                // the question goes to the next server.
                //
                // It is said before the two ways out of this loop, and not
                // after it. The two ways out return from the whole function,
                // and the note of the server that is not there was after them
                // - so a server that was not there was not left alone when the
                // answer came in the meantime or when the deadline was
                // reached. The next name asked it again and waited for it
                // again.
                //
                // It was found by reading the sources on the fifth of December
                // 2026.
                if outcome.isGone { RemoteDNS.pause(server) }
                if box.value != nil { return }
                if Date() >= deadline { return }
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { return }
                _ = box.signal.wait(timeout: .now() + remaining)
            }
            // the server is not there: it is left alone for a while, and the
            // question goes to the next server
            if outcome.isGone { RemoteDNS.pause(server) }
        }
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
            pausedUntil[endpoint] = now + pauseFor(endpoint: endpoint)
            lock.unlock()
            return nil
        }
        lock.lock()
        // The relay was opened, so the server is there: it is remembered, and
        // it is asked before the ones that were never reached.
        reachable.insert(endpoint)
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
        relays[endpoint] = fresh
        lock.unlock()
        return fresh
    }

    // A server that did not answer is not asked again for a while.
    //
    // The first wait is short, and it grows with every failure.
    //
    // A server that is not there yet is the normal case right after the tunnel
    // comes up: the proxy server of the profile is often still starting, and
    // the relay cannot be opened. With one flat wait of thirty seconds, that
    // single failure costs every name of the machine half a minute of
    // resolution: the names are answered by the resolver of the network, which
    // does not know them, and the browser says that the sites do not exist.
    // That is the difference between "the site is down" and "the app gave up
    // on the site for half a minute", and it is why the wait starts small.
    private static func pauseFor(endpoint: Socks5RelayEndpoint) -> TimeInterval {
        let count = (failures[endpoint] ?? 0) + 1
        failures[endpoint] = count
        switch count {
        case 1: return 3
        case 2: return 10
        default: return RemoteDNS.pause
        }
    }

    // A server that did not answer is not asked again for a while, so that it
    // does not add a timeout to every name.
    //
    // The server that got the question and had no answer for it is not left
    // alone: it is there, it simply does not know the name. Such a name is
    // the usual answer for the names of a local network, and it must not cost
    // the servers that do answer a timeout of their own.
    private static func pause(_ endpoint: Socks5RelayEndpoint) {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        // a server that is already left alone is not left alone for longer:
        // the round that failed to reach it asks about it again and again,
        // and every one of those asks would push the moment back
        if let until = pausedUntil[endpoint], until > now { return }
        pausedUntil[endpoint] = now + pauseFor(endpoint: endpoint)
        relays[endpoint]?.close()
        relays[endpoint] = nil
        // The server is not known to be there any more. The list of the
        // servers that were reached is a list of the ones that are there, and
        // a server that is gone must not be asked before the ones that are
        // there - it is asked again when the wait is over.
        reachable.remove(endpoint)
    }

    // A server that answered is there, and the next failure is a new one: the
    // count of the failures is forgotten and the wait is over.
    private static func forgive(_ endpoint: Socks5RelayEndpoint) {
        lock.lock()
        pausedUntil[endpoint] = nil
        failures[endpoint] = nil
        // the server answered: it is there
        reachable.insert(endpoint)
        lock.unlock()
    }

    // Is this server left alone for a moment?
    private static func isPaused(_ endpoint: Socks5RelayEndpoint) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        guard let until = pausedUntil[endpoint] else { return false }
        return until > now
    }

    // Forgets everything. It is called when the tunnel stops.
    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        for relay in relays.values { relay.close() }
        relays.removeAll()
        pausedUntil.removeAll()
        failures.removeAll()
        reachable.removeAll()
        preferred = nil
    }
}
