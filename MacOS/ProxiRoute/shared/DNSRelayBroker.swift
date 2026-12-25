import Foundation
import Darwin

// WP01: the loopback broker for the DNS relay credentials.
//
// The tunnel provider has the proxy passwords in memory. The DNS provider is a
// separate process and still needs them when it resolves a name through a
// SOCKS5 proxy. Writing the passwords into the shared container put them in a
// readable file, and the provider configuration kept them in the system's
// stored DNS proxy settings too.
//
// The broker keeps the passwords in memory of the tunnel provider. Only a
// descriptor with an ephemeral loopback port and a random token is written to
// the shared container. The DNS provider asks the broker on loopback with the
// token and receives the relay list. The descriptor file is written with mode
// 0600 and the tunnel removes it when it stops.

// The JSON written to the shared container; it holds no password or host.
struct DNSRelayBrokerDescriptor: Codable, Equatable {
    static let currentVersion = 1
    var version: Int
    var brokerPort: UInt16
    var token: String
    var count: Int

    enum CodingKeys: String, CodingKey {
        case version, brokerPort, token, count
    }

    init(version: Int = DNSRelayBrokerDescriptor.currentVersion,
         brokerPort: UInt16,
         token: String,
         count: Int) {
        self.version = version
        self.brokerPort = brokerPort
        self.token = token
        self.count = count
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? DNSRelayBrokerDescriptor.currentVersion
        brokerPort = try c.decode(UInt16.self, forKey: .brokerPort)
        token = try c.decode(String.self, forKey: .token)
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
    }

    var isValid: Bool {
        return version == DNSRelayBrokerDescriptor.currentVersion
            && brokerPort > 0 && !token.isEmpty && token.count <= 256
    }
}

// The server that runs in the tunnel provider process.
final class DNSRelayBrokerServer {
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var stopped = false
    private var payload: Data = Data()
    private let queue = DispatchQueue(label: "com.sdpong.proxiroute.dnsrelaybroker")
    // The time one wake-up of the accept loop waits for a question.
    private static let acceptPollInterval: TimeInterval = 0.2
    let token: String
    private(set) var port: UInt16 = 0

    init() {
        // A random token that is not a password and changes with the tunnel.
        var raw = [UInt8](repeating: 0, count: 24)
        for i in raw.indices { raw[i] = UInt8.random(in: 0...255) }
        token = raw.map { String(format: "%02x", $0) }.joined()
    }

    // Starts listening on 127.0.0.1 with an ephemeral port. Returns the
    // descriptor to publish, or nil when the socket could not be opened.
    func start() -> DNSRelayBrokerDescriptor? {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: Darwin.inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            return nil
        }
        var got = sockaddr_in()
        var gotLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &got) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &gotLength)
            }
        }
        guard named == 0 else {
            Darwin.close(fd)
            return nil
        }
        lock.lock()
        listenFD = fd
        stopped = false
        lock.unlock()
        port = UInt16(bigEndian: got.sin_port)
        let descriptor = DNSRelayBrokerDescriptor(brokerPort: port, token: token, count: 0)
        queue.async { [weak self] in self?.acceptLoop() }
        return descriptor
    }

    func update(payload: Data) {
        lock.lock()
        self.payload = payload
        lock.unlock()
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        let fd = listenFD
        listenFD = -1
        lock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func currentListener() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        return listenFD
    }

    private func acceptLoop() {
        while !isStopped {
            let fd = currentListener()
            if fd < 0 { return }
            var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pollFD, 1, SocketTimeout.milliseconds(DNSRelayBrokerServer.acceptPollInterval))
            if ready <= 0 { continue }
            if pollFD.revents & Int16(POLLIN) == 0 { continue }
            var peer = sockaddr_in()
            var peerLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &peer) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(fd, sa, &peerLength)
                }
            }
            if client < 0 { continue }
            answer(client: client)
        }
    }

    private func answer(client: Int32) {
        defer { Darwin.close(client) }
        var timeout = SocketTimeout.timeValue(1)
        Darwin.setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        Darwin.setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        guard let line = DNSRelayBrokerWire.readLine(client, limit: 512),
              DNSRelayBrokerWire.constantTimeEqual(line, token) else {
            return
        }
        lock.lock()
        let data = payload
        lock.unlock()
        DNSRelayBrokerWire.writeAll(client, data)
    }
}

// The client that runs in the DNS proxy provider process.
enum DNSRelayBrokerClient {
    static func fetch(descriptor: DNSRelayBrokerDescriptor, timeout: TimeInterval = 0.4) -> Data? {
        guard descriptor.isValid else { return nil }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var tv = SocketTimeout.timeValue(timeout)
        Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = descriptor.brokerPort.bigEndian
        addr.sin_addr = in_addr(s_addr: Darwin.inet_addr("127.0.0.1"))
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        guard DNSRelayBrokerWire.writeAll(fd, Data((descriptor.token + "\n").utf8)) else { return nil }
        return DNSRelayBrokerWire.readAll(fd, limit: 4 * 1024 * 1024)
    }
}

enum DNSRelayBrokerWire {
    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        if x.count != y.count { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    @discardableResult
    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        var sent = 0
        let bytes = [UInt8](data)
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { raw -> Int in
                let base = raw.baseAddress!.advanced(by: sent)
                return Darwin.send(fd, base, bytes.count - sent, 0)
            }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }

    static func readLine(_ fd: Int32, limit: Int) -> String? {
        var bytes: [UInt8] = []
        var one: UInt8 = 0
        while bytes.count < limit {
            let n = Darwin.recv(fd, &one, 1, 0)
            if n <= 0 { break }
            if one == 0x0A { break }
            bytes.append(one)
        }
        guard !bytes.isEmpty else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func readAll(_ fd: Int32, limit: Int) -> Data? {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while out.count < limit {
            let n = Darwin.recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { break }
            out.append(contentsOf: buffer[0..<n])
        }
        return out.isEmpty ? nil : out
    }
}
