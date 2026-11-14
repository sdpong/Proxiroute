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

    // what the log says about it
    var label: String { "\(host):\(port)" }
}

// The client of such a server.
//
// One relay is one open control connection and one open socket. The control
// connection has to stay open: the server drops the udp relay when it goes
// away.
final class Socks5UDPRelay {
    private let endpoint: Socks5RelayEndpoint
    private let lock = NSLock()

    private var controlSocket: Int32 = -1
    private var udpSocket: Int32 = -1
    // the address the relay of the server listens on
    private var relayAddress = sockaddr_storage()
    private var relayLength: socklen_t = 0

    // when the relay was opened.
    //
    // The owner keeps a relay for every server it uses, and a profile may
    // hold a lot of servers. The oldest relay is the one that is dropped
    // when there are too many of them, so this is the one that says which
    // one is the oldest.
    private(set) var openedAt: TimeInterval = 0

    init(endpoint: Socks5RelayEndpoint) {
        self.endpoint = endpoint
    }

    deinit {
        close()
    }

    // Is the relay open?
    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return controlSocket >= 0 && udpSocket >= 0
    }

    // Opens the relay: a control connection that asks the server for its udp
    // relay, and the socket that talks to it.
    @discardableResult
    func open(timeout: TimeInterval = 2) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if controlSocket >= 0 && udpSocket >= 0 { return true }
        closeLocked()

        guard let control = Socks5UDPRelay.openTCP(host: endpoint.host,
                                                   port: endpoint.port,
                                                   timeout: timeout) else {
            ProviderDiagnostics.note("Socks5 relay: cannot open a connection to \(endpoint.label)")
            return false
        }
        controlSocket = control.socket
        openedAt = ProcessInfo.processInfo.systemUptime
        let peerHost = control.peerHost

        // the greeting: the methods this client is able to do
        let wantsPassword = !endpoint.username.isEmpty
        var greeting: [UInt8] = wantsPassword ? [0x05, 0x02, 0x00, 0x02] : [0x05, 0x01, 0x00]
        guard Socks5UDPRelay.writeAll(controlSocket, bytes: &greeting) else {
            closeLocked()
            return false
        }
        guard let methodReply = Socks5UDPRelay.readExactly(controlSocket, count: 2, deadline: Socks5UDPRelay.deadline(in: timeout)) else {
            ProviderDiagnostics.note("Socks5 relay: \(endpoint.label) did not answer the greeting")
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
            ProviderDiagnostics.note("Socks5 relay: \(endpoint.label) did not answer the request for a udp relay")
            closeLocked()
            return false
        }
        guard head[1] == 0x00 else {
            // the server refused to give a udp relay
            ProviderDiagnostics.note("Socks5 relay: \(endpoint.label) refused the udp relay with \(head[1])")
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

        guard let udp = Socks5UDPRelay.openUDP(to: boundHost, port: boundPort, timeout: timeout) else {
            ProviderDiagnostics.note("Socks5 relay: cannot open the socket of the relay at \(boundHost):\(boundPort)")
            closeLocked()
            return false
        }
        ProviderDiagnostics.note("Socks5 relay: \(endpoint.label) gave the relay at \(boundHost):\(boundPort)")
        udpSocket = udp.socket
        relayAddress = udp.address
        relayLength = udp.length
        return true
    }

    // Asks one question and waits for the answer.
    //
    // The answer is the datagram of the relay without its header. The id of
    // the dns message has to be the one of the question, or the client will
    // not take it for its own.
    func exchange(query: Data, destination: String, port: UInt16, timeout: TimeInterval = 3) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard udpSocket >= 0 else { return nil }
        // the address of the resolver has to be a number: the datagram carries
        // no name. a resolver that is written as a name is resolved here, which
        // is the one lookup that goes out to the network of this machine
        guard let target = Socks5UDPRelay.resolve(host: destination, port: port) else { return nil }
        guard let header = Socks5UDPRelay.udpHeader(destination: target.text, port: port) else { return nil }

        var packet = header
        packet.append(query)
        let sent = packet.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return send(udpSocket, base, packet.count, 0)
        }
        guard sent == packet.count else {
            ProviderDiagnostics.note("Socks5 relay: the datagram for \(destination):\(port) did not go out")
            return nil
        }
        ProviderDiagnostics.note("Socks5 relay: the datagram for \(destination):\(port) went out")

        let deadline = Socks5UDPRelay.deadline(in: timeout)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while ProcessInfo.processInfo.systemUptime < deadline {
            guard Socks5UDPRelay.waitForRead(udpSocket, deadline: deadline) else {
                ProviderDiagnostics.note("Socks5 relay: no answer for \(destination):\(port) in time")
                return nil
            }
            let received = recv(udpSocket, &buffer, buffer.count, 0)
            if received > 0 {
                let data = Data(buffer[0..<received])
                guard let payload = Socks5UDPRelay.stripUDPHeader(data) else { continue }
                // a datagram of another question is not ours
                if payload.count >= 2 && query.count >= 2,
                   payload[0] != query[0] || payload[1] != query[1] {
                    continue
                }
                return payload
            }
            if received == 0 { return nil }
            if errno == EINTR { continue }
            return nil
        }
        return nil
    }

    // Closes the relay.
    func close() {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
    }

    private func closeLocked() {
        if udpSocket >= 0 {
            Darwin.close(udpSocket)
            udpSocket = -1
        }
        if controlSocket >= 0 {
            Darwin.close(controlSocket)
            controlSocket = -1
        }
        relayLength = 0
        openedAt = 0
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

    // Takes the header off a datagram that came back.
    static func stripUDPHeader(_ data: Data) -> Data? {
        let b = [UInt8](data)
        guard b.count >= 5 else { return nil }
        switch b[3] {
        case 0x01:
            guard b.count >= 10 else { return nil }
            return Data(b[10...])
        case 0x03:
            let length = Int(b[4])
            guard b.count >= 5 + length + 2 else { return nil }
            return Data(b[(5 + length + 2)...])
        case 0x04:
            guard b.count >= 22 else { return nil }
            return Data(b[22...])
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
    private struct OpenSocket {
        var socket: Int32
        var address: sockaddr_storage
        var length: socklen_t
        var peerHost: String
    }

    // Opens a tcp connection to a server.
    private static func openTCP(host: String, port: UInt16, timeout: TimeInterval) -> OpenSocket? {
        guard let target = Socks5UDPRelay.resolve(host: host, port: port) else { return nil }
        let fd = socket(Int32(target.address.ss_family), SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        // the connection waits instead of blocking forever
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        // the connection is opened without blocking and waited for with a
        // limit: a server that does not answer must not hold the question of
        // a program for ever
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var address = target.address
        var length = target.length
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
            let ready = poll(&descriptor, 1, Int32((timeout * 1000).rounded(.up)))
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

    // Opens the socket that talks to the relay of the server.
    private static func openUDP(to host: String, port: UInt16, timeout: TimeInterval) -> OpenSocket? {
        guard let target = Socks5UDPRelay.resolve(host: host, port: port) else { return nil }
        let fd = socket(Int32(target.address.ss_family), SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }

        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var address = target.address
        let length = target.length
        let result = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                connect(fd, rebound, length)
            }
        }
        guard result == 0 else {
            Darwin.close(fd)
            return nil
        }
        return OpenSocket(socket: fd, address: address, length: length, peerHost: target.text)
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
    private static func writeAll(_ fd: Int32, bytes: inout [UInt8]) -> Bool {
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
    private static func readExactly(_ fd: Int32, count: Int, deadline: TimeInterval) -> Data? {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 512)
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
            let ready = poll(&descriptor, 1, Int32((remaining * 1000).rounded(.up)))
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
