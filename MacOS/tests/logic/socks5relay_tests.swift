// Socks5UDPRelay: the header of a datagram that carries a dns query through a
// socks5 server, the reading of an answer back, and the questions that go
// through a relay that is really open. Compiled as main.swift by run.sh.
import Foundation
import Darwin

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// the header of a datagram to an address of this network
if let header = Socks5UDPRelay.udpHeader(destination: "1.1.1.1", port: 53) {
    let b = [UInt8](header)
    t("the header of an ipv4 address is ten bytes", header.count == 10)
    t("the header is not a fragment", b[0] == 0 && b[1] == 0 && b[2] == 0)
    t("the header says ipv4", b[3] == 0x01)
    t("the header carries the address", b[4] == 1 && b[5] == 1 && b[6] == 1 && b[7] == 1)
    t("the header carries the port", b[8] == 0 && b[9] == 53)
} else {
    t("the header of an ipv4 address is built", false)
}

// the header of a datagram to an address of the next network
if let header = Socks5UDPRelay.udpHeader(destination: "2606:4700:4700::1111", port: 5353) {
    let b = [UInt8](header)
    t("the header of an ipv6 address is 22 bytes", header.count == 22)
    t("the header says ipv6", b[3] == 0x04)
    t("the header carries the port of ipv6", b[20] == 0x14 && b[21] == 0xE9)
} else {
    t("the header of an ipv6 address is built", false)
}

// a name cannot be carried in the header: the servers that are common do not
// accept one
t("a name has no header", Socks5UDPRelay.udpHeader(destination: "one.one.one.one", port: 53) == nil)
t("an empty address has no header", Socks5UDPRelay.udpHeader(destination: "", port: 53) == nil)

// the answer of a relay comes back without its header
var datagram = Data([0x00, 0x00, 0x00, 0x01, 1, 1, 1, 1, 0, 53])
datagram += Data([0x12, 0x34, 0x81, 0x80])
if let payload = Socks5UDPRelay.stripUDPHeader(datagram) {
    t("the answer comes back without the header", payload == Data([0x12, 0x34, 0x81, 0x80]))
} else {
    t("the answer comes back without the header", false)
}

// an answer that came with a name in the header
var named = Data([0x00, 0x00, 0x00, 0x03, 3])
named += Data("dns".utf8)
named += Data([0x00, 53])
named += Data([0x12, 0x34])
if let payload = Socks5UDPRelay.stripUDPHeader(named) {
    t("an answer with a name in the header is read", payload == Data([0x12, 0x34]))
} else {
    t("an answer with a name in the header is read", false)
}

// a datagram that is too short for a header
t("a short datagram has no answer", Socks5UDPRelay.stripUDPHeader(Data([0x00, 0x00])) == nil)
t("a datagram of an unknown kind has no answer", Socks5UDPRelay.stripUDPHeader(Data([0x00, 0x00, 0x00, 0x09, 1, 2, 3])) == nil)

// the address of a server
let endpoint = Socks5RelayEndpoint(host: "127.0.0.1", port: 9991, username: "", password: "")
t("the address of a server names it", endpoint.address == "127.0.0.1:9991")
t("two servers are the same when they are the same",
  endpoint == Socks5RelayEndpoint(host: "127.0.0.1", port: 9991, username: "", password: ""))
t("two servers are not the same when they are not",
  endpoint != Socks5RelayEndpoint(host: "127.0.0.1", port: 9992, username: "", password: ""))

// MARK: - a relay that is really open

// The port of the resolver decides how long the answer takes: one answers at
// once, the other waits a moment.
let fastPort: UInt16 = 5354
let slowPort: UInt16 = 5353
// The port of the resolver that loses the first question.
//
// Every tenth datagram on this road is lost, and the loss is behind the proxy.
// The question is therefore sent again when the first one is not answered.
let flakyPort: UInt16 = 5355
// The port of the resolver that takes a moment - less than a second, and more
// than the wait a question used to have for a socket.
//
// It is the port that tells a waiting question from a dropped one: the socket
// of a question that is at work comes back between the two waits.
let mediumPort: UInt16 = 5356

// a dns question for a name
func question(_ id: UInt16, _ name: String) -> Data {
    var bytes: [UInt8] = [
        UInt8(id >> 8), UInt8(id & 0xFF),
        0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    ]
    for label in name.split(separator: ".") {
        bytes.append(UInt8(label.count))
        bytes.append(contentsOf: Array(label.utf8))
    }
    bytes.append(0)
    bytes += [0x00, 0x01, 0x00, 0x01]     // QTYPE A, QCLASS IN
    return Data(bytes)
}

// the answer to a question: the same id and one A record
func answer(to query: Data) -> Data {
    var bytes = [UInt8](query)
    bytes[2] = 0x81
    bytes[3] = 0x80
    bytes[6] = 0x00
    bytes[7] = 0x01                     // one answer
    bytes += [0xC0, 0x0C,               // the name of the question
              0x00, 0x01, 0x00, 0x01,   // TYPE A, CLASS IN
              0x00, 0x00, 0x00, 0x3C,   // the time to live
              0x00, 0x04,               // the length of the address
              1, 2, 3, 4]               // the address
    return Data(bytes)
}

// the port a socket is bound to
func portOf(_ fd: Int32) -> UInt16 {
    var address = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ok = withUnsafeMutablePointer(to: &address) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            getsockname(fd, $0, &length)
        }
    }
    return ok == 0 ? UInt16(bigEndian: address.sin_port) : 0
}

// A socks5 server that can carry udp.
//
// It does the greeting and the request for a udp relay, and then it answers
// the questions that come in as datagrams. How long it waits before the
// answer is taken from the port of the resolver that is asked.
final class FakeSocks5Server {
    // the queue the answers are given on
    static let answers = DispatchQueue(label: "test.socks5.answers", qos: .userInitiated, attributes: .concurrent)
    private(set) var tcpPort: UInt16 = 0
    private(set) var udpPort: UInt16 = 0
    private var listener: Int32 = -1
    private var relaySocket: Int32 = -1
    private var running = true
    private let lock = NSLock()
    // How many questions came in for every port.
    //
    // It says whether a question was sent again: a resolver that loses the
    // first question has to be asked a second time.
    private var questionCount: [UInt16: Int] = [:]

    // How many questions came in for a port.
    func questionsFor(_ port: UInt16) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return questionCount[port] ?? 0
    }

    func start() -> Bool {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { return false }
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(listener, 8) == 0 else { return false }
        tcpPort = portOf(listener)

        relaySocket = socket(AF_INET, SOCK_DGRAM, 0)
        guard relaySocket >= 0 else { return false }
        var relayAddress = sockaddr_in()
        relayAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        relayAddress.sin_family = sa_family_t(AF_INET)
        relayAddress.sin_port = 0
        relayAddress.sin_addr.s_addr = inet_addr("127.0.0.1")
        let relayBound = withUnsafePointer(to: &relayAddress) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(relaySocket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard relayBound == 0 else { return false }
        udpPort = portOf(relaySocket)

        Thread.detachNewThread { [weak self] in
            self?.acceptLoop()
        }
        Thread.detachNewThread { [weak self] in
            self?.datagramLoop()
        }
        return true
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
        if listener >= 0 { Darwin.close(listener); listener = -1 }
        if relaySocket >= 0 { Darwin.close(relaySocket); relaySocket = -1 }
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    // The connections that come in. Each one is greeted on a thread of its
    // own, so that a second connection can be taken while the first is open.
    private func acceptLoop() {
        while isRunning {
            autoreleasepool {
                guard listener >= 0 else { return }
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                Thread.detachNewThread { [weak self] in
                    self?.handle(client)
                }
            }
        }
    }

    // the greeting and the request for a udp relay
    private func handle(_ client: Int32) {
        var greeting = [UInt8](repeating: 0, count: 2)
        guard read(client, &greeting, 2) == 2 else { Darwin.close(client); return }
        let methods = Int(greeting[1])
        var offered = [UInt8](repeating: 0, count: methods)
        guard read(client, &offered, methods) == methods else { Darwin.close(client); return }
        var chosen: [UInt8] = [0x05, 0x00]
        _ = write(client, &chosen, 2)

        var request = [UInt8](repeating: 0, count: 10)
        guard read(client, &request, 10) == 10 else { Darwin.close(client); return }
        // the answer: the address the relay listens on
        var reply: [UInt8] = [0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1,
                              UInt8(udpPort >> 8), UInt8(udpPort & 0xFF)]
        _ = write(client, &reply, reply.count)

        // the connection stays open until the relay closes it
        var scratch = [UInt8](repeating: 0, count: 64)
        _ = Darwin.read(client, &scratch, scratch.count)
        Darwin.close(client)
    }

    // The questions that come in as datagrams.
    //
    // Every question is answered on a thread of its own: a name that takes a
    // moment must not hold up the names that come after it, or the test
    // would measure the server of the test and not the relay.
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
                // the header of a socks5 datagram: reserved, the kind of the
                // address, the address, the port
                let destinationPort = (UInt16(buffer[8]) << 8) | UInt16(buffer[9])
                let payload = Data(buffer[10..<received])
                lock.lock()
                questionCount[destinationPort, default: 0] += 1
                let count = questionCount[destinationPort] ?? 0
                lock.unlock()
                // The resolver that loses the first question: the question
                // goes out and the answer does not come back. That is what
                // happens to every tenth datagram on this road.
                if destinationPort == flakyPort && count == 1 { return }
                // The address of the one that asked is copied into a constant.
                // A variable would be captured by the block below, and the
                // block runs after the loop has gone on: every answer would
                // then go to the address of the last question, and only that
                // one would ever be answered.
                let source = from
                let sourceLength = length

                // A queue of its own: the tasks of the global queue share
                // their threads with the tasks of the test, and eight
                // questions that wait a second each would then be run one
                // after the other. The test would measure the queue of the
                // system and not the relay.
                FakeSocks5Server.answers.async { [weak self] in
                    guard let self, self.isRunning else { return }
                    // a resolver that is not one of ours gets no answer at all
                    guard destinationPort == fastPort || destinationPort == slowPort
                        || destinationPort == flakyPort || destinationPort == mediumPort else { return }
                    if destinationPort == slowPort {
                        // a name that no resolver answers: the answer takes a moment
                        Thread.sleep(forTimeInterval: 1.0)
                    }
                    if destinationPort == mediumPort {
                        // an answer that comes while a question is waiting for a socket
                        Thread.sleep(forTimeInterval: 0.45)
                    }
                    guard self.isRunning else { return }
                    var out = [UInt8]([0x00, 0x00, 0x00, 0x01, 127, 0, 0, 1,
                                       UInt8(destinationPort >> 8), UInt8(destinationPort & 0xFF)])
                    out.append(contentsOf: answer(to: payload))
                    var target = source
                    withUnsafePointer(to: &target) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            _ = sendto(self.relaySocket, out, out.count, 0, $0, sourceLength)
                        }
                    }
                }
            }
        }
    }

    private func read(_ fd: Int32, _ bytes: inout [UInt8], _ count: Int) -> Int {
        var got = 0
        while got < count {
            let read = Darwin.read(fd, &bytes[got], count - got)
            if read > 0 { got += read; continue }
            if read < 0 && errno == EINTR { continue }
            return got
        }
        return got
    }
}

let server = FakeSocks5Server()
if server.start() {
    defer { server.stop() }
    let live = Socks5RelayEndpoint(host: "127.0.0.1", port: server.tcpPort, username: "", password: "")
    let relay = Socks5UDPRelay(endpoint: live)

    // the relay opens and gives the address of its own relay
    t("the relay opens", relay.open(timeout: 2))
    t("the relay is open", relay.isOpen)

    // a question gets the answer of the server
    let query = question(0x4321, "www.example.com")
    let answered = relay.exchange(query: query, destination: "127.0.0.1", port: fastPort, timeout: 2)
    t("the question is answered", answered.answer != nil)
    t("a server that answers is not gone", !answered.serverIsGone)
    if let payload = answered.answer {
        t("the answer has the id of the question",
          payload.count >= 2 && payload[payload.startIndex] == query[query.startIndex]
          && payload[payload.startIndex + 1] == query[query.startIndex + 1])
        t("the answer holds the address",
          payload.count >= 4 && payload[payload.count - 4] == 1 && payload[payload.count - 3] == 2
          && payload[payload.count - 2] == 3 && payload[payload.count - 1] == 4)
    }

    // A resolver that does not answer: the question got out, but there is no
    // answer. The server is there and does not know the name, and it must
    // not be put aside because of it.
    let silentStarted = Date()
    let silent = relay.exchange(query: question(0x1111, "nothing.local"),
                                 destination: "127.0.0.1", port: 5399, timeout: 0.5)
    let silentElapsed = Date().timeIntervalSince(silentStarted)
    t("a question without an answer has none", silent.answer == nil)
    t("a question without an answer does not make the server go away", !silent.serverIsGone)

    // The question waits half a second for an answer and then comes back. It
    // must not wait for the control connection on the way.
    //
    // The control connection is a socket whose receive timeout was rounded
    // down to nothing, and a socket like that waits for ever. The question
    // that asks it whether the connection is still there never comes back,
    // and it takes a thread of the pool with it. The pool runs out after a
    // while, and then no name is asked at all: the names that only the proxy
    // can answer stop answering, and nothing in the log says why.
    t("a question without an answer comes back at once", silentElapsed < 1.2)
    print(String(format: "  the question without an answer took %.0f ms", silentElapsed * 1000))

    // The same with a relay that was opened with a timeout of less than a
    // second: the timeout of the control connection is rounded down to
    // nothing there, so a question on such a relay never came back.
    let quick = Socks5UDPRelay(endpoint: live)
    t("a relay with a short timeout opens", quick.open(timeout: 0.4))
    let quickFinished = NSLock()
    var quickDone = false
    Thread.detachNewThread {
        _ = quick.exchange(query: question(0x6666, "nothing.local"),
                            destination: "127.0.0.1", port: 5399, timeout: 0.4)
        quickFinished.lock()
        quickDone = true
        quickFinished.unlock()
    }
    var waited = 0.0
    while waited < 3 {
        quickFinished.lock()
        let done = quickDone
        quickFinished.unlock()
        if done { break }
        usleep(20000)
        waited += 0.02
    }
    quickFinished.lock()
    let quickBack = quickDone
    quickFinished.unlock()
    t("a question on a relay with a short timeout comes back", quickBack)
    quick.close()

    // A resolver that cannot be reached at all: the question never went out.
    // That says nothing about the server either.
    let missing = relay.exchange(query: question(0x2222, "www.example.com"),
                                  destination: "no-such-host.invalid", port: fastPort, timeout: 1)
    t("a resolver that is not there has no answer", missing.answer == nil)
    t("a resolver that is not there does not make the server go away", !missing.serverIsGone)

    // The heart of it: a question that is waited for must not hold up the
    // question that comes after it.
    let slowStarted = Date()
    var slowFinished: Date?
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global().async {
        _ = relay.exchange(query: question(0x3333, "slow.example.com"),
                            destination: "127.0.0.1", port: slowPort, timeout: 3)
        slowFinished = Date()
        group.leave()
    }
    // the second question comes a moment later and has to be answered at once
    Thread.sleep(forTimeInterval: 0.15)
    let fastStarted = Date()
    let fast = relay.exchange(query: question(0x4444, "fast.example.com"),
                               destination: "127.0.0.1", port: fastPort, timeout: 3)
    let fastElapsed = Date().timeIntervalSince(fastStarted)
    group.wait()
    let slowElapsed = slowFinished?.timeIntervalSince(slowStarted) ?? 0

    t("the second question is answered", fast.answer != nil)
    t("the second question is not held up by the first", fastElapsed < 0.6 && slowElapsed >= 0.9)
    print(String(format: "  the second question took %.0f ms, the first took %.0f ms",
                 fastElapsed * 1000, slowElapsed * 1000))

    // Many questions at the same time.
    //
    // A name is asked of four resolvers at once, and the page of a web site
    // asks for six names at once - so eight names at once are thirty-two
    // questions at the same time, on every relay that carries them. Every one
    // of them has to get a socket of its own: a question that finds every
    // socket at work gets no answer at all, and a name with no answer is a
    // name the browser says does not exist.
    //
    // The pool used to hold sixteen sockets, and thirty-two questions did not
    // fit in it: sixteen of them found every socket at work, waited, and were
    // dropped before they went out.
    let many = Socks5UDPRelay(endpoint: live)
    t("the relay for many questions opens", many.open(timeout: 2))
    let manyAnswers = NSLock()
    var crowdAnswered = 0
    let manyGroup = DispatchGroup()
    let crowd = DispatchQueue(label: "test.socks5.crowd", qos: .userInitiated, attributes: .concurrent)
    for index in 1...32 {
        manyGroup.enter()
        crowd.async {
            let result = many.exchange(query: question(UInt16(0x7000 + index), "many.example.com"),
                                        destination: "127.0.0.1", port: slowPort, timeout: 3)
            manyAnswers.lock()
            if result.answer != nil { crowdAnswered += 1 }
            manyAnswers.unlock()
            manyGroup.leave()
        }
    }
    manyGroup.wait()
    manyAnswers.lock()
    let answeredCount = crowdAnswered
    manyAnswers.unlock()
    t("every question of a crowd gets an answer", answeredCount == 32)
    print("  \(answeredCount) of 32 questions were answered")
    // the number that was at work at the most is what says whether the pool is
    // big enough: it was thirty-two at once here
    t("the pool held every question at once", many.socketsAtWorkAtTheMost == 32)
    print("  \(many.socketsAtWorkAtTheMost) sockets were at work at the most")
    many.close()

    // The pool is full, and a socket comes back while a question waits for it.
    //
    // The questions that find every socket at work used to wait a third of a
    // second and then be dropped: the question never went out, and the name
    // was answered by the resolver of this machine instead. A question that
    // waits for a socket is asked as long as there is time left for it - the
    // wait comes out of its own budget.
    //
    // The pool is made small on purpose: a pool that is too small is the thing
    // that has to be proved unable to lose a question.
    let crowded = Socks5UDPRelay(endpoint: live, maxSockets: 2)
    t("the relay for a full pool opens", crowded.open(timeout: 2))
    let fullAnswers = NSLock()
    var fullAnswered = 0
    let fullGroup = DispatchGroup()
    let fullCrowd = DispatchQueue(label: "test.socks5.full", qos: .userInitiated, attributes: .concurrent)
    // more questions than the pool can hold, so that some of them have to wait
    for index in 1...4 {
        fullGroup.enter()
        fullCrowd.async {
            let result = crowded.exchange(query: question(UInt16(0x8000 + index), "full.example.com"),
                                          destination: "127.0.0.1", port: mediumPort, timeout: 3)
            fullAnswers.lock()
            if result.answer != nil { fullAnswered += 1 }
            fullAnswers.unlock()
            fullGroup.leave()
        }
    }
    fullGroup.wait()
    fullAnswers.lock()
    let fullCount = fullAnswered
    fullAnswers.unlock()
    t("a question that waits for a socket is asked all the same", fullCount == 4)
    print("  \(fullCount) of 4 questions were answered")
    crowded.close()

    // a relay that is closed gives nothing, and it can be opened again
    relay.close()
    t("a closed relay is not open", !relay.isOpen)
    let afterClose = relay.exchange(query: query, destination: "127.0.0.1", port: fastPort, timeout: 1)
    t("a closed relay answers nothing", afterClose.answer == nil)
    // A relay that was closed under a question says nothing about the server.
    // The tunnel is stopped and started again now and then, and a server that
    // is put aside for that would be gone for a while for no reason at all.
    t("a closed relay does not make the server go away", !afterClose.serverIsGone)
    t("the relay opens again", relay.open(timeout: 2))
    let afterOpen = relay.exchange(query: query, destination: "127.0.0.1", port: fastPort, timeout: 2)
    t("the relay answers again after it was opened again", afterOpen.answer != nil)

    // The same thing when the relay is closed while the question waits: the
    // question is left over, and the server is not to blame for it.
    let closingRelay = Socks5UDPRelay(endpoint: live)
    t("the second relay opens", closingRelay.open(timeout: 2))
    var leftover: (answer: Data?, serverIsGone: Bool)?
    let waiting = DispatchGroup()
    waiting.enter()
    DispatchQueue.global().async {
        leftover = closingRelay.exchange(query: question(0x5555, "slow.example.com"),
                                          destination: "127.0.0.1", port: slowPort, timeout: 3)
        waiting.leave()
    }
    Thread.sleep(forTimeInterval: 0.2)
    closingRelay.close()
    waiting.wait()
    t("a question that was left over by a closed relay comes back", leftover != nil)
    // The answer that was on its way may still come: it is a real answer of
    // the resolver, and a name is better off with it than without it. What
    // the question must not do is say that the server is gone: the server
    // was never asked.
    t("a question that was left over by a closed relay does not make the server go away",
      leftover?.serverIsGone == false)

    // MARK: - the question that was lost

    // Every tenth datagram on this road is lost, and the loss is behind the
    // proxy: the question arrives there and the answer does not come back.
    // Measured on this machine with a capture of the loopback: 381 questions
    // went out and 338 answers came back.
    //
    // So the question is sent again when the first one is not answered. The
    // resolver below loses the first question and answers the second.
    let beforeLost = server.questionsFor(flakyPort)
    let lostStarted = Date()
    let lost = relay.exchange(query: question(0x7777, "flaky.example.com"),
                               destination: "127.0.0.1", port: flakyPort, timeout: 2)
    let lostElapsed = Date().timeIntervalSince(lostStarted)
    t("a question that was lost is answered when it is asked again", lost.answer != nil)
    t("the question that was lost was asked again", server.questionsFor(flakyPort) == beforeLost + 2)
    // the answer carries the id of the question: the same question was asked
    // again, and it is the same question
    if let payload = lost.answer {
        t("the answer of the second try is the answer of the question",
          payload.count >= 2 && payload[payload.startIndex] == 0x77 && payload[payload.startIndex + 1] == 0x77)
    }
    // The wait is not one moment longer than it was: the budget is cut in
    // two, and the second half is used for the second try.
    t("the question that was lost does not wait longer than the budget",
      lostElapsed < 2.0)
    print(String(format: "  the question that was lost took %.0f ms", lostElapsed * 1000))

    // A resolver that never answers: the question is asked again and then
    // given up, and the server is not to blame for it.
    let beforeNever = server.questionsFor(5398)
    let neverStarted = Date()
    let never = relay.exchange(query: question(0x8888, "never.example.com"),
                                destination: "127.0.0.1", port: 5398, timeout: 1)
    let neverElapsed = Date().timeIntervalSince(neverStarted)
    t("a resolver that never answers has no answer", never.answer == nil)
    t("a resolver that never answers does not make the server go away", !never.serverIsGone)
    t("the question of a resolver that never answers is asked again",
      server.questionsFor(5398) == beforeNever + 2)
    t("a resolver that never answers does not wait longer than the budget",
      neverElapsed < 1.6)
    print(String(format: "  the question that was never answered took %.0f ms", neverElapsed * 1000))
} else {
    t("the server of the test could be started", false)
}

print(fails == 0 ? "socks5 relay tests: ALL PASS" : "socks5 relay tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
