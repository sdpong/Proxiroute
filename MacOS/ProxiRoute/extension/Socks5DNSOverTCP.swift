import Foundation

// The book of the questions that went over tcp.
//
// The tcp road had no count of its own.
//
// In the log of the machine of the twenty fourth of November 2026 there were
// 1748 questions that went over tcp, one line about a server that did not
// answer the request for a tunnel, and not one line that said the road had
// answered. Nothing could say whether the road was working, nothing could
// say which of the two roads had answered a name, and nothing could say why
// the questions that did not answer did not answer.
//
// The book says it now: every pair of a server and a resolver is counted on
// its own, with the reasons of the misses, and the names are counted by the
// road that answered them.
final class DNSTCPBook {
    static let shared = DNSTCPBook()

    // What one pair of a server and a resolver did.
    struct Pair {
        var asked = 0
        var answered = 0
        // why the misses did not answer
        var reasons: [String: Int] = [:]
        // how long the answers took
        var times: [Double] = []
    }

    private let lock = NSLock()
    // every pair of a server and a resolver
    private var pairs: [String: Pair] = [:]
    // the pairs that failed and when they failed
    //
    // This is the thing the road over udp has and the road over tcp did not
    // have. It was found by reading the sources on the fifth of December 2026:
    // the udp road keeps a list of the servers that did not answer
    // (pausedUntil), and the road over tcp reads that very list - but the
    // road over tcp only ever wrote to it when the connection could not be
    // opened at all. The answer that did not come in time, which is the way
    // this road misses most often, said nothing to anybody.
    //
    // What it cost was measured on the twentieth of November 2026 and written
    // down in the report of the round 68: the same dead proxy was asked over
    // tcp seven hundred and twelve times in sixty one milliseconds, while the
    // udp road knocked on it four times and remembered. The udp road was asked
    // the same question and it learned from it; the tcp road asked the same
    // question seven hundred times and learned nothing, because it had nowhere
    // to put what it learned.
    //
    // That number is what the report of the round 68 measured on that day. It
    // was not measured again on this machine, and the round 109 did not
    // reproduce it: the round 109 changed the code and did not run the load of
    // the round 68.
    //
    // So the memory is here now, and it is a memory of the pair and not of
    // the name: a pair that failed is asked again after a while, and a pair
    // that answers is asked right away.
    private var failedAt: [String: TimeInterval] = [:]
    // how many times in a row a pair failed
    //
    // It is a row of its own and not the difference between the questions and
    // the answers: that difference is the number of the failures since the
    // pair was first asked, and it does not go back to zero when the pair
    // answers.
    private var failuresInARow: [String: Int] = [:]
    // How many pairs are remembered at the same time.
    //
    // The memory is a memory and not a store: a pair that is left alone is
    // asked again after its wait, and a pair that is not asked any more does
    // not have to be remembered. Without a limit the memory would grow with
    // every name that ever failed, and the names of a machine are many.
    //
    // The oldest pair is dropped when the list is full: the pair that has
    // been failing the longest is the one that has been left alone the
    // longest, and its wait has grown the most.
    //
    // It is a limit on the memory and not on one of its two rows: the two
    // rows have the same keys at all times, and the pair that is dropped
    // goes out of both of them.
    private static let memoryLimit = 64
    // How long a pair that failed is left alone.
    //
    // It is not for ever: a proxy that comes back has to be asked again, and
    // a pair that is left alone for ever is a pair that is never used again.
    // The wait grows with the number of failures in a row, the same way the
    // wait of the udp road grows, so that a dead proxy is asked less and less
    // and a proxy that comes back is asked sooner.
    private static let firstWait: TimeInterval = 3
    private static let secondWait: TimeInterval = 10
    private static let lastWait: TimeInterval = 30
    // the names that the udp road of the relay answered
    private var namesByUDP = 0
    // the names that the tcp road answered
    private var namesByTCP = 0
    // how many times the road was started as the fallback of the udp road
    //
    // This is not the number of the questions of the road: one fallback asks
    // every resolver of every server, so the number of the questions is
    // several times this one. This is the number of the names that the udp
    // road gave up on.
    private var fallbacks = 0
    // how many of the last answers are kept
    private let limit = 200

    private init() {}

    // One question that went over tcp.
    //
    // The reason is nil when the answer came; when it is nil the answer did
    // not come and the reason says why.
    //
    // TheServerIsNotThere says that the server itself is the thing that did
    // not work: the connection could not be opened, the greeting was not
    // answered, the request for the tunnel was not answered. Those are the
    // failures of a server, and a server that fails like that is not asked
    // again for a while.
    //
    // The other failures are the failures of a name: the tunnel was opened
    // and the resolver did not answer in time, or the answer was cut in
    // half, or the answer was about another question. The server is there
    // for those, and the next name may well be answered by it. The road over
    // udp makes the same difference: a server that could not be reached is
    // left alone, and a server that got the question and had no answer for
    // it is asked again.
    //
    // Before the round 109 every failure was the same, and every one of them
    // left the pair alone.
    func note(pair: String, answered: Bool, reason: String?, ms: Double,
              theServerIsNotThere: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        var entry = pairs[pair] ?? Pair()
        entry.asked += 1
        if answered {
            entry.answered += 1
            entry.times.append(ms)
            if entry.times.count > limit { entry.times.removeFirst() }
            // The pair answered: it is not left alone, and the next failure of
            // it is a new one.
            //
            // The row of the failures in a row starts over here. It is a row
            // of its own and not the difference between the questions and the
            // answers: that difference is the number of the failures since
            // the pair was first asked, and it does not go back to zero when
            // the pair answers. It was found by the test of the round 109:
            // the wait of a pair that had failed and answered was the wait of
            // the second failure, because the difference was still one.
            //
            // Both rows go out here, and not only one of them. A pair that is
            // not left alone is in neither of them, and a pair that is left
            // alone is in both of them. The two rows have the same keys at
            // all times, and that is what keeps the memory bounded: the row
            // of the failures in a row was written as a zero for every pair
            // that answered, and a zero is still a row - so a pair that never
            // failed at all got a row of its own, and the memory grew with
            // every name of the machine while the limit did not see it.
            failedAt.removeValue(forKey: pair)
            failuresInARow.removeValue(forKey: pair)
        } else if let reason {
            entry.reasons[reason] = (entry.reasons[reason] ?? 0) + 1
            // The pair failed. Only the failure of the server itself leaves
            // the pair alone: the failure of a name does not, because the
            // server is there and the next name may well be answered by it.
            if theServerIsNotThere {
                // The pair is left alone for a while, and the row of the
                // failures in a row grows.
                //
                // The clock is the clock of the machine that has been up, and
                // not the clock of the wall: the wall can be moved by hand and
                // by the system that keeps the time, and a wait that is
                // measured with it can be made longer or shorter from the
                // outside. The road over udp uses this clock for the same
                // thing.
                failedAt[pair] = ProcessInfo.processInfo.systemUptime
                failuresInARow[pair] = (failuresInARow[pair] ?? 0) + 1
                // The memory has a limit: the pair that has been failing the
                // longest is the one that is dropped when the list is full.
                if failedAt.count > DNSTCPBook.memoryLimit,
                   let oldest = failedAt.min(by: { $0.value < $1.value })?.key {
                    failedAt.removeValue(forKey: oldest)
                    failuresInARow.removeValue(forKey: oldest)
                }
            }
        }
        pairs[pair] = entry
    }

    // Is this pair left alone for a moment?
    //
    // The wait is not the same for every pair: it grows with the number of
    // failures in a row, the same way the wait of the udp road grows.
    func isLeftAlone(pair: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let failed = failedAt[pair] else { return false }
        let count = failuresInARow[pair] ?? 1
        let wait: TimeInterval
        switch count {
        case ...1: wait = DNSTCPBook.firstWait
        case 2: wait = DNSTCPBook.secondWait
        default: wait = DNSTCPBook.lastWait
        }
        return now - failed < wait
    }

    // How many pairs are in the memory of the failures.
    //
    // It is the size of the memory and not the size of the book: the book
    // keeps what every pair did and that grows with the names of the
    // machine. The memory is the part that says "this pair is left alone",
    // and that part has a limit.
    //
    // The two numbers are the two rows of the memory, and they are the same
    // number: a pair that is left alone is in both rows and a pair that is
    // not left alone is in neither of them. The test of the round 109 asks
    // for both of them, because a limit that is only on one of the two rows
    // is not a limit on the memory.
    func sizeOfTheMemory() -> (leftAlone: Int, failures: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (failedAt.count, failuresInARow.count)
    }

    // A name that the other side of the world answered, and the road it came
    // from.
    func noteName(overTCP: Bool) {
        lock.lock()
        if overTCP { namesByTCP += 1 } else { namesByUDP += 1 }
        lock.unlock()
    }

    // The road is started as the fallback of the udp road.
    //
    // The count says how many names the udp road gave up on.
    func noteFallback() {
        lock.lock()
        fallbacks += 1
        lock.unlock()
    }

    // The book is emptied. The tests need a book that is empty.
    func reset() {
        lock.lock()
        pairs.removeAll()
        failedAt.removeAll()
        failuresInARow.removeAll()
        namesByUDP = 0
        namesByTCP = 0
        fallbacks = 0
        lock.unlock()
    }

    // The middle of the times.
    //
    // The road over tcp is not a fast road: measured on this machine on the
    // twenty fourth of November 2026 it answers in two hundred to nine hundred
    // milliseconds, and the middle of it is what says how much of it the
    // budget of the extension cuts off.
    private func middle(of times: [Double]) -> Int {
        guard !times.isEmpty else { return 0 }
        let sorted = times.sorted()
        return Int(sorted[sorted.count / 2].rounded())
    }

    // What the road did.
    //
    // The pairs that missed the most come first: they are the ones that are
    // worth looking at.
    //
    // The count of the times the road was started comes first, so that it is
    // there even when the road was never asked anything: "the road was not
    // needed" is a thing that has to be said out loud too.
    //
    // The names are said in the same way: they are said even when there is no
    // question yet, because a book that has nothing in it is not a book that
    // says nothing. Before, the count of the names was behind the guard and
    // was swallowed by "no question yet" - the same thing that happened to
    // the count of the times the road was started, and it is fixed in the
    // same way.
    //
    // The names that are counted are the names the program really got: the
    // one that hands the answer to the program is the one that counts it,
    // and not the extension that made the answer. An answer that comes after
    // the three seconds of the provider are over is an answer the program
    // never got.
    func summary() -> String {
        lock.lock()
        defer { lock.unlock() }
        var out = "the road was started \(fallbacks) time(s) as the fallback of the udp road"
        let names = ", the names the program really got: \(namesByUDP) by the udp road, \(namesByTCP) by the tcp road"
        guard !pairs.isEmpty else { return out + names + ", no question yet" }
        var asked = 0
        var answered = 0
        for entry in pairs.values {
            asked += entry.asked
            answered += entry.answered
        }
        out += ", \(asked) question(s), \(answered) answered, \(asked - answered) not answered"
        out += names
        let rows = pairs.sorted { lhs, rhs in
            let left = lhs.value.asked - lhs.value.answered
            let right = rhs.value.asked - rhs.value.answered
            if left != right { return left > right }
            return lhs.key < rhs.key
        }
        let pieces = rows.prefix(8).map { key, entry in
            var piece = "\(key) \(entry.asked) asked, \(entry.answered) answered"
            if entry.answered > 0 {
                piece += ", \(middle(of: entry.times)) ms in the middle"
            }
            if entry.asked > entry.answered {
                let why = entry.reasons.sorted { $0.key < $1.key }
                    .map { "\($0.key) x\($0.value)" }.joined(separator: ", ")
                piece += ", \(entry.asked - entry.answered) not answered" + (why.isEmpty ? "" : " (\(why))")
            }
            return piece
        }
        out += "; the pairs: " + pieces.joined(separator: "; ")
        return out
    }
}

// A dns question that is asked through the proxy over tcp.
//
// The udp road of a proxy loses packets.
//
// Measured on this machine on the 17th of November 2026, with the very same
// question asked over the very same relay, one question at a time:
//
//   8.8.8.8     17 of 30 answered   56.7%
//   1.1.1.1     18 of 30 answered   60.0%
//   223.5.5.5   26 of 30 answered   86.7%
//   9.9.9.9     27 of 30 answered   90.0%
//
// The same questions over tcp through the same relay:
//
//   8.8.8.8     30 of 30 answered  100%
//   1.1.1.1     30 of 30 answered  100%
//   9.9.9.9     30 of 30 answered  100%
//
// (223.5.5.5 does not answer dns over tcp on that road at all. A resolver that
// does not answer is a resolver that is asked again over udp.)
//
// The udp road stays the fast one - it answers in fifty milliseconds most of
// the time, the tcp road needs five hundred - so it is the road that is asked
// first. This one is the road that is taken when the udp one says nothing:
// the same question is asked again, and this time over a tunnel of its own.
//
// The question travels as a dns message with its two byte length in front,
// which is what dns over tcp is.
final class Socks5DNSOverTCP {
    private let endpoint: Socks5RelayEndpoint
    // what to do when the server is not there at all
    //
    // A question that goes to a server that cannot be reached says one thing
    // about the server and nothing about the name. The caller has to know it:
    // otherwise the next name asks the same server again and waits for it
    // again, and the names that a server that is there could answer never get
    // asked.
    private let onTheServerIsNotThere: (() -> Void)?

    init(endpoint: Socks5RelayEndpoint, onTheServerIsNotThere: (() -> Void)? = nil) {
        self.endpoint = endpoint
        self.onTheServerIsNotThere = onTheServerIsNotThere
    }

    // Asks one resolver one question and waits for the answer.
    //
    // nil when there was no answer: the resolver does not know the name, the
    // server refused the tunnel, or the answer did not come in time.
    //
    // Every way of not answering is written down and counted, so that the
    // road says what it did. Before, the two ways that happen most - the
    // question could not be written, and the answer did not come in time -
    // said nothing at all.
    //
    // The connection is opened for this one question and closed again: a dns
    // question over tcp is a connection of its own, and there is nothing that
    // could be kept for the next question.
    func ask(query: Data, destination: String, port: UInt16, timeout: TimeInterval) -> Data? {
        // The run of the provider this question is asked in.
        let session = DNSRoadClock.shared.sessionToken()
        let pair = "\(endpoint.safeLabel) -> \(destination):\(port)"
        let started = Date()
        // The pair is left alone for a moment: it failed a moment ago, and
        // asking it again now would cost the whole timeout again and learn
        // nothing.
        //
        // This is the thing the road over udp has had since the beginning and
        // this road did not have: the udp road remembers that a server that
        // did not answer is not asked again for a while. The tcp road counted
        // the failures and forgot them, so it asked the same dead proxy once
        // for every name - seven hundred and twelve times in sixty one
        // milliseconds, measured on the twentieth of November 2026.
        guard !DNSTCPBook.shared.isLeftAlone(pair: pair) else {
            return nil
        }
        guard let control = Socks5UDPRelay.openTCP(host: endpoint.host,
                                                   port: endpoint.port,
                                                   timeout: timeout) else {
            // The line is not written every time: a server that is not there
            // is asked again by every name until it is left alone, and a line
            // for every one of them fills the log with the same sentence.
            ProviderDiagnostics.note("Socks5 tcp dns: cannot open a connection to \(endpoint.safeLabel)",
                                     level: .warning,
                                     atMostEvery: 30, key: "tcpgone:\(endpoint.safeLabel)")
            // the server is not there: the caller has to know it
            onTheServerIsNotThere?()
            return fail(pair, "the connection could not be opened", theServerIsNotThere: true)
        }
        defer { Darwin.close(control.socket) }
        let socket = control.socket
        let deadline = Socks5UDPRelay.deadline(in: timeout)

        // the greeting: the methods this client is able to do
        let wantsPassword = !endpoint.username.isEmpty
        var greeting: [UInt8] = wantsPassword ? [0x05, 0x02, 0x00, 0x02] : [0x05, 0x01, 0x00]
        guard Socks5UDPRelay.writeAll(socket, bytes: &greeting) else {
            return fail(pair, "the greeting could not be written")
        }
        guard let methodReply = Socks5UDPRelay.readExactly(socket, count: 2, deadline: deadline),
              methodReply.count == 2, methodReply[0] == 0x05 else {
            ProviderDiagnostics.note("Socks5 tcp dns: \(endpoint.safeLabel) did not answer the greeting",
                                     level: .warning,
                                     atMostEvery: 30, key: "tcpgreet:\(endpoint.safeLabel)")
            return fail(pair, "the greeting was not answered", theServerIsNotThere: true)
        }
        let method = methodReply[1]
        if method == 0xFF {
            // the server does not accept any method this client knows
            ProviderDiagnostics.note("Socks5 tcp dns: \(endpoint.safeLabel) accepts no method this client knows",
                                     level: .warning,
                                     atMostEvery: 30, key: "tcpmethod:\(endpoint.safeLabel)")
            return fail(pair, "the server accepts no method this client knows", theServerIsNotThere: true)
        }
        if method == 0x02 {
            // the name and the password (RFC 1929)
            var auth: [UInt8] = [0x01]
            auth.append(UInt8(min(endpoint.username.utf8.count, 255)))
            auth.append(contentsOf: Array(endpoint.username.utf8.prefix(255)))
            auth.append(UInt8(min(endpoint.password.utf8.count, 255)))
            auth.append(contentsOf: Array(endpoint.password.utf8.prefix(255)))
            guard Socks5UDPRelay.writeAll(socket, bytes: &auth) else {
                return fail(pair, "the name and the password could not be written")
            }
            guard let authReply = Socks5UDPRelay.readExactly(socket, count: 2, deadline: deadline),
                  authReply.count == 2, authReply[1] == 0x00 else {
                ProviderDiagnostics.note("Socks5 tcp dns: \(endpoint.safeLabel) refused the name and the password",
                                         level: .warning,
                                         atMostEvery: 30, key: "tcppass:\(endpoint.safeLabel)")
                return fail(pair, "the name and the password were refused", theServerIsNotThere: true)
            }
        }

        // the request: connect to the resolver
        guard var request = Socks5DNSOverTCP.connectRequest(destination: destination, port: port) else {
            ProviderDiagnostics.note("Socks5 tcp dns: cannot ask \(destination):\(port)",
                                     level: .warning,
                                     atMostEvery: 30, key: "tcpask:\(endpoint.safeLabel):\(destination)")
            return fail(pair, "the question could not be asked")
        }
        guard Socks5UDPRelay.writeAll(socket, bytes: &request) else {
            return fail(pair, "the request for the tunnel could not be written")
        }
        guard let head = Socks5UDPRelay.readExactly(socket, count: 4, deadline: deadline),
              head.count == 4, head[0] == 0x05 else {
            ProviderDiagnostics.note("Socks5 tcp dns: \(endpoint.safeLabel) did not answer the request for a tunnel",
                                     level: .warning,
                                     atMostEvery: 30, key: "tcpreq:\(endpoint.safeLabel)")
            return fail(pair, "the request for the tunnel was not answered", theServerIsNotThere: true)
        }
        guard head[1] == 0x00 else {
            // the server refused the tunnel
            //
            // A server that does not let a tunnel go to the port of a resolver
            // is not rare: the port 53 is one of the ports a proxy is asked to
            // keep shut. The udp road is still there, and the question is
            // asked there.
            ProviderDiagnostics.note("Socks5 tcp dns: \(endpoint.safeLabel) refused the tunnel to \(destination):\(port) with \(head[1])",
                                     level: .warning,
                                     atMostEvery: 30, key: "tcprefuse:\(endpoint.safeLabel):\(destination)")
            return fail(pair, "the server refused the tunnel")
        }
        // the address that comes with the answer is of no use here, but it has
        // to be read all the same, or the message of the resolver would be
        // read as the answer
        switch head[3] {
        case 0x01:
            guard Socks5UDPRelay.readExactly(socket, count: 6, deadline: deadline) != nil else {
                return fail(pair, "the address of the tunnel could not be read")
            }
        case 0x03:
            guard let lengthByte = Socks5UDPRelay.readExactly(socket, count: 1, deadline: deadline),
                  lengthByte.count == 1,
                  Socks5UDPRelay.readExactly(socket, count: Int(lengthByte[0]) + 2, deadline: deadline) != nil else {
                return fail(pair, "the address of the tunnel could not be read")
            }
        case 0x04:
            guard Socks5UDPRelay.readExactly(socket, count: 18, deadline: deadline) != nil else {
                return fail(pair, "the address of the tunnel could not be read")
            }
        default:
            return fail(pair, "the address of the tunnel is of a kind that is not known")
        }

        // the question, with its two byte length in front
        var message: [UInt8] = [UInt8((query.count >> 8) & 0xFF), UInt8(query.count & 0xFF)]
        message.append(contentsOf: query)
        guard Socks5UDPRelay.writeAll(socket, bytes: &message) else {
            return fail(pair, "the question could not be written")
        }

        // the answer
        guard let lengthBytes = Socks5UDPRelay.readExactly(socket, count: 2, deadline: deadline),
              lengthBytes.count == 2 else {
            // The answer did not come in time.
            //
            // This is the way the tcp road misses most often, and it said
            // nothing at all: the question went out, the resolver did not
            // answer, and the log had no line about it.
            return fail(pair, "the answer did not come in time")
        }
        let length = (Int(lengthBytes[0]) << 8) | Int(lengthBytes[1])
        guard length > 0,
              let answer = Socks5UDPRelay.readExactly(socket, count: length, deadline: deadline),
              answer.count == length else {
            return fail(pair, "the answer was cut in half")
        }
        // the answer has to be about the question that was asked: the id of a
        // dns message is what says so, and an answer with another id belongs
        // to another question
        // The answer is written down before it is used.
        //
        // The two bytes that are compared here are the number of the message
        // and nothing else, so the message is checked properly as well: the
        // flags of it and the question that is in it have to be the question
        // that was asked. A message that cannot be checked is written down
        // as one that cannot be checked - not as the absence of an answer.
        let verified = DNSRoadClock.isTheAnswer(of: query, answer)
        guard query.count >= 2, answer.count >= 2,
              answer[0] == query[0], answer[1] == query[1] else {
            DNSRoadClock.shared.noteAnswer(road: .remote, verified: false,
                                           why: "another-question", token: session)
            ProviderDiagnostics.note("Socks5 tcp dns: the answer of \(destination):\(port) is about another question",
                                     level: .warning,
                                     atMostEvery: 30, key: "tcpwrong:\(endpoint.safeLabel):\(destination)")
            return fail(pair, "the answer was about another question")
        }
        DNSRoadClock.shared.noteAnswer(road: .remote, verified: verified,
                                       why: verified ? "" : "id-mismatch",
                                       token: session)
        DNSTCPBook.shared.note(pair: pair, answered: true, reason: nil,
                               ms: Date().timeIntervalSince(started) * 1000)
        return answer
    }

    // The road did not answer, and the reason is written down.
    //
    // The reason is counted for the pair of the server and the resolver, so
    // that the road says which of its pairs is the one that is quiet.
    //
    // TheServerIsNotThere says that the server is the thing that did not
    // work: those failures leave the pair alone for a while, and the
    // failures of a name do not.
    private func fail(_ pair: String, _ reason: String,
                      theServerIsNotThere: Bool = false) -> Data? {
        DNSTCPBook.shared.note(pair: pair, answered: false, reason: reason, ms: 0,
                               theServerIsNotThere: theServerIsNotThere)
        return nil
    }

    // The request that opens a tunnel to a place.
    //
    // The address of a resolver is a number, so the request carries it as a
    // number. A name is carried as a name as well, for the case that a
    // resolver is configured by name.
    private static func connectRequest(destination: String, port: UInt16) -> [UInt8]? {
        var request: [UInt8] = [0x05, 0x01, 0x00]
        var v4 = in_addr()
        if inet_pton(AF_INET, destination, &v4) == 1 {
            request.append(0x01)
            withUnsafeBytes(of: &v4) { request.append(contentsOf: $0) }
        } else {
            var v6 = in6_addr()
            if inet_pton(AF_INET6, destination, &v6) == 1 {
                request.append(0x04)
                withUnsafeBytes(of: &v6) { request.append(contentsOf: $0) }
            } else {
                let name = Array(destination.utf8)
                guard !name.isEmpty, name.count <= 255 else { return nil }
                request.append(0x03)
                request.append(UInt8(name.count))
                request.append(contentsOf: name)
            }
        }
        request.append(UInt8((port >> 8) & 0xFF))
        request.append(UInt8(port & 0xFF))
        return request
    }
}
