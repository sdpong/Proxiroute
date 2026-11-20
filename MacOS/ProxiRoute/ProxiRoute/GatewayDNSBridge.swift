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
    private static let answerWait: TimeInterval = 3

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
        // The resolvers are asked in two steps: the first one alone, the way
        // it was always asked, and the rest at the same time when it does not
        // answer. Asked one after the other, a closed road costs the time of
        // all of them before it is certain that nobody answers.
        //
        // When the road was found closed a moment ago, it is not asked at all:
        // the check that says whether it is still closed goes on in the
        // background, and the question does not wait for it.
        let closed = DNSOverTLS.roadIsClosed()
        let first: (answer: Data, endpoint: DNSOverTLS.Endpoint)?
        if closed {
            first = nil
        } else {
            first = DNSOverTLS.askFirstThenRest(query: question, endpoints: endpoints,
                                                 timeout: GatewayDNSBridge.resolverWait,
                                                 restTimeout: GatewayDNSBridge.resolverRestWait)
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
        if let answer = self.askOverTLS(question, name: name) { return answer }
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
