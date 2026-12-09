// The dns question that goes over tcp.
//
// The udp road of a proxy loses packets: the same question over the same
// relay came back with no answer ten to forty percent of the time, while the
// same question over tcp came back every time. The question is therefore
// asked over udp first - that road answers in fifty milliseconds - and over
// tcp when the udp one says nothing.
//
// The test needs no network and no proxy: the server of the test speaks both
// roads of socks5, and it can be told to stay silent on either of them.
//
// Compiled as main.swift by run.sh.
import Foundation
import Darwin

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// a dns question for a name
func question(_ id: UInt16, _ name: String = "www.example.com") -> Data {
    var bytes: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF), 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    for label in name.split(separator: ".") {
        bytes.append(UInt8(label.count))
        bytes.append(contentsOf: Array(label.utf8))
    }
    bytes.append(0)
    bytes += [0x00, 0x01, 0x00, 0x01]
    return Data(bytes)
}

// the answer of a resolver: the question again, with one address behind it
func dnsAnswer(for query: Data, wrongId: Bool = false) -> Data {
    var out = Data(query)
    out[2] = 0x81                       // the flags of an answer
    out[3] = 0x80
    out[6] = 0x00                       // one answer
    out[7] = 0x01
    out.append(contentsOf: [0xC0, 0x0C])              // the name of the question
    out.append(contentsOf: [0x00, 0x01])              // A
    out.append(contentsOf: [0x00, 0x01])              // IN
    out.append(contentsOf: [0x00, 0x00, 0x00, 0x3C])  // sixty seconds
    out.append(contentsOf: [0x00, 0x04])              // four bytes of address
    out.append(contentsOf: [127, 0, 0, 1])
    if wrongId { out[0] = out[0] &+ 1 }
    return out
}

// reads exactly that many bytes, or nothing
func readExactly(_ fd: Int32, _ buffer: inout [UInt8], _ count: Int) -> Bool {
    var got = 0
    while got < count {
        let received = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.read(fd, base.advanced(by: got), count - got)
        }
        if received > 0 { got += received; continue }
        if received < 0 && errno == EINTR { continue }
        return false
    }
    return true
}

// writes everything, or nothing
func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
    var sent = 0
    while sent < bytes.count {
        let written = bytes.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.send(fd, base.advanced(by: sent), bytes.count - sent, 0)
        }
        if written > 0 { sent += written; continue }
        if written < 0 && errno == EINTR { continue }
        return false
    }
    return true
}

// A socks5 server of the test.
//
// It speaks both roads: the request for a udp relay, and the request for a
// tunnel of its own. It can be told to stay silent on the udp road, to
// refuse the tunnel, to answer with the id of another question, and to want
// a name and a password.
final class FakeSocks5TCPServer {
    private let lock = NSLock()
    private var running = false
    private var listener: Int32 = -1
    private var relaySocket: Int32 = -1
    private var port: UInt16 = 0
    private var udpPort: UInt16 = 0

    // what the server is told to do
    private let refuseTunnel: Bool
    private let wrongId: Bool
    private let needsAuth: Bool
    // whether the server opens the tunnel and then says nothing at all
    //
    // This is the way the road over tcp misses most often: the tunnel opens,
    // the question goes into it, and the resolver does not answer. Before,
    // this said nothing at all in the log.
    private let silentTunnel: Bool
    // whether the udp road answers late
    //
    // The road over udp is slow, but it does answer. The road over tcp is
    // asked at the same time as it when the two roads run together, so a
    // slow answer over udp is beaten by the answer over tcp and thrown away.
    private let slowUDP: Bool
    // whether the udp road answers at all
    private var answersUDP = false

    // what the server has seen
    private var tunnels = 0
    private var associates = 0
    private var authSeen = false
    private var askedOverTCP: [String] = []
    // how many questions came in over udp
    //
    // This is how a test knows that a question was not asked: an answer that
    // does not come and a question that was never asked look the same from
    // the outside.
    private var udpQuestions = 0

    init(refuseTunnel: Bool = false, wrongId: Bool = false, needsAuth: Bool = false,
         silentTunnel: Bool = false, slowUDP: Bool = false) {
        self.refuseTunnel = refuseTunnel
        self.wrongId = wrongId
        self.needsAuth = needsAuth
        self.silentTunnel = silentTunnel
        self.slowUDP = slowUDP
    }

    // the port the server listens on
    var listenPort: UInt16 { port }

    // the times a tunnel was asked for
    var tunnelCount: Int { lock.lock(); defer { lock.unlock() }; return tunnels }
    // the times a udp relay was asked for
    var associateCount: Int { lock.lock(); defer { lock.unlock() }; return associates }
    // the questions that came in over udp
    var udpQuestionCount: Int { lock.lock(); defer { lock.unlock() }; return udpQuestions }
    // whether the server was given a name and a password
    var sawAuth: Bool { lock.lock(); defer { lock.unlock() }; return authSeen }
    // the places the tunnels were opened to
    var tunnelDestinations: [String] { lock.lock(); defer { lock.unlock() }; return askedOverTCP }

    // whether the udp road answers
    func setAnswersUDP(_ value: Bool) {
        lock.lock()
        answersUDP = value
        lock.unlock()
    }

    func start() -> Bool {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { return false }
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(listener, 16) == 0 else {
            Darwin.close(listener); listener = -1
            return false
        }
        var taken = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &taken) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) }
        }
        port = UInt16(bigEndian: taken.sin_port)

        // the socket that carries the questions of the udp road
        relaySocket = socket(AF_INET, SOCK_DGRAM, 0)
        guard relaySocket >= 0 else { Darwin.close(listener); listener = -1; return false }
        var relayAddress = sockaddr_in()
        relayAddress.sin_family = sa_family_t(AF_INET)
        relayAddress.sin_port = 0
        relayAddress.sin_addr.s_addr = inet_addr("127.0.0.1")
        let relayBound = withUnsafePointer(to: &relayAddress) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(relaySocket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard relayBound == 0 else {
            Darwin.close(listener); Darwin.close(relaySocket)
            listener = -1; relaySocket = -1
            return false
        }
        var relayTaken = sockaddr_in()
        var relayLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &relayTaken) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(relaySocket, $0, &relayLength) }
        }
        udpPort = UInt16(bigEndian: relayTaken.sin_port)

        lock.lock()
        running = true
        lock.unlock()
        Thread.detachNewThread { [weak self] in self?.acceptLoop() }
        Thread.detachNewThread { [weak self] in self?.datagramLoop() }
        return true
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
        if listener >= 0 { Darwin.close(listener); listener = -1 }
        if relaySocket >= 0 { Darwin.close(relaySocket); relaySocket = -1 }
    }

    // The server stops taking connections, and its relay stays.
    //
    // This is the server that was there a moment ago and is not there now:
    // the road of the udp still goes out (the socket of the relay is open),
    // and the road of the tcp cannot even be opened.
    //
    // It is the shape of the proxy that goes away while the machine is busy:
    // the port answers for a while and then it does not.
    func stopListening() {
        let closing = listener
        listener = -1
        if closing >= 0 { Darwin.close(closing) }
    }

    private var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    // the connections that come in, each one on a thread of its own
    private func acceptLoop() {
        while isRunning {
            autoreleasepool {
                guard listener >= 0 else { return }
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                Thread.detachNewThread { [weak self] in self?.handle(client) }
            }
        }
    }

    private func handle(_ client: Int32) {
        // the greeting
        var greeting = [UInt8](repeating: 0, count: 2)
        guard readExactly(client, &greeting, 2) else { Darwin.close(client); return }
        let methods = Int(greeting[1])
        var offered = [UInt8](repeating: 0, count: methods)
        guard readExactly(client, &offered, methods) else { Darwin.close(client); return }
        var chosen: [UInt8] = [0x05, needsAuth ? 0x02 : 0x00]
        _ = writeAll(client, chosen)

        if needsAuth {
            // the name and the password (RFC 1929)
            var head = [UInt8](repeating: 0, count: 2)
            guard readExactly(client, &head, 2) else { Darwin.close(client); return }
            var name = [UInt8](repeating: 0, count: Int(head[1]))
            guard readExactly(client, &name, name.count) else { Darwin.close(client); return }
            var lengthOfPassword = [UInt8](repeating: 0, count: 1)
            guard readExactly(client, &lengthOfPassword, 1) else { Darwin.close(client); return }
            var password = [UInt8](repeating: 0, count: Int(lengthOfPassword[0]))
            guard readExactly(client, &password, password.count) else { Darwin.close(client); return }
            lock.lock(); authSeen = true; lock.unlock()
            var accepted: [UInt8] = [0x01, 0x00]
            _ = writeAll(client, accepted)
        }

        // the request
        var head = [UInt8](repeating: 0, count: 4)
        guard readExactly(client, &head, 4) else { Darwin.close(client); return }
        let command = head[1]
        let kind = head[3]
        var destination = ""
        switch kind {
        case 0x01:
            var address = [UInt8](repeating: 0, count: 4)
            guard readExactly(client, &address, 4) else { Darwin.close(client); return }
            destination = "\(address[0]).\(address[1]).\(address[2]).\(address[3])"
        case 0x03:
            var length = [UInt8](repeating: 0, count: 1)
            guard readExactly(client, &length, 1) else { Darwin.close(client); return }
            var name = [UInt8](repeating: 0, count: Int(length[0]))
            guard readExactly(client, &name, name.count) else { Darwin.close(client); return }
            destination = String(decoding: name, as: UTF8.self)
        default:
            Darwin.close(client); return
        }
        var portBytes = [UInt8](repeating: 0, count: 2)
        guard readExactly(client, &portBytes, 2) else { Darwin.close(client); return }

        if command == 0x03 {
            // the request for a udp relay: the address the relay listens on
            lock.lock(); associates += 1; lock.unlock()
            let reply: [UInt8] = [0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1,
                                  UInt8(udpPort >> 8), UInt8(udpPort & 0xFF)]
            _ = writeAll(client, reply)
            // the connection stays open: the relay keeps it
            var scratch = [UInt8](repeating: 0, count: 64)
            _ = Darwin.read(client, &scratch, scratch.count)
            Darwin.close(client)
            return
        }

        // the request for a tunnel
        lock.lock(); tunnels += 1; askedOverTCP.append(destination); lock.unlock()
        if refuseTunnel {
            let reply: [UInt8] = [0x05, 0x01, 0x00, 0x01, 0, 0, 0, 0, 0, 0]
            _ = writeAll(client, reply)
            Darwin.close(client)
            return
        }
        let reply: [UInt8] = [0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0]
        _ = writeAll(client, reply)

        // the question, with its two byte length in front
        var lengthBytes = [UInt8](repeating: 0, count: 2)
        guard readExactly(client, &lengthBytes, 2) else { Darwin.close(client); return }
        let length = (Int(lengthBytes[0]) << 8) | Int(lengthBytes[1])
        guard length > 0 else { Darwin.close(client); return }
        var query = [UInt8](repeating: 0, count: length)
        guard readExactly(client, &query, length) else { Darwin.close(client); return }

        if silentTunnel {
            // the tunnel is open and the resolver says nothing: the question
            // goes into the tunnel and the answer does not come back
            Thread.sleep(forTimeInterval: 2)
            Darwin.close(client)
            return
        }

        let out = dnsAnswer(for: Data(query), wrongId: wrongId)
        var framed: [UInt8] = [UInt8((out.count >> 8) & 0xFF), UInt8(out.count & 0xFF)]
        framed.append(contentsOf: out)
        _ = writeAll(client, framed)
        Darwin.close(client)
    }

    // the questions of the udp road
    private func datagramLoop() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while isRunning {
            autoreleasepool {
                var from = sockaddr_storage()
                var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let received = withUnsafeMutablePointer(to: &from) { pointer -> Int in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(relaySocket, &buffer, buffer.count, 0, $0, &length)
                    }
                }
                guard received > 10 else { return }
                lock.lock()
                let silent = !answersUDP
                udpQuestions += 1
                lock.unlock()
                // the question is swallowed: this is the road that loses
                // packets, and the test wants it to stay quiet
                if !silent {
                    // the header of a socks5 datagram is ten bytes
                    let payload = Data(buffer[10..<received])
                    let source = from
                    let sourceLength = length
                    var out = [UInt8]([0x00, 0x00, 0x00, 0x01, 127, 0, 0, 1,
                                       UInt8(buffer[8]), UInt8(buffer[9])])
                    out.append(contentsOf: dnsAnswer(for: payload))
                    if slowUDP {
                        // The answer comes late: the road over udp is slow, but
                        // it does answer.
                        //
                        // The wait is on a thread of its own, so that the
                        // loop of the datagrams goes on while the answer is on
                        // its way.
                        Thread.detachNewThread { [weak self] in
                            Thread.sleep(forTimeInterval: 0.7)
                            guard let self, self.isRunning else { return }
                            var target = source
                            withUnsafePointer(to: &target) { pointer in
                                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                    _ = sendto(self.relaySocket, out, out.count, 0, $0, sourceLength)
                                }
                            }
                        }
                    } else {
                        var target = source
                        withUnsafePointer(to: &target) { pointer in
                            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                _ = sendto(relaySocket, out, out.count, 0, $0, sourceLength)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - the question over tcp

let server = FakeSocks5TCPServer()
if server.start() {
    let client = Socks5DNSOverTCP(endpoint: Socks5RelayEndpoint(host: "127.0.0.1",
                                                                port: server.listenPort,
                                                                username: "",
                                                                password: ""))
    let asked = question(0x4711)
    let answer = client.ask(query: asked, destination: "8.8.8.8", port: 53, timeout: 2)
    t("a question over tcp is answered", answer != nil)
    t("the answer is about the question that was asked",
      answer.map { $0.count > 2 && $0[0] == asked[0] && $0[1] == asked[1] } ?? false)
    t("the tunnel was opened once", server.tunnelCount == 1)
    t("the tunnel was opened to the resolver that was asked",
      server.tunnelDestinations == ["8.8.8.8"])

    // a server that refuses the tunnel
    let refusing = FakeSocks5TCPServer(refuseTunnel: true)
    if refusing.start() {
        let refused = Socks5DNSOverTCP(endpoint: Socks5RelayEndpoint(host: "127.0.0.1",
                                                                       port: refusing.listenPort,
                                                                       username: "",
                                                                       password: ""))
        t("a server that refuses the tunnel gives no answer",
          refused.ask(query: asked, destination: "8.8.8.8", port: 53, timeout: 2) == nil)
        refusing.stop()
    } else {
        t("the server that refuses the tunnel starts", false)
    }

    // an answer that is about another question is not taken
    let confused = FakeSocks5TCPServer(wrongId: true)
    if confused.start() {
        let wrong = Socks5DNSOverTCP(endpoint: Socks5RelayEndpoint(host: "127.0.0.1",
                                                                   port: confused.listenPort,
                                                                   username: "",
                                                                   password: ""))
        t("an answer about another question is not taken",
          wrong.ask(query: asked, destination: "8.8.8.8", port: 53, timeout: 2) == nil)
        confused.stop()
    } else {
        t("the server that answers about another question starts", false)
    }

    // a server that wants a name and a password
    let guarded = FakeSocks5TCPServer(needsAuth: true)
    if guarded.start() {
        let withName = Socks5DNSOverTCP(endpoint: Socks5RelayEndpoint(host: "127.0.0.1",
                                                                      port: guarded.listenPort,
                                                                      username: "user",
                                                                      password: "secret"))
        t("a server that wants a name and a password gets them",
          withName.ask(query: asked, destination: "8.8.8.8", port: 53, timeout: 2) != nil)
        t("the server was given the name and the password", guarded.sawAuth)
        guarded.stop()
    } else {
        t("the server that wants a name and a password starts", false)
    }

    server.stop()
} else {
    t("the server of the test starts", false)
}

// MARK: - the name that the udp road does not answer

// This is the whole point of the tcp road.
//
// The udp road of a proxy loses packets. A name whose questions are all lost
// gets no answer, and it is answered by the resolver of this machine instead
// - the leak the remote mode is there to prevent.
//
// So the name is asked again over tcp when the udp road says nothing.
let relay = FakeSocks5TCPServer()
if relay.start() {
    var policy = DNSPolicy()
    policy.mode = .remote
    policy.remoteResolvers = ["127.0.0.1:53"]
    DNSRelayStore.shared.set([["host": "127.0.0.1",
                                "port": Int(relay.listenPort),
                                "username": "",
                                "password": ""]])

    // the udp road says nothing
    relay.setAnswersUDP(false)
    let started = ProcessInfo.processInfo.systemUptime
    let remote = RemoteDNS.answer(query: question(0x4712), name: "www.example.com", policy: policy)
    let took = ProcessInfo.processInfo.systemUptime - started
    t("a name that the udp road does not answer is answered over tcp", remote != nil)
    t("the answer is about the question that was asked",
      remote.map { $0.count > 2 && $0[0] == 0x47 && $0[1] == 0x12 } ?? false)
    t("a tunnel was opened for it", relay.tunnelCount == 1)
    // The road over udp of this section has one pair only, so it is done
    // after one round of two pairs' time: the road over tcp is asked then.
    t("the name was answered inside the budget of the name", took < 2.5)
    print(String(format: "  the name was answered in %.2f s", took))

    // the udp road answers: the tcp road is not needed
    let tunnelsBefore = relay.tunnelCount
    relay.setAnswersUDP(true)
    let secondStarted = ProcessInfo.processInfo.systemUptime
    let second = RemoteDNS.answer(query: question(0x4713), name: "www.example.org", policy: policy)
    let secondTook = ProcessInfo.processInfo.systemUptime - secondStarted
    t("a name that the udp road answers is answered", second != nil)
    t("no tunnel was opened for it", relay.tunnelCount == tunnelsBefore)
    t("it was answered at once", secondTook < 0.5)
    print(String(format: "  the name was answered in %.2f s", secondTook))

    relay.stop()
} else {
    t("the server of the test starts", false)
}

// MARK: - the name that a server that is not there must not eat

// Two servers: one that is there, and one that is not there.
//
// The server that is not there was there a moment ago: the relay of it is
// open, so the road of the udp still goes out and comes back with no answer -
// and the road of the tcp cannot even be opened.
//
// A name that is asked of it must not be lost. The question goes to the
// server that is there, and the server that is not there is left alone for a
// while, so that the next name does not pay a timeout for it again.
let gone = FakeSocks5TCPServer()
let there = FakeSocks5TCPServer()
if gone.start(), there.start() {
    var policy = DNSPolicy()
    policy.mode = .remote
    policy.remoteResolvers = ["127.0.0.1:53"]
    gone.setAnswersUDP(false)
    there.setAnswersUDP(false)
    DNSRelayStore.shared.set([["host": "127.0.0.1",
                                "port": Int(gone.listenPort),
                                "username": "",
                                "password": ""],
                               ["host": "localhost",
                                "port": Int(there.listenPort),
                                "username": "",
                                "password": ""]])

    // the first question: the server that is going to go away is there, and
    // the name is answered by it
    let first = RemoteDNS.answer(query: question(0x4714), name: "first.example.com", policy: policy)
    t("the name is answered while the server is there", first != nil)

    // the server goes away: its relay stays, its listener does not
    gone.stopListening()

    // the second question: the server that is not there must not eat the name
    let second = RemoteDNS.answer(query: question(0x4715), name: "second.example.com", policy: policy)
    t("the name is answered by the server that is there", second != nil)
    t("the server that is there was asked over tcp", there.tunnelCount >= 1)

    // the third question: the server that is not there is left alone
    let tunnelsBefore = gone.tunnelCount
    let third = RemoteDNS.answer(query: question(0x4716), name: "third.example.com", policy: policy)
    t("the name is answered without the server that is not there", third != nil)
    t("the server that is not there is not asked again", gone.tunnelCount == tunnelsBefore)

    gone.stop()
    there.stop()
} else {
    t("the servers of the test start", false)
}

// MARK: - the road that answered

// The road over tcp had no count of its own.
//
// In thirteen hours of the machine on the twenty fourth of November 2026 the
// log had 1748 lines that said a question went over tcp, one line about a
// server that did not answer the request for a tunnel, and not one line that
// said the road had answered. The names of the other side of the world were
// answered by the road over udp or by the road over tcp, and the log could not
// say which of the two it was.
//
// So the answer carries the road it came in on, and the book of the road over
// tcp says how many names each of the two roads answered.
DNSTCPBook.shared.reset()

let voiced = FakeSocks5TCPServer()
if voiced.start() {
    var policy = DNSPolicy()
    policy.mode = .remote
    policy.remoteResolvers = ["127.0.0.1:53"]
    DNSRelayStore.shared.set([["host": "127.0.0.1",
                                "port": Int(voiced.listenPort),
                                "username": "",
                                "password": ""]])

    // the road over udp answers
    voiced.setAnswersUDP(true)
    var udpRoad = ""
    let overUDP = RemoteDNS.answer(query: question(0x4720), name: "udp.example.com", policy: policy,
                                    onTheRoad: { udpRoad = $0.label })
    t("a name that the udp road answers is answered", overUDP != nil)
    t("the name is said to have come over the udp road", udpRoad == "over udp")

    // the road over udp says nothing: the same question goes over tcp
    voiced.setAnswersUDP(false)
    var tcpRoad = ""
    let overTCP = RemoteDNS.answer(query: question(0x4721), name: "tcp.example.com", policy: policy,
                                    onTheRoad: { tcpRoad = $0.label })
    t("a name that the udp road does not answer is answered over tcp", overTCP != nil)
    t("the name is said to have come over the tcp road", tcpRoad == "over tcp")

    let book = DNSTCPBook.shared.summary()
    // The extension does not count the names any more.
    //
    // It cannot know whether the program that asked got the answer: the
    // provider waits three seconds for the extension to come back, and an
    // answer that arrives after that is an answer the program never got - it
    // was given the answer of the resolver of this machine, which is the leak
    // the remote mode is there to prevent.
    //
    // On the twenty fourth of November 2026, over fifteen minutes of a busy
    // machine, ninety names were counted that the program never received, and
    // twenty five of them were over tcp. The one that hands the answer to the
    // program is the one that counts it.
    t("the extension does not count the names: only the one that hands the answer over knows that the program got it",
      book.contains("0 by the udp road, 0 by the tcp road"))
    t("the book says the pair of the tunnel and the resolver that went over tcp",
      book.contains("127.0.0.1:\(voiced.listenPort) -> 127.0.0.1:53"))
    t("the book says that the pair was asked once and answered once",
      book.contains("127.0.0.1:\(voiced.listenPort) -> 127.0.0.1:53 1 asked, 1 answered"))

    voiced.stop()
} else {
    t("the server of the test starts", false)
}

// MARK: - why the road did not answer

// Every way of not answering is written down.
//
// The two ways that happen most - the question could not be written, and the
// answer did not come in time - said nothing at all before. The extension
// could not tell a road that is broken from a resolver that does not answer,
// and the log could not say which of the pairs of a tunnel was the quiet one.
DNSTCPBook.shared.reset()

// a server that is not there at all
let emptyServer = FakeSocks5TCPServer()
var emptyPort: UInt16 = 0
if emptyServer.start() {
    emptyPort = emptyServer.listenPort
    emptyServer.stop()
}
if emptyPort != 0 {
    let absent = Socks5DNSOverTCP(endpoint: Socks5RelayEndpoint(host: "127.0.0.1",
                                                                  port: emptyPort,
                                                                  username: "",
                                                                  password: ""))
    t("a server that is not there gives no answer",
      absent.ask(query: question(0x4722), destination: "8.8.8.8", port: 53, timeout: 2) == nil)
} else {
    t("the server that is not there starts", false)
}

// a server that refuses the tunnel
let refusingServer = FakeSocks5TCPServer(refuseTunnel: true)
if refusingServer.start() {
    let refusing = Socks5DNSOverTCP(endpoint: Socks5RelayEndpoint(host: "127.0.0.1",
                                                                    port: refusingServer.listenPort,
                                                                    username: "",
                                                                    password: ""))
    t("a server that refuses the tunnel gives no answer",
      refusing.ask(query: question(0x4723), destination: "8.8.8.8", port: 53, timeout: 2) == nil)
    refusingServer.stop()
} else {
    t("the server that refuses the tunnel starts", false)
}

// a server that opens the tunnel and then says nothing
let muteServer = FakeSocks5TCPServer(silentTunnel: true)
if muteServer.start() {
    let mute = Socks5DNSOverTCP(endpoint: Socks5RelayEndpoint(host: "127.0.0.1",
                                                                port: muteServer.listenPort,
                                                                username: "",
                                                                password: ""))
    t("a server that opens the tunnel and says nothing gives no answer",
      mute.ask(query: question(0x4724), destination: "8.8.8.8", port: 53, timeout: 0.6) == nil)
    muteServer.stop()
} else {
    t("the server that says nothing starts", false)
}

// an answer that is about another question
let confusedServer = FakeSocks5TCPServer(wrongId: true)
if confusedServer.start() {
    let confused = Socks5DNSOverTCP(endpoint: Socks5RelayEndpoint(host: "127.0.0.1",
                                                                   port: confusedServer.listenPort,
                                                                   username: "",
                                                                   password: ""))
    t("an answer about another question gives no answer",
      confused.ask(query: question(0x4725), destination: "8.8.8.8", port: 53, timeout: 2) == nil)
    confusedServer.stop()
} else {
    t("the server that answers about another question starts", false)
}

let reasons = DNSTCPBook.shared.summary()
t("the reason that the connection could not be opened is written down",
  reasons.contains("the connection could not be opened"))
t("the reason that the tunnel was refused is written down",
  reasons.contains("the server refused the tunnel"))
t("the reason that the answer did not come in time is written down",
  reasons.contains("the answer did not come in time"))
t("the reason that the answer was about another question is written down",
  reasons.contains("the answer was about another question"))
t("every pair that missed is said with the pair it belongs to",
  reasons.contains("-> 8.8.8.8:53"))

// MARK: - the shape of the change in the sources

let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
let remoteSource = (try? String(contentsOf: extensionDir.appendingPathComponent("RemoteDNS.swift"),
                                 encoding: .utf8)) ?? ""
let tcpSource = (try? String(contentsOf: extensionDir.appendingPathComponent("Socks5DNSOverTCP.swift"),
                              encoding: .utf8)) ?? ""
let providerSource = (try? String(contentsOf: extensionDir.appendingPathComponent("DNSProxyProvider.swift"),
                                   encoding: .utf8)) ?? ""
t("the source of the remote dns is there", !remoteSource.isEmpty)
t("the source of the dns over tcp is there", !tcpSource.isEmpty)
t("the source of the provider is there", !providerSource.isEmpty)
t("the answer of the road over udp is marked as the answer of that road",
  remoteSource.contains("road: .udp"))
t("the answer of the road over tcp is marked as the answer of that road",
  remoteSource.contains("road: .tcp"))
t("the road that answered is told to the one that asked",
  remoteSource.contains("onTheRoad"))
// The counting of the names is not done by the extension.
//
// The extension cannot know whether the program that asked got the answer:
// the provider waits three seconds for the extension to come back, and an
// answer that arrives after that never reaches the program - it was given
// the answer of the resolver of this machine, which is the leak the remote
// mode is there to prevent.
//
// On the twenty fourth of November 2026, over fifteen minutes of a busy
// machine, ninety names were counted that the program never received, and
// twenty five of them were over tcp.
t("the extension does not count the names for the road",
  !remoteSource.contains("DNSTCPBook.shared.noteName"))
t("the one that hands the answer to the program counts it",
  providerSource.components(separatedBy: "DNSTCPBook.shared.noteName(overTCP: kind == .tcp)").count == 2)
// The counting has to be after the answer is in hand: a name that the
// program never got is not a name that was saved.
//
// The answer is in hand where the counting happens: the function that counts
// the name gets the answer of the road, and the guard that says there is one
// is the first thing it does. Before, the answer was read out of a box and
// the guard said so; the answer comes the same way and the guard is in the
// same place.
let answerInHand = providerSource.range(of: "guard let answer else { return nil }")
let theCounting = providerSource.range(of: "DNSTCPBook.shared.noteName")
t("the counting is done after the answer is in hand",
  answerInHand != nil && theCounting != nil && answerInHand!.lowerBound < theCounting!.lowerBound)
// The counting has to be after the guard that says the answer is a response
// at all: a message that is not a response never goes back to the program,
// and a name counted for it is a name the program never got.
let isAResponse = providerSource.range(of: "guard let remote = DNSParser.remoteAnswer(answer)")
t("the counting is done after the answer is known to be a response",
  isAResponse != nil && theCounting != nil && isAResponse!.lowerBound < theCounting!.lowerBound)
// The line of the answer is written before the name is counted: the book and
// the log are then never apart, and every name the book counts is a name
// the log shows.
let theAnswerLine = providerSource.range(of: "DNS answer from the proxy: \\(domain)")
t("the line of the answer is written before the name is counted",
  theAnswerLine != nil && theCounting != nil && theAnswerLine!.lowerBound < theCounting!.lowerBound)
t("every way of not answering goes through one place",
  tcpSource.contains("private func fail(_ pair: String, _ reason: String,"))
t("the answer that did not come in time is one of the reasons",
  tcpSource.contains("the answer did not come in time"))
t("the book of the road over tcp is written into the status of the provider",
  providerSource.contains("DNS road over tcp: "))
t("the answer says which road it came in on",
  providerSource.contains("(\\(road))"))

// MARK: - the tcp road is the fallback of the udp road

// The two roads used to run at the same time.
//
// The question was asked over tcp half a second after it went out over udp,
// while the udp road was still waiting for its answer. Measured on this
// machine over fifteen minutes: fifty six questions went over tcp, forty two
// of them were answered, and only two names came from them - the other forty
// answers arrived after the udp road had answered and were thrown away.
//
// Now the udp road has a window of its own, and the tcp road is asked when
// that window is over and nothing came back.
DNSTCPBook.shared.reset()

// The slow road over udp.
//
// The answer over udp comes after seven hundred milliseconds: the road over
// udp is slow, but it does answer. When the two roads run together, the
// question goes over tcp after five hundred milliseconds, the answer over
// tcp comes first, and the answer of the udp road is thrown away.
//
// The policy of this test has four resolvers, so the udp road has four pairs
// to ask and is busy for two rounds: the road over tcp is asked when the udp
// road is done, and the answer of the udp road is there before that.
let slow = FakeSocks5TCPServer(slowUDP: true)
if slow.start() {
    var policy = DNSPolicy()
    policy.mode = .remote
    policy.remoteResolvers = ["127.0.0.1:53", "1.1.1.1:53", "8.8.8.8:53", "9.9.9.9:53"]
    DNSRelayStore.shared.set([["host": "127.0.0.1",
                                "port": Int(slow.listenPort),
                                "username": "",
                                "password": ""]])
    slow.setAnswersUDP(true)
    var slowRoad = ""
    let slowAnswer = RemoteDNS.answer(query: question(0x4730), name: "slow.example.com", policy: policy,
                                       onTheRoad: { slowRoad = $0.label })
    t("a name that the udp road answers late is answered", slowAnswer != nil)
    t("no tunnel was opened over tcp for it", slow.tunnelCount == 0)
    t("the name is said to have come over the udp road", slowRoad == "over udp")
    t("the tcp road was not started at all",
      DNSTCPBook.shared.summary().contains("the road was started 0 time(s)"))
    slow.stop()
} else {
    t("the server that answers late starts", false)
}

// The road over udp that says nothing.
//
// The name is answered over tcp, but only after the road over udp is done:
// the two roads do not run at the same time.
//
// The road over udp is done when all of its pairs were asked and gave up, or
// when the window of the road over udp is over - whichever comes first. With
// the four pairs of the test that is two rounds of two pairs, so the road
// over tcp is asked after about a second and a fifth. When the two roads ran
// together it was asked after half a second, while the road over udp was
// still waiting.
DNSTCPBook.shared.reset()

let mute = FakeSocks5TCPServer()
if mute.start() {
    var policy = DNSPolicy()
    policy.mode = .remote
    policy.remoteResolvers = ["127.0.0.1:53", "1.1.1.1:53", "8.8.8.8:53", "9.9.9.9:53"]
    DNSRelayStore.shared.set([["host": "127.0.0.1",
                                "port": Int(mute.listenPort),
                                "username": "",
                                "password": ""]])
    mute.setAnswersUDP(false)
    let started = Date()
    var muteRoad = ""
    let muteAnswer = RemoteDNS.answer(query: question(0x4731), name: "mute.example.com", policy: policy,
                                       onTheRoad: { muteRoad = $0.label })
    let took = Date().timeIntervalSince(started)
    t("a name that the udp road does not answer is answered over tcp", muteAnswer != nil)
    t("the name is said to have come over the tcp road", muteRoad == "over tcp")
    t("a tunnel was opened over tcp for it", mute.tunnelCount >= 1)
    t("the tcp road was started once",
      DNSTCPBook.shared.summary().contains("the road was started 1 time(s)"))
    // The road over tcp was asked only after the road over udp was done: it
    // was asked after half a second when the two roads ran together.
    t("the tcp road was asked only after the road over udp was done", took >= 1.1)
    t("the name was answered inside the budget of the name", took < 2.5)
    print(String(format: "  the name was answered in %.2f s", took))
    mute.stop()
} else {
    t("the server that says nothing starts", false)
}

// The shape of the change in the sources.
let callsOfTheTCP = remoteSource.components(separatedBy: "RemoteDNS.askOverTCP(query: query").count - 1
t("the road over tcp is asked in one place only", callsOfTheTCP == 1)
t("the old hedge is gone", !remoteSource.contains("hedgeAfter"))
t("the whole budget of the name is written down",
  remoteSource.contains("private static let nameBudget: TimeInterval ="))
t("the budget of the name is the number it was",
  remoteSource.contains("RemoteDNS.openWait + RemoteDNS.answerWait + 0.5"))
t("the window of the road over udp is the budget of one pair",
  remoteSource.contains("private static let udpWindow: TimeInterval = RemoteDNS.answerWait"))
t("the budget of the road over tcp is what is left of the budget of the name",
  remoteSource.contains("private static let tcpBudget: TimeInterval = RemoteDNS.nameBudget - RemoteDNS.udpWindow"))
t("the window of the road over udp is the window of the udp road",
  remoteSource.contains("RemoteDNS.udpWindow"))
t("the pairs of the udp road are given the window of the udp road",
  remoteSource.contains("deadline: udpDeadline"))
t("the wait of a round never goes past the window of the udp road",
  remoteSource.contains("RemoteDNS.pairSlice), udpDeadline"))
t("the book says how many times the road was started",
  tcpSource.contains("the road was started \\(fallbacks) time(s)"))

// MARK: - who counts the names

// The names are counted by the one that hands the answer to the program.
//
// The extension used to count a name as soon as it had an answer in its own
// box. The provider waits three seconds for the extension to come back, and
// an answer that arrives after that is an answer the program never got: it
// was given the answer of the resolver of this machine, which is the leak
// the remote mode is there to prevent.
//
// Measured on the twenty fourth of November 2026, over fifteen minutes of a
// busy machine: the book said 2244 names and the answer lines of the log
// said 2154 - ninety names counted that the program never received, and
// twenty five of them over tcp. The book said twenty eight names came from
// the tcp road and the log said three.
//
// The check of this section is the shape of the change: the extension must
// not count, the provider must, and the counting must be after the answer is
// in hand.
t("the extension does not count the names",
  !remoteSource.contains("DNSTCPBook.shared.noteName"))
t("the provider counts the names",
  providerSource.components(separatedBy: "DNSTCPBook.shared.noteName(overTCP: kind == .tcp)").count == 2)
let inHand = providerSource.range(of: "guard let answer else { return nil }")
let counted = providerSource.range(of: "DNSTCPBook.shared.noteName")
t("the counting is after the answer is in hand",
  inHand != nil && counted != nil && inHand!.lowerBound < counted!.lowerBound)
// The counting is after the guard that says the answer is a response at all:
// a message that is not a response never goes back to the program.
let knownToBeAResponse = providerSource.range(of: "guard let remote = DNSParser.remoteAnswer(answer)")
t("the counting is after the answer is known to be a response",
  knownToBeAResponse != nil && counted != nil && knownToBeAResponse!.lowerBound < counted!.lowerBound)
// The line of the answer is written before the name is counted: the book and
// the log are then never apart, and every name the book counts is a name the
// log shows.
let answerLine = providerSource.range(of: "DNS answer from the proxy: \\(domain)")
t("the line of the answer is written before the name is counted",
  answerLine != nil && counted != nil && answerLine!.lowerBound < counted!.lowerBound)
// The name of the line falls back to the name that was asked when the answer
// carries none: a name that is counted is a name that is in the log.
t("the line of the answer always has a name",
  providerSource.contains("let domain = remote.name ?? name"))
t("the road is kept as the road and not as its name",
  providerSource.contains("private var road: DNSRoad?"))
t("the road is handed over as the road",
  remoteSource.contains("onTheRoad: ((DNSRoad) -> Void)?"))
t("the provider keeps the road of the answer",
  providerSource.contains("onTheRoad: { road in box.setRoad(road) })"))

// The book of the road still has the place for the names, and it is the
// provider that fills it now.
DNSTCPBook.shared.reset()
DNSTCPBook.shared.noteName(overTCP: false)
DNSTCPBook.shared.noteName(overTCP: false)
DNSTCPBook.shared.noteName(overTCP: true)
let countedBook = DNSTCPBook.shared.summary()
t("the book counts the names that are given to it",
  countedBook.contains("2 by the udp road, 1 by the tcp road"))
DNSTCPBook.shared.reset()
t("the book is empty again",
  DNSTCPBook.shared.summary().contains("0 by the udp road, 0 by the tcp road"))

// MARK: - the question that is too late

// The provider hands a question out and waits three seconds for it.
//
// A question that has waited longer than that in a queue is a question whose
// answer nobody will get: the provider gave up long ago, and the program was
// given the answer of the resolver of this machine instead. Asking it is work
// for nothing - and when the machine is busy, there is a great deal of that
// work.
//
// The wait used to be measured from the log of the machine after the fact, and
// the numbers were only there when somebody looked for them. Now the wait is
// counted while it happens, and a question that is already too late is not
// asked at all.
//
// Measured on the twenty fourth of November 2026, over fifteen minutes of a
// busy machine: the questions waited 0.00 seconds at the middle when the
// machine was healthy and 36.55 seconds at the middle when it was sick, and
// 99% of the names went out after the three seconds of the provider were long
// gone.
//
// The server of the test counts the questions it is asked over udp: an answer
// that does not come and a question that was never asked look the same from
// the outside, and the test has to be able to tell them apart.
let lateServer = FakeSocks5TCPServer()
if lateServer.start() {
    var policy = DNSPolicy()
    policy.mode = .remote
    policy.remoteResolvers = ["127.0.0.1:53"]
    DNSRelayStore.shared.set([["host": "127.0.0.1",
                                "port": Int(lateServer.listenPort),
                                "username": "",
                                "password": ""]])

    DNSQueueBook.shared.reset()

    // A question that is handed out now: it goes out and it is answered.
    let questionsBefore = lateServer.udpQuestionCount
    let onTime = RemoteDNS.answer(query: question(0x4740), name: "ontime.example.com",
                                   policy: policy, dispatchedAt: Date())
    t("the question that is handed out now is answered", onTime != nil)
    t("the question that is handed out now really goes out",
      lateServer.udpQuestionCount > questionsBefore)
    t("the book says the question went out",
      DNSQueueBook.shared.summary().contains("1 question(s)"))
    t("the book says that no question was too late yet",
      DNSQueueBook.shared.summary().contains("0 of them were already too late"))

    // A question that was handed out ten seconds ago: the provider gave up
    // long ago, and the question is not asked at all.
    let questionsBeforeLate = lateServer.udpQuestionCount
    let tunnelsBefore = lateServer.tunnelCount
    let late = RemoteDNS.answer(query: question(0x4741), name: "late.example.com",
                                 policy: policy,
                                 dispatchedAt: Date().addingTimeInterval(-10))
    t("the question that was too late has no answer", late == nil)
    t("the question that was too late was not asked at all",
      lateServer.udpQuestionCount == questionsBeforeLate)
    t("the tcp road was not asked for it either",
      lateServer.tunnelCount == tunnelsBefore)
    t("the book says the question was already too late",
      DNSQueueBook.shared.summary().contains("1 of them were already too late"))
    t("the book says how long the question waited",
      DNSQueueBook.shared.summary().contains("they waited"))
    t("the book says the wait in the queue of the provider",
      DNSQueueBook.shared.summary().contains("the wait in the queue of the provider"))
    t("the book says the wait in the queue of the relay",
      DNSQueueBook.shared.summary().contains("the wait in the queue of the relay"))

    // The shape of the change: the moment of the question is handed over, the
    // budget of the provider is the budget of the book, and the wait is said
    // in the status of the provider.
    //
    // The moment is not written down with a clock any more: the gate of the
    // queue writes it down, because the gate is the thing that has to say how
    // long the question waited there. The provider takes the moment from the
    // gate and gives it to the gate again, and that is where the wait is
    // measured.
    t("the provider writes down the moment the question was handed out",
      providerSource.contains("guard let dispatchedAt = DNSQueueGate.provider.enter()")
        && providerSource.contains("DNSQueueGate.provider.start(at: dispatchedAt)"))
    t("the provider tells the moment to the extension",
      providerSource.contains("dispatchedAt: dispatchedAt"))
    t("the extension takes the moment of the question",
      remoteSource.contains("dispatchedAt: Date? = nil"))
    t("the budget of the provider is the budget of the book of the wait",
      providerSource.contains("remoteWait: TimeInterval = DNSQueueBook.budget"))
    t("the question that is too late is not asked",
      remoteSource.contains("if box.isTooLate { return }"))
    t("the wait of the question is counted while it happens",
      remoteSource.contains("DNSQueueBook.shared.note(waited: waited, providerWait: providerWait)"))
    t("the wait is said in the status of the provider",
      providerSource.contains("DNS queue of the questions: "))

    DNSQueueBook.shared.reset()
    t("the book of the wait is empty again",
      DNSQueueBook.shared.summary().contains("0 question(s)")
        && DNSQueueBook.shared.summary().contains("0 of them were already too late"))

    lateServer.stop()
} else {
    t("the server of the test starts", false)
}

if fails > 0 {
    print("socks5 dns tests: \(fails) FAILED")
    exit(1)
} else {
    print("socks5 dns tests: ALL PASS")
}
