import Foundation
import Darwin

// The door between the questions of the terminals and the encrypted way out.
//
// The flow of the datagrams of a terminal speaks udp to a socket, and a
// question of a name goes out as a datagram. The way out that keeps the name
// is tls, and tls is a stream: the question and the answer are not datagrams.
//
// The door is the piece that speaks both. It takes the questions of the flow
// on a socket of its own, asks them of the resolvers of the policy over tls,
// and gives the answers back the way they came.
//
// The door is on this machine only: it listens on the loopback, so that
// nothing of the network can ask it anything. It is a door of the app, and
// the app is the only one that knows about it.
//
// The questions that come in at the same time do not wait for one another:
// every question has its own way out, and the answers come back in the order
// the questions were asked in, which is the order the resolver answered them
// in.
final class GatewayDNSBridge {

    static let shared = GatewayDNSBridge()

    // The address of the door.
    //
    // The loopback: the door is not a service of the network, and nothing of
    // the network may ask it a question.
    static let host = "127.0.0.1"

    // How long a question may wait for its answer.
    //
    // A terminal waits for the answer of a name for a few seconds and asks
    // again when there is none. The door gives every resolver of the policy a
    // part of that time, and the whole of it is shorter than the wait of the
    // terminal.
    //
    // It is four seconds now, and it was three before: the road that speaks
    // tls can take two and a half of them, and the tunnel that is behind it
    // needs the rest. dig waits five seconds and a browser waits thirty, so
    // the door is still faster than the one that asks.
    private static let answerWait: TimeInterval = 4

    // The resolvers are asked one after the other, and each of them is given
    // this part of the time.
    //
    // The first one is asked alone with this time, and the rest are asked at
    // the same time with the time below. It was a second and a half for
    // every resolver in turn: with four resolvers a road that is closed cost
    // six seconds before it was certain that nobody answers.
    private static let resolverWait: TimeInterval = 1.2

    // How long the rest of the resolvers are given, when they are asked at the
    // same time.
    private static let resolverRestWait: TimeInterval = 0.8

    // How long the tunnel of the door may take.
    //
    // The tunnel is the road of the last resort: the road that speaks tls is
    // closed, and the question still has to be answered somewhere. It gets
    // three seconds of the four, and the road that speaks tls gets what is
    // left of what it did not use.
    private static let tunnelWait: TimeInterval = 3

    // How long the opening of the tunnel may take.
    //
    // The servers of the policy are tried one after the other, and a server
    // somewhere else takes a timeout to say that it is not there. The door
    // cannot wait for that: it has an answer to give. The servers on this
    // machine come first, and they open at once.
    private static let tunnelOpenWait: TimeInterval = 1

    private let lock = NSLock()
    private var udpFD: Int32 = -1
    private var tcpFD: Int32 = -1
    private var udpPort: Int = 0
    private var tcpPort: Int = 0
    private var opened = false

    // The questions that are asked at the same time.
    private let workers = DispatchQueue(label: "com.sdpong.proxiroute.gateway.dns.door",
                                        qos: .utility,
                                        attributes: .concurrent)

    // The door is opened when it is asked for.
    //
    // It is opened once: the sockets and the threads of the door are here
    // until the app goes.
    func open() -> Bool {
        lock.lock()
        if opened {
            let ready = udpFD >= 0 && tcpFD >= 0
            lock.unlock()
            return ready
        }
        opened = true
        lock.unlock()

        let udp = GatewayDNSBridge.makeUDP()
        let tcp = GatewayDNSBridge.makeTCP()
        lock.lock()
        udpFD = udp.fd
        udpPort = udp.port
        tcpFD = tcp.fd
        tcpPort = tcp.port
        lock.unlock()

        guard udp.fd >= 0, tcp.fd >= 0 else {
            GatewayDNSChannel.sayAlways("The dns of this app cannot open its door: the questions of the terminals are not answered")
            if udp.fd >= 0 { Darwin.close(udp.fd) }
            if tcp.fd >= 0 { Darwin.close(tcp.fd) }
            lock.lock()
            udpFD = -1
            tcpFD = -1
            lock.unlock()
            return false
        }

        let thread = Thread { [weak self] in
            self?.serveUDP(udp.fd)
        }
        thread.stackSize = 256 * 1024
        thread.start()

        let acceptThread = Thread { [weak self] in
            self?.serveTCP(tcp.fd)
        }
        acceptThread.stackSize = 256 * 1024
        acceptThread.start()

        GatewayDNSChannel.say("The dns of this app has its door open on \(GatewayDNSBridge.host):\(udp.port)")
        return true
    }

    // The port the door takes the datagrams of a flow on.
    var datagramPort: Int {
        lock.lock()
        defer { lock.unlock() }
        return udpPort
    }

    // The port the door takes the questions of a stream on.
    var streamPort: Int {
        lock.lock()
        defer { lock.unlock() }
        return tcpPort
    }

    // MARK: - the way out

    // Asks the resolvers of the policy one question.
    //
    // The cache is asked first: a name that was answered a moment ago has
    // very likely the same answer now, and the question does not have to
    // leave the machine at all.
    //
    // The resolvers are then asked at the same time, and the answer that
    // comes first is the answer. A resolver that is not asked within its
    // time is left alone, and the next one is asked.
    //
    // Nothing is asked of the resolver of the network here: the name must not
    // go out in plain text, and a name that goes out in plain text is a name
    // the network knows.
    func askOverTLS(_ question: Data, name: String?) -> Data? {
        let key = DNSCache.key(for: question)
        if let key,
           let cached = DNSCache.answer(for: key),
           let id = DNSParser.id(of: question),
           let out = DNSParser.setID(cached, to: id) {
            GatewayDNSChannel.say("The name \(name ?? "of the question") is answered from the cache")
            return out
        }
        let endpoints = GatewayDNSChannel.tlsEndpoints()
        guard !endpoints.isEmpty else {
            GatewayDNSChannel.sayAlways("The dns of this app has no resolver that speaks tls: the name is not asked")
            return nil
        }
        // The resolvers are asked at the same time, every one of them on a
        // connection of its own, and the answer that comes first is the answer.
        //
        // Asked in two steps - the first one alone, the rest after it - a
        // closed road costs two waits: a second and a tenth of a second for
        // the first one and another second for the rest of them. The first
        // question of the app paid both of them, and it paid them before the
        // tunnel was even opened.
        //
        // Asked at the same time, the wait is the time of one of them. The
        // tunnel of the door already works this way, and the extension has
        // worked this way for a long time.
        //
        // When the road was found closed a moment ago, it is not asked at all:
        // the check that says whether it is still closed goes on in the
        // background, and the question does not wait for it.
        let closed = DNSOverTLS.roadIsClosed()
        let first: (answer: Data, endpoint: DNSOverTLS.Endpoint)?
        if closed {
            first = nil
            GatewayDoorTLSCosts.shared.noteSkipped()
        } else {
            let mark0 = Date()
            // The wait ends with the last connection and not a moment later.
            //
            // The connections give up at the timeout, one and a tenth of a
            // second. The old wait was the timeout and a fifth of a second
            // more, and the fifth of a second was paid by every question that
            // the road did not answer - the fifth of a second after the last
            // connection had given up and there was nothing left to wait for.
            //
            // A road that is closed is paid for by every question until it is
            // believed to be closed, and the fifth of a second was paid by
            // every one of them.
            first = DNSOverTLS.askFirst(query: question, endpoints: endpoints,
                                        timeout: GatewayDNSBridge.resolverWait,
                                        untilAllGiveUp: true)
            GatewayDoorTLSCosts.shared.noteAsked(seconds: Date().timeIntervalSince(mark0),
                                                  answered: first != nil)
            GatewayDoorTLSCosts.shared.sayStatusIfDue()
        }
        if let first {
            DNSOverTLS.noteRoadOpen()
            GatewayDNSChannel.say("The name \(name ?? "of the question") is answered by \(first.endpoint.label) over tls")
            if let key { DNSCache.remember(first.answer, for: key) }
            return first.answer
        }
        DNSOverTLS.noteRoadClosed()
        // The check of the road goes on in the background: the next question
        // must not pay two seconds to find out what this question already found
        // out.
        DNSOverTLS.startRoadProbe(query: question, endpoints: endpoints)
        if closed {
            // the road was found closed a moment ago and it is still closed:
            // the question is not asked of anybody else
            GatewayDNSChannel.sayAlways("The road of the resolvers that speak tls is still closed")
        } else {
            for endpoint in endpoints {
                GatewayDNSChannel.sayAlways("The resolver \(endpoint.label) did not answer in time")
            }
        }
        return nil
    }

    // The answer to a question: the road that speaks tls first, and the
    // tunnel of a server when that road says nothing.
    //
    // The two roads are asked in this order for a reason: the one that speaks
    // tls keeps the name inside the encrypted part, and it is the one that
    // works when the network lets it. The tunnel is the road of the last
    // resort, and it is only there so that a question is never left without
    // an answer.
    func ask(_ question: Data, name: String?) -> Data? {
        let mark0 = Date()
        if let answer = self.askOverTLS(question, name: name) { return answer }
        // The road that speaks tls is closed. The question goes through the
        // tunnel before it is given up on, and the time it has is what is left
        // of the time of the door.
        let used = Date().timeIntervalSince(mark0)
        let budget = min(max(GatewayDNSBridge.answerWait - used, 1),
                         GatewayDNSBridge.tunnelWait)
        if let answer = self.askOverTunnel(question, name: name, budget: budget) {
            return answer
        }
        return nil
    }

    // Asks the resolvers of the policy through the tunnel of a server.
    //
    // The road of the resolvers that speak tls is closed, and the question
    // must still be answered somewhere. It is not asked of the resolver of the
    // network: the name would go out in plain text, and that is the one thing
    // this way out exists to prevent.
    //
    // It goes through a server of the policy instead. The server carries the
    // question as a datagram, and the name is inside that datagram: the
    // network of this machine sees the server and not the name.
    //
    // Every resolver gets an association of its own, and they are all asked
    // at the same time. A proxy that gets two questions at once on one socket
    // does not answer either of them, and that was measured on this machine:
    // the four resolvers asked at the same time on one association gave two
    // answers out of four. With an association of its own, every resolver is
    // asked at the same time, and the answer that comes first is the answer.
    private func askOverTunnel(_ question: Data, name: String?, budget: TimeInterval) -> Data? {
        let mark0 = Date()
        guard let racing = GatewayDNSChannel.openRacing(budget: min(GatewayDNSBridge.tunnelOpenWait, budget)) else {
            GatewayDoorTunnelCosts.shared.noteNoWayOut()
            GatewayDoorTunnelCosts.shared.sayStatusIfDue()
            GatewayDNSChannel.sayAlways("The dns of this app cannot go through the tunnel: "
                                        + "no server of the policy carried the question")
            return nil
        }
        defer { racing.close() }
        let markOpen = Date()
        GatewayDoorTunnelCosts.shared.noteWayOut(opening: markOpen.timeIntervalSince(mark0),
                                                 legs: racing.legs.count)

        let id = DNSParser.id(of: question)
        // Every resolver is asked now, and every one of them on an association
        // of its own.
        for leg in racing.legs {
            var datagram = leg.header
            datagram.append(question)
            let relay = GatewayUDPSession.address(host: leg.association.host, port: leg.association.port)
            GatewayDNSBridge.send(datagram, to: relay, on: leg.association.socket)
        }

        let left = budget - Date().timeIntervalSince(mark0)
        let mark1 = Date()
        guard let answer = GatewayDNSBridge.waitForAnswer(legs: racing.legs, id: id,
                                                           timeout: max(left, 0.05)) else {
            GatewayDoorTunnelCosts.shared.noteNoAnswer()
            GatewayDoorTunnelCosts.shared.sayStatusIfDue()
            GatewayDNSChannel.sayAlways("The dns of this app went through the tunnel and nobody answered")
            return nil
        }
        GatewayDoorTunnelCosts.shared.noteAnswered(seconds: Date().timeIntervalSince(mark1))
        GatewayDoorTunnelCosts.shared.sayStatusIfDue()
        GatewayDNSChannel.sayAlways("The name \(name ?? "of the question") is answered through the tunnel")
        if let key = DNSCache.key(for: question) { DNSCache.remember(answer, for: key) }
        return answer
    }

    // One datagram goes out to the relay of the proxy.
    private static func send(_ datagram: Data, to address: sockaddr_in, on fd: Int32) -> Bool {
        var to = address
        return datagram.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            let sent = withUnsafePointer(to: &to) { pointer -> Int in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    Darwin.sendto(fd, base, raw.count, 0, generic,
                                  socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            return sent == datagram.count
        }
    }

    // The answer comes back on one of the ways out.
    //
    // The answer of a proxy carries the address it came from in front of it,
    // and the part that is behind is the answer of the resolver. An answer
    // that belongs to another question is thrown away: the number in front of
    // the question says which answer is ours.
    //
    // The ways out are waited for together, and the first one that says
    // something is the answer. A way out that is broken is left alone: it is
    // not watched any more, and the others carry on.
    private static func waitForAnswer(legs: [GatewayDNSChannel.Racing.Leg],
                                      id: UInt16?, timeout: TimeInterval) -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 65535)
        var watching = legs.map { pollfd(fd: $0.association.socket, events: Int16(POLLIN), revents: 0) }
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return nil }
            let milliseconds = min(SocketTimeout.milliseconds(left), 60_000)
            guard poll(&watching, nfds_t(watching.count), milliseconds) > 0 else { return nil }
            for index in watching.indices {
                guard watching[index].fd >= 0 else { continue }
                guard watching[index].revents & Int16(POLLIN) != 0 else { continue }
                var from = sockaddr_storage()
                var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let count = withUnsafeMutablePointer(to: &from) { pointer -> Int in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        Darwin.recvfrom(watching[index].fd, &buffer, buffer.count, 0, generic, &length)
                    }
                }
                guard count > 0 else {
                    // this way out is broken: it is not watched any more
                    watching[index].fd = -1
                    continue
                }
                let datagram = Data(buffer[0..<count])
                guard let bare = LocalProxyDialer.stripUDPHeader(datagram) else { continue }
                if let id, let got = DNSParser.id(of: bare), got != id { continue }
                return bare
            }
        }
    }

    // MARK: - the datagrams

    // The datagrams of a flow come in.
    private func serveUDP(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65535)
        while true {
            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &from) { pointer -> Int in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    Darwin.recvfrom(fd, &buffer, buffer.count, 0, generic, &length)
                }
            }
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            let question = Data(buffer[0..<count])
            let sender = from
            workers.async { [weak self] in
                self?.answerDatagram(question, to: sender, from: fd)
            }
        }
    }

    // The answer goes back the way the question came.
    private func answerDatagram(_ question: Data, to sender: sockaddr_in, from fd: Int32) {
        let name = DNSParser.questionName(question)
        guard let answer = self.answerTo(question, name: name) else { return }
        var to = sender
        answer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = withUnsafePointer(to: &to) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    Darwin.sendto(fd, base, raw.count, 0, generic,
                                  socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    // MARK: - the streams

    // The answer to a question, or the answer that says the question was not
    // answered.
    //
    // When the road of the resolvers that speak tls is closed, the question
    // was not answered by anybody. The old answer to that was silence: the
    // client waited for its own timeout, which is five seconds for a command
    // and half a minute for a browser, and it learned nothing about why.
    //
    // The answer that says "the question was not answered" is much better:
    // the client is told at once, and it can ask again or say that the name
    // does not work. It is not the answer "no such name": that one says the
    // name does not exist, and this one says that nobody answered.
    private func answerTo(_ question: Data, name: String?) -> Data? {
        if let answer = self.ask(question, name: name) { return answer }
        guard let failure = DNSParser.serverFailure(question) else { return nil }
        GatewayDNSChannel.sayAlways("The question of \(name ?? "a name") was not answered: "
                                    + "the client is told that the question could not be answered")
        return failure
    }

    // A question of a stream comes in.
    private func serveTCP(_ fd: Int32) {
        while true {
            var client = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let accepted = withUnsafeMutablePointer(to: &client) { pointer -> Int32 in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    Darwin.accept(fd, generic, &length)
                }
            }
            if accepted < 0 {
                if errno == EINTR { continue }
                break
            }
            workers.async { [weak self] in
                self?.answerStream(accepted)
            }
        }
    }

    // The question of a stream is asked and the answer is written back.
    //
    // A question over tcp has its two byte length in front of it, and so has
    // the answer: that is what dns over tcp is.
    private func answerStream(_ fd: Int32) {
        defer { Darwin.close(fd) }
        guard let question = GatewayDNSBridge.readMessage(fd) else { return }
        let name = DNSParser.questionName(question)
        guard let answer = self.answerTo(question, name: name) else { return }
        var framed = Data()
        framed.append(UInt8((answer.count >> 8) & 0xFF))
        framed.append(UInt8(answer.count & 0xFF))
        framed.append(answer)
        framed.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = Darwin.write(fd, base, raw.count)
        }
    }

    // One message of a stream.
    //
    // The two bytes in front say how long the message is, and the message is
    // read whole: a question that is cut in half is not a question.
    private static func readMessage(_ fd: Int32) -> Data? {
        var head = [UInt8](repeating: 0, count: 2)
        var got = 0
        while got < 2 {
            let count = Darwin.read(fd, &head[got], 2 - got)
            if count > 0 {
                got += count
                continue
            }
            if count < 0, errno == EINTR { continue }
            return nil
        }
        let length = (Int(head[0]) << 8) | Int(head[1])
        guard length > 0, length <= 65535 else { return nil }
        var message = [UInt8](repeating: 0, count: length)
        got = 0
        while got < length {
            let count = Darwin.read(fd, &message[got], length - got)
            if count > 0 {
                got += count
                continue
            }
            if count < 0, errno == EINTR { continue }
            return nil
        }
        return Data(message)
    }

    // MARK: - the sockets

    // The socket the datagrams of a flow come in on.
    private static func makeUDP() -> (fd: Int32, port: Int) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return (-1, 0) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return (-1, 0)
        }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &actual) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.getsockname(fd, generic, &length)
            }
        }
        guard named == 0 else {
            Darwin.close(fd)
            return (-1, 0)
        }
        return (fd, Int(UInt16(bigEndian: actual.sin_port)))
    }

    // The socket the questions of a stream come in on.
    private static func makeTCP() -> (fd: Int32, port: Int) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return (-1, 0) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            return (-1, 0)
        }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &actual) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.getsockname(fd, generic, &length)
            }
        }
        guard named == 0 else {
            Darwin.close(fd)
            return (-1, 0)
        }
        return (fd, Int(UInt16(bigEndian: actual.sin_port)))
    }
}

// What the road of the resolvers that speak tls cost the door.
//
// The extension has had this book for a long time: it says how much the
// opening of the connection, the waiting for the answer and the closing of it
// cost. The app had nothing, and the first question of the app was a black
// box: three and a third seconds, and nobody could say which part of it was
// what.
//
// The line is said every time the road is asked. The road is asked rarely:
// once when the app starts, and again when the memory that says it is closed
// is over. The tunnel of the door is asked many times a minute, and its line
// is said every ten questions.
final class GatewayDoorTLSCosts {
    static let shared = GatewayDoorTLSCosts()

    // how many of the last questions are kept
    private let limit = 200

    private let lock = NSLock()
    // the questions that asked the road
    private var questions = 0
    // the ones the road answered
    private var answered = 0
    // the ones the road did not answer
    private var noAnswer = 0
    // the ones that did not even ask: the road was believed to be closed
    private var skipped = 0
    // how long the wait for the road took
    private var waits: [Double] = []
    // when this book began, so that the share of the time the road was
    // believed closed has something to be a share of
    private let began = Date().timeIntervalSince1970

    private init() {}

    // The road was asked, and it answered or it did not.
    func noteAsked(seconds: TimeInterval, answered: Bool) {
        lock.lock()
        questions += 1
        if answered {
            self.answered += 1
        } else {
            noAnswer += 1
        }
        waits.append(seconds * 1000)
        if waits.count > limit { waits.removeFirst() }
        lock.unlock()
    }

    // The road was not asked: it was believed to be closed.
    func noteSkipped() {
        lock.lock()
        skipped += 1
        lock.unlock()
    }

    // The line of the road.
    func sayStatusIfDue() {
        lock.lock()
        let line = GatewayDoorTLSCosts.summary(questions: questions, answered: answered,
                                               noAnswer: noAnswer, skipped: skipped,
                                               waits: waits, began: began)
        lock.unlock()
        AppLog.write(line)
    }

    private static func summary(questions: Int, answered: Int, noAnswer: Int,
                                 skipped: Int, waits: [Double],
                                 began: TimeInterval) -> String {
        // how long the road was believed closed, and how long the book has
        // been open: the share of the time the road was closed is the number
        // that says whether asking the resolvers at the same time is worth
        // its price
        let closed = DNSOverTLS.roadClosedSeconds()
        let since = Date().timeIntervalSince1970 - began
        let share = since > 0 ? Int(closed * 100 / since) : 0
        return "DNS door tls: \(questions) question(s) went to the road that speaks tls, "
            + "\(answered) were answered, the wait " + describe(waits)
            + ", \(noAnswer) question(s) got no answer"
            + ", \(skipped) question(s) did not ask because the road was believed closed"
            + ", \(questions + skipped) question(s) came to the road"
            + ", the road was believed closed for \(Int(closed)) of \(Int(since)) seconds (\(share) %)"
    }

    private static func describe(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "no question yet" }
        let sorted = values.sorted()
        return "\(values.count) question(s), \(Int(sorted[sorted.count / 2])) ms at the middle, "
            + "\(Int(sorted.last ?? 0)) ms at the most"
    }
}

// What the tunnel of the door cost.
//
// The door has two roads: the one that speaks tls, and the tunnel of a server.
// The first one is closed now and then, and then every question of the
// terminals pays for the second one. These numbers say how many questions
// went that way, how many of them were answered, and how long the answers
// took.
//
// The line is said every ten questions, and the first time the tunnel is
// used: a person who watches the machine wants to see that the questions go
// through the tunnel at once, and not after ten of them.
final class GatewayDoorTunnelCosts {
    static let shared = GatewayDoorTunnelCosts()

    // how many questions go through the tunnel before the line is said again
    private static let sayEvery = 10

    // how many of the last questions are kept
    private let limit = 200

    private let lock = NSLock()
    // the questions that went through the tunnel
    private var questions = 0
    // the questions that found no server that carried them
    private var noWayOut = 0
    // the questions that were answered
    private var answered = 0
    // the questions that nobody answered
    private var noAnswer = 0
    // from the datagram going out to the answer coming back
    private var trips: [Double] = []
    // the opening of the way out of the tunnel
    private var openings: [Double] = []
    // how many ways out the last question had
    private var legs = 0
    // the count of the last line that was said
    private var lastSaid = 0

    private init() {}

    // The way out was opened and the question went out through it.
    func noteWayOut(opening: TimeInterval, legs: Int) {
        lock.lock()
        questions += 1
        self.legs = legs
        openings.append(opening * 1000)
        if openings.count > limit { openings.removeFirst() }
        lock.unlock()
    }

    // There was no server of the policy that carried the question.
    func noteNoWayOut() {
        lock.lock()
        questions += 1
        noWayOut += 1
        lock.unlock()
    }

    // The question went out and an answer came back.
    func noteAnswered(seconds: TimeInterval) {
        lock.lock()
        answered += 1
        trips.append(seconds * 1000)
        if trips.count > limit { trips.removeFirst() }
        lock.unlock()
    }

    // The question went out and nobody answered.
    func noteNoAnswer() {
        lock.lock()
        noAnswer += 1
        lock.unlock()
    }

    // The line is said when the questions that went through the tunnel reach a
    // multiple of ten, and the first time it is used.
    //
    // The questions come in at the same time, and the counter goes past the
    // multiples without standing on them: the count is nine, three questions
    // come in, and the count is twelve. A line that is said only when the
    // count is exactly ten is never said at all, and that is what happened
    // with the lines of ten and of twenty and of thirty.
    //
    // So the line is said when the count **crosses** a multiple: the last
    // count that was said is remembered, and the line is said when the count
    // is in a part of the way that the last one was not in.
    func sayStatusIfDue() {
        lock.lock()
        let count = questions
        let last = lastSaid
        let band = count / GatewayDoorTunnelCosts.sayEvery
        let lastBand = last / GatewayDoorTunnelCosts.sayEvery
        guard count > 0, count == 1 || band > lastBand else {
            lock.unlock()
            return
        }
        lastSaid = count
        let line = GatewayDoorTunnelCosts.summary(questions: count, noWayOut: noWayOut,
                                                   answered: answered, noAnswer: noAnswer,
                                                   trips: trips, openings: openings, legs: legs)
        lock.unlock()
        AppLog.write(line)
    }

    private static func summary(questions: Int, noWayOut: Int, answered: Int,
                                 noAnswer: Int, trips: [Double], openings: [Double],
                                 legs: Int) -> String {
        return "DNS door tunnel: \(questions) question(s) went through the tunnel, "
            + "\(answered) were answered, their round trip " + describe(trips)
            + ", the opening of the way out " + describe(openings)
            + ", \(legs) way(s) out for the last question"
            + ", \(noAnswer) question(s) got no answer"
            + ", \(noWayOut) question(s) found no server"
    }

    private static func describe(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "no question yet" }
        let sorted = values.sorted()
        return "\(values.count) question(s), \(Int(sorted[sorted.count / 2])) ms at the middle, "
            + "\(Int(sorted.last ?? 0)) ms at the most"
    }
}
