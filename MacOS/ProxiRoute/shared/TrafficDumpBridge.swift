import Foundation
import Darwin

// WP12: the loopback bridge between the app and the extension.
//
// macOS checks the provider channel against the app's signature and refuses it
// for a build that is signed ad hoc. The system extension is also sandboxed as
// root, so it cannot open the user's App Group container. What both can reach
// is loopback: the app listens on 127.0.0.1 with an ephemeral port and hands
// the port and a random token to the extension in the configuration of the
// tunnel start. The extension connects back to that port, authenticates with
// the token, and the connection carries one JSON request and answer at a time.
//
// The token lives only in memory and in the tunnel start options; it is never
// written to disk or to a log.

struct TrafficDumpBridgeDescriptor: Equatable {
    let port: UInt16
    let token: String

    var wire: [String: Any] {
        return ["port": Int(port), "token": token]
    }

    init(port: UInt16, token: String) {
        self.port = port
        self.token = token
    }

    static func from(_ object: Any?) -> TrafficDumpBridgeDescriptor? {
        guard let dict = object as? [String: Any],
              let portNumber = dict["port"] as? NSNumber,
              let token = dict["token"] as? String,
              token.count >= 16, token.count <= 128 else { return nil }
        let port = portNumber.intValue
        guard port > 0, port <= 65535 else { return nil }
        return TrafficDumpBridgeDescriptor(port: UInt16(port), token: token)
    }
}

// One line at a time, with a buffer of its own: reading a large answer does
// not turn into one recv call per byte.
final class TrafficDumpBridgeLineReader {
    private let fd: Int32
    private var buffer = Data()

    init(fd: Int32) {
        self.fd = fd
    }

    func readLine(limit: Int) -> Data? {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                return line
            }
            if buffer.count > limit { return nil }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}

enum TrafficDumpBridgeWire {
    static let maxRequestBytes = 64 * 1024
    static let maxResponseBytes = 256 * 1024
    static let maxAuthBytes = 1024

    static func writeLine(_ fd: Int32, _ object: [String: Any]) -> Bool {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return false
        }
        data.append(0x0A)
        return DNSRelayBrokerWire.writeAll(fd, data)
    }

    static func parse(_ data: Data) -> [String: Any]? {
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

// The server in the app. It sends one request at a time over the authenticated
// connection and matches the answer by its id. Requests wait for the
// extension to connect, and a request that is not answered within the timeout
// completes with nil.
final class TrafficDumpBridgeServer {
    private struct Pending {
        let message: [String: Any]
        let completion: ([String: Any]?) -> Void
    }

    private let lock = NSLock()
    private let writeLock = NSLock()
    private let tokenValue: String
    private var listenFD: Int32 = -1
    private var clientFD: Int32 = -1
    private var stopped = true
    private var portValue: UInt16 = 0
    private var pending: [String: Pending] = [:]
    private var unsent: [String] = []
    private let acceptQueue = DispatchQueue(label: "com.sdpong.proxiroute.trafficdump.bridge.accept")
    private let readQueue = DispatchQueue(label: "com.sdpong.proxiroute.trafficdump.bridge.read", attributes: .concurrent)

    init() {
        var raw = [UInt8](repeating: 0, count: 24)
        for i in raw.indices { raw[i] = UInt8.random(in: 0...255) }
        tokenValue = raw.map { String(format: "%02x", $0) }.joined()
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !stopped && listenFD >= 0
    }

    // Starts listening on an ephemeral loopback port once and returns the
    // descriptor the extension needs. Calling it again returns the same one.
    func startIfNeeded() -> TrafficDumpBridgeDescriptor? {
        lock.lock()
        defer { lock.unlock() }
        if !stopped, listenFD >= 0 {
            return TrafficDumpBridgeDescriptor(port: portValue, token: tokenValue)
        }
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
        listenFD = fd
        portValue = UInt16(bigEndian: got.sin_port)
        stopped = false
        acceptQueue.async { [weak self] in self?.acceptLoop() }
        return TrafficDumpBridgeDescriptor(port: portValue, token: tokenValue)
    }

    func send(_ message: [String: Any], completion: @escaping ([String: Any]?) -> Void) {
        let id = UUID().uuidString
        var fd: Int32 = -1
        lock.lock()
        guard !stopped, listenFD >= 0 else {
            lock.unlock()
            DispatchQueue.main.async { completion(nil) }
            return
        }
        pending[id] = Pending(message: message, completion: completion)
        fd = clientFD
        if fd < 0 {
            unsent.append(id)
        }
        lock.unlock()

        if fd >= 0 {
            _ = writeRequest(id: id, message: message, fd: fd)
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5.0) { [weak self] in
            self?.timeout(id: id)
        }
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        let listening = listenFD
        listenFD = -1
        let client = clientFD
        clientFD = -1
        let completions = pending.values.map { $0.completion }
        pending.removeAll()
        unsent.removeAll()
        lock.unlock()
        if listening >= 0 {
            Darwin.shutdown(listening, SHUT_RDWR)
            Darwin.close(listening)
        }
        if client >= 0 {
            Darwin.shutdown(client, SHUT_RDWR)
            Darwin.close(client)
        }
        for completion in completions {
            DispatchQueue.main.async { completion(nil) }
        }
    }

    // MARK: - the connection

    private func acceptLoop() {
        while true {
            lock.lock()
            let fd = listenFD
            let isStopped = stopped
            lock.unlock()
            if isStopped || fd < 0 { return }
            var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pollFD, 1, 200)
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
            var timeout = SocketTimeout.timeValue(1)
            Darwin.setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            Darwin.setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let reader = TrafficDumpBridgeLineReader(fd: client)
            guard let authData = reader.readLine(limit: TrafficDumpBridgeWire.maxAuthBytes),
                  let auth = TrafficDumpBridgeWire.parse(authData),
                  let token = auth["token"] as? String,
                  DNSRelayBrokerWire.constantTimeEqual(token, tokenValue) else {
                Darwin.close(client)
                continue
            }
            // The receive timeout was only for the authentication line. The
            // connection is kept open while the app and the extension are
            // idle, so the timeout is cleared on purpose before the bridge
            // uses it.
            var noTimeout = timeval(tv_sec: 0, tv_usec: 0)
            Darwin.setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &noTimeout,
                              socklen_t(MemoryLayout<timeval>.size))
            attachClient(fd: client, reader: reader)
        }
    }

    private func attachClient(fd: Int32, reader: TrafficDumpBridgeLineReader) {
        var old: Int32 = -1
        var toSend: [(String, [String: Any])] = []
        lock.lock()
        if stopped {
            lock.unlock()
            Darwin.close(fd)
            return
        }
        old = clientFD
        clientFD = fd
        let ids = unsent
        unsent.removeAll()
        for id in ids {
            if let item = pending[id] { toSend.append((id, item.message)) }
        }
        lock.unlock()
        if old >= 0 {
            Darwin.shutdown(old, SHUT_RDWR)
            Darwin.close(old)
        }
        for (id, message) in toSend {
            if !writeRequest(id: id, message: message, fd: fd) { break }
        }
        readQueue.async { [weak self] in self?.readLoop(fd: fd, reader: reader) }
    }

    private func readLoop(fd: Int32, reader: TrafficDumpBridgeLineReader) {
        while true {
            guard let line = reader.readLine(limit: TrafficDumpBridgeWire.maxResponseBytes),
                  let object = TrafficDumpBridgeWire.parse(line),
                  let id = object["id"] as? String else { break }
            let response = object["response"] as? [String: Any]
            let completion = takePending(id: id)
            if let completion = completion {
                DispatchQueue.main.async { completion(response) }
            }
        }
        detachClient(fd: fd)
    }

    private func detachClient(fd: Int32) {
        var completions: [([String: Any]?) -> Void] = []
        lock.lock()
        if clientFD == fd {
            clientFD = -1
            completions = pending.values.map { $0.completion }
            pending.removeAll()
            unsent.removeAll()
        }
        lock.unlock()
        Darwin.close(fd)
        for completion in completions {
            DispatchQueue.main.async { completion(nil) }
        }
    }

    private func writeRequest(id: String, message: [String: Any], fd: Int32) -> Bool {
        writeLock.lock()
        let ok = TrafficDumpBridgeWire.writeLine(fd, ["id": id, "message": message])
        writeLock.unlock()
        if !ok {
            if let completion = takePending(id: id) {
                DispatchQueue.main.async { completion(nil) }
            }
        }
        return ok
    }

    private func takePending(id: String) -> (([String: Any]?) -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        return pending.removeValue(forKey: id)?.completion
    }

    private func timeout(id: String) {
        lock.lock()
        let item = pending.removeValue(forKey: id)
        if let index = unsent.firstIndex(of: id) { unsent.remove(at: index) }
        lock.unlock()
        if let item = item {
            DispatchQueue.main.async { item.completion(nil) }
        }
    }
}

// The client in the extension. It keeps a connection to the loopback port of
// the app, answers each request with the handler, and reconnects when the
// connection is lost, until the tunnel stops.
final class TrafficDumpBridgeClient {
    private let lock = NSLock()
    private var descriptor: TrafficDumpBridgeDescriptor?
    private var handler: (([String: Any]) -> [String: Any]?)?
    private var stopped = true
    private var generation = 0
    private var socketFD: Int32 = -1
    private let queue = DispatchQueue(label: "com.sdpong.proxiroute.trafficdump.bridge.client", qos: .utility)

    func start(descriptor: TrafficDumpBridgeDescriptor,
               handler: @escaping ([String: Any]) -> [String: Any]?) {
        stop()
        lock.lock()
        generation += 1
        let current = generation
        self.descriptor = descriptor
        self.handler = handler
        stopped = false
        lock.unlock()
        queue.async { [weak self] in self?.run(generation: current) }
    }

    func stop() {
        lock.lock()
        stopped = true
        generation += 1
        let fd = socketFD
        socketFD = -1
        descriptor = nil
        handler = nil
        lock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !stopped && self.generation == generation
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func run(generation current: Int) {
        while isCurrent(current) {
            lock.lock()
            let descriptorNow = descriptor
            let answer = handler
            lock.unlock()
            guard let descriptorNow = descriptorNow, let answer = answer else { return }
            let fd = connect(descriptor: descriptorNow)
            if fd < 0 {
                Thread.sleep(forTimeInterval: 0.3)
                continue
            }
            lock.lock()
            if stopped || generation != current {
                lock.unlock()
                Darwin.close(fd)
                return
            }
            socketFD = fd
            lock.unlock()
            serve(fd: fd, token: descriptorNow.token, handler: answer)
            lock.lock()
            if socketFD == fd { socketFD = -1 }
            let stillCurrent = !stopped && self.generation == current
            lock.unlock()
            Darwin.close(fd)
            if !stillCurrent { return }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    private func connect(descriptor: TrafficDumpBridgeDescriptor) -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var timeout = SocketTimeout.timeValue(1)
        Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = descriptor.port.bigEndian
        addr.sin_addr = in_addr(s_addr: Darwin.inet_addr("127.0.0.1"))
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(fd)
            return -1
        }
        return fd
    }

    private func serve(fd: Int32, token: String, handler: ([String: Any]) -> [String: Any]?) {
        guard TrafficDumpBridgeWire.writeLine(fd, ["token": token]) else { return }
        let reader = TrafficDumpBridgeLineReader(fd: fd)
        while !isStopped {
            guard let line = reader.readLine(limit: TrafficDumpBridgeWire.maxRequestBytes),
                  let object = TrafficDumpBridgeWire.parse(line),
                  let id = object["id"] as? String,
                  let message = object["message"] as? [String: Any] else { return }
            let response = handler(message) ?? ["status": "error", "message": "Unsupported action"]
            guard TrafficDumpBridgeWire.writeLine(fd, ["id": id, "response": response]) else { return }
        }
    }
}
