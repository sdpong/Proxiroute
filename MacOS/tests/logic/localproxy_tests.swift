import Foundation
import Darwin

// The proxy server of the app.
//
// The test starts the server on a port of its own, talks to it with a
// SOCKS5 client and with an http client, and looks at what comes back. A
// server that only works when a person clicks on it is a server that is
// never tested.
//
// Compiled as main.swift by run.sh.

// the output is not buffered: the test may hang, and then the lines that
// were printed before are the ones that say where it stopped
setvbuf(stdout, nil, _IONBF, 0)

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

// MARK: - the echo server the proxy talks to

// A server that sends back what it gets. It stands for the site the client
// wants to reach.
final class EchoServer {
    private var fd: Int32 = -1
    private var thread: Thread?
    private(set) var port: Int = 0

    func start() -> Bool {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return false }
        var yes: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(0).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(socket, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(socket, 16) == 0 else {
            Darwin.close(socket)
            return false
        }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                getsockname(socket, generic, &length)
            }
        }
        port = Int(UInt16(bigEndian: local.sin_port))
        fd = socket
        let thread = Thread { [weak self] in self?.loop() }
        thread.stackSize = 256 * 1024
        thread.start()
        self.thread = thread
        return true
    }

    private func loop() {
        while true {
            let client = Darwin.accept(fd, nil, nil)
            if client < 0 { return }
            serve(client)
            Darwin.close(client)
        }
    }

    // The connection is served until it is over.
    //
    // A request for "/open" is a request for a connection that stays open: the
    // server reads it, sends it back and waits for more instead of hanging up.
    // The connection of a test that asks for one has to stay open, or the proxy
    // closes the flow it is about and there is nothing left to look at.
    //
    // Every other request is served the way it was: read once, send it back,
    // hang up.
    private func serve(_ client: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.recv(client, &buffer, buffer.count, 0)
            if n <= 0 { return }
            _ = buffer[0..<n].withUnsafeBytes { raw in
                Darwin.send(client, raw.baseAddress, raw.count, 0)
            }
            let text = String(decoding: buffer[0..<n], as: UTF8.self)
            if !text.contains("/open") { return }
        }
    }

    // the udp side of the echo server. a datagram comes in and the same
    // datagram goes back.
    private var udpFD: Int32 = -1
    private(set) var udpPort: Int = 0

    func startUDP() -> Bool {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard socket >= 0 else { return false }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(0).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(socket, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(socket)
            return false
        }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                getsockname(socket, generic, &length)
            }
        }
        udpPort = Int(UInt16(bigEndian: local.sin_port))
        udpFD = socket
        let thread = Thread { [weak self] in self?.udpLoop() }
        thread.stackSize = 256 * 1024
        thread.start()
        return true
    }

    private func udpLoop() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            var from = sockaddr_in()
            var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { pointer -> Int in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    recvfrom(udpFD, &buffer, buffer.count, 0, generic, &fromLength)
                }
            }
            if n > 0 {
                // the answer goes back to the one who sent it
                withUnsafePointer(to: &from) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        buffer[0..<n].withUnsafeBytes { raw in
                            sendto(udpFD, raw.baseAddress, raw.count, 0, generic, fromLength)
                        }
                    }
                }
            }
        }
    }

    func stop() {
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
            fd = -1
        }
    }
}

// MARK: - a client that talks to the server

func connectLocal(port: Int) -> Int32? {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard socket >= 0 else { return nil }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(UInt16(port)).bigEndian
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let connected = withUnsafePointer(to: &address) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            Darwin.connect(socket, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    if connected != 0 {
        Darwin.close(socket)
        return nil
    }
    return socket
}

func sendBytes(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
    return bytes.withUnsafeBytes { raw -> Bool in
        var sent = 0
        while sent < raw.count {
            let n = Darwin.send(fd, raw.baseAddress!.advanced(by: sent), raw.count - sent, 0)
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}

func readSome(_ fd: Int32, _ count: Int) -> [UInt8] {
    var buffer = [UInt8](repeating: 0, count: count)
    let n = Darwin.recv(fd, &buffer, count, 0)
    return n > 0 ? Array(buffer[0..<n]) : []
}

// A minimal socks5 proxy that supports a UDP association. It answers the
// control handshake and echoes UDP datagrams with a prefix, so that the test
// can tell the way through the proxy from a direct way out.
final class FakeSocks5UDPProxy {
    private var tcpFD: Int32 = -1
    private var udpFD: Int32 = -1
    private let lock = NSLock()
    private var closed = false
    private var saw = false
    private var sawPayload = ""
    private var associationCount = 0
    private(set) var port: Int = 0
    private(set) var udpPort: Int = 0

    func start() -> Bool {
        let tcp = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        let udp = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard tcp >= 0, udp >= 0 else {
            if tcp >= 0 { Darwin.close(tcp) }
            if udp >= 0 { Darwin.close(udp) }
            return false
        }
        var yes: Int32 = 1
        setsockopt(tcp, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var tcpAddress = sockaddr_in()
        tcpAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        tcpAddress.sin_family = sa_family_t(AF_INET)
        tcpAddress.sin_port = in_port_t(0).bigEndian
        tcpAddress.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let tcpBound = withUnsafePointer(to: &tcpAddress) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(tcp, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        let tcpListening = tcpBound == 0 && Darwin.listen(tcp, 16) == 0
        var tcpLocal = sockaddr_in()
        var tcpLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        if tcpListening {
            _ = withUnsafeMutablePointer(to: &tcpLocal) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    getsockname(tcp, generic, &tcpLength)
                }
            }
        }
        var udpAddress = sockaddr_in()
        udpAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        udpAddress.sin_family = sa_family_t(AF_INET)
        udpAddress.sin_port = in_port_t(0).bigEndian
        udpAddress.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let udpBound = withUnsafePointer(to: &udpAddress) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(udp, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var udpLocal = sockaddr_in()
        var udpLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        if udpBound == 0 {
            _ = withUnsafeMutablePointer(to: &udpLocal) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    getsockname(udp, generic, &udpLength)
                }
            }
        }
        guard tcpListening, udpBound == 0 else {
            Darwin.close(tcp)
            Darwin.close(udp)
            return false
        }
        tcpFD = tcp
        udpFD = udp
        port = Int(UInt16(bigEndian: tcpLocal.sin_port))
        udpPort = Int(UInt16(bigEndian: udpLocal.sin_port))
        let tcpThread = Thread { [weak self] in self?.tcpLoop() }
        tcpThread.stackSize = 128 * 1024
        tcpThread.start()
        let udpThread = Thread { [weak self] in self?.udpLoop() }
        udpThread.stackSize = 128 * 1024
        udpThread.start()
        return true
    }

    func stop() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()
        if tcpFD >= 0 { Darwin.close(tcpFD); tcpFD = -1 }
        if udpFD >= 0 { Darwin.close(udpFD); udpFD = -1 }
    }

    func observation() -> (sawWFC: Bool, payload: String, associations: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (saw, sawPayload, associationCount)
    }

    private func tcpLoop() {
        while true {
            let client = Darwin.accept(tcpFD, nil, nil)
            if client < 0 { return }
            let thread = Thread { [weak self] in self?.serve(client: client) }
            thread.stackSize = 128 * 1024
            thread.start()
        }
    }

    private func serve(client: Int32) {
        defer { Darwin.close(client) }
        LocalProxySocket.setTimeout(client, 5)
        guard let greeting = LocalProxySocket.recvExact(client, 2), greeting[0] == 0x05 else { return }
        let methodCount = Int(greeting[1])
        guard methodCount > 0, LocalProxySocket.recvExact(client, methodCount) != nil else { return }
        guard LocalProxySocket.sendAll(client, Data([0x05, 0x00])) else { return }
        guard let request = LocalProxySocket.recvExact(client, 4),
              request[0] == 0x05, request[1] == 0x03 else { return }
        let addressLength: Int
        switch request[3] {
        case 0x01: addressLength = 4
        case 0x04: addressLength = 16
        case 0x03:
            guard let length = LocalProxySocket.recvExact(client, 1)?.first else { return }
            addressLength = Int(length)
        default: return
        }
        guard LocalProxySocket.recvExact(client, addressLength + 2) != nil else { return }
        lock.lock()
        associationCount += 1
        lock.unlock()
        var reply = Data([0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1])
        reply.append(UInt8((udpPort >> 8) & 0xFF))
        reply.append(UInt8(udpPort & 0xFF))
        guard LocalProxySocket.sendAll(client, reply) else { return }
        var buffer = [UInt8](repeating: 0, count: 1)
        while recv(client, &buffer, 1, 0) > 0 {}
    }

    private func udpLoop() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { pointer -> Int in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    recvfrom(udpFD, &buffer, buffer.count, 0, generic, &length)
                }
            }
            if n <= 0 {
                lock.lock()
                let done = closed
                lock.unlock()
                if done { return }
                continue
            }
            let data = Array(buffer[0..<n])
            guard data.count > 10, data[3] == 0x01 else { continue }
            let port = (Int(data[8]) << 8) | Int(data[9])
            let payload = String(decoding: data[10...], as: UTF8.self)
            lock.lock()
            saw = port == 4500
            sawPayload = payload
            lock.unlock()
            var reply = Array(data[0..<10])
            reply.append(contentsOf: Array("via-socks5-".utf8))
            reply.append(contentsOf: data[10...])
            _ = withUnsafePointer(to: &from) { pointer -> Int in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    reply.withUnsafeBytes { raw in
                        sendto(udpFD, raw.baseAddress, raw.count, 0, generic, length)
                    }
                }
            }
        }
    }
}

// MARK: - the test

let echo = EchoServer()
guard echo.start() else {
    print("FAIL the echo server did not start")
    exit(1)
}
_ = echo.startUDP()

var settings = LocalProxySettings.default
settings.enabled = true
settings.protocolMode = .both
settings.listenAddress = "127.0.0.1"
settings.port = 45871
settings.upstream = .direct
// the udp association is off by default: a server that carries udp is
// something a person asks for
settings.udpEnabled = true

let server = LocalProxyServer()
server.logHandler = { message, level in
    if level == "ERROR" { print("  note the server says: \(message)") }
}
var startResult: LocalProxyServer.StartResult? = nil
server.start(settings: settings) { startResult = $0 }
guard case .started? = startResult else {
    print("FAIL the server did not start: \(String(describing: startResult))")
    exit(1)
}
print("  ok   the server starts")

// socks5: the greeting, the request, and the answer
if let client = connectLocal(port: settings.port) {
    check("the greeting is answered", sendBytes(client, [0x05, 0x01, 0x00]))
    let greeting = readSome(client, 2)
    check("the server answers the greeting", greeting == [0x05, 0x00])

    var request: [UInt8] = [0x05, 0x01, 0x00, 0x01, 127, 0, 0, 1]
    request.append(UInt8((echo.port >> 8) & 0xFF))
    request.append(UInt8(echo.port & 0xFF))
    check("the request is sent", sendBytes(client, request))
    let answer = readSome(client, 10)
    check("the server grants the request", answer.count == 10 && answer[0] == 0x05 && answer[1] == 0x00)

    check("the payload goes out", sendBytes(client, Array("hello".utf8)))
    let back = readSome(client, 5)
    check("the payload comes back", String(decoding: back, as: UTF8.self) == "hello")
    Darwin.close(client)
} else {
    check("the client can reach the server", false)
}

// http: CONNECT
if let client = connectLocal(port: settings.port) {
    let request = "CONNECT 127.0.0.1:\(echo.port) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
    check("the connect is sent", sendBytes(client, Array(request.utf8)))
    let answer = readSome(client, 64)
    let text = String(decoding: answer, as: UTF8.self)
    check("the server answers the connect", text.contains("200"))
    check("the payload goes out", sendBytes(client, Array("hello".utf8)))
    let back = readSome(client, 5)
    check("the payload comes back", String(decoding: back, as: UTF8.self) == "hello")
    Darwin.close(client)
} else {
    check("the client can reach the server", false)
}

// a port that is taken is reported with the name of the program that has it
let second = LocalProxyServer()
var secondResult: LocalProxyServer.StartResult? = nil
second.start(settings: settings) { secondResult = $0 }
if case .failed(let reason)? = secondResult {
    check("the taken port is reported", reason.contains("taken") || reason.contains("taken by"))
} else {
    check("the taken port is reported", false)
}

// the traffic of the clients is counted
//
// The tables of the window are fed by the extension while the route mode is
// on, and the extension is stopped in the server mode. The server counts the
// traffic of the clients itself, or the tables would be empty in the one
// mode where the app does the work.
var snapshot = server.trafficSnapshot()
// the flows are closed when the far side goes away, so the totals are given
// a moment to arrive
for _ in 0..<20 {
    snapshot = server.trafficSnapshot()
    if snapshot.totals.first(where: { $0.proxy == "Direct" })?.connections ?? 0 >= 2 { break }
    Thread.sleep(forTimeInterval: 0.1)
}
let direct = snapshot.totals.first { $0.proxy == "Direct" }
check("the traffic of the clients is counted", direct != nil)
check("both connections are counted", (direct?.connections ?? 0) >= 2)
check("what the clients sent is counted", (direct?.bytesUp ?? 0) >= 10)
check("what came back is counted", (direct?.bytesDown ?? 0) >= 10)
check("the open connections leave the list when they are over", snapshot.flows.isEmpty)
check("a direct connection is named Direct", LocalProxyServer.proxyName(.direct) == "Direct")
check("a blocked connection is named BLOCK", LocalProxyServer.proxyName(.blocked) == "BLOCK")
// the traffic of every client is counted apart: the table of the window says
// who carried what, and a client on the network has an address of its own
check("the traffic knows the client it came from", !(direct?.client.isEmpty ?? true))
check("every client and proxy has a line of its own", {
    let pairs = snapshot.totals.map { "\($0.client)|\($0.proxy)" }
    return Set(pairs).count == pairs.count
}())
check("the clients of the network are counted apart",
      snapshot.totals.filter { $0.proxy == "Direct" }.allSatisfy { !$0.client.isEmpty })

// the udp association of socks5
//
// The client opens an association over tcp, is told the port its datagrams
// have to go to, and sends them there. The datagrams carry the address they
// are for in a small header.
if let client = connectLocal(port: settings.port) {
    sendBytes(client, [0x05, 0x01, 0x00])
    _ = readSome(client, 2)
    // udp associate
    sendBytes(client, [0x05, 0x03, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
    let answer = readSome(client, 10)
    check("the association is granted", answer.count == 10 && answer[0] == 0x05 && answer[1] == 0x00)
    if answer.count == 10 {
        let relayPort = (Int(answer[8]) << 8) | Int(answer[9])
        check("the relay has a port", relayPort > 0)

        // a datagram for the echo server, in the socks5 udp header
        let echoPort = echo.udpPort
        var datagram: [UInt8] = [0x00, 0x00, 0x00, 0x01, 127, 0, 0, 1]
        datagram.append(UInt8((echoPort >> 8) & 0xFF))
        datagram.append(UInt8(echoPort & 0xFF))
        datagram.append(contentsOf: Array("hello".utf8))

        let udp = socket(AF_INET, SOCK_DGRAM, 0)
        // the wait for the answer is not for ever: a test that hangs says
        // nothing about what went wrong
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(udp, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var to = sockaddr_in()
        to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        to.sin_family = sa_family_t(AF_INET)
        to.sin_port = in_port_t(UInt16(relayPort)).bigEndian
        to.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let sent = withUnsafePointer(to: &to) { pointer -> Int in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                datagram.withUnsafeBytes { raw in
                    sendto(udp, raw.baseAddress, raw.count, 0, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        check("the datagram goes out", sent == datagram.count)

        // and the answer comes back with the same header
        var back = [UInt8](repeating: 0, count: 2048)
        var from = sockaddr_in()
        var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &from) { pointer -> Int in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                recvfrom(udp, &back, back.count, 0, generic, &fromLength)
            }
        }
        check("the answer comes back", ready > 10)
        if ready > 10 {
            let payload = String(decoding: back[10..<ready], as: UTF8.self)
            check("the payload is the answer of the far side", payload == "hello")
        }
        Darwin.close(udp)
    }
    Darwin.close(client)
} else {
    check("the client can reach the server", false)
}

// wifi calling through an upstream socks5 proxy
//
// The proxy server's own udp association must carry the datagrams through
// the upstream socks5 proxy when the way out is a socks5 proxy. The target is
// UDP 4500, the NAT-T port of ePDG.
let fakeProxy = FakeSocks5UDPProxy()
check("the fake socks5 udp proxy starts", fakeProxy.start())
if fakeProxy.port > 0 {
    var wfcSettings = LocalProxySettings.default
    wfcSettings.enabled = true
    wfcSettings.protocolMode = .both
    wfcSettings.listenAddress = "127.0.0.1"
    wfcSettings.port = 45872
    wfcSettings.udpEnabled = true
    wfcSettings.upstream = .proxy("fake-socks5")
    let wfcServer = LocalProxyServer()
    wfcServer.proxyConfigs = [ProxyEndpoint(id: "fake-socks5", name: "fake-socks5",
                                            type: "socks5", host: "127.0.0.1",
                                            port: fakeProxy.port,
                                            username: nil, password: nil)]
    wfcServer.logHandler = { message, level in
        if level == "ERROR" { print("  note the wfc server says: \(message)") }
    }
    var wfcStart: LocalProxyServer.StartResult? = nil
    wfcServer.start(settings: wfcSettings) { wfcStart = $0 }
    check("the wfc proxy server starts", {
        if case .started? = wfcStart { return true }
        return false
    }())
    if let client = connectLocal(port: wfcSettings.port) {
        _ = sendBytes(client, [0x05, 0x01, 0x00])
        _ = readSome(client, 2)
        _ = sendBytes(client, [0x05, 0x03, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
        let answer = readSome(client, 10)
        check("the wfc association is granted", answer.count == 10 && answer[0] == 0x05 && answer[1] == 0x00)
        if answer.count == 10 {
            let relayPort = (Int(answer[8]) << 8) | Int(answer[9])
            var datagram: [UInt8] = [0x00, 0x00, 0x00, 0x01, 127, 0, 0, 1,
                                     0x11, 0x94]
            datagram.append(contentsOf: Array("wfc".utf8))
            let udp = socket(AF_INET, SOCK_DGRAM, 0)
            LocalProxySocket.setTimeout(udp, 5)
            var to = sockaddr_in()
            to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            to.sin_family = sa_family_t(AF_INET)
            to.sin_port = in_port_t(UInt16(relayPort)).bigEndian
            to.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let sent = withUnsafePointer(to: &to) { pointer -> Int in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    datagram.withUnsafeBytes { raw in
                        sendto(udp, raw.baseAddress, raw.count, 0, generic,
                               socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            check("the wfc datagram goes out", sent == datagram.count)
            var back = [UInt8](repeating: 0, count: 2048)
            var from = sockaddr_in()
            var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let ready = withUnsafeMutablePointer(to: &from) { pointer -> Int in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    recvfrom(udp, &back, back.count, 0, generic, &fromLength)
                }
            }
            check("the wfc answer comes back", ready > 10)
            if ready > 10 {
                let payload = String(decoding: back[10..<ready], as: UTF8.self)
                check("the wfc datagram went through the upstream socks5 proxy",
                      payload == "via-socks5-wfc")
            }
            Darwin.close(udp)
            let observed = fakeProxy.observation()
            check("the upstream proxy saw UDP port 4500", observed.sawWFC)
            check("the upstream proxy saw the wfc payload", observed.payload == "wfc")
            check("the upstream proxy opened an association", observed.associations >= 1)
        }
        Darwin.close(client)
    } else {
        check("the wfc client can reach the server", false)
    }
    wfcServer.stop()
}
fakeProxy.stop()

// ---------------------------------------------------------------- wifi calling settings
//
// The settings of the Wi-Fi Calling redirect keep the phone address and
// refuse anything that is not an IPv4 address of a LAN client.
var wfc = WfcSettings()
wfc.clientAddress = " 192.168.254.162 "
check("the wfc client address is trimmed", wfc.normalized().clientAddress == "192.168.254.162")
check("a phone IPv4 address is accepted", WfcSettings.isIPv4("192.168.254.162"))
check("the loopback is not a phone address", !WfcSettings.isIPv4("127.0.0.1"))
check("the zero address is not a phone address", !WfcSettings.isIPv4("0.0.0.0"))
check("a multicast address is not a phone address", !WfcSettings.isIPv4("224.0.0.1"))
check("a short address is refused", !WfcSettings.isIPv4("192.168.1"))
check("a long address is refused", !WfcSettings.isIPv4("192.168.1.2.3"))
check("a number above 255 is refused", !WfcSettings.isIPv4("192.168.1.256"))
check("an empty wfc address is a problem", WfcSettings().problem() == .clientAddress)
check("a valid wfc address is accepted", wfc.normalized().problem() == nil)
let wfcStored = wfc.normalized()
let wfcEncoded = (try? JSONEncoder().encode(wfcStored)) ?? Data()
let wfcDecoded = try? JSONDecoder().decode(WfcSettings.self, from: wfcEncoded)
check("the wfc settings survive a round trip", wfcDecoded == wfcStored)
let wfcSuite = "com.sdpong.proxiroute.wfc-tests-\(ProcessInfo.processInfo.processIdentifier)"
if let wfcDefaults = UserDefaults(suiteName: wfcSuite) {
    wfcDefaults.removePersistentDomain(forName: wfcSuite)
    var enabledWfc = wfcStored
    enabledWfc.enabled = true
    enabledWfc.save(to: wfcDefaults)
    check("the wfc settings are loaded from the preferences", WfcSettings.load(from: wfcDefaults) == enabledWfc)
    wfcDefaults.removePersistentDomain(forName: wfcSuite)
} else {
    check("the wfc preferences suite can be made", false)
}

// ---------------------------------------------------------------- wifi calling udp forwarder
//
// The forwarder receives redirected UDP 500/4500 datagrams, asks the lookup
// for the original destination and carries them through the upstream socks5
// association. Fail-closed: an http proxy or a chain carries no UDP and the
// datagram is dropped.
let wfcProxy = FakeSocks5UDPProxy()
check("the wfc fake socks5 proxy starts", wfcProxy.start())
if wfcProxy.port > 0 {
    let wfcLock = NSLock()
    var wfcLookups: [(String, Int, String, Int)] = []
    var wfcMessages: [(String, String)] = []
    let wfcEndpoint = ProxyEndpoint(id: "fake-wfc", name: "fake-wfc", type: "socks5",
                                    host: "127.0.0.1", port: wfcProxy.port,
                                    username: nil, password: nil)
    let wfcForwarder = WfcUDPForwarder(configuration: WfcUDPForwarder.Configuration(
        listenAddress: "127.0.0.1",
        listenPort: 0,
        clientAddress: "127.0.0.1",
        lookup: { client, port, redirectAddress, redirectPort in
            wfcLock.lock()
            wfcLookups.append((client, port, redirectAddress, redirectPort))
            wfcLock.unlock()
            return ("203.0.113.10", 4500)
        },
        upstream: { _, _, _ in .proxy(wfcEndpoint) },
        log: { message, level in
            wfcLock.lock()
            wfcMessages.append((message, level))
            wfcLock.unlock()
        }))
    check("the wfc udp forwarder starts", wfcForwarder.start() == nil)
    let listenerPort = wfcForwarder.port
    check("the wfc udp forwarder listens on a port", listenerPort > 0)
    // The helper probes the port with a tcp connection. The listener takes
    // the probe and closes it at once, and does not fill its backlog.
    let probe = socket(AF_INET, SOCK_STREAM, 0)
    LocalProxySocket.setTimeout(probe, 2)
    var probeTo = sockaddr_in()
    probeTo.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    probeTo.sin_family = sa_family_t(AF_INET)
    probeTo.sin_port = in_port_t(UInt16(listenerPort)).bigEndian
    probeTo.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let probeConnected = withUnsafePointer(to: &probeTo) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            Darwin.connect(probe, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    check("the helper probe of the wfc port connects", probeConnected == 0)
    var probeByte: UInt8 = 0
    let probeClosed = recv(probe, &probeByte, 1, 0)
    check("the helper probe of the wfc port is closed at once", probeClosed == 0)
    Darwin.close(probe)
    let wfcClient = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
    var wfcClientAddress = sockaddr_in()
    wfcClientAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    wfcClientAddress.sin_family = sa_family_t(AF_INET)
    wfcClientAddress.sin_port = in_port_t(0).bigEndian
    wfcClientAddress.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let wfcBound = withUnsafePointer(to: &wfcClientAddress) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            Darwin.bind(wfcClient, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    check("the wfc client socket is bound", wfcBound == 0)
    var wfcLocal = sockaddr_in()
    var wfcLocalLength = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &wfcLocal) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            getsockname(wfcClient, generic, &wfcLocalLength)
        }
    }
    let wfcClientPort = Int(UInt16(bigEndian: wfcLocal.sin_port))
    LocalProxySocket.setTimeout(wfcClient, 5)
    var wfcTo = sockaddr_in()
    wfcTo.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    wfcTo.sin_family = sa_family_t(AF_INET)
    wfcTo.sin_port = in_port_t(UInt16(listenerPort)).bigEndian
    wfcTo.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let wfcPayload = Array("wfc-udp-test".utf8)
    let wfcSent = withUnsafePointer(to: &wfcTo) { pointer -> Int in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            wfcPayload.withUnsafeBytes { raw in
                sendto(wfcClient, raw.baseAddress, raw.count, 0, generic,
                       socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
    check("the wfc datagram reaches the forwarder", wfcSent == wfcPayload.count)
    var wfcBack = [UInt8](repeating: 0, count: 2048)
    var wfcFrom = sockaddr_in()
    var wfcFromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
    let wfcReady = withUnsafeMutablePointer(to: &wfcFrom) { pointer -> Int in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            recvfrom(wfcClient, &wfcBack, wfcBack.count, 0, generic, &wfcFromLength)
        }
    }
    check("the wfc answer comes back", wfcReady > 0)
    if wfcReady > 0 {
        let answer = String(decoding: wfcBack[0..<wfcReady], as: UTF8.self)
        check("the wfc answer went through the upstream socks5 proxy",
              answer == "via-socks5-wfc-udp-test")
    }
    let wfcObserved = wfcProxy.observation()
    check("the wfc upstream proxy saw UDP port 4500", wfcObserved.sawWFC)
    check("the wfc upstream proxy saw the payload", wfcObserved.payload == "wfc-udp-test")
    check("the wfc upstream proxy opened an association", wfcObserved.associations >= 1)
    wfcLock.lock()
    let lookups = wfcLookups
    wfcLock.unlock()
    check("the wfc lookup names the client and the redirected port",
          lookups.first?.0 == "127.0.0.1" && lookups.first?.1 == wfcClientPort
            && lookups.first?.2 == "127.0.0.1" && lookups.first?.3 == listenerPort)
    // the second datagram of the same client reuses the session and the
    // association: no second lookup and no second association
    let associationsBefore = wfcObserved.associations
    let secondSent = withUnsafePointer(to: &wfcTo) { pointer -> Int in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            wfcPayload.withUnsafeBytes { raw in
                sendto(wfcClient, raw.baseAddress, raw.count, 0, generic,
                       socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
    _ = secondSent
    let wfcReadyAgain = withUnsafeMutablePointer(to: &wfcFrom) { pointer -> Int in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            recvfrom(wfcClient, &wfcBack, wfcBack.count, 0, generic, &wfcFromLength)
        }
    }
    check("the second wfc datagram of the session comes back", wfcReadyAgain > 0)
    wfcLock.lock()
    let lookupCount = wfcLookups.count
    wfcLock.unlock()
    check("the wfc session reuses its lookup", lookupCount == 1)
    check("the wfc session reuses its association",
          wfcProxy.observation().associations == associationsBefore)
    Darwin.close(wfcClient)
    wfcForwarder.stop()
    wfcProxy.stop()

    // An http proxy, a direct way out and a chain cannot carry the Wi-Fi
    // Calling datagrams through the proxy: the datagram is dropped and the
    // reason is logged. Fail-closed means no answer reaches the phone.
    func checkDroppedWfcForwarder(choice: RuleUpstream, expected: String, name: String) {
        let droppedLock = NSLock()
        var droppedMessages: [(String, String)] = []
        let droppedForwarder = WfcUDPForwarder(configuration: WfcUDPForwarder.Configuration(
            listenAddress: "127.0.0.1",
            listenPort: 0,
            clientAddress: "127.0.0.1",
            lookup: { _, _, _, _ in ("203.0.113.11", 500) },
            upstream: { _, _, _ in choice },
            log: { message, level in
                droppedLock.lock()
                droppedMessages.append((message, level))
                droppedLock.unlock()
            }))
        check("the \(name) wfc forwarder starts", droppedForwarder.start() == nil)
        let droppedClient = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        LocalProxySocket.setTimeout(droppedClient, 0.3)
        var droppedTo = sockaddr_in()
        droppedTo.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        droppedTo.sin_family = sa_family_t(AF_INET)
        droppedTo.sin_port = in_port_t(UInt16(droppedForwarder.port)).bigEndian
        droppedTo.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let droppedPayload = Array("dropped".utf8)
        _ = withUnsafePointer(to: &droppedTo) { pointer -> Int in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                droppedPayload.withUnsafeBytes { raw in
                    sendto(droppedClient, raw.baseAddress, raw.count, 0, generic,
                           socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        var logged = false
        for _ in 0..<100 {
            droppedLock.lock()
            logged = droppedMessages.contains { $0.0.contains(expected) && $0.1 == "WARN" }
            droppedLock.unlock()
            if logged { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        check("the \(name) limitation of the wfc datagram is logged", logged)
        var droppedBack = [UInt8](repeating: 0, count: 256)
        let droppedReady = recv(droppedClient, &droppedBack, droppedBack.count, 0)
        check("the \(name) upstream drops the wfc datagram without an answer", droppedReady < 0)
        Darwin.close(droppedClient)
        droppedForwarder.stop()
    }
    let httpEndpoint = ProxyEndpoint(id: "fake-http", name: "fake-http", type: "http",
                                     host: "127.0.0.1", port: 1,
                                     username: nil, password: nil)
    checkDroppedWfcForwarder(choice: .proxy(httpEndpoint),
                             expected: "cannot carry UDP", name: "http")
    checkDroppedWfcForwarder(choice: .direct,
                             expected: "direct way out is not allowed", name: "direct")
    checkDroppedWfcForwarder(choice: .chain([httpEndpoint]),
                             expected: "proxy chain cannot carry UDP", name: "chain")
}

// the settings survive a round trip
let stored = LocalProxySettings.fromDictionary(settings.toDictionary())
check("the settings survive the trip", stored == settings)
check("the port is kept", stored.port == 45871)
check("the upstream is kept", stored.upstream == .direct)

// the rules of the app: a client on the network has no program, so a rule
// that names one is not about it
let rules = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "DIRECT", hasProgram: true)],
    target: FlowTarget(host: "example.com", port: 80), proxies: [], chains: [:])
check("a rule with a program is skipped", rules.upstream == .direct)

let blocked = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "BLOCK", hosts: ["*.example.com"])],
    target: FlowTarget(host: "www.example.com", port: 80), proxies: [], chains: [:])
check("a rule that names a host blocks the traffic", blocked.upstream == .blocked)

let allowed = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "DIRECT", hosts: ["*.example.com"])],
    target: FlowTarget(host: "www.example.com", port: 80), proxies: [], chains: [:])
check("a rule that names a host matches the traffic", allowed.upstream == .direct)

let other = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "BLOCK", hosts: ["*.example.com"])],
    target: FlowTarget(host: "www.other.com", port: 80), proxies: [], chains: [:])
check("a rule that names another host does not match", other.upstream == .direct)

// the patterns of the rules
check("a host pattern with a star matches", EngineRule.host("*.example.com", matches: "www.example.com"))
check("a host pattern with a star does not match the other one", !EngineRule.host("*.example.com", matches: "www.other.com"))
check("a plain host matches itself", EngineRule.host("example.com", matches: "example.com"))
check("a port range matches", EngineRule.port("8000-9000", matches: 8443))
check("a port range does not match the other one", !EngineRule.port("8000-9000", matches: 7000))
check("a single port matches", EngineRule.port("443", matches: 443))

// the targets of the http client
check("an url is read", FlowTarget.parse(url: "http://example.com/x") == FlowTarget(host: "example.com", port: 80))
check("an url with a port is read", FlowTarget.parse(url: "http://example.com:8080/x") == FlowTarget(host: "example.com", port: 8080))
check("a connect line is read", FlowTarget.parse(hostPort: "example.com:443") == FlowTarget(host: "example.com", port: 443))

// the traffic of a connection that is still open
//
// The bytes of a connection only go into the totals when it ends, so a table
// that showed the totals alone would show the traffic that is over and not
// the traffic that is running. The extension counts it the same way for the
// traffic of this machine, and the two tables are shown together.
if let client = connectLocal(port: settings.port) {
    let request = "GET http://127.0.0.1:\(echo.port)/open HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
    check("the request of the open connection is sent", sendBytes(client, Array(request.utf8)))
    _ = readSome(client, 64)
    var open = server.trafficSnapshot()
    // The totals and the list of the open connections are not written at the
    // same moment, and a slow machine needs a moment longer. So the waiting is
    // for what the checks are about - the totals and the list - and not for a
    // fixed number of tries.
    //
    // It waited only for the totals before, and then asked for the list right
    // away: on a busy machine the list was not there yet, and the test failed
    // for a reason that has nothing to do with the code it checks.
    for _ in 0..<100 {
        open = server.trafficSnapshot()
        let row = open.totals.first { $0.proxy == "Direct" }
        if (row?.bytesUp ?? 0) >= 10 && !open.flows.isEmpty { break }
        Thread.sleep(forTimeInterval: 0.1)
    }
    let openDirect = open.totals.first { $0.proxy == "Direct" }
    check("the open connection is counted", (openDirect?.connections ?? 0) >= 1)
    check("what the open connection sent is counted", (openDirect?.bytesUp ?? 0) >= 10)
    check("the open connection is in the list of the open ones", !open.flows.isEmpty)
    Darwin.close(client)
} else {
    check("the client can reach the server", false)
}

// MARK: - the clients of the relay
//
// The relay is the server of the udp half of a socks5 udp association, and
// every association of the extension is a client of its own. Two of them can
// ask for the same destination at the same time.
//
// The relay used to remember one client and no more: the address of the
// client was written over with the address of the one that spoke last, and
// the answer of the first one went to the second one. Neither of them got
// the answer it was waiting for.

var clients = UDPRelayClients<String>()
clients.note("first", for: "1.1.1.1:53")
check("the client that asked is the one that gets the answer",
      clients.clients(for: "1.1.1.1:53") == ["first"])

clients.note("second", for: "1.1.1.1:53")
check("two clients that asked for the same target both get the answer",
      clients.clients(for: "1.1.1.1:53") == ["first", "second"])

clients.note("second", for: "1.1.1.1:53")
check("a client that asks again is not in the list twice",
      clients.clients(for: "1.1.1.1:53") == ["first", "second"])

clients.note("third", for: "8.8.8.8:53")
check("the client of another target is not in this one",
      clients.clients(for: "1.1.1.1:53") == ["first", "second"])
check("the client of the other target is in that one",
      clients.clients(for: "8.8.8.8:53") == ["third"])

clients.removeAll()
check("the table can be emptied", clients.clients(for: "1.1.1.1:53").isEmpty)

// the wiring: the relay really remembers every client of a target
func callsIt(_ source: String, _ call: String) -> Bool {
    for line in source.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        if trimmed.contains(call) { return true }
    }
    return false
}
let appSources = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
let relaySource = (try? String(contentsOfFile: appSources + "/LocalProxyUDPRelay.swift",
                                encoding: .utf8)) ?? ""
check("the relay remembers the client of a target",
      callsIt(relaySource, "clients.note(client, for: key)"))
check("the answer goes to every client that asked for the target",
      callsIt(relaySource, "waiting = clients.clients(for: key)"))
check("the relay does not remember one client and no more",
      !callsIt(relaySource, "clientAddress = from"))

server.stop()
echo.stop()

print(fails == 0 ? "local proxy tests: ALL PASS" : "local proxy tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
