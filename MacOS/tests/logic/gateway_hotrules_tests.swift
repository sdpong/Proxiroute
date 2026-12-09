import Foundation
import Darwin

// The rules of the gateway mode change while the gateway mode is on.
//
// The traffic of the terminals of the network does not go through the
// extension: it goes through the gateway, which is in this process. Before
// the rules of the app were given to it at once - the gateway was turned off
// and on again for them - and a person who changed a rule had to turn the
// gateway mode off and on again to see the change.
//
// What is tested here:
//
//   1. the rules of the data plane are swapped alone: the proxies, the chains
//      and the switches above the rules are not touched by it.
//   2. the connection that comes after the change goes by the new rules.
//   3. the connection that is open keeps the route it was given.
//   4. the same is true of a flow of datagrams: the flow that is there keeps
//      its way out, and the flow that comes after the change goes by the new
//      rules.
//   5. the rules that were saved while the gateway was not running are the
//      ones the first connection after it comes up goes by.
//   6. a rule that names the traffic decides, even when the global mode is
//      on - the global mode is the answer for the traffic that no rule names.
//   7. the shape of the code is checked as well: the change of the rules
//      does not turn the gateway off and on, and it is not mixed into the
//      change of the profile.

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

// the lines are written as they come: the test waits for the traffic of the
// network, and a line that is kept in a buffer is a line that is not there
// when it is needed
setvbuf(stdout, nil, _IONBF, 0)

// ---------------------------------------------------------------- the proxy of the test

print("gateway hot rules tests:")

// A proxy that says it is a socks5 one.
//
// Every connection that comes to it is served by a thread of its own, and the
// bytes that come after the handshake are said back with the name of the proxy
// in front of them. The test keeps one connection open while it opens another
// one, so a proxy that waits for the first connection to be over before it
// accepts the second one would make the second handshake wait for ever - and
// a proxy that says nothing about which connection carried the bytes would
// make the test unable to tell two proxies apart.
final class FakeSocks5 {

    // the name of the proxy: it is the first byte of everything it says back
    let label: String
    let controlPort: Int
    let relayPort: Int

    private let controlFD: Int32
    private let relayFD: Int32
    private let countLock = NSLock()
    private var connects = 0
    private var associates = 0

    // how many connections came to this proxy
    var connectsDone: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return connects
    }

    // how many associations of datagrams came to this proxy
    var associatesDone: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return associates
    }

    private var marker: UInt8 { Array(label.utf8)[0] }

    init(label: String) {
        self.label = label

        let control = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(control, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = 0
        local.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        withUnsafePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                _ = bind(control, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        _ = listen(control, 16)
        var named = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &named) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                _ = getsockname(control, generic, &length)
            }
        }
        controlFD = control
        controlPort = Int(UInt16(bigEndian: named.sin_port))

        let relay = socket(AF_INET, SOCK_DGRAM, 0)
        setsockopt(relay, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var relayLocal = sockaddr_in()
        relayLocal.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        relayLocal.sin_family = sa_family_t(AF_INET)
        relayLocal.sin_port = 0
        relayLocal.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        withUnsafePointer(to: &relayLocal) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                _ = bind(relay, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var relayNamed = sockaddr_in()
        var relayLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &relayNamed) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                _ = getsockname(relay, generic, &relayLength)
            }
        }
        relayFD = relay
        relayPort = Int(UInt16(bigEndian: relayNamed.sin_port))
    }

    func start() {
        let control = Thread { [weak self] in self?.serveControl() }
        control.start()
        let relay = Thread { [weak self] in self?.serveRelay() }
        relay.start()
    }

    // the connections come in one after the other, and each one is served
    // apart from the others
    private func serveControl() {
        while true {
            let client = accept(controlFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            let thread = Thread { [weak self] in self?.serveOne(client: client) }
            thread.start()
        }
    }

    // one connection: the greeting, the request, and then the traffic
    private func serveOne(client: Int32) {
        defer { Darwin.close(client) }

        // a wait that ends: a client that says nothing must not hold the
        // thread of the proxy for ever
        var wait = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))

        // the greeting: the version, the number of the ways, the ways
        guard let _ = FakeSocks5.readExactly(client, 3) else { return }
        var greeting: [UInt8] = [0x05, 0x00]
        guard write(client, &greeting, greeting.count) == greeting.count else { return }

        // the request: the version, the thing that is asked for, the place
        // that is not used, and the kind of the address that is asked for
        guard let head = FakeSocks5.readExactly(client, 4) else { return }
        let command = head[1]
        switch head[3] {
        case 0x01:
            guard FakeSocks5.readExactly(client, 6) != nil else { return }
        case 0x03:
            guard let length = FakeSocks5.readExactly(client, 1), let count = length.first else { return }
            guard FakeSocks5.readExactly(client, Int(count) + 2) != nil else { return }
        case 0x04:
            guard FakeSocks5.readExactly(client, 18) != nil else { return }
        default:
            return
        }

        // The count is taken here, before the answer goes out.
        //
        // The relay of this proxy is a thread of its own: it may carry the
        // answer of the association back to the client before the thread of
        // the control connection gets to count it - and the test reads the
        // count as soon as the client has the answer.
        countLock.lock()
        // a connection and an association of datagrams are told apart: the
        // test looks at each of them
        if command == 0x03 {
            associates += 1
        } else {
            connects += 1
        }
        countLock.unlock()

        // the answer of the request: the relay of this proxy
        var reply: [UInt8] = [0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1,
                              UInt8((relayPort >> 8) & 0xFF), UInt8(relayPort & 0xFF)]
        guard write(client, &reply, reply.count) == reply.count else { return }

        // the traffic of the connection: it is said back with the name of this
        // proxy in front of it, so that the test can tell which proxy carried
        // the bytes
        var scratch = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(client, &scratch, scratch.count)
            if n <= 0 { break }
            var out = Data([marker])
            out.append(contentsOf: scratch[0..<n])
            out.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = write(client, base, raw.count)
            }
        }
    }

    // the datagrams: they go out with the header of the place they are for,
    // and they come back with the name of this proxy in front of them
    private func serveRelay() {
        var buffer = [UInt8](repeating: 0, count: 65535)
        while true {
            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { pointer -> Int in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    recvfrom(relayFD, &buffer, buffer.count, 0, generic, &length)
                }
            }
            guard n > 0 else { continue }
            let datagram = Data(buffer[0..<n])
            guard let payload = FakeSocks5.payload(of: datagram) else { continue }
            var answer = Data([0x00, 0x00, 0x00, 0x01, 127, 0, 0, 1,
                               UInt8((relayPort >> 8) & 0xFF), UInt8(relayPort & 0xFF)])
            answer.append(marker)
            answer.append(payload)
            answer.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                withUnsafePointer(to: &from) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        _ = sendto(relayFD, base, raw.count, 0, generic, length)
                    }
                }
            }
        }
    }

    // the bytes that are read, all of them or none
    private static func readExactly(_ fd: Int32, _ count: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = read(fd, &out[got], count - got)
            if n <= 0 { return nil }
            got += n
        }
        return out
    }

    // the bytes of a datagram, without the header of socks5
    private static func payload(of datagram: Data) -> Data? {
        guard datagram.count >= 4 else { return nil }
        switch datagram[3] {
        case 0x01:
            guard datagram.count >= 10 else { return nil }
            return datagram.subdata(in: 10..<datagram.count)
        case 0x03:
            guard datagram.count >= 5 else { return nil }
            let offset = 5 + Int(datagram[4]) + 2
            guard datagram.count >= offset else { return nil }
            return datagram.subdata(in: offset..<datagram.count)
        default:
            return nil
        }
    }
}

// ---------------------------------------------------------------- the place on the loopback

// The place the traffic of the test goes to.
//
// It is on the loopback of the machine, and it is a place of its own that
// counts what arrives and says a mark of its own back. The rule of the test
// sends the traffic of the clients to a proxy, so nothing comes here - and
// when a change puts a rule in that points at a proxy that is not there, the
// traffic goes straight out instead, and it comes here. That is what makes
// the going straight out something that can be seen and not only something
// that can be guessed from a client that got no answer.
//
// The mark of this place is a letter of its own, so that the answer of the
// place and the answer of a proxy are never the same.
//
// A place that could not be made is a failure of the test and not a place
// that nothing comes to: the counts of a broken place would say that nothing
// went straight out, and that is the very thing the test is about.
final class LocalSink {

    private let fd: Int32
    let port: Int

    private let lock = NSLock()
    private var arrived = 0

    // How many connections came here
    var connectionsDone: Int {
        lock.lock()
        defer { lock.unlock() }
        return arrived
    }

    init() {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else {
            print("  FAIL the socket of the place on the loopback could not be made")
            exit(1)
        }
        var yes: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = 0
        local.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &local) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(socketFD, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            print("  FAIL the place on the loopback could not be bound")
            exit(1)
        }
        guard listen(socketFD, 16) == 0 else {
            print("  FAIL the place on the loopback could not listen")
            exit(1)
        }
        var named = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let namedOK = withUnsafeMutablePointer(to: &named) { pointer -> Bool in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                getsockname(socketFD, generic, &length) == 0
            }
        }
        guard namedOK else {
            print("  FAIL the place on the loopback could not say which port it is on")
            exit(1)
        }
        fd = socketFD
        port = Int(UInt16(bigEndian: named.sin_port))
        guard port > 0 else {
            print("  FAIL the place on the loopback has no port")
            exit(1)
        }
    }

    func start() {
        let thread = Thread { [weak self] in self?.serve() }
        thread.start()
    }

    // The mark of this place: a letter that no proxy of the test uses.
    private var marker: UInt8 { Array("S".utf8)[0] }

    private func serve() {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            lock.lock()
            arrived += 1
            lock.unlock()
            // the bytes that come are said back with the mark in front of them
            let thread = Thread { [weak self] in self?.serveOne(client: client) }
            thread.start()
        }
    }

    private func serveOne(client: Int32) {
        defer { Darwin.close(client) }
        var wait = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var scratch = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(client, &scratch, scratch.count)
            if n <= 0 { break }
            var out = Data([marker])
            out.append(contentsOf: scratch[0..<n])
            out.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = write(client, base, raw.count)
            }
        }
    }
}

// The dialer of the fixture.
//
// The traffic that goes straight out has to go somewhere, and it must not go
// to the internet: it goes to the place on the loopback, which counts it and
// says a mark of its own back. The mark is a letter that no proxy of the test
// uses, so that the answer of a place that is not a proxy is never the answer
// of a proxy.
func dialToThePlaceOnTheLoopback(_ host: String, _ port: Int) -> Int32? {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var remote = sockaddr_in()
    remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    remote.sin_family = sa_family_t(AF_INET)
    remote.sin_port = UInt16(sink.port).bigEndian
    remote.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let made = withUnsafePointer(to: &remote) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            Darwin.connect(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard made == 0 else {
        Darwin.close(fd)
        return nil
    }
    return fd
}

// ---------------------------------------------------------------- the clients of the test

// A client that comes from the port that is asked for, so that the test can
// tell two clients apart.
func connectClient(from port: Int, to targetPort: Int) -> Int32? {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var local = sockaddr_in()
    local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    local.sin_family = sa_family_t(AF_INET)
    local.sin_port = UInt16(port).bigEndian
    local.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bound = withUnsafePointer(to: &local) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            bind(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard bound == 0 else {
        Darwin.close(fd)
        return nil
    }
    var remote = sockaddr_in()
    remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    remote.sin_family = sa_family_t(AF_INET)
    remote.sin_port = UInt16(targetPort).bigEndian
    remote.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let made = withUnsafePointer(to: &remote) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            Darwin.connect(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard made == 0 else {
        Darwin.close(fd)
        return nil
    }
    return fd
}

// The bytes that come back, with a wait that ends.
func readSome(_ fd: Int32, count: Int = 4096, seconds: Int = 5) -> Data? {
    var wait = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    var buffer = [UInt8](repeating: 0, count: count)
    let n = read(fd, &buffer, count)
    guard n > 0 else { return nil }
    return Data(buffer[0..<n])
}

// The bytes that come back, all of them or none.
//
// The client of the test sends one byte at a time, and one byte comes back
// with the name of the proxy in front of it: a read that stops in the middle
// of a message would make the test read a message that is not there.
func readExactly(_ fd: Int32, _ count: Int, seconds: Int = 5) -> Data? {
    var wait = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    var out = [UInt8](repeating: 0, count: count)
    var got = 0
    while got < count {
        let n = read(fd, &out[got], count - got)
        if n <= 0 { return nil }
        got += n
    }
    return Data(out)
}

// Whether a connection was closed or whether nothing came.
//
// The two are not the same thing, and a test that does not tell them apart
// says that a connection was closed when it was only slow. The end of the
// file is a close, and a wait that is over without anything is not.
//
// The errno is said when the read fails, so that a reader of the test knows
// what the machine said and does not have to guess.
func closedOrNot(_ fd: Int32, seconds: Int = 5) -> String {
    var wait = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    var buffer = [UInt8](repeating: 0, count: 4096)
    let n = read(fd, &buffer, 4096)
    if n == 0 { return "closed" }
    if n < 0 {
        let why = errno
        // The other side closed the connection and the bytes that were not
        // read were thrown away: the machine says so with a reset, and that
        // is the end of the connection too.
        if why == ECONNRESET { return "reset" }
        return "nothing(\(why))"
    }
    return "said"
}

// Whether the connection was ended, whatever the machine called it.
func endedOrNot(_ what: String) -> Bool {
    return what == "closed" || what == "reset"
}

// A question of a name, as it goes over tcp.
//
// The two bytes of the length come first, and then the question itself: the
// header, the name, the kind and the class. A question that is not whole is
// not a question, and a client that sends half of one is not answered by
// anything.
func aQuestionOfAName() -> Data {
    var out = Data()
    // the header of dns is twelve bytes: the number of the question, the
    // flags, and how many questions, answers, authorities and extras there
    // are
    out.append(UInt8(0x12))   // the number of the question
    out.append(UInt8(0x34))
    out.append(UInt8(0x01))   // the flags: a recursion is wanted
    out.append(UInt8(0x00))
    out.append(UInt8(0x00))   // one question
    out.append(UInt8(0x01))
    out.append(UInt8(0x00))   // no answer
    out.append(UInt8(0x00))
    out.append(UInt8(0x00))   // no authority
    out.append(UInt8(0x00))
    out.append(UInt8(0x00))   // no extra
    out.append(UInt8(0x00))
    for part in "example.test".split(separator: ".") {
        out.append(UInt8(part.count))
        out.append(contentsOf: Array(part.utf8))
    }
    out.append(UInt8(0x00))   // the end of the name
    out.append(UInt8(0x00))   // the kind: A
    out.append(UInt8(0x01))
    out.append(UInt8(0x00))   // the class: IN
    out.append(UInt8(0x01))
    return out
}

// A client of datagrams, from the port that is asked for.
func datagramClient(from port: Int) -> Int32? {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    guard fd >= 0 else { return nil }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var local = sockaddr_in()
    local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    local.sin_family = sa_family_t(AF_INET)
    local.sin_port = UInt16(port).bigEndian
    local.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bound = withUnsafePointer(to: &local) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            bind(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard bound == 0 else {
        Darwin.close(fd)
        return nil
    }
    return fd
}

// A datagram to the plane of the gateway.
func sendDatagram(_ fd: Int32, to targetPort: Int, _ text: String) -> Bool {
    var to = sockaddr_in()
    to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    to.sin_family = sa_family_t(AF_INET)
    to.sin_port = UInt16(targetPort).bigEndian
    to.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bytes = Array(text.utf8)
    return bytes.withUnsafeBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return false }
        return withUnsafePointer(to: &to) { pointer -> Bool in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                sendto(fd, base, raw.count, 0, generic,
                        socklen_t(MemoryLayout<sockaddr_in>.size)) > 0
            }
        }
    }
}

// The datagram that comes back, with a wait that ends.
func readDatagram(_ fd: Int32, seconds: Int = 5) -> Data? {
    var wait = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    var buffer = [UInt8](repeating: 0, count: 65535)
    var from = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let n = withUnsafeMutablePointer(to: &from) { pointer -> Int in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            recvfrom(fd, &buffer, buffer.count, 0, generic, &length)
        }
    }
    guard n > 0 else { return nil }
    return Data(buffer[0..<n])
}

// ---------------------------------------------------------------- the plane

// the three proxies of the test
let fakeA = FakeSocks5(label: "A")
let fakeB = FakeSocks5(label: "B")
let fakeC = FakeSocks5(label: "C")
let fakeD = FakeSocks5(label: "D")
fakeA.start()
fakeB.start()
fakeC.start()
fakeD.start()

// The place on the loopback that the traffic of the test goes to.
//
// The rules of the test send that traffic to a proxy, so the place sees
// nothing - unless a change puts a rule in that points at a proxy that is
// not there, and then the traffic goes straight out and the place sees it.
let sink = LocalSink()
sink.start()

// The place on the loopback is asked whether it works.
//
// A place that is broken and counts nothing would say that nothing went
// straight out, and that is the very thing the test is about. So the place is
// asked first, and the mark of its answer is a letter that no proxy of the
// test uses.
guard let toThePlace = connectClient(from: 45810, to: sink.port) else {
    print("  FAIL the test could not reach the place on the loopback")
    exit(1)
}
check(write(toThePlace, Array("0".utf8), 1) == 1, "the test sent its bytes to the place on the loopback")
guard let answerOfThePlace = readExactly(toThePlace, 2) else {
    print("  FAIL the place on the loopback said nothing")
    exit(1)
}
check(answerOfThePlace == Data("S0".utf8), "the place on the loopback says a mark of its own")
Darwin.close(toThePlace)

let proxyA = ProxyEndpoint(id: "200", name: "Proxy A", type: "socks5",
                           host: "127.0.0.1", port: fakeA.controlPort,
                           username: nil, password: nil)
let proxyB = ProxyEndpoint(id: "201", name: "Proxy B", type: "socks5",
                           host: "127.0.0.1", port: fakeB.controlPort,
                           username: nil, password: nil)
let proxyC = ProxyEndpoint(id: "202", name: "Proxy C", type: "socks5",
                           host: "127.0.0.1", port: fakeC.controlPort,
                           username: nil, password: nil)
// the proxy of the other profile: another id and another place
let proxyD = ProxyEndpoint(id: "203", name: "Proxy D", type: "socks5",
                           host: "127.0.0.1", port: fakeD.controlPort,
                           username: nil, password: nil)

// The switches above the rules.
//
// The global mode is on, and it says that the traffic that no rule names goes
// through proxy B. The rules that name the traffic decide over it, and that
// is what a person who writes a rule expects to happen in every mode.
var options = GatewayRouting.Options()
options.globalMode = true
options.globalProxyId = "201"
options.localNetworkDirect = true
options.proxyUDP = true

// The address that the traffic was going to.
//
// The client that comes from the port 45999 asks for a place that no rule
// names: the global mode is the answer for it. Every other client asks for
// the place that the rule of the test names.
let plane = GatewayDataPlane()
plane.directDialHandler = { dialToThePlaceOnTheLoopback($0, $1) }
plane.lookupHandler = { _, clientPort, _, _, _ in
    var answer = GatewayProtocol.Response.success()
    if clientPort == 45999 {
        answer.originalAddress = "198.51.100.7"
    } else {
        answer.originalAddress = "203.0.113.34"
    }
    answer.originalPort = 443
    return answer
}

// the rule that names the place, and the proxy it points at
let ruleToA = EngineRule(action: "200", hosts: ["203.0.113.34"])
// the rule that names the same place and points at another proxy
let ruleToC = EngineRule(action: "202", hosts: ["203.0.113.34"])

plane.update(rules: [ruleToA],
             proxies: [proxyA, proxyB, proxyC],
             chains: [:],
             options: options)

let started = plane.start(port: 0, address: "127.0.0.1")
guard case .success(let startMessage) = started else {
    print("  FAIL the plane of the gateway could not be started")
    exit(1)
}
check(true, "the plane of the gateway is listening")
check(plane.tcpPort > 0, "the plane is listening on a port for the connections")
check(plane.datagramPort > 0, "the plane is listening on a port for the datagrams")

// ---------------------------------------------------------------- the change of the rules

print("gateway hot rules change tests:")

// The first connection: it goes by the rule that is there now.
guard let first = connectClient(from: 45801, to: plane.tcpPort) else {
    print("  FAIL the first client could not be connected")
    exit(1)
}
defer { Darwin.close(first) }
check(write(first, Array("1".utf8), 1) == 1, "the first client sent its bytes")
guard let firstAnswer = readExactly(first, 2) else {
    print("  FAIL the first client got no answer")
    exit(1)
}
check(firstAnswer == Data("A1".utf8), "the connection that came before the change went by the rule that was there")
check(fakeA.connectsDone == 1, "the proxy of the rule was asked for one connection")

// The first flow of datagrams: it is made now, and it is made by the rule
// that is there now.
guard let firstDatagrams = datagramClient(from: 45881) else {
    print("  FAIL the first client of the datagrams could not be made")
    exit(1)
}
defer { Darwin.close(firstDatagrams) }
check(sendDatagram(firstDatagrams, to: plane.datagramPort, "1"), "the first client of the datagrams sent its datagram")
guard let firstDatagramAnswer = readDatagram(firstDatagrams) else {
    print("  FAIL the first client of the datagrams got no answer")
    exit(1)
}
check(firstDatagramAnswer == Data("A1".utf8), "the flow of datagrams that came before the change went by the rule that was there")
check(fakeA.associatesDone == 1, "the proxy of the rule was asked for one association of datagrams")

// The rules change.
//
// Only the list of the rules goes in. The proxies, the chains and the
// switches above the rules are not part of this: the proxies are in two
// places that are not the plane - the filter of the machine has to leave the
// traffic to them alone, and the dns of this app has the ones that can carry
// a datagram - so changing them here alone would leave those two places
// saying something different.
plane.updateRulesIfTheyCanBeTaken([ruleToC], currentProxies: [proxyA, proxyB, proxyC], currentChains: [:])

// The connection that is open keeps the route it was given: a route is
// decided when the connection is made, and the bytes of a connection that is
// already going somewhere do not change their way halfway.
check(write(first, Array("2".utf8), 1) == 1, "the first client sent its bytes again")
guard let firstAgain = readExactly(first, 2) else {
    print("  FAIL the first client got no answer after the change")
    exit(1)
}
check(firstAgain == Data("A2".utf8), "the connection that was open kept the way out it was given")
check(fakeA.connectsDone == 1, "the proxy of the rule before the change was not asked for another connection")

// The connection that comes after the change goes by the new rules.
guard let second = connectClient(from: 45802, to: plane.tcpPort) else {
    print("  FAIL the second client could not be connected")
    exit(1)
}
defer { Darwin.close(second) }
check(write(second, Array("3".utf8), 1) == 1, "the second client sent its bytes")
guard let secondAnswer = readExactly(second, 2) else {
    print("  FAIL the second client got no answer")
    exit(1)
}
check(secondAnswer == Data("C3".utf8), "the connection that came after the change went by the new rule")
check(fakeC.connectsDone == 1, "the proxy of the new rule was asked for one connection")

// The flow of datagrams that is there keeps its way out as well.
check(sendDatagram(firstDatagrams, to: plane.datagramPort, "2"), "the first client of the datagrams sent its datagram again")
guard let firstDatagramsAgain = readDatagram(firstDatagrams) else {
    print("  FAIL the first client of the datagrams got no answer after the change")
    exit(1)
}
check(firstDatagramsAgain == Data("A2".utf8), "the flow of datagrams that was there kept the way out it was given")
check(fakeA.associatesDone == 1, "the proxy of the rule before the change was not asked for another association")

// The flow of datagrams that comes after the change goes by the new rules.
guard let secondDatagrams = datagramClient(from: 45882) else {
    print("  FAIL the second client of the datagrams could not be made")
    exit(1)
}
defer { Darwin.close(secondDatagrams) }
check(sendDatagram(secondDatagrams, to: plane.datagramPort, "3"), "the second client of the datagrams sent its datagram")
guard let secondDatagramAnswer = readDatagram(secondDatagrams) else {
    print("  FAIL the second client of the datagrams got no answer")
    exit(1)
}
check(secondDatagramAnswer == Data("C3".utf8), "the flow of datagrams that came after the change went by the new rule")
check(fakeC.associatesDone == 1, "the proxy of the new rule was asked for one association of datagrams")

// The global mode is still on, and it is still the answer for the traffic
// that no rule names: the change of the rules did not touch it.
guard let third = connectClient(from: 45999, to: plane.tcpPort) else {
    print("  FAIL the third client could not be connected")
    exit(1)
}
defer { Darwin.close(third) }
check(write(third, Array("4".utf8), 1) == 1, "the third client sent its bytes")
guard let thirdAnswer = readExactly(third, 2) else {
    print("  FAIL the third client got no answer")
    exit(1)
}
check(thirdAnswer == Data("B4".utf8), "the traffic that no rule names still goes by the global mode")

// ---------------------------------------------------------------- the rules that were saved while the gateway was off

print("gateway hot rules waiting tests:")

// The rules were changed while the gateway was not running: the list is given
// to the plane before it starts listening.
let waiting = GatewayDataPlane()
waiting.directDialHandler = { dialToThePlaceOnTheLoopback($0, $1) }
waiting.lookupHandler = { _, _, _, _, _ in
    var answer = GatewayProtocol.Response.success()
    answer.originalAddress = "203.0.113.34"
    answer.originalPort = 443
    return answer
}
waiting.update(rules: [ruleToA], proxies: [proxyA, proxyB, proxyC], chains: [:], options: options)
// the change of the rules, while the gateway is waiting
waiting.updateRulesIfTheyCanBeTaken([ruleToC], currentProxies: [proxyA, proxyB, proxyC], currentChains: [:])

let waitingStarted = waiting.start(port: 0, address: "127.0.0.1")
guard case .success = waitingStarted else {
    print("  FAIL the plane that was waiting could not be started")
    exit(1)
}
check(true, "the plane that was waiting is listening")

guard let afterWaiting = connectClient(from: 45803, to: waiting.tcpPort) else {
    print("  FAIL the client could not be connected to the plane that was waiting")
    exit(1)
}
defer { Darwin.close(afterWaiting) }
check(write(afterWaiting, Array("5".utf8), 1) == 1, "the client sent its bytes")
guard let afterWaitingAnswer = readExactly(afterWaiting, 2) else {
    print("  FAIL the client got no answer")
    exit(1)
}
check(afterWaitingAnswer == Data("C5".utf8),
      "the first connection after the gateway came up went by the rules that were saved while it was waiting")

// ---------------------------------------------------------------- a profile that was switched

print("gateway hot rules profile tests:")

// The rule of the other profile: it names the proxy of that profile.
let missingProxy = EngineRule(action: "203", hosts: ["203.0.113.34"])

// The whole set goes in when the gateway mode is switched.
//
// The rules of the other profile point at a proxy of that profile, and the
// proxies of that profile come with them: the first connection after the
// switch goes by the new proxy, and not straight out.
let switched = GatewayDataPlane()
switched.directDialHandler = { dialToThePlaceOnTheLoopback($0, $1) }
switched.lookupHandler = { _, _, _, _, _ in
    var answer = GatewayProtocol.Response.success()
    answer.originalAddress = "203.0.113.34"
    answer.originalPort = 443
    return answer
}
switched.update(rules: [ruleToA], proxies: [proxyA, proxyB, proxyC], chains: [:], options: options)
let switchedStarted = switched.start(port: 0, address: "127.0.0.1")
guard case .success = switchedStarted else {
    print("  FAIL the plane of the profile that was switched could not be started")
    exit(1)
}
check(true, "the plane of the profile that was switched is listening")

// the rules of the other profile and the proxies of the other profile go in
switched.update(rules: [missingProxy], proxies: [proxyD], chains: [:], options: options)

guard let afterSwitch = connectClient(from: 45804, to: switched.tcpPort) else {
    print("  FAIL the client after the switch could not be connected")
    exit(1)
}
defer { Darwin.close(afterSwitch) }
check(write(afterSwitch, Array("6".utf8), 1) == 1, "the client after the switch sent its bytes")
guard let afterSwitchAnswer = readExactly(afterSwitch, 2) else {
    print("  FAIL the client after the switch got no answer")
    exit(1)
}
check(afterSwitchAnswer == Data("D6".utf8),
      "the first connection after the switch went by the proxy of the new profile")

// ---------------------------------------------------------------- the rules that need something the gateway was not given

print("gateway hot rules dependency tests:")

// The way the app gives the rules to the gateway.
//
// The plane is asked: it knows the set it was given, and it puts the list in
// only when the list needs nothing that it does not have. The list goes in
// whole or not at all, because the engine reads the rules in order and the
// first rule that speaks about a flow decides - a list with a rule missing lets
// the flow through the rule that comes after it, or straight out.
//
// This is the way of the app itself: the test does not decide here, it asks
// the plane, so that a branch that is the wrong way round in the app is caught
// here too.
func deliverToTheGateway(_ rules: [EngineRule], proxies: [ProxyEndpoint],
                          chains: [String: [String]], to plane: GatewayDataPlane) -> GatewayRouting.Take {
    return plane.updateRulesIfTheyCanBeTaken(rules, currentProxies: proxies, currentChains: chains)
}

// The answer of the plane about the place the traffic was going to.
//
// The client that comes from the port 45999 asks for a place that the rule of
// the other test names; every other client asks for the place that the rule
// of the test names.
func answerOfThePlane(_ clientPort: Int) -> GatewayProtocol.Response {
    var answer = GatewayProtocol.Response.success()
    answer.originalAddress = clientPort == 45999 ? "198.51.100.7" : "203.0.113.34"
    answer.originalPort = 443
    return answer
}

// ---------------------------------------------------------------- a proxy that no rule names

// A proxy was added in the app, and no rule names it.
//
// The gateway was given its set before the proxy was added, and the set it was
// given is the set that the filter of the machine and the dns of this app were
// built with. The proxy that was added is in neither of them - and no rule
// names it, so the rules do not need it, and they go in.
let added = GatewayDataPlane()
added.directDialHandler = { dialToThePlaceOnTheLoopback($0, $1) }
added.lookupHandler = { _, clientPort, _, _, _ in answerOfThePlane(clientPort) }
added.update(rules: [ruleToA], proxies: [proxyA, proxyB, proxyC], chains: [:], options: options)
guard case .success = added.start(port: 0, address: "127.0.0.1") else {
    print("  FAIL the plane of the added proxy could not be started")
    exit(1)
}
check(true, "the plane of the added proxy is listening")

let connectsOfCBefore = fakeC.connectsDone
let sinkBeforeAdded = sink.connectionsDone
let addedTake = deliverToTheGateway([ruleToC], proxies: [proxyA, proxyB, proxyC, proxyD], chains: [:],
                                    to: added)
check(addedTake.all, "the rules went in even though a proxy was added that no rule names")

guard let afterAdded = connectClient(from: 45805, to: added.tcpPort) else {
    print("  FAIL the client after the added proxy could not be connected")
    exit(1)
}
defer { Darwin.close(afterAdded) }
check(write(afterAdded, Array("7".utf8), 1) == 1, "the client after the added proxy sent its bytes")
guard let afterAddedAnswer = readExactly(afterAdded, 2) else {
    print("  FAIL the client after the added proxy got no answer")
    exit(1)
}
check(afterAddedAnswer == Data("C7".utf8),
      "the connection that came after the added proxy went by the new rule")
check(fakeC.connectsDone == connectsOfCBefore + 1, "the proxy of the new rule was asked for one connection")
check(sink.connectionsDone == sinkBeforeAdded,
      "the traffic of the place went by the proxy and not straight out to the place on the loopback")

// ---------------------------------------------------------------- a rule that needs a proxy the gateway was not given

// The rule widens the ports of the place and points at the proxy of another
// profile, and it is saved together with another rule that could have gone in.
//
// The list goes in whole or not at all: the list that is running stays, and
// the traffic of the place goes by the proxy it was going by.
let kept = GatewayDataPlane()
kept.directDialHandler = { dialToThePlaceOnTheLoopback($0, $1) }
kept.lookupHandler = { _, clientPort, _, _, _ in answerOfThePlane(clientPort) }
// the rule that is running now: the port of the place goes by proxy A
let oldRule = EngineRule(action: "200", hosts: ["203.0.113.34"], ports: ["443"])
kept.update(rules: [oldRule], proxies: [proxyA, proxyB, proxyC], chains: [:], options: options)
guard case .success = kept.start(port: 0, address: "127.0.0.1") else {
    print("  FAIL the plane of the kept rules could not be started")
    exit(1)
}
check(true, "the plane of the kept rules is listening")

let wideRule = EngineRule(action: "203", hosts: ["203.0.113.34"], ports: ["443-8443"])
let otherRule = EngineRule(action: "202", hosts: ["198.51.100.7"])

// What would have happened if the list had gone in: the rule that needed the
// proxy that was not there would have let the traffic out straight.
let planOfWide = GatewayRouting.decide(rules: [wideRule, otherRule], proxies: [proxyA, proxyB, proxyC],
                                        chains: [:], options: options,
                                        target: FlowTarget(name: nil, address: "203.0.113.34",
                                                           aliases: [], port: 443, transport: .tcp))
check(planOfWide.upstream == .direct,
      "the rule that needed the proxy that was not there would have let the traffic out straight")
check(planOfWide.note != nil, "the rule that needed the proxy that was not there says why")

let connectsOfABefore = fakeA.connectsDone
let connectsOfCBeforeKept = fakeC.connectsDone
let sinkBeforeKept = sink.connectionsDone
let keptTake = deliverToTheGateway([wideRule, otherRule], proxies: [proxyA, proxyB, proxyC, proxyD],
                                    chains: [:], to: kept)
check(!keptTake.all, "the list of the rules did not go in when one of them needed a proxy the gateway was not given")
check(keptTake.missing == ["203"], "the rule that needed the proxy that was not given is named")

guard let afterKept = connectClient(from: 45806, to: kept.tcpPort) else {
    print("  FAIL the client after the kept rules could not be connected")
    exit(1)
}
defer { Darwin.close(afterKept) }
check(write(afterKept, Array("8".utf8), 1) == 1, "the client after the kept rules sent its bytes")
guard let afterKeptAnswer = readExactly(afterKept, 2) else {
    print("  FAIL the client after the kept rules got no answer")
    exit(1)
}
check(afterKeptAnswer == Data("A8".utf8),
      "the traffic of the place still goes by the proxy of the list that is running")
check(fakeA.connectsDone == connectsOfABefore + 1, "the proxy of the list that is running carried the traffic")
check(sink.connectionsDone == sinkBeforeKept,
      "the traffic of the place did not go straight out to the place on the loopback")

// The other rule of the same save did not go in either: the list goes in
// whole or not at all, and the traffic that no rule names is still the answer
// of the global mode.
guard let afterKeptGlobal = connectClient(from: 45999, to: kept.tcpPort) else {
    print("  FAIL the client of the global mode could not be connected")
    exit(1)
}
defer { Darwin.close(afterKeptGlobal) }
check(write(afterKeptGlobal, Array("9".utf8), 1) == 1, "the client of the global mode sent its bytes")
guard let afterKeptGlobalAnswer = readExactly(afterKeptGlobal, 2) else {
    print("  FAIL the client of the global mode got no answer")
    exit(1)
}
check(afterKeptGlobalAnswer == Data("B9".utf8),
      "the other rule of the same save did not go in either")
check(fakeC.connectsDone == connectsOfCBeforeKept, "the proxy of the rule that was not given was not asked for a connection")

// ---------------------------------------------------------------- the rules that were saved while the gateway was not up

print("gateway hot rules waiting and refusing tests:")

// A plane that has never been given a configuration.
//
// The rules that were saved while the gateway was waiting could not be put
// in - the plane has no set to carry them - and the retry gives the plane the
// whole configuration of the app: the first connection after it comes up goes
// by the rules that were saved.
let neverGiven = GatewayDataPlane()
neverGiven.directDialHandler = { dialToThePlaceOnTheLoopback($0, $1) }
neverGiven.lookupHandler = { _, clientPort, _, _, _ in answerOfThePlane(clientPort) }
let refusedWhileWaiting = neverGiven.updateRulesIfTheyCanBeTaken([ruleToC],
                                                               currentProxies: [proxyA, proxyB, proxyC],
                                                               currentChains: [:])
check(!refusedWhileWaiting.all, "the rules could not be put into a plane that has no set")
check(refusedWhileWaiting.missing == ["202"],
      "the rule that names a proxy that the plane does not have is named")

// the retry: the whole configuration of the app goes in
let carried = neverGiven.commit(rules: [ruleToC], proxies: [proxyA, proxyB, proxyC], chains: [:],
                                options: options)
check(carried.isEmpty, "the whole configuration of the app went in")
guard case .success = neverGiven.start(port: 0, address: "127.0.0.1") else {
    print("  FAIL the plane that was waiting could not be started")
    exit(1)
}
guard let afterTheRetry = connectClient(from: 45807, to: neverGiven.tcpPort) else {
    print("  FAIL the client after the retry could not be connected")
    exit(1)
}
defer { Darwin.close(afterTheRetry) }
check(write(afterTheRetry, Array("4".utf8), 1) == 1, "the client after the retry sent its bytes")
guard let afterTheRetryAnswer = readExactly(afterTheRetry, 2) else {
    print("  FAIL the client after the retry got no answer")
    exit(1)
}
check(afterTheRetryAnswer == Data("C4".utf8),
      "the first connection after the retry went by the rules that were saved while the gateway was waiting")

// ---------------------------------------------------------------- the traffic that is held

print("gateway hot rules held traffic tests:")

// The traffic that comes in before the configuration of the app is in force
// waits for it.
//
// The listener is bound before the rules of the filter are in place, and the
// filter may send the traffic of the clients to the port at any moment: a
// connection that is routed by the table of before is a connection that goes
// the wrong way.
let heldPlane = GatewayDataPlane()
heldPlane.directDialHandler = { dialToThePlaceOnTheLoopback($0, $1) }
heldPlane.lookupHandler = { _, clientPort, _, _, _ in answerOfThePlane(clientPort) }
heldPlane.update(rules: [ruleToA], proxies: [proxyA, proxyB, proxyC], chains: [:], options: options)
// only the port is bound: the traffic of it is not taken in yet
guard case .success = heldPlane.bind(port: 0, address: "127.0.0.1") else {
    print("  FAIL the plane with the bound port could not be bound")
    exit(1)
}
check(heldPlane.tcpPort > 0, "the plane with the bound port is listening on a port")

// the traffic is taken in a moment later
DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
    _ = heldPlane.go()
}

guard let heldClient = connectClient(from: 45811, to: heldPlane.tcpPort) else {
    print("  FAIL the client of the held traffic could not be connected")
    exit(1)
}
defer { Darwin.close(heldClient) }
check(write(heldClient, Array("6".utf8), 1) == 1, "the client of the held traffic sent its bytes")
guard let heldAnswer = readExactly(heldClient, 2, seconds: 8) else {
    print("  FAIL the client of the held traffic got no answer")
    exit(1)
}
check(heldAnswer == Data("A6".utf8),
      "the connection that waited for the configuration was answered by the rule of the configuration")
check(fakeA.connectsDone >= 1, "the proxy of the rule carried the traffic that was waiting")

// ---------------------------------------------------------------- a rule that the configuration of the app cannot carry

// The plane is running with the configuration of before.
//
// A rule that names a proxy that is not in the list of the app is a rule that
// the engine would send straight out. So it is not put in, and the whole
// configuration that does not carry it is not put in either: the
// configuration that is in force stays as it is, and the traffic keeps going
// by the proxy it was going by.
let running = GatewayDataPlane()
running.directDialHandler = { dialToThePlaceOnTheLoopback($0, $1) }
running.lookupHandler = { _, clientPort, _, _, _ in answerOfThePlane(clientPort) }
running.update(rules: [ruleToA], proxies: [proxyA, proxyB, proxyC], chains: [:], options: options)
guard case .success = running.start(port: 0, address: "127.0.0.1") else {
    print("  FAIL the running plane could not be started")
    exit(1)
}
check(true, "the running plane is listening")

let dangling = EngineRule(action: "999", hosts: ["203.0.113.34"])
let refusedDangling = running.updateRulesIfTheyCanBeTaken([dangling],
                                                        currentProxies: [proxyA, proxyB, proxyC],
                                                        currentChains: [:])
check(!refusedDangling.all, "the rule that names a proxy that is not there was not put in")
check(refusedDangling.unknown == ["999"],
      "the rule that names a proxy that is nowhere is named as the broken one")

let notCarried = running.commit(rules: [dangling], proxies: [proxyA, proxyB, proxyC], chains: [:],
                                options: options)
check(notCarried == ["999"], "the configuration of the app cannot carry that rule, and it is said out loud")

let connectsOfABeforeRunning = fakeA.connectsDone
guard let afterTheRefusal = connectClient(from: 45808, to: running.tcpPort) else {
    print("  FAIL the client after the refusal could not be connected")
    exit(1)
}
defer { Darwin.close(afterTheRefusal) }
check(write(afterTheRefusal, Array("5".utf8), 1) == 1, "the client after the refusal sent its bytes")
guard let afterTheRefusalAnswer = readExactly(afterTheRefusal, 2) else {
    print("  FAIL the client after the refusal got no answer")
    exit(1)
}
check(afterTheRefusalAnswer == Data("A5".utf8),
      "the traffic still goes by the proxy of the configuration that is in force")
check(fakeA.connectsDone == connectsOfABeforeRunning + 1,
      "the proxy of the configuration that is in force carried the traffic")

// ---------------------------------------------------------------- the order of the rules

print("gateway hot rules order tests:")

// A rule that names a proxy the plane was not given.
//
// The action of a rule is the id of a proxy, so the rules belong to the
// proxies: a rule that names a proxy that is not there has no proxy to go
// through, and the traffic goes straight out.
let planOfMissing = GatewayDataPlane.plan(rules: [missingProxy], proxies: [proxyA],
                                          chains: [:], options: options,
                                          originalAddress: "203.0.113.34", originalPort: 443)
check(planOfMissing.upstream == .direct, "a rule that names a proxy that is not there lets the traffic out straight")
check(planOfMissing.note != nil, "a rule that names a proxy that is not there says why")

// Whether the gateway can take the rules with the set it was given.
//
// Only the proxies and the chains that the rules really name are looked at. A
// proxy that was added and that no rule names is not the business of the
// rules: it must not make every change of a rule wait for the gateway mode to
// be switched.
check(GatewayRouting.whatTheGatewayCanTake(rules: [ruleToA],
                                           proxies: [proxyA, proxyB],
                                           chains: [:],
                                           as: [proxyA, proxyB], otherChains: [:]).all,
      "the rules that name the proxies the gateway was given can go in")
check(GatewayRouting.whatTheGatewayCanTake(rules: [ruleToA],
                                           proxies: [proxyA, proxyB, proxyD],
                                           chains: [:],
                                           as: [proxyA, proxyB], otherChains: [:]).all,
      "a proxy that was added and that no rule names does not stop the rules from going in")

// A rule that needs a proxy the gateway was not given: switching the gateway
// mode puts the whole set in, and the rule goes in with it.
let missingProxyTake = GatewayRouting.whatTheGatewayCanTake(rules: [missingProxy],
                                                            proxies: [proxyA, proxyD],
                                                            chains: [:],
                                                            as: [proxyA], otherChains: [:])
check(missingProxyTake.missing == ["203"],
      "a rule that names a proxy the gateway was not given is named as the one that is missing")
check(missingProxyTake.unknown.isEmpty,
      "a proxy that is in the list of the app is not the broken one")

// A rule that names a proxy that is not in the list of the app either: the
// rule is the broken one, and switching the gateway mode does not make it
// right.
let unknownProxyTake = GatewayRouting.whatTheGatewayCanTake(
    rules: [EngineRule(action: "999", hosts: ["203.0.113.34"])],
    proxies: [proxyA], chains: [:], as: [proxyA], otherChains: [:])
check(unknownProxyTake.unknown == ["999"],
      "a rule that names a proxy that is not in the list of the app is named as the broken one")
check(unknownProxyTake.missing.isEmpty,
      "a proxy that is nowhere is not the one that is missing")

let proxyOnAnotherPort = ProxyEndpoint(id: "200", name: "Proxy A", type: "socks5",
                                        host: "127.0.0.1", port: 9992,
                                        username: nil, password: nil)
check(GatewayRouting.whatTheGatewayCanTake(rules: [ruleToA],
                                           proxies: [proxyOnAnotherPort],
                                           chains: [:],
                                           as: [proxyA], otherChains: [:]).missing == ["200"],
      "a rule that names a proxy that is another port now is named")
// the same proxy, the same port, another host: the place the traffic goes to
// is another one, so the rule cannot go in
let proxyOnAnotherHost = ProxyEndpoint(id: "200", name: "Proxy A", type: "socks5",
                                        host: "127.0.0.2", port: proxyA.port,
                                        username: nil, password: nil)
check(GatewayRouting.whatTheGatewayCanTake(rules: [ruleToA],
                                           proxies: [proxyOnAnotherHost],
                                           chains: [:],
                                           as: [proxyA], otherChains: [:]).missing == ["200"],
      "a rule that names a proxy that is another host now is named")
// the same proxy and the same host, another port: the port is compared on its
// own as well
let proxyOnAnotherPortOnly = ProxyEndpoint(id: "200", name: "Proxy A", type: "socks5",
                                            host: proxyA.host, port: proxyA.port + 1,
                                            username: nil, password: nil)
check(GatewayRouting.whatTheGatewayCanTake(rules: [ruleToA],
                                           proxies: [proxyOnAnotherPortOnly],
                                           chains: [:],
                                           as: [proxyA], otherChains: [:]).missing == ["200"],
      "a rule that names a proxy that is another port now is named")

// The two actions that are not a proxy and not a chain need nothing.
check(GatewayRouting.whatTheGatewayCanTake(rules: [EngineRule(action: "DIRECT", hosts: ["203.0.113.34"])],
                                           proxies: [proxyA], chains: [:],
                                           as: [proxyA], otherChains: [:]).all,
      "a rule that sends the traffic straight out needs no proxy")
check(GatewayRouting.whatTheGatewayCanTake(rules: [EngineRule(action: "BLOCK", hosts: ["203.0.113.34"])],
                                           proxies: [proxyA], chains: [:],
                                           as: [proxyA], otherChains: [:]).all,
      "a rule that stops the traffic needs no proxy")

// A rule that is off is not read, and a rule that names a program is about the
// traffic of this machine: the traffic of the network is not behind it.
check(GatewayRouting.whatTheGatewayCanTake(rules: [EngineRule(action: "203", hosts: ["203.0.113.34"],
                                                               enabled: false)],
                                           proxies: [proxyA, proxyD], chains: [:],
                                           as: [proxyA], otherChains: [:]).all,
      "a rule that is off is not read by the gateway")
check(GatewayRouting.whatTheGatewayCanTake(rules: [EngineRule(action: "203", hosts: ["203.0.113.34"],
                                                               hasProgram: true)],
                                           proxies: [proxyA, proxyD], chains: [:],
                                           as: [proxyA], otherChains: [:]).all,
      "a rule that names a program is not about the traffic of the network")

// A chain is a walk through proxies: the same proxies in the same order, and
// every one of them has to be a proxy the gateway was given.
let ruleOfChain = EngineRule(action: "chain:126", hosts: ["203.0.113.34"])
check(GatewayRouting.whatTheGatewayCanTake(rules: [ruleOfChain],
                                           proxies: [proxyA, proxyB], chains: ["126": ["200", "201"]],
                                           as: [proxyA, proxyB], otherChains: ["126": ["200", "201"]]).all,
      "a chain that is the same walk can go in")
check(GatewayRouting.whatTheGatewayCanTake(rules: [ruleOfChain],
                                           proxies: [proxyA, proxyB], chains: ["126": ["200", "201"]],
                                           as: [proxyA, proxyB], otherChains: ["126": ["201", "200"]]).missing == ["chain:126"],
      "a chain that walks the proxies in another order is named")
check(GatewayRouting.whatTheGatewayCanTake(rules: [ruleOfChain],
                                           proxies: [proxyA, proxyB], chains: ["126": ["200", "201"]],
                                           as: [proxyA, proxyB], otherChains: ["126": ["200"]]).missing == ["chain:126"],
      "a chain that is another walk is named")
check(GatewayRouting.whatTheGatewayCanTake(rules: [ruleOfChain],
                                           proxies: [proxyA, proxyB], chains: ["126": ["200", "201"]],
                                           as: [proxyA, proxyB], otherChains: [:]).missing == ["chain:126"],
      "a chain the gateway was not given is named")
// the walk is the same on both sides, and the hop is not in the list of the
// proxies the gateway was given: the rule cannot go in
check(GatewayRouting.whatTheGatewayCanTake(rules: [ruleOfChain],
                                           proxies: [proxyA, proxyB], chains: ["126": ["200", "201"]],
                                           as: [proxyA], otherChains: ["126": ["200", "201"]]).missing == ["chain:126"],
      "a chain that walks through a proxy the gateway was not given is named")
// the hop is not in the list of the app either: the chain is broken itself
check(GatewayRouting.whatTheGatewayCanTake(rules: [ruleOfChain],
                                           proxies: [proxyA], chains: ["126": ["200", "201"]],
                                           as: [proxyA, proxyB], otherChains: ["126": ["200", "201"]]).unknown == ["chain:126"],
      "a chain that walks through a proxy that is not in the list of the app is the broken one")
// The chain of the app is broken and the chain of the gateway is another walk
// as well: the broken one is the one that is said out loud. Switching the
// gateway mode would put the same broken chain in.
let brokenAndOther = GatewayRouting.whatTheGatewayCanTake(rules: [ruleOfChain],
                                                           proxies: [proxyA], chains: ["126": ["200", "999"]],
                                                           as: [proxyA], otherChains: ["126": ["200"]])
check(brokenAndOther.unknown == ["chain:126"],
      "a chain that is broken in the app is the broken one, even when the chain of the gateway is another walk")
check(brokenAndOther.missing.isEmpty,
      "a chain that is broken in the app does not wait for the gateway mode to be switched")

// A chain that cannot work sends the traffic straight out.
//
// The engine says so itself: a chain that has no proxy in it, or a proxy of a
// kind that cannot be in a chain, lets the traffic out. Such a rule must not
// go into the gateway, and switching the gateway mode does not make it right:
// the chain is broken in the app itself.
let emptyChain = EngineRule(action: "chain:127", hosts: ["203.0.113.34"])
check(GatewayRouting.whatTheGatewayCanTake(rules: [emptyChain],
                                           proxies: [proxyA, proxyB], chains: ["127": []],
                                           as: [proxyA, proxyB], otherChains: ["127": []]).unknown == ["chain:127"],
      "a chain that has no proxy in it is the broken one")
let planOfEmptyChain = GatewayRouting.decide(rules: [emptyChain], proxies: [proxyA, proxyB],
                                             chains: ["127": []], options: options,
                                             target: FlowTarget(name: nil, address: "203.0.113.34",
                                                                aliases: [], port: 443, transport: .tcp))
check(planOfEmptyChain.upstream == .direct, "a chain that has no proxy in it lets the traffic out straight")
check(planOfEmptyChain.note != nil, "a chain that has no proxy in it says why")
check(planOfEmptyChain.note?.contains("chain:127") == true,
      "the reason names the chain that cannot work")
let httpProxy = ProxyEndpoint(id: "204", name: "Proxy H", type: "http",
                               host: "127.0.0.1", port: 9993, username: nil, password: nil)
let chainWithHttp = EngineRule(action: "chain:128", hosts: ["203.0.113.34"])
check(GatewayRouting.whatTheGatewayCanTake(rules: [chainWithHttp],
                                           proxies: [proxyA, httpProxy], chains: ["128": ["204", "200"]],
                                           as: [proxyA, httpProxy], otherChains: ["128": ["204", "200"]]).unknown == ["chain:128"],
      "a chain with a proxy of a kind that cannot be in it is the broken one")

// The rule that names the traffic decides, and the global mode is not looked
// at. This is the order the extension uses as well.
let byRule = GatewayRouting.decide(rules: [ruleToA], proxies: [proxyA, proxyB, proxyC],
                                   chains: [:], options: options,
                                   target: FlowTarget(name: nil, address: "203.0.113.34",
                                                      aliases: [], port: 443, transport: .tcp))
check(byRule.upstream == .proxy(proxyA), "a rule that names the traffic decides, even with the global mode on")

// The traffic that no rule names goes by the global mode.
let byGlobal = GatewayRouting.decide(rules: [], proxies: [proxyA, proxyB, proxyC],
                                     chains: [:], options: options,
                                     target: FlowTarget(name: nil, address: "198.51.100.7",
                                                        aliases: [], port: 443, transport: .tcp))
check(byGlobal.upstream == .proxy(proxyB), "the traffic that no rule names goes by the global mode")

// Without the global mode the traffic goes straight out.
var withoutGlobal = GatewayRouting.Options()
withoutGlobal.globalMode = false
let direct = GatewayRouting.decide(rules: [], proxies: [proxyA, proxyB, proxyC],
                                   chains: [:], options: withoutGlobal,
                                   target: FlowTarget(name: nil, address: "198.51.100.7",
                                                      aliases: [], port: 443, transport: .tcp))
check(direct.upstream == .direct, "without the global mode the traffic that no rule names goes straight out")

// ---------------------------------------------------------------- a start that comes again

print("gateway hot rules restart tests:")

// A port that the machine gives and that nobody is waiting on.
//
// The port is asked of the machine, because the test has to bind the same
// port twice: a port that is bound by somebody else would make the test say
// that the gateway cannot come up again, and it would say it for the wrong
// reason.
func aPortOfTheMachine() -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var local = sockaddr_in()
    local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    local.sin_family = sa_family_t(AF_INET)
    local.sin_port = 0
    local.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    withUnsafePointer(to: &local) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            _ = bind(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    _ = listen(fd, 1)
    var named = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &named) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            _ = getsockname(fd, generic, &length)
        }
    }
    Darwin.close(fd)
    return Int(UInt16(bigEndian: named.sin_port))
}

// The port that a start lets go of.
//
// A start that bound the port and did not come up - the helper said no
// after that - leaves a socket that is bound and that nobody takes the
// traffic of any more. It holds the port, and the next start cannot bind
// it: the gateway then stays down until the machine is restarted, and the
// reason is in no log at all.
let portPlane = GatewayDataPlane()
portPlane.directDialHandler = { dialToThePlaceOnTheLoopback($0, $1) }
portPlane.lookupHandler = { _, clientPort, _, _, _ in answerOfThePlane(clientPort) }
portPlane.update(rules: [ruleToA], proxies: [proxyA, proxyB, proxyC], chains: [:], options: options)
// the port is one that is asked for, so that both the listeners of the plane
// are on it: the connections and the datagrams come in on the same port
let thePortOfTheStart = aPortOfTheMachine()
// only the port is bound: the traffic of it is not taken in
guard case .success = portPlane.bind(port: thePortOfTheStart, address: "127.0.0.1") else {
    print("  FAIL the port of the start could not be bound")
    exit(1)
}
check(portPlane.tcpPort == thePortOfTheStart, "the listener of the connections is on the port that was asked for")
check(portPlane.datagramPort == thePortOfTheStart, "the listener of the datagrams is on the port that was asked for")
portPlane.stop()
// the port is let go of, and the next start binds it again
guard case .success = portPlane.bind(port: thePortOfTheStart, address: "127.0.0.1") else {
    print("  FAIL the port that was let go of could not be bound again")
    exit(1)
}
check(portPlane.tcpPort == thePortOfTheStart, "the listener of the connections is bound again on the same port")
check(portPlane.datagramPort == thePortOfTheStart, "the listener of the datagrams is bound again on the same port")
portPlane.stop()

// The thread of the start before may still be waiting for the traffic when
// the next start begins.
//
// The machine gives the number of a socket that is closed to the next socket
// that is made, and a thread of the start before that waits on that number
// would take the traffic of the start of now in. The test holds the thread
// of the start before at the question to the helper: the thread is past the
// check of the start and before the rules are read. The next start is made
// while it waits there, and the thread is let go afterwards.
//
// It must not answer the client of the start of before by the rules of the
// start of now, and the datagram of the start of before must not go into a
// flow of the start of now.
let tcpGate = DispatchSemaphore(value: 0)
let tcpGateIsHeld = DispatchSemaphore(value: 0)
let dnsGate = DispatchSemaphore(value: 0)
let dnsGateIsHeld = DispatchSemaphore(value: 0)
let udpGate = DispatchSemaphore(value: 0)
let udpGateIsHeld = DispatchSemaphore(value: 0)
let theClientOfBefore = 45831
let theClientOfTheDNS = 45834
let theDatagramOfBefore = 45832
// the datagrams of the client of the start before: only the first one is
// held, the ones of the start of now go by
let gateLock = NSLock()
var heldDatagrams = 0

let gatePlane = GatewayDataPlane()
gatePlane.directDialHandler = { dialToThePlaceOnTheLoopback($0, $1) }
let linesOfTheGate = NSLock()
var whatTheGateSaid: [String] = []
gatePlane.logHandler = { message, _ in
    linesOfTheGate.lock()
    whatTheGateSaid.append(message)
    linesOfTheGate.unlock()
}
gatePlane.lookupHandler = { _, clientPort, _, _, _ in
    if clientPort == theClientOfBefore {
        tcpGateIsHeld.signal()
        tcpGate.wait()
    }
    if clientPort == theClientOfTheDNS {
        dnsGateIsHeld.signal()
        dnsGate.wait()
    }
    if clientPort == theDatagramOfBefore {
        gateLock.lock()
        heldDatagrams += 1
        let isTheFirst = heldDatagrams == 1
        gateLock.unlock()
        if isTheFirst {
            udpGateIsHeld.signal()
            udpGate.wait()
        }
    }
    if clientPort == theClientOfTheDNS {
        // a question of a name that came to this machine itself: the dns of
        // this app is the one that answers it
        var answer = GatewayProtocol.Response.success()
        answer.originalAddress = "127.0.0.1"
        answer.originalPort = 53
        return answer
    }
    return answerOfThePlane(clientPort)
}
gatePlane.update(rules: [ruleToA], proxies: [proxyA, proxyB, proxyC], chains: [:], options: options)
let thePortOfTheGate = aPortOfTheMachine()
guard case .success = gatePlane.start(port: thePortOfTheGate, address: "127.0.0.1") else {
    print("  FAIL the gateway of the held thread could not be started")
    exit(1)
}

// the connection of the start before: its thread stops at the question
guard let clientOfBefore = connectClient(from: theClientOfBefore, to: thePortOfTheGate) else {
    print("  FAIL the client of the start before could not be connected")
    exit(1)
}
check(write(clientOfBefore, Array("9".utf8), 1) == 1, "the client of the start before sent its bytes")
check(tcpGateIsHeld.wait(timeout: .now() + 10) == .success,
      "the thread of the start before stopped at the question to the helper")

// the datagram of the start before: its flow stops at the same question
guard let datagramOfBefore = datagramClient(from: theDatagramOfBefore) else {
    print("  FAIL the datagram client of the start before could not be made")
    exit(1)
}
check(sendDatagram(datagramOfBefore, to: thePortOfTheGate, "9"), "the datagram of the start before was sent")
check(udpGateIsHeld.wait(timeout: .now() + 10) == .success,
      "the flow of the start before stopped at the question to the helper")

// the question of a name that came to this machine itself: its thread stops
// at the same question, and it would be answered by the dns of this app
guard let clientOfTheDNS = connectClient(from: theClientOfTheDNS, to: thePortOfTheGate) else {
    print("  FAIL the client of the dns could not be connected")
    exit(1)
}
let theQuestion = aQuestionOfAName()
var theFrame = Data()
theFrame.append(UInt8((theQuestion.count >> 8) & 0xFF))
theFrame.append(UInt8(theQuestion.count & 0xFF))
theFrame.append(theQuestion)
check(theFrame.withUnsafeBytes { raw -> Bool in
    guard let base = raw.baseAddress else { return false }
    return write(clientOfTheDNS, base, raw.count) == raw.count
}, "the client of the dns sent its question")
check(dnsGateIsHeld.wait(timeout: .now() + 10) == .success,
      "the thread of the dns of the start before stopped at the question to the helper")

// the gateway goes off and comes up again on the same port while the threads
// of the start before are held
gatePlane.stop()
guard case .success = gatePlane.start(port: thePortOfTheGate, address: "127.0.0.1") else {
    print("  FAIL the gateway could not come up again on the same port")
    exit(1)
}
check(gatePlane.tcpPort == thePortOfTheGate, "the gateway came up again on the same port")
// the rules of the start of now: they are not the rules of the start before
let takeOfTheStartOfNow = gatePlane.updateRulesIfTheyCanBeTaken([ruleToC],
                                                                  currentProxies: [proxyA, proxyB, proxyC],
                                                                  currentChains: [:])
check(takeOfTheStartOfNow.all, "the rules of the start of now went in")

// the flow of datagrams of the start of now is made by the same client, and
// it is made before the old datagram is let go
check(sendDatagram(datagramOfBefore, to: thePortOfTheGate, "1"), "the client of the datagrams sent its datagram again")
guard let answerOfTheStartOfNow = readDatagram(datagramOfBefore) else {
    print("  FAIL the client of the datagrams got no answer from the start of now")
    exit(1)
}
check(answerOfTheStartOfNow == Data("C1".utf8),
      "the flow of datagrams of the start of now went by the rule of the start of now")

// the threads of the start before are let go
let connectsBeforeTheRelease = (fakeA.connectsDone, fakeB.connectsDone,
                                fakeC.connectsDone, fakeD.connectsDone)
let associatesBeforeTheRelease = (fakeA.associatesDone, fakeB.associatesDone,
                                  fakeC.associatesDone, fakeD.associatesDone)
tcpGate.signal()
dnsGate.signal()
udpGate.signal()

// the connection of the start before is ended and is not answered by the
// rules of the start of now
let whatTheOldClientGot = closedOrNot(clientOfBefore)
if !endedOrNot(whatTheOldClientGot) {
    print("  the client of the start before got: \(whatTheOldClientGot)")
}
check(endedOrNot(whatTheOldClientGot),
      "the connection of the start before was ended by the plane of the start of now")
Darwin.close(clientOfBefore)

// the question of a name of the start before is not answered by the dns of
// this app either
let whatTheDNSClientGot = closedOrNot(clientOfTheDNS)
if !endedOrNot(whatTheDNSClientGot) {
    print("  the client of the dns got: \(whatTheDNSClientGot)")
}
check(endedOrNot(whatTheDNSClientGot),
      "the question of a name of the start before was not answered by the dns of this app")
Darwin.close(clientOfTheDNS)

// the plane saw that the start was over, and it says so
linesOfTheGate.lock()
let saidByTheGate = whatTheGateSaid.joined(separator: " | ")
linesOfTheGate.unlock()
check(saidByTheGate.contains("was started again while it was coming in"),
      "the plane saw that the start of the old connections was over")
check((fakeA.connectsDone, fakeB.connectsDone, fakeC.connectsDone, fakeD.connectsDone) == connectsBeforeTheRelease,
      "the connection of the start before did not go to a proxy")

// the datagram of the start before does not go into the flow of the start of
// now, and the flow of the start of now is not taken away by the end of the
// flow of the start before
check(readDatagram(datagramOfBefore, seconds: 3) == nil,
      "the datagram of the start before did not go into the flow of the start of now")
check(sendDatagram(datagramOfBefore, to: thePortOfTheGate, "2"), "the client of the datagrams sent its datagram again")
guard let answerAfterTheOld = readDatagram(datagramOfBefore) else {
    print("  FAIL the client of the datagrams got no answer after the old datagram")
    exit(1)
}
check(answerAfterTheOld == Data("C2".utf8),
      "the flow of datagrams of the start of now was not taken away by the flow of the start before")
check((fakeA.associatesDone, fakeB.associatesDone, fakeC.associatesDone, fakeD.associatesDone) == associatesBeforeTheRelease,
      "the datagram of the start before did not go to a proxy of datagrams")
Darwin.close(datagramOfBefore)

// and the traffic of the start of now goes by the rules of the start of now
guard let clientOfNow = connectClient(from: 45833, to: thePortOfTheGate) else {
    print("  FAIL the client of the start of now could not be connected")
    exit(1)
}
defer { Darwin.close(clientOfNow) }
check(write(clientOfNow, Array("0".utf8), 1) == 1, "the client of the start of now sent its bytes")
guard let answerOfNow = readExactly(clientOfNow, 2) else {
    print("  FAIL the client of the start of now got no answer")
    exit(1)
}
check(answerOfNow == Data("C0".utf8), "the connection of the start of now went by the rule of the start of now")

// ---------------------------------------------------------------- the shape of the code

print("gateway hot rules code tests:")

let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let controller = (try? String(contentsOf: appDir.appendingPathComponent("GatewayController.swift"),
                              encoding: .utf8)) ?? ""
let viewModel = (try? String(contentsOf: appDir.appendingPathComponent("ProxiRouteViewModel.swift"),
                              encoding: .utf8)) ?? ""
let dataPlaneSource = (try? String(contentsOf: appDir.appendingPathComponent("GatewayDataPlane.swift"),
                              encoding: .utf8)) ?? ""
check(!controller.isEmpty, "the source of the controller of the gateway is there")
check(!viewModel.isEmpty, "the source of the view model is there")
check(!dataPlaneSource.isEmpty, "the source of the plane of the gateway is there")

// The part of a file that is between two places.
func part(of source: String, after marker: String, until next: String) -> String {
    guard let start = source.range(of: marker) else { return "" }
    let rest = source[start.upperBound...]
    guard let end = rest.range(of: next) else { return "" }
    return String(rest[rest.startIndex..<end.lowerBound])
}

// The change of the rules is a change of the rules alone.
//
// It does not turn the gateway off and on: the person who changes a rule
// expects the next connection to go by the new rule, and the gateway does not
// have to be restarted for that.
check(controller.contains("func updateRules(_ newRules: [EngineRule]"),
      "the controller of the gateway has a way to take the new rules")
check(controller.contains("dataPlane.updateRulesIfTheyCanBeTaken(newRules"),
      "the new rules are given to the plane that carries the traffic")

let changeOfRules = part(of: controller, after: "func updateRules(_ newRules: [EngineRule]",
                          until: "\n    func ")
check(!changeOfRules.isEmpty, "the change of the rules is there")
check(!changeOfRules.contains("start()"), "the change of the rules does not turn the gateway on")
check(!changeOfRules.contains("stop()"), "the change of the rules does not turn the gateway off")
check(!changeOfRules.contains("apply()"), "the change of the rules does not do the whole work of the gateway")
check(!changeOfRules.contains("proxies ="), "the change of the rules does not change the set of the proxies that the plane is routing by")
check(!changeOfRules.contains("chains ="), "the change of the rules does not change the chains that the plane is routing by")
check(!changeOfRules.contains("options ="), "the change of the rules does not touch the switches above the rules")

// The plane asks the question with the set it was given, and puts the list in
// under the same lock.
//
// The lock matters: if the question were asked and the list put in in two
// turns, a whole set could come in between them, and the rules would be put
// in beside a set they were not asked about.
let takingOfRules = part(of: dataPlaneSource, after: "func updateRulesIfTheyCanBeTaken(",
                         until: "\n    // The rules as they are right now.")
check(!takingOfRules.isEmpty, "the way the rules go into the plane is there")
check(takingOfRules.contains("as: proxies,"),
      "the question is asked against the proxies the plane was given")
check(takingOfRules.contains("otherChains: chains"),
      "the question is asked against the chains the plane was given")
check(takingOfRules.contains("stateLock.lock()"),
      "the question and the putting in are under one lock")
check(takingOfRules.contains("rules = newRules"),
      "the rules are put in by the same lock")
check(!takingOfRules.contains("updateRules(newRules)"),
      "the putting in does not go through another lock")
check(takingOfRules.contains("if take.all"),
      "the list goes in whole or not at all")

// The configuration that the gateway will use the next time it comes up.
//
// It is an optional snapshot and not three empty tables: a table of rules
// that is empty is a configuration that was accepted, and that is not the
// same thing as a gateway that was never given a configuration at all.
//
// And the two doors into it are one door: the rules that are saved and the
// configuration that is set are taken in the same way, whole or not at all.
check(controller.contains("private var pending: PendingConfiguration?"),
      "the configuration that the gateway will use is an optional snapshot")
let theSettingOfTheConfiguration = part(of: controller, after: "func setTheConfiguration(rules newRules",
                                         until: "\n    func ")
check(!theSettingOfTheConfiguration.isEmpty, "the door of the configuration is there")
check(theSettingOfTheConfiguration.contains("takeTheConfiguration(rules: newRules"),
      "the configuration that is set goes in by the one door")
check(changeOfRules.contains("takeTheConfiguration(rules: newRules"),
      "the rules that are saved go in by the same one door")
let theOneDoor = part(of: controller, after: "private func takeTheConfiguration(rules newRules",
                      until: "\n    // ")
check(!theOneDoor.isEmpty, "the one door of the configuration is there")
check(theOneDoor.contains("guard take.all else { return take }"),
      "the configuration goes in as a whole or it does not go in")
check(theOneDoor.contains("pending = PendingConfiguration("),
      "the configuration that is accepted is the one that is kept")

// The gateway is on when the whole set went in and the traffic is taken in.
//
// A gateway that says that it is on while nobody waits on the port sends the
// traffic of the clients nowhere.
let theTurningOn = part(of: controller, after: "func start() {", until: "\n    func ")
if let asked = theTurningOn.range(of: "dataPlane.commit("),
   let going = theTurningOn.range(of: "dataPlane.go()"),
   let said = theTurningOn.range(of: "isRunning = true") {
    check(asked.lowerBound < going.lowerBound, "the set goes in before the traffic is taken in")
    check(going.lowerBound < said.lowerBound, "the gateway is said to be on after the traffic is taken in")
} else {
    check(false, "the order of the set and of the traffic of the gateway is checked")
}

// The window does not say that the gateway is on because the helper says so.
//
// The answer of the helper is about the rules of the filter, and it is not
// the answer of the question "is the gateway on": a helper that says that
// its rules are in place while nobody waits on the port is a gateway that
// sends the traffic of the clients to a port where nobody waits for it.
let theRefresh = part(of: controller, after: "func refresh() {", until: "\n    // ")
check(!theRefresh.isEmpty, "the question that is asked every few seconds is there")
check(theRefresh.contains("localGatewayIsUp"),
      "the state of the gateway is not read from the answer of the helper alone")
check(theRefresh.contains("theRulesPointWhereTheProgramWaits(response)"),
      "the rules of the filter have to point at the place the program waits on")
check(!theRefresh.contains("isRunning = result.response.gatewayEnabled"),
      "the window is not told that the gateway is on by the answer of the helper alone")

// The gateway that comes up later does not throw the rules away.
//
// The rules that were saved while the gateway was waiting are the ones the
// first connection after it comes up goes by. The turn on of the gateway does
// not put the list of the rules of before in the plane again.
let turnOn = part(of: controller, after: "func start() {", until: "\n    func ")
check(!turnOn.isEmpty, "the turning on of the gateway is there")

// The whole set goes into the plane when the gateway comes up, and not when
// the checks that say whether it can come up say no.
//
// A check that says no leaves the old listener and the set it is routing by
// as they are: a set that is put in beside a listener that keeps running
// would be a set that the filter of the machine does not know about.
let theApply = part(of: controller, after: "func apply()", until: "\n    func ")
check(!theApply.isEmpty, "the whole work of the gateway is there")
check(!theApply.contains("dataPlane.update("),
      "the whole set does not go into the plane before the checks that say whether the gateway can come up")
if let checks = turnOn.range(of: "let name = interface.trimmingCharacters"),
   let listener = turnOn.range(of: "dataPlane.bind(address: redirectAddress)"),
   let helper = turnOn.range(of: "enableHelper(redirectAddress: redirectAddress"),
   let commit = turnOn.range(of: "dataPlane.commit("),
   let go = turnOn.range(of: "dataPlane.go()") {
    check(checks.lowerBound < commit.lowerBound,
          "the set goes into the plane after the checks that say whether the gateway can come up")
    if let asked = turnOn.range(of: "whatTheSetCannotCarry("),
       let closed = turnOn.range(of: "dataPlane.stop()", range: asked.upperBound..<turnOn.endIndex) {
        check(asked.lowerBound < closed.lowerBound,
              "the configuration of the app is asked about before the listener of before is closed")
    } else {
        check(false, "the configuration of the app is asked about before the listener of before is closed")
    }
    check(listener.lowerBound < helper.lowerBound,
          "the port is bound before the helper is asked, so that the filter does not point at a port that nobody listens on")
    check(helper.lowerBound < commit.lowerBound,
          "the set goes into the plane after the helper has taken the rules of the filter in")
    check(commit.lowerBound < go.lowerBound,
          "the traffic is taken in after the set is in force")
} else {
    check(false, "the order of the coming up of the gateway is checked")
}

// The rules are read from the place they are written down in, and the ones
// that were read are the ones that are given to the gateway.
check(viewModel.contains("private func deliverRulesToTheGateway(theListThatWasWritten written:"),
      "the view model has a way to give the rules to the gateway")

let deliveryToGateway = part(of: viewModel, after: "private func deliverRulesToTheGateway(theListThatWasWritten written:",
                              until: "\n    func ")
check(!deliveryToGateway.isEmpty, "the way the rules are given to the gateway is there")
// The conversion of the list into the rules of the engine lives in a file of
// its own now (EngineRulesFromPreferences), so that the window and the
// question about the table of the gateway read the list the same way. The
// order is what this check is about: the rules are made before the gateway
// is given them.
if let read = deliveryToGateway.range(of: "EngineRulesFromPreferences.rules(of: written)"),
   let given = deliveryToGateway.range(of: "gateway.updateRules(") {
    check(read.lowerBound < given.lowerBound,
          "the rules are read before they are given to the gateway")
} else {
    check(false, "the rules are read before they are given to the gateway")
}

// The list is read once.
//
// The rules that go to the gateway and the list the answer of the gateway is
// about have to be made of one list: a list that another program writes in
// between the two reads would be given the answer of the first one.
let readsOfTheList = deliveryToGateway.components(separatedBy: "forKey: \"proxyRules\"").count - 1
check(readsOfTheList == 1, "the list of the rules is read once in the delivery")

// The list that is given to the gateway is the list that was read.
//
// The rules of the window are written into the preferences by the window
// itself, so the app has to read them again: a list that was kept from
// before would be a list of the rules of before.
let readList = deliveryToGateway.range(of: "let list = EngineRulesFromPreferences.rules(of: written)")
check(readList != nil, "the list of the rules is read into a name of its own")
if let readList {
    let given = deliveryToGateway.range(of: "gateway.updateRules(list")
    check(given != nil, "the list that was read is the one that is given to the gateway")
    if let given {
        check(readList.lowerBound < given.lowerBound,
              "the list that is given to the gateway was read first")
    }
}

// The rules go into the gateway only when they need nothing that the gateway
// was not given.
//
// The action of a rule is the id of a proxy or of a chain, so a rule depends
// on the proxies and on the chains it names. A rule that needs a proxy the
// gateway was not given would point at a proxy that is not there, and the
// traffic would go straight out.
//
// Only the proxies and the chains that the rules really name are looked at: a
// proxy that was added and that no rule names must not stop the rules from
// going in.
//
// The gateway is asked, because it is the one that knows the set it was given,
// and the list of the app goes with the question: without it the question
// could not be asked at all.
check(deliveryToGateway.contains("currentProxies: endpoints"),
      "the list of the proxies of the app goes with the rules to the gateway")
check(deliveryToGateway.contains("currentChains: chainMap"),
      "the list of the chains of the app goes with the rules to the gateway")
if let given = deliveryToGateway.range(of: "gateway.updateRules(list"),
   let asked = deliveryToGateway.range(of: "let take = ") {
    check(asked.lowerBound < given.lowerBound,
          "the gateway is asked before the rules are given to it")
} else {
    check(false, "the gateway is asked before the rules are given to it")
}
if let branch = deliveryToGateway.range(of: "} else {") {
    let rest = String(deliveryToGateway[branch.upperBound...])
    check(!rest.contains("gateway.updateRules("),
          "the rules are not given to the gateway when they need something it was not given")
    check(!rest.contains("startGateway()"),
          "the gateway is not restarted for a change of the rules")
    check(!rest.contains("gateway.apply()"),
          "the gateway is not started and stopped for a change of the rules")
    check(!rest.contains("stopGateway()"),
          "the gateway is not turned off for a change of the rules")
    // The line that is said out loud has to say that the whole list did not
    // go in: a person who changes two rules and does not see the traffic
    // change has to be able to see that neither of the two changes went in.
    check(rest.contains("the new list of the rules is not applied"),
          "the line says that the whole new list of the rules is not applied")
    check(rest.contains("the gateway keeps the list of the rules it is running"),
          "the line says that the gateway keeps the list of the rules it is running")
    // The two reasons are told apart: a rule that needs a proxy the gateway
    // was not given goes in when the configuration of the gateway is loaded
    // again, and a rule that needs something the list of the app does not have
    // is broken itself.
    check(rest.contains("take.missing"),
          "the line names the rules that the gateway was not given")
    check(rest.contains("take.unknown"),
          "the line names the rules that are broken themselves")
    // The broken one comes first: the list of the app has to be put right
    // before the configuration of the gateway is loaded again, because the
    // configuration of the gateway is the list of the app as well.
    if let unknown = rest.range(of: "take.unknown"),
       let missing = rest.range(of: "take.missing") {
        check(unknown.lowerBound < missing.lowerBound,
              "the line says the broken rules first")
    } else {
        check(false, "the line says the broken rules first")
    }
} else {
    check(false, "the delivery has a branch for the rules that the gateway cannot take")
}

let changedInTheWindow = part(of: viewModel, after: "func rulesWereChangedInTheWindow(theListThatWasWritten:",
                               until: "\n    func ")
check(!changedInTheWindow.isEmpty, "the change of the rules in the window is there")
if let delivery = changedInTheWindow.range(of: "deliverRulesToTheGateway(theListThatWasWritten:"),
   let guardOfTunnel = changedInTheWindow.range(of: "guard let session = tunnelSession") {
    check(delivery.lowerBound < guardOfTunnel.lowerBound,
          "the rules are given to the gateway before the question of the tunnel is asked")
} else {
    check(false, "the rules are given to the gateway before the question of the tunnel is asked")
}

// A save carries one list.
//
// The list that was written is the list that goes to the gateway, the list
// the identity of the extension is made of, and the list that goes to the
// extension. When another program replaces the list in the preferences in the
// middle of it, the rest of the save stops: the list that is there now was
// not written by this save.
check(changedInTheWindow.contains("guard RuleListClaim.theSameList(theListThatWasWritten, theListOfThePreferences()) else {"),
      "the save looks at the preferences again before it goes on to the extension")
check(changedInTheWindow.contains("rememberTheListThatHasToBeRunning(theList: theListThatWasWritten)"),
      "the identity the extension is asked about is made of the list of this save")
check(changedInTheWindow.contains("RuleManager.applyRules(session: session, rules: theListThatWasWritten, from: \"the rules window\""),
      "the list of this save is the list that goes to the extension")
check(deliveryToGateway.contains("guard RuleListClaim.theSameList(written, dicts) else {"),
      "the gateway is given nothing when the list of this save is not in the preferences any more")
check(deliveryToGateway.contains("theListItIsAbout: written"),
      "the answer about the gateway is about the list of this save")

// The change of the profile is a different thing.
//
// It carries the rules with it, but it carries the proxies of the profile of
// before as well. The rules of the gateway must not be mixed with it: a rule
// that points at a proxy of another profile would send the traffic of the
// terminals to a place that is not there.
let changeOfProfile = part(of: viewModel, after: "private func deliverChangeToExtension()",
                           until: "\n    private func ")
check(!changeOfProfile.isEmpty, "the change of the profile is there")
check(!changeOfProfile.contains("deliverRulesToTheGateway("),
      "the change of the profile does not give the rules to the gateway")

print("gateway hot rules tests: ALL PASS")
