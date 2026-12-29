import Foundation
import Darwin

// The transparent UDP forwarder of Wi-Fi Calling.
//
// The helper redirects UDP 500/4500 of one LAN client to this listener. A
// datagram is matched back to the place it was going before the redirect and
// is carried through the selected SOCKS5 proxy by an UDP association. The
// listener binds a TCP socket on the same port only so that the helper sees
// the port as waiting and its watchdog keeps the rules in place.
final class WfcUDPForwarder {

    struct Configuration {
        let listenAddress: String
        let listenPort: Int
        let clientAddress: String
        // (client address, client port, redirect address, redirect port)
        // -> the original destination before the redirect
        let lookup: (String, Int, String, Int) -> (host: String, port: Int)?
        let upstream: (String, Int, String) -> RuleUpstream
        let log: (String, String) -> Void
    }

    // The sessions are kept as references: the loop updates the time of the
    // last datagram through the same session that is in the table, and the
    // stalled ones are taken out of the table when they are older than the
    // idle time.
    private final class Session {
        let socket: Int32
        let control: Int32?
        let header: Data?
        let relay: sockaddr_storage?
        let relayLength: socklen_t
        let client: sockaddr_storage
        let clientLength: socklen_t
        var lastActive: TimeInterval

        init(socket: Int32, control: Int32?, header: Data?,
             relay: sockaddr_storage?, relayLength: socklen_t,
             client: sockaddr_storage, clientLength: socklen_t) {
            self.socket = socket
            self.control = control
            self.header = header
            self.relay = relay
            self.relayLength = relayLength
            self.client = client
            self.clientLength = clientLength
            self.lastActive = ProcessInfo.processInfo.systemUptime
        }
    }

    // A session that has not carried a datagram for this long is closed. The
    // ePDG keeps its association alive with a datagram every few seconds, so
    // a session that is quiet for this long belongs to a client that is gone.
    static let idleTimeout: TimeInterval = 300

    private let configuration: Configuration
    private let stateLock = NSLock()
    private var closed = false
    private var udpFD: Int32 = -1
    private var tcpFD: Int32 = -1
    private var sessions: [String: Session] = [:]
    private var thread: Thread?
    private(set) var port: Int = 0

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    deinit {
        stop()
    }

    func start() -> String? {
        let tcp = LocalProxySocket.listen(address: configuration.listenAddress,
                                          port: configuration.listenPort,
                                          interfaceName: nil)
        guard let tcpSocket = tcp.fd else {
            return tcp.reason ?? "The TCP socket of the Wi-Fi Calling listener could not be made."
        }
        let actualPort = configuration.listenPort == 0
            ? (WfcUDPForwarder.boundPort(of: tcpSocket) ?? 0)
            : configuration.listenPort
        guard actualPort > 0 else {
            Darwin.close(tcpSocket)
            return "The port of the Wi-Fi Calling listener could not be read."
        }
        let udp = LocalProxySocket.listenUDP(address: configuration.listenAddress, port: actualPort)
        guard let udpSocket = udp.fd else {
            Darwin.close(tcpSocket)
            return udp.reason ?? "The UDP socket of the Wi-Fi Calling listener could not be made."
        }
        stateLock.lock()
        tcpFD = tcpSocket
        udpFD = udpSocket
        port = actualPort
        closed = false
        stateLock.unlock()
        let runner = Thread { [weak self] in self?.loop() }
        runner.stackSize = 256 * 1024
        runner.start()
        thread = runner
        return nil
    }

    func stop() {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            return
        }
        closed = true
        let open = sessions
        sessions.removeAll()
        let udp = udpFD
        let tcp = tcpFD
        udpFD = -1
        tcpFD = -1
        stateLock.unlock()
        for session in open.values {
            Darwin.close(session.socket)
            if let control = session.control {
                Darwin.close(control)
            }
        }
        if udp >= 0 { Darwin.close(udp) }
        if tcp >= 0 { Darwin.close(tcp) }
    }

    private func loop() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            stateLock.lock()
            if closed {
                stateLock.unlock()
                return
            }
            let current = sessions.values.sorted { $0.socket < $1.socket }
            let udp = udpFD
            let tcp = tcpFD
            stateLock.unlock()
            guard udp >= 0, tcp >= 0 else { return }
            // The tcp listener is polled only so that the probes of the
            // helper are accepted and closed at once. A probe that is left
            // waiting in the backlog would fill it after a while and the
            // helper would stop seeing the port as waiting.
            var fds = [pollfd(fd: udp, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: tcp, events: Int16(POLLIN), revents: 0)]
            for session in current {
                fds.append(pollfd(fd: session.socket, events: Int16(POLLIN), revents: 0))
            }
            let ready = poll(&fds, nfds_t(fds.count), 1000)
            if ready < 0 {
                if errno == EINTR { continue }
                return
            }
            if ready == 0 {
                reapIdleSessions()
                continue
            }

            if fds[0].revents & Int16(POLLIN) != 0 {
                var from = sockaddr_storage()
                var fromLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let count = withUnsafeMutablePointer(to: &from) { pointer -> Int in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        recvfrom(udp, &buffer, buffer.count, 0, generic, &fromLength)
                    }
                }
                if count > 0 {
                    handle(datagram: Data(buffer[0..<count]), from: from, fromLength: fromLength)
                }
            }
            if fds[1].revents & Int16(POLLIN) != 0 {
                let accepted = accept(tcp, nil, nil)
                if accepted >= 0 {
                    Darwin.close(accepted)
                }
            }
            if fds.count > 2 {
                for index in 2..<fds.count where fds[index].revents & Int16(POLLIN) != 0 {
                    let session = current[index - 2]
                    let count = recv(session.socket, &buffer, buffer.count, 0)
                    if count > 0 {
                        var payload = Data(buffer[0..<count])
                        if session.header != nil {
                            guard let bare = LocalProxyDialer.stripUDPHeader(payload) else { continue }
                            payload = bare
                        }
                        session.lastActive = ProcessInfo.processInfo.systemUptime
                        sendBack(payload: payload, to: session.client, length: session.clientLength)
                    }
                }
            }
            reapIdleSessions()
        }
    }

    // Closes the sessions that have been quiet longer than the idle time.
    // The loop is the only one that makes and uses sessions, so the table is
    // read under the lock and the sockets are closed after it is let go.
    private func reapIdleSessions() {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        var stale: [Session] = []
        for (key, session) in sessions where now - session.lastActive > WfcUDPForwarder.idleTimeout {
            sessions.removeValue(forKey: key)
            stale.append(session)
        }
        stateLock.unlock()
        for session in stale {
            Darwin.close(session.socket)
            if let control = session.control {
                Darwin.close(control)
            }
        }
    }

    private func handle(datagram: Data, from: sockaddr_storage, fromLength: socklen_t) {
        guard let source = WfcUDPForwarder.endpoint(of: from) else { return }
        guard source.address == configuration.clientAddress else { return }
        let key = "\(source.address):\(source.port)"
        stateLock.lock()
        var session = sessions[key]
        stateLock.unlock()

        if session == nil {
            stateLock.lock()
            let currentPort = port
            stateLock.unlock()
            guard let destination = configuration.lookup(source.address, source.port,
                                                          configuration.listenAddress, currentPort) else {
                configuration.log("The Wi-Fi Calling datagram of \(source.address) could not be matched to its destination.", "WARN")
                return
            }
            guard destination.port == 500 || destination.port == 4500 else { return }
            guard let made = makeSession(destination: destination, client: from, clientLength: fromLength) else {
                return
            }
            stateLock.lock()
            if let existing = sessions[key] {
                stateLock.unlock()
                Darwin.close(made.socket)
                if let control = made.control { Darwin.close(control) }
                session = existing
            } else {
                sessions[key] = made
                stateLock.unlock()
                session = made
            }
        }
        guard let session else { return }
        session.lastActive = ProcessInfo.processInfo.systemUptime
        if let header = session.header, let relay = session.relay {
            var packed = header
            packed.append(datagram)
            var to = relay
            let length = session.relayLength
            packed.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = withUnsafePointer(to: &to) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        sendto(session.socket, base, raw.count, 0, generic, length)
                    }
                }
            }
        } else {
            _ = LocalProxySocket.sendAll(session.socket, datagram)
        }
    }

    private func makeSession(destination: (host: String, port: Int),
                             client: sockaddr_storage,
                             clientLength: socklen_t) -> Session? {
        let upstream = configuration.upstream(destination.host, destination.port, configuration.clientAddress)
        switch upstream {
        case .blocked:
            return nil
        case .direct:
            // Wi-Fi Calling only goes through a socks5 proxy. A direct way
            // out is a leak of the ePDG datagrams around the proxy, so it is
            // dropped rather than used as a fallback.
            configuration.log("The Wi-Fi Calling datagram was dropped: a direct way out is not allowed.", "WARN")
            return nil
        case .proxy(let endpoint):
            guard endpoint.type.lowercased() == "socks5" else {
                configuration.log("The Wi-Fi Calling datagram was dropped: \(endpoint.type) cannot carry UDP.", "WARN")
                return nil
            }
            let opened = LocalProxyDialer.udpAssociate(endpoint: endpoint)
            guard let association = opened.association else {
                configuration.log("The Wi-Fi Calling datagram could not use the SOCKS5 proxy: \(opened.failure?.words ?? "the association failed").", "ERROR")
                return nil
            }
            guard let relay = WfcUDPForwarder.relayAddress(host: association.host,
                                                           port: association.port,
                                                           socket: association.socket) else {
                Darwin.close(association.socket)
                Darwin.close(association.control)
                configuration.log("The relay of the SOCKS5 proxy could not be resolved.", "ERROR")
                return nil
            }
            let header = LocalProxyDialer.udpHeader(host: destination.host, port: destination.port)
            return Session(socket: association.socket, control: association.control,
                           header: header, relay: relay.storage, relayLength: relay.length,
                           client: client, clientLength: clientLength)
        case .chain:
            configuration.log("The Wi-Fi Calling datagram was dropped: a proxy chain cannot carry UDP.", "WARN")
            return nil
        }
    }

    private func sendBack(payload: Data, to client: sockaddr_storage, length: socklen_t) {
        stateLock.lock()
        let udp = udpFD
        stateLock.unlock()
        guard udp >= 0 else { return }
        var to = client
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = withUnsafePointer(to: &to) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    sendto(udp, base, raw.count, 0, generic, length)
                }
            }
        }
    }

    private static func endpoint(of storage: sockaddr_storage) -> (address: String, port: Int)? {
        var address = storage
        if storage.ss_family == sa_family_t(AF_INET) {
            var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let result = withUnsafePointer(to: &address) { pointer -> Int32 in
                pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { value in
                    var raw = value.pointee.sin_addr
                    return inet_ntop(AF_INET, &raw, &host, socklen_t(INET_ADDRSTRLEN)).map { _ in 1 } ?? 0
                }
            }
            guard result != 0 else { return nil }
            let value = withUnsafePointer(to: &address) { pointer -> sockaddr_in in
                pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            }
            return (String(cString: host), Int(UInt16(bigEndian: value.sin_port)))
        }
        if storage.ss_family == sa_family_t(AF_INET6) {
            var host = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            let result = withUnsafePointer(to: &address) { pointer -> Int32 in
                pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { value in
                    var raw = value.pointee.sin6_addr
                    return inet_ntop(AF_INET6, &raw, &host, socklen_t(INET6_ADDRSTRLEN)).map { _ in 1 } ?? 0
                }
            }
            guard result != 0 else { return nil }
            let value = withUnsafePointer(to: &address) { pointer -> sockaddr_in6 in
                pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
            }
            return (String(cString: host), Int(UInt16(bigEndian: value.sin6_port)))
        }
        return nil
    }

    private static func relayAddress(host: String, port: Int, socket fd: Int32)
        -> (storage: sockaddr_storage, length: socklen_t)? {
        var local = sockaddr_storage()
        var localLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
        var family = AF_INET
        let named = withUnsafeMutablePointer(to: &local) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                getsockname(fd, generic, &localLength)
            }
        }
        if named == 0 { family = Int32(local.ss_family) }
        var hints = addrinfo()
        hints.ai_family = family
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_flags = AI_NUMERICSERV
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let first = result else {
            return nil
        }
        defer { freeaddrinfo(result) }
        let length = socklen_t(first.pointee.ai_addrlen)
        var storage = sockaddr_storage()
        withUnsafeMutableBytes(of: &storage) { raw in
            guard let source = first.pointee.ai_addr else { return }
            raw.copyBytes(from: UnsafeRawBufferPointer(start: source, count: Int(length)))
        }
        return (storage, length)
    }

    private static func boundPort(of fd: Int32) -> Int? {
        var storage = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to: &storage) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                getsockname(fd, generic, &length)
            }
        }
        guard status == 0 else { return nil }
        return Int(UInt16(bigEndian: storage.sin_port))
    }
}
