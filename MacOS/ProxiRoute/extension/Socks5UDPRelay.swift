import Foundation
import Darwin

// A SOCKS5 server that can carry UDP, and the client that talks to it.
//
// It is here for one thing: to ask a resolver that is somewhere else.
//
// Many resolvers only answer for the names they know. A resolver inside China
// answers "no such name" for a name that a resolver outside can see, and the
// browser gives up before it ever opens a connection. The proxy server is
// abroad, so a resolver that is reached through it sees the name.
//
// The query travels as UDP over the proxy's own connection: the network of
// this Mac never sees the query, and never sees the answer.
//
// The datagram carries the address of the resolver as a number, never as a
// name. A SOCKS5 server is free to accept a name there, but the common ones
// do not - mihomo, for one, drops such a datagram - so the name is resolved
// before it is asked for.

// A SOCKS5 server that can carry UDP.
struct Socks5RelayEndpoint: Hashable {
    var host: String
    var port: UInt16
    var username: String
    var password: String
    // The id of the proxy in the profile of the app.
    //
    // It is empty when the endpoint did not come from the app: the list of
    // the relays of the dns proxy is built by the app and by the extension,
    // and the id is in it when the app built it.
    var id: String = ""

    // The address of the server.
    //
    // It is not for the log: the log of the machine must not hold the
    // address of a remote proxy.  It is the address the socket is opened
    // to, and it is the order the servers are asked in.
    var address: String { "\(host):\(port)" }

    // What the log says about it.
    //
    // The id of the proxy when the app gave one, and a short digest of the
    // address when it did not.
    var safeLabel: String { RelayIdentity.label(id: id, address: address) }
}

// The client of such a server.
//
// One relay is one open control connection and one open socket. The control
// connection has to stay open: the server drops the udp relay when it goes
// away.
final class Socks5UDPRelay {
    private let endpoint: Socks5RelayEndpoint
    private let lock = NSLock()
    // how many sockets may be in use at the same time
    private let maxSockets: Int
    // how many sockets are kept ready for the next question
    private let maxIdleSockets: Int

    private var controlSocket: Int32 = -1
    // The sockets that talk to the relay of the server.
    //
    // There is more than one on purpose. A question that is waited for must
    // not hold up the question that comes after it: a name that no resolver
    // answers keeps the wait busy for a second and more, and every other
    // name that is asked in that time would wait for it - the page of a web
    // site that asks for six names at once would then wait for the slowest
    // of them.
    //
    // The sockets are used one at a time and are given back afterwards, so
    // the number of them does not grow with the number of questions. The
    // server keeps a connection of its own for every address a datagram
    // comes from, so the number of them is kept down on purpose.
    private var udpSockets: [Int32] = []
    // how many sockets are kept ready for the next question
    private static let maxIdleSockets = 8
    // how many sockets may be in use at the same time
    //
    // One question per resolver per server: a name is asked of four
    // resolvers at the same time, and the page of a web site asks for six
    // names at once - so eight names at once are thirty-two questions at
    // the same time, on every relay that carries them.
    //
    // The number is what the demand is and not what is comfortable. A
    // question that cannot get a socket gets no answer at all, and a name
    // with no answer is a name the browser says does not exist - and the
    // answer of the resolver of this machine is written instead, which is
    // the leak the remote mode is there to prevent.
    //
    // The sockets are cheap - they are a few kilobytes each - and the price
    // of asking many questions at once is that the server keeps a session of
    // its own for every address a datagram comes from.
    private static let maxSockets = 64
    // how long a question may wait for a socket, at the most
    //
    // A question that waits for a socket is still asked, as long as there is
    // time left for it: the wait comes out of the budget of the question.
    private static let maxSocketWait: TimeInterval = 0.6
    // The smallest half of the wait that is worth asking the question again.
    //
    // A question that is asked again needs a moment of its own: the answer
    // comes back in about a fifth of a second, and a wait that is shorter
    // than that would only produce a second question that is lost as well.
    private static let minimumRetrySlice: TimeInterval = 0.15
    // How long the first wait for an answer lasts, at the most.
    //
    // The question is asked again when the first wait is over, and the loss of
    // a datagram behind the proxy is about one in nine. Half of the budget
    // used to be the first wait: a lost question then cost six hundred
    // milliseconds before the same question went out a second time, and the
    // names that were hit by a loss were the slow ones of the lot - the tail
    // of the times was seven hundred milliseconds long.
    //
    // The first wait is short on purpose now. A question that was lost is
    // asked again after three hundred milliseconds, and the second wait has
    // what is left of the budget - so the whole question still costs what it
    // cost, and the loss costs three hundred milliseconds instead of six
    // hundred. The second wait is long on purpose: the question that comes
    // back the second time is the question that was there all along, and
    // giving it the rest of the time makes it certain that it is read.
    private static let firstSlice: TimeInterval = 0.3
    // how large the buffer for one datagram of the relay is
    private static let readBufferSize = 4096
    // how many sockets are in use at this moment
    private var busySockets = 0
    // how many sockets were at work at the most
    //
    // The ceiling of the pool is a number that has to be chosen with the
    // demand in mind, and the demand is only known by measuring it. The
    // number is written down when a question goes out, so that the choice can
    // be made with the numbers of this machine and not with a guess.
    private var peakSockets = 0
    // Which relay the sockets belong to.
    //
    // A relay that is closed and opened again gets a new address of the
    // server, and a socket of the old one is of no use then. The number
    // tells the two apart.
    private var generation = 0
    // Whether the relay was closed.
    //
    // A socket that is in use when the relay is closed is closed when it is
    // given back. A socket that is closed while it is in use could be used by
    // something else by the time it is given back, and the question would go
    // to the wrong place.
    private var closed = false
    // the address the relay of the server listens on
    private var relayAddress = sockaddr_storage()
    private var relayLength: socklen_t = 0

    // The size of the pool can be given, so that the tests can look at a pool
    // that is too small on purpose - a pool that is too small is the thing
    // that has to be proved unable to lose a question any more.
    init(endpoint: Socks5RelayEndpoint,
         maxSockets: Int = Socks5UDPRelay.maxSockets,
         maxIdleSockets: Int = Socks5UDPRelay.maxIdleSockets) {
        self.endpoint = endpoint
        self.maxSockets = maxSockets
        self.maxIdleSockets = maxIdleSockets
    }

    deinit {
        close()
    }

    // Is the relay open?
    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        // The relay is open as long as the control connection is there. The
        // socket of a datagram is opened when it is needed, so it is not
        // part of the answer.
        return controlSocket >= 0 && !closed
    }

    // Opens the relay: a control connection that asks the server for its udp
    // relay, and the socket that talks to it.
    @discardableResult
    func open(timeout: TimeInterval = 2) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if controlSocket >= 0 && !closed { return true }
        closeLocked()

        guard let control = Socks5UDPRelay.openTCP(host: endpoint.host,
                                                   port: endpoint.port,
                                                   timeout: timeout) else {
            ProviderDiagnostics.note("Socks5 relay: cannot open a connection to \(endpoint.safeLabel)", level: .warning)
            return false
        }
        controlSocket = control.socket
        let peerHost = control.peerHost

        // the greeting: the methods this client is able to do
        let wantsPassword = !endpoint.username.isEmpty
        var greeting: [UInt8] = wantsPassword ? [0x05, 0x02, 0x00, 0x02] : [0x05, 0x01, 0x00]
        guard Socks5UDPRelay.writeAll(controlSocket, bytes: &greeting) else {
            closeLocked()
            return false
        }
        guard let methodReply = Socks5UDPRelay.readExactly(controlSocket, count: 2, deadline: Socks5UDPRelay.deadline(in: timeout)) else {
            ProviderDiagnostics.note("Socks5 relay: \(endpoint.safeLabel) did not answer the greeting", level: .warning)
            closeLocked()
            return false
        }
        let method = methodReply[methodReply.count - 1]
        if method == 0xFF {
            // the server does not accept any method this client knows
            closeLocked()
            return false
        }
        if method == 0x02 {
            // the name and the password (RFC 1929)
            var auth: [UInt8] = [0x01]
            auth.append(UInt8(min(endpoint.username.utf8.count, 255)))
            auth.append(contentsOf: Array(endpoint.username.utf8.prefix(255)))
            auth.append(UInt8(min(endpoint.password.utf8.count, 255)))
            auth.append(contentsOf: Array(endpoint.password.utf8.prefix(255)))
            guard Socks5UDPRelay.writeAll(controlSocket, bytes: &auth) else {
                closeLocked()
                return false
            }
            guard let authReply = Socks5UDPRelay.readExactly(controlSocket, count: 2, deadline: Socks5UDPRelay.deadline(in: timeout)),
                  authReply.count == 2, authReply[1] == 0x00 else {
                closeLocked()
                return false
            }
        }

        // the request: udp associate. the address is left empty, the server
        // answers with the address its relay listens on
        var request: [UInt8] = [0x05, 0x03, 0x00, 0x01, 0, 0, 0, 0, 0, 0]
        guard Socks5UDPRelay.writeAll(controlSocket, bytes: &request) else {
            closeLocked()
            return false
        }
        guard let head = Socks5UDPRelay.readExactly(controlSocket, count: 4, deadline: Socks5UDPRelay.deadline(in: timeout)),
              head.count == 4, head[0] == 0x05 else {
            ProviderDiagnostics.note("Socks5 relay: \(endpoint.safeLabel) did not answer the request for a udp relay", level: .warning)
            closeLocked()
            return false
        }
        guard head[1] == 0x00 else {
            // the server refused to give a udp relay
            ProviderDiagnostics.note("Socks5 relay: \(endpoint.safeLabel) refused the udp relay with \(head[1])", level: .warning)
            closeLocked()
            return false
        }

        var boundHost = ""
        var boundPort: UInt16 = 0
        switch head[3] {
        case 0x01:
            guard let data = Socks5UDPRelay.readExactly(controlSocket, count: 6, deadline: Socks5UDPRelay.deadline(in: timeout)),
                  data.count == 6 else { closeLocked(); return false }
            boundHost = Socks5UDPRelay.text(of: Data(data[0..<4]))
            boundPort = UInt16(data[4]) << 8 | UInt16(data[5])
        case 0x03:
            guard let lengthData = Socks5UDPRelay.readExactly(controlSocket, count: 1, deadline: Socks5UDPRelay.deadline(in: timeout)),
                  lengthData.count == 1 else { closeLocked(); return false }
            let length = Int(lengthData[0])
            guard let rest = Socks5UDPRelay.readExactly(controlSocket, count: length + 2, deadline: Socks5UDPRelay.deadline(in: timeout)),
                  rest.count == length + 2 else { closeLocked(); return false }
            boundHost = String(decoding: rest[0..<length], as: UTF8.self)
            boundPort = UInt16(rest[length]) << 8 | UInt16(rest[length + 1])
        case 0x04:
            guard let data = Socks5UDPRelay.readExactly(controlSocket, count: 18, deadline: Socks5UDPRelay.deadline(in: timeout)),
                  data.count == 18 else { closeLocked(); return false }
            boundHost = Socks5UDPRelay.text(of: Data(data[0..<16]))
            boundPort = UInt16(data[16]) << 8 | UInt16(data[17])
        default:
            closeLocked()
            return false
        }

        // a server that answers 0.0.0.0 means "the address you came from"
        if boundHost.isEmpty || boundHost == "0.0.0.0" || boundHost == "::" {
            boundHost = peerHost
        }
        guard boundPort != 0 else {
            closeLocked()
            return false
        }

        guard let target = Socks5UDPRelay.resolve(host: boundHost, port: boundPort),
              let udp = Socks5UDPRelay.openUDP(address: target.address, length: target.length) else {
            ProviderDiagnostics.note("Socks5 relay: cannot open the socket of the relay of \(endpoint.safeLabel) on the port \(boundPort)", level: .warning)
            closeLocked()
            return false
        }
        ProviderDiagnostics.note("Socks5 relay: \(endpoint.safeLabel) gave the relay on the port \(boundPort)", level: .notice)
        relayAddress = target.address
        relayLength = target.length
        udpSockets = [udp]
        generation += 1
        closed = false
        return true
    }

    // Asks the resolver and waits for the answer.
    //
    // The answer is the datagram of the relay without its header. The id of
    // the dns message has to be the one of the question, or the client will
    // not take it for its own.
    //
    // The answer is nil when there was none. The second value says whether
    // the server is known to be gone, and only that is a reason to leave the
    // server alone for a while.
    //
    // The three things that are told apart here are:
    //
    //   - the server got the question and had no answer for it: the server
    //     is there and does not know the name. That is the usual answer for
    //     the names of a local network, and it says nothing about the server.
    //   - the relay was closed while the question was waiting for a socket:
    //     that happens when the tunnel is stopped and started again, and it
    //     says nothing about the server either. A server that is put aside
    //     for it would be gone for a while for no reason at all.
    //   - the datagram did not go out: the relay is broken, and the server
    //     behind it is very likely not there.
    func exchange(query: Data, destination: String, port: UInt16, timeout: TimeInterval = 3) -> (answer: Data?, serverIsGone: Bool) {
        // The run of the provider this question is asked in: an answer of a
        // run that is over is not written down in the run that came after it.
        let session = DNSRoadClock.shared.sessionToken()
        // the address of the resolver has to be a number: the datagram carries
        // no name. a resolver that is written as a name is resolved here, which
        // is the one lookup that goes out to the network of this machine
        guard let target = Socks5UDPRelay.resolve(host: destination, port: port) else { return (nil, false) }
        guard let header = Socks5UDPRelay.udpHeader(destination: target.text, port: port) else { return (nil, false) }
        // A socket of its own for this question, taken from the ones that are
        // ready. The question is then asked without holding on to the relay,
        // so that a name nobody answers does not hold up the names that come
        // after it.
        //
        // The wait for a socket comes out of the budget of the question: half
        // of it at the most, so that the other half is there for the question
        // itself. A question that has to wait and is then asked late is worth
        // more than a question that is dropped before it goes out.
        let started = Date()
        let taken = takeSocket(timeout: min(timeout * 0.5, Socks5UDPRelay.maxSocketWait))
        // how long the wait for a socket was: it comes out of the budget of
        // the question, so it is worth knowing how much of it there is
        let socketWait = Date().timeIntervalSince(started)
        // from the datagram going out to the answer coming back
        var trip = 0.0
        // whether the question was answered at all
        var answered = false
        // whether the question was asked a second time
        var retried = false
        defer {
            DNSTunnelCosts.shared.note(socket: socketWait,
                                       trip: trip,
                                       total: Date().timeIntervalSince(started),
                                       answered: answered,
                                       retried: retried,
                                       pair: "\(endpoint.safeLabel) -> \(destination):\(port)")
        }
        let budget = timeout - Date().timeIntervalSince(started)
        let socket: Int32
        let number: Int
        switch taken {
        case .taken(let fd, let generation):
            socket = fd
            number = generation
        case .busy:
            // Every socket of the relay is at work and none of them came back
            // in time. The question did not go out at all - and the name is
            // answered by the resolver of this machine instead, which is the
            // leak the remote mode is there to prevent.
            //
            // It used to be said to nobody: the question was simply lost, and
            // the name looked like a name that does not exist.
            ProviderDiagnostics.note("Socks5 relay: every socket is at work, the question for \(destination):\(port) did not go out (\(socketsAtWork) sockets at work) through \(endpoint.safeLabel)",
                                     level: .warning,
                                     atMostEvery: 30, key: "busy:\(endpoint.safeLabel):\(destination)")
            DNSTunnelCosts.shared.noteWithoutSocket()
            return (nil, false)
        case .none:
            // The relay was closed while the question was waiting for a
            // socket. That says nothing about the server.
            return (nil, false)
        }
        // The socket is given back when the question is over, and not one
        // moment earlier.
        //
        // A defer that is written inside a case of a switch runs when that
        // case is left, not when the function returns. The socket was given
        // back before the question was even sent, and the question that came
        // after it took the same socket: two questions on one socket, and the
        // answer of one of them was read and thrown away by the other.
        //
        // A name is asked of four resolvers at the same time, and all four
        // of them shared one socket - so all four of them read the answer of
        // one of them, threw it away because the id was not theirs, and
        // waited for an answer that had already been thrown away. The name
        // had no answer at all, and the browser says that the name does not
        // exist.
        defer { giveBack(socket, generation: number) }
        // there has to be time left for the question itself
        guard budget > Socks5UDPRelay.minimumRetrySlice else {
            ProviderDiagnostics.note("Socks5 relay: the question for \(destination):\(port) had no time left after waiting for a socket (\(endpoint.safeLabel))",
                                     level: .warning,
                                     atMostEvery: 30, key: "notime:\(endpoint.safeLabel):\(destination)")
            return (nil, false)
        }
        let fd = socket

        var packet = header
        packet.append(query)

        // The question is sent, waited for, and sent again when there is no
        // answer.
        //
        // Every tenth datagram on this road is lost. Measured on this machine
        // with a capture of the loopback: 381 questions went out and 338
        // answers came back - 11.3% were lost, and the loss is behind the
        // proxy: the question arrives there and the answer does not come back.
        // The loss has nothing to do with the resolver: over a hundred
        // questions every one of the four lost about the same.
        //
        // So the question is sent a second time when the first one is not
        // answered. The second try has the rest of the budget, so the wait is
        // not one moment longer than it was - and a question that comes back
        // the second time comes back 98.7% of the time instead of 88.7%.
        //
        // The same datagram is sent again, with the same id. An answer that
        // comes late - after the first wait is over - is still the answer to
        // this question, and it is read out of the socket that is already
        // open.
        //
        // The first wait for an answer is short on purpose, and the second one
        // has what is left of the budget.
        //
        // The budget is not changed by this: the whole question still costs
        // what it cost. What is changed is when the question goes out a
        // second time - after three hundred milliseconds instead of after
        // six hundred - so a datagram that was lost behind the proxy costs
        // three hundred milliseconds and not six hundred.
        var slice = min(budget / 2, Socks5UDPRelay.firstSlice)
        var left = budget
        // One buffer for the datagrams of this question, taken once and used
        // again for the second try. Its bytes are not cleared: the part that
        // recv did not write is never read.
        let readBytes = UnsafeMutableRawBufferPointer.allocate(
            byteCount: Socks5UDPRelay.readBufferSize, alignment: 1)
        defer { readBytes.deallocate() }
        while true {
            let sent = packet.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return send(fd, base, packet.count, 0)
            }
            guard sent == packet.count else {
                ProviderDiagnostics.note("Socks5 relay: the datagram for \(destination):\(port) did not go out (\(endpoint.safeLabel))", level: .warning)
                // the datagram did not leave: the relay is broken, and the server
                // behind it is very likely not there
                return (nil, true)
            }
            ProviderDiagnostics.note("Socks5 relay: the datagram for \(destination):\(port) went out through \(endpoint.safeLabel) (\(socketsAtWork) sockets at work, \(socketsAtWorkAtTheMost) at the most)",
                                     level: .debug,
                                     atMostEvery: 30, key: "out:\(endpoint.safeLabel):\(destination)")
            // the round trip starts here: from the datagram going out to the
            // answer coming back
            let sentAt = Date()

            let deadline = Socks5UDPRelay.deadline(in: min(slice, left))
            let waiting = true
            while waiting && ProcessInfo.processInfo.systemUptime < deadline {
                if !Socks5UDPRelay.waitForRead(fd, deadline: deadline) { break }
                let received = recv(fd, readBytes.baseAddress, readBytes.count, 0)
                if received > 0 {
                    // The datagram is read where it lies in the buffer; only
                    // the payload is copied out, as a Data of its own.
                    let datagram = UnsafeRawBufferPointer(start: readBytes.baseAddress, count: received)
                    guard let payload = Socks5UDPRelay.stripUDPHeader(datagram) else {
                        // Something came in and could not be read. It is
                        // written down, because a window in which something
                        // came in cannot be used to say that the road was
                        // quiet - and it is not the answer of anything, so it
                        // cannot be counted as one either.
                        DNSRoadClock.shared.noteAnswer(road: .remote, verified: false,
                                                      why: "not-understood", token: session)
                        continue
                    }
                    // a datagram of another question is not ours
                    if payload.count >= 2 && query.count >= 2,
                       payload[0] != query[0] || payload[1] != query[1] {
                        // The road spoke, even though it was not speaking to
                        // this question. It is written down, because a window
                        // in which the road said something cannot be used to
                        // say that the road was quiet.
                        DNSRoadClock.shared.noteAnswer(road: .remote, verified: false,
                                                      why: "another-question", token: session)
                        continue
                    }
                    // The answer is written down before it is used.
                    //
                    // The check above is a weak one: it looks at two bytes
                    // only, and it lets a datagram through that carries no id
                    // at all. So the message is checked properly here, against
                    // the id of the question that was asked, and a message that
                    // cannot be checked is written down as one that cannot be
                    // checked - not as the absence of an answer.
                    let verified = DNSRoadClock.isTheAnswer(of: query, payload)
                    DNSRoadClock.shared.noteAnswer(road: .remote, verified: verified,
                                                  why: verified ? "" : "id-mismatch",
                                                  token: session)
                    trip = Date().timeIntervalSince(sentAt)
                    answered = true
                    return (payload, false)
                }
                if received == 0 { return (nil, false) }
                if errno == EINTR { continue }
                return (nil, false)
            }

            left -= slice
            // there is not enough time left for a question that is worth
            // asking again
            guard left > 0.01, slice >= Socks5UDPRelay.minimumRetrySlice else { break }
            // The second try gets what is left of the budget. The first wait
            // was short on purpose; the question that comes back the second
            // time is the question that was there all along, and the rest of
            // the time is what makes certain that it is read.
            slice = left
            retried = true
            ProviderDiagnostics.note("Socks5 relay: the datagram for \(destination):\(port) is sent again through \(endpoint.safeLabel)",
                                     level: .debug,
                                     atMostEvery: 30, key: "again:\(endpoint.safeLabel):\(destination)")
        }

        ProviderDiagnostics.note("Socks5 relay: no answer for \(destination):\(port) in time through \(endpoint.safeLabel)",
                                 level: .warning,
                                 atMostEvery: 30, key: "none:\(endpoint.safeLabel):\(destination)")
        // The question got out and the server had no answer for it, so
        // the server is there. A relay whose control connection is
        // gone is closed, though, so that the next question opens a
        // new one.
        if !controlIsAlive() { close() }
        return (nil, false)
    }

    // Is the control connection of the relay still there?
    //
    // The server drops the udp relay when the control connection goes away,
    // and a relay that is dead has to be opened again - otherwise the
    // questions would go to it for ever and never be answered.
    private func controlIsAlive() -> Bool {
        lock.lock()
        let fd = controlSocket
        lock.unlock()
        guard fd >= 0 else { return false }
        var scratch = [UInt8](repeating: 0, count: 1)
        // Nothing is read: the peek only says whether the connection is still
        // open, and a byte that is already there is left where it is.
        //
        // The peek must not wait. The control connection is a socket that was
        // opened with a timeout of less than a second, and a socket whose
        // receive timeout was rounded down to nothing waits for ever. A
        // question that is waiting for that peek never comes back, and every
        // question that fails takes a thread of the pool with it. The pool
        // runs out after a while, and then no question is asked at all: the
        // names that only the proxy can answer stop answering, and nothing in
        // the log says why.
        //
        // MSG_DONTWAIT says what is wanted here: is there something to read,
        // or is the connection gone. It never waits for an answer.
        let got = recv(fd, &scratch, 1, Int32(MSG_PEEK | MSG_DONTWAIT))
        if got == 0 { return false }
        if got < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR { return false }
        return true
    }

    // A socket to ask with, and the socket is given back when the question is
    // over.
    //
    // A socket that is ready is used first. When there is none, a new one is
    // opened - unless there are already as many at work as there may be, in
    // which case the question waits a little for one of them to come back.
    //
    // The three answers are kept apart: a relay that is not there and a relay
    // that is busy are told apart, because only the first one is a reason to
    // leave the server alone for a while.
    private enum SocketTake {
        case taken(socket: Int32, generation: Int)
        case busy
        case none
    }

    private func takeSocket(timeout: TimeInterval) -> SocketTake {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            lock.lock()
            if closed || controlSocket < 0 {
                lock.unlock()
                return .none
            }
            if let fd = udpSockets.popLast() {
                busySockets += 1
                peakSockets = max(peakSockets, busySockets)
                let number = generation
                lock.unlock()
                return .taken(socket: fd, generation: number)
            }
            if busySockets < maxSockets {
                if let fd = Socks5UDPRelay.openUDP(address: relayAddress, length: relayLength) {
                    busySockets += 1
                    peakSockets = max(peakSockets, busySockets)
                    let number = generation
                    lock.unlock()
                    return .taken(socket: fd, generation: number)
                }
                lock.unlock()
                return .none
            }
            lock.unlock()
            // every socket is at work: wait for one of them
            if Date() >= deadline { return .busy }
            usleep(2000)
        }
    }

    // how many sockets are at work at this moment
    //
    // It is written down with every question that goes out: the number is
    // what says whether the ceiling of the pool is the right one.
    private var socketsAtWork: Int {
        lock.lock()
        defer { lock.unlock() }
        return busySockets
    }

    // how many sockets were at work at the most
    var socketsAtWorkAtTheMost: Int {
        lock.lock()
        defer { lock.unlock() }
        return peakSockets
    }

    // The socket of a question that is over. It is kept for the next question
    // when the relay is still open, it is the same relay, and there is room
    // for it.
    private func giveBack(_ fd: Int32, generation number: Int) {
        lock.lock()
        defer { lock.unlock() }
        busySockets = max(0, busySockets - 1)
        if closed || number != generation || udpSockets.count >= maxIdleSockets {
            Darwin.close(fd)
        } else {
            udpSockets.append(fd)
        }
    }

    // Closes the relay.
    func close() {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
    }

    private func closeLocked() {
        closed = true
        // The sockets that are in use are closed when they are given back: a
        // socket that is closed while it is in use could be used by something
        // else by the time it is given back.
        for fd in udpSockets { Darwin.close(fd) }
        udpSockets.removeAll()
        if controlSocket >= 0 {
            Darwin.close(controlSocket)
            controlSocket = -1
        }
        relayLength = 0
    }

    // MARK: - the datagram header
    //
    // It is put apart from the sockets, so that it can be looked at without a
    // network.

    // The header of a socks5 udp datagram: the address of the destination and
    // its port. The datagram itself follows.
    static func udpHeader(destination: String, port: UInt16) -> Data? {
        var header = Data([0x00, 0x00, 0x00])  // reserved, no fragment
        if let v4 = ipv4Bytes(destination) {
            header.append(0x01)
            header.append(contentsOf: v4)
        } else if let v6 = ipv6Bytes(destination) {
            header.append(0x04)
            header.append(contentsOf: v6)
        } else {
            // a name cannot be carried here: the servers that are common do
            // not accept one
            return nil
        }
        header.append(UInt8((port >> 8) & 0xFF))
        header.append(UInt8(port & 0xFF))
        return header
    }

    // Takes the header off a datagram that is sitting in the buffer it was
    // read into.
    //
    // The bytes of the header are read in place and only the payload is
    // copied out as a Data of its own, so the datagram is not turned into a
    // Data and then sliced again for every answer that comes back. The rule
    // is the same as stripUDPHeader(_ data: Data) byte for byte.
    static func stripUDPHeader(_ bytes: UnsafeRawBufferPointer) -> Data? {
        let count = bytes.count
        guard count >= 5, let base = bytes.baseAddress else { return nil }
        let b = base.assumingMemoryBound(to: UInt8.self)
        let offset: Int
        switch b[3] {
        case 0x01:
            guard count >= 10 else { return nil }
            offset = 10
        case 0x03:
            let length = Int(b[4])
            guard count >= 5 + length + 2 else { return nil }
            offset = 5 + length + 2
        case 0x04:
            guard count >= 22 else { return nil }
            offset = 22
        default:
            return nil
        }
        return Data(bytes: b + offset, count: count - offset)
    }

    // Takes the header off a datagram that came back.
    //
    // The header is read out of the bytes of the data itself and the payload is
    // returned as a slice of it, without turning the whole datagram into an
    // array of bytes and back: the datagram comes back for every question that
    // goes over this road.
    static func stripUDPHeader(_ data: Data) -> Data? {
        let count = data.count
        guard count >= 5 else { return nil }
        let start = data.startIndex
        switch data[start + 3] {
        case 0x01:
            guard count >= 10 else { return nil }
            return Data(data.dropFirst(10))
        case 0x03:
            let length = Int(data[start + 4])
            guard count >= 5 + length + 2 else { return nil }
            return Data(data.dropFirst(5 + length + 2))
        case 0x04:
            guard count >= 22 else { return nil }
            return Data(data.dropFirst(22))
        default:
            return nil
        }
    }

    // The four bytes of an ipv4 address.
    static func ipv4Bytes(_ address: String) -> [UInt8]? {
        var out = in_addr()
        guard inet_pton(AF_INET, address, &out) == 1 else { return nil }
        return withUnsafeBytes(of: &out) { Array($0) }
    }

    // The sixteen bytes of an ipv6 address.
    static func ipv6Bytes(_ address: String) -> [UInt8]? {
        var out = in6_addr()
        guard inet_pton(AF_INET6, address, &out) == 1 else { return nil }
        return withUnsafeBytes(of: &out) { Array($0) }
    }

    // MARK: - the sockets

    // A connection that is open, and the address of the other side.
    //
    // It is not private: the dns question that goes over tcp needs the very
    // same three things - a socket, a way to write all of it, a way to read
    // exactly this much of it - and a second copy of them would be a second
    // place where the same mistake can be made.
    struct OpenSocket {
        var socket: Int32
        var address: sockaddr_storage
        var length: socklen_t
        var peerHost: String
    }

    // Opens a tcp connection to a server.
    static func openTCP(host: String, port: UInt16, timeout: TimeInterval) -> OpenSocket? {
        guard let target = Socks5UDPRelay.resolve(host: host, port: port) else { return nil }
        let fd = socket(Int32(target.address.ss_family), SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        // The connection waits instead of blocking forever.
        //
        // The whole number of seconds is not enough on its own: a timeout of
        // 0.8 becomes 0, and a socket whose receive timeout is 0 does not
        // time out at all - it waits for ever. That is not a small thing: the
        // control connection is read from without a limit in more than one
        // place, and a question that waits there never comes back.
        var tv = SocketTimeout.timeValue(timeout)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        // the connection is opened without blocking and waited for with a
        // limit: a server that does not answer must not hold the question of
        // a program for ever
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var address = target.address
        let length = target.length
        let result = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                connect(fd, rebound, length)
            }
        }
        if result != 0 {
            guard errno == EINPROGRESS else {
                Darwin.close(fd)
                return nil
            }
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&descriptor, 1, SocketTimeout.milliseconds(timeout))
            guard ready > 0 else {
                Darwin.close(fd)
                return nil
            }
            // the error of the connection is read out of the socket itself
            var errorCode: Int32 = 0
            var lengthOfError = socklen_t(MemoryLayout<Int32>.size)
            let got = withUnsafeMutablePointer(to: &errorCode) { pointer in
                getsockopt(fd, SOL_SOCKET, SO_ERROR, pointer, &lengthOfError)
            }
            guard got == 0, errorCode == 0 else {
                Darwin.close(fd)
                return nil
            }
            _ = fcntl(fd, F_SETFL, flags)
        }
        return OpenSocket(socket: fd, address: address, length: length, peerHost: target.text)
    }

    // Opens a socket that talks to the relay of the server.
    //
    // The socket is connected to the address of the relay, so that a datagram
    // goes to that one place and the answer comes back to this socket and to
    // no other. Every question can have a socket of its own this way, which
    // is what keeps one question from holding up the next.
    private static func openUDP(address: sockaddr_storage, length: socklen_t) -> Int32? {
        let fd = socket(Int32(address.ss_family), SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }

        // the wait for an answer is done with poll, so this is only a net
        var tv = SocketTimeout.timeValue(5)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var target = address
        let result = withUnsafePointer(to: &target) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                connect(fd, rebound, length)
            }
        }
        guard result == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    // The address of a host, as a number.
    private static func resolve(host: String, port: UInt16) -> (address: sockaddr_storage, length: socklen_t, text: String)? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_flags = AI_NUMERICHOST

        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let first = result else {
            // the host is a name after all: let the system resolve it
            var plain = addrinfo()
            plain.ai_family = AF_UNSPEC
            plain.ai_socktype = SOCK_DGRAM
            var second: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, String(port), &plain, &second) == 0, let firstPlain = second else {
                return nil
            }
            defer { freeaddrinfo(second) }
            return Socks5UDPRelay.address(of: firstPlain)
        }
        defer { freeaddrinfo(result) }
        return Socks5UDPRelay.address(of: first)
    }

    private static func address(of info: UnsafeMutablePointer<addrinfo>) -> (address: sockaddr_storage, length: socklen_t, text: String)? {
        guard let raw = info.pointee.ai_addr else { return nil }
        var storage = sockaddr_storage()
        let length = info.pointee.ai_addrlen
        guard length <= MemoryLayout<sockaddr_storage>.size else { return nil }
        withUnsafeMutableBytes(of: &storage) { destination in
            guard let start = destination.baseAddress else { return }
            memcpy(start, raw, Int(length))
        }
        var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(raw, length, &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
            let text = String(cString: hostBuffer)
            return (storage, length, text)
        }
        return (storage, length, "")
    }

    // Writes everything, or nothing.
    static func writeAll(_ fd: Int32, bytes: inout [UInt8]) -> Bool {
        var sent = 0
        while sent < bytes.count {
            let written = bytes.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return send(fd, base.advanced(by: sent), bytes.count - sent, 0)
            }
            if written <= 0 {
                if errno == EINTR { continue }
                return false
            }
            sent += written
        }
        return true
    }

    // Reads exactly that many bytes, or nothing.
    //
    // The wait has a limit: a server that says nothing must not hold the
    // question of a program for ever.
    static func readExactly(_ fd: Int32, count: Int, deadline: TimeInterval) -> Data? {
        var out = Data()
        // The buffer is no larger than what is still asked for: most reads of
        // the handshake ask for two, four or six bytes, and a buffer of 512
        // for each of them was clearing and allocating far more than it used.
        var buffer = [UInt8](repeating: 0, count: min(512, max(count, 1)))
        while out.count < count {
            guard waitForRead(fd, deadline: deadline) else { return nil }
            let received = recv(fd, &buffer, min(buffer.count, count - out.count), 0)
            if received > 0 {
                out.append(contentsOf: buffer[0..<received])
                continue
            }
            if received < 0 && errno == EINTR { continue }
            return nil
        }
        return out
    }

    // Waits until the socket has something to say, or until the deadline is
    // reached. The socket is never waited for without a limit.
    private static func waitForRead(_ fd: Int32, deadline: TimeInterval) -> Bool {
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return false }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, SocketTimeout.milliseconds(remaining))
            if ready > 0 { return true }
            if ready == 0 { return false }
            if errno == EINTR { continue }
            return false
        }
    }

    // The moment in time a wait has to be over.
    static func deadline(in seconds: TimeInterval) -> TimeInterval {
        return ProcessInfo.processInfo.systemUptime + seconds
    }

    // The text of an address of any kind.
    private static func text(of bytes: Data) -> String {
        var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if bytes.count == 4 {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            bytes.withUnsafeBytes { source in
                guard let start = source.baseAddress else { return }
                memcpy(&addr.sin_addr, start, 4)
            }
            let status = withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                    getnameinfo(rebound, socklen_t(MemoryLayout<sockaddr_in>.size),
                                &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST)
                }
            }
            guard status == 0 else { return "" }
            return String(cString: hostBuffer)
        }
        if bytes.count == 16 {
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            bytes.withUnsafeBytes { source in
                guard let start = source.baseAddress else { return }
                memcpy(&addr.sin6_addr, start, 16)
            }
            let status = withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                    getnameinfo(rebound, socklen_t(MemoryLayout<sockaddr_in6>.size),
                                &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST)
                }
            }
            guard status == 0 else { return "" }
            return String(cString: hostBuffer)
        }
        return ""
    }
}

// What the tunnel side costs, part by part.
//
// The tunnel is the road of the other side of the world: the question goes
// out through a socks5 server and comes back with the answer. Three parts
// are told apart, because "the answer took two hundred milliseconds" says
// nothing about whether the machine was waiting for a socket, or the network
// was slow, or the answer was there and nobody noticed.
//
// Measured on the twentieth of November 2026: the whole tunnel answered in
// about two hundred milliseconds, and this is what says where those
// milliseconds were.
final class DNSTunnelCosts {
    static let shared = DNSTunnelCosts()

    private let lock = NSLock()
    // the wait for a socket of the relay
    private var sockets: [Double] = []
    // from the datagram going out to the answer coming back
    private var trips: [Double] = []
    // the whole exchange
    private var totals: [Double] = []
    // the time the answer lay there waiting to be seen
    private var detections: [Double] = []
    // the questions that found no socket at all
    private var withoutSocket = 0
    // The same two things, but only for the questions that were answered.
    //
    // The middle of all of them together says little: a question that got no
    // answer at all has a round trip of zero, and it drags the middle of the
    // round trips down. The two sets are kept apart, so that the middle of
    // the answered ones is the middle of the questions that really were
    // answered, and the questions that were lost are counted on their own.
    private var answeredTrips: [Double] = []
    private var answeredTotals: [Double] = []
    // how many questions were answered
    private var answered = 0
    // how many questions got no answer
    private var lost = 0
    // how many questions were asked a second time
    private var retried = 0
    // how many questions every pair of a tunnel and a resolver asked, and how
    // many of them were answered
    //
    // The loss of the tunnel was one number for the whole of it, and it did
    // not say whose loss it was. The pair is the thing that answers: a
    // tunnel that answers for one resolver does not answer for another one,
    // and which pairs answer changes with the node behind the tunnel.
    private var pairs: [String: (asked: Int, answered: Int)] = [:]
    // how many of the last questions are kept
    private let limit = 200

    private init() {}

    func note(socket: TimeInterval, trip: TimeInterval, total: TimeInterval,
              answered: Bool, retried: Bool, pair: String) {
        lock.lock()
        sockets.append(socket * 1000)
        trips.append(trip * 1000)
        totals.append(total * 1000)
        var entry = pairs[pair] ?? (asked: 0, answered: 0)
        entry.asked += 1
        if answered { entry.answered += 1 }
        pairs[pair] = entry
        if answered {
            self.answered += 1
            answeredTrips.append(trip * 1000)
            answeredTotals.append(total * 1000)
            if answeredTrips.count > limit {
                answeredTrips.removeFirst()
                answeredTotals.removeFirst()
            }
        } else {
            lost += 1
        }
        if retried { self.retried += 1 }
        if sockets.count > limit {
            sockets.removeFirst()
            trips.removeFirst()
            totals.removeFirst()
        }
        lock.unlock()
    }

    // The pairs, and what every one of them did.
    //
    // The pairs that missed the most are the ones that are worth looking at,
    // so they come first. The pairs that were never asked are not in here.
    func pairsSummary() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard !pairs.isEmpty else { return "no question yet" }
        let rows = pairs.sorted { lhs, rhs in
            let left = lhs.value.asked - lhs.value.answered
            let right = rhs.value.asked - rhs.value.answered
            if left != right { return left > right }
            return lhs.key < rhs.key
        }
        return rows.prefix(8).map { "\($0.key) \($0.value.asked) asked, \($0.value.answered) answered" }
            .joined(separator: "; ")
    }

    func noteWithoutSocket() {
        lock.lock()
        withoutSocket += 1
        lock.unlock()
    }

    // the time the answer lay there waiting to be seen
    func noteDetection(_ seconds: TimeInterval) {
        lock.lock()
        detections.append(seconds * 1000)
        if detections.count > limit { detections.removeFirst() }
        lock.unlock()
    }

    func summary() -> String {
        lock.lock()
        defer { lock.unlock() }
        return "waiting for a socket " + DNSTunnelCosts.describe(sockets)
            + ", the round trip " + DNSTunnelCosts.describe(trips)
            + ", the whole exchange " + DNSTunnelCosts.describe(totals)
            + ", the answer waited to be seen " + DNSTunnelCosts.describe(detections)
            + ", \(withoutSocket) question(s) found no socket"
    }

    // The same numbers, but with the questions that were answered apart from
    // the questions that were not.
    //
    // The line above is kept as it was, so that the numbers of one build can
    // be read next to the numbers of the build before it. This one is the one
    // that can be understood: the middle of the answered ones is the middle
    // of the questions that really were answered.
    func answeredSummary() -> String {
        lock.lock()
        defer { lock.unlock() }
        return "\(answered) question(s) were answered, their round trip "
            + DNSTunnelCosts.describe(answeredTrips)
            + ", their whole exchange " + DNSTunnelCosts.describe(answeredTotals)
            + ", \(lost) question(s) got no answer"
            + ", \(retried) question(s) were asked a second time"
    }

    private static func describe(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "no question yet" }
        let sorted = values.sorted()
        return "\(values.count) question(s), \(Int(sorted[sorted.count / 2])) ms at the middle, \(Int(sorted.last ?? 0)) ms at the most"
    }
}
