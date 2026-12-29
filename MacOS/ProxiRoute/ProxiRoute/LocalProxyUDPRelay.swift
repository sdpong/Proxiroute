import Foundation
import Darwin
import Network

// The udp half of a socks5 udp association.
//
// A client that wants udp opens an association over tcp, and the server
// answers with the address and the port its datagrams have to go to. From
// then on the datagrams are wrapped in a small header that says where they
// are going, and they come back the same way.
//
// One socket per target: a client that talks to three servers has three of
// them, and each one knows its own way back. When the proxy server's way out
// is a socks5 proxy, a target's socket is the udp association of that proxy
// and every datagram carries the socks5 header of its destination.
final class UDPRelay {

    private struct Target {
        let socket: Int32
        // the tcp connection that holds a socks5 association open, if any
        let control: Int32?
        let host: String
        let port: Int
        // the socks5 udp header when the target goes through a socks5 proxy
        let header: Data?
        let relay: sockaddr_storage?
        let relayLength: socklen_t
    }

    private var fd: Int32 = -1
    private var thread: Thread?
    private let stateLock = NSLock()
    private var closed = false
    private var targets: [String: Target] = [:]
    // the clients that asked for a target, so that the answer goes back to
    // the ones that asked for it
    private var clients = UDPRelayClients<ClientAddress>()

    // The address of a client of the relay.
    //
    // It is the address of the association that sent the datagram: every
    // association of the extension is a client of its own, and two of them can
    // ask for the same destination at the same time.
    struct ClientAddress: Hashable {
        // the raw bytes of the address, so that two of them can be compared
        let bytes: Data
        let length: Int

        init(address: sockaddr_in6, length: socklen_t) {
            var copy = address
            self.bytes = withUnsafeBytes(of: &copy) { Data($0) }
            self.length = Int(length)
        }

        // the address as the system wants it.
        func sockaddr() -> sockaddr_in6? {
            return bytes.withUnsafeBytes { raw -> sockaddr_in6? in
                guard let base = raw.baseAddress else { return nil }
                return base.load(as: sockaddr_in6.self)
            }
        }

        // The identity of the client, so that two clients asking for the same
        // target keep associations of their own and the rules of each client
        // are not mixed up.
        var identity: String {
            return bytes.base64EncodedString()
        }
    }

    private let server: LocalProxyServer

    // the port the datagrams have to go to
    private(set) var port: Int = 0

    private init(server: LocalProxyServer) {
        self.server = server
    }

    static func start(server: LocalProxyServer) -> UDPRelay? {
        let udpSocket = socket(AF_INET6, SOCK_DGRAM, 0)
        guard udpSocket >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(udpSocket, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(udpSocket, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var no: Int32 = 0
        setsockopt(udpSocket, IPPROTO_IPV6, IPV6_V6ONLY, &no, socklen_t(MemoryLayout<Int32>.size))

        var local = sockaddr_in6()
        local.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        local.sin6_family = sa_family_t(AF_INET6)
        local.sin6_port = 0
        local.sin6_addr = in6addr_any
        let bound = withUnsafePointer(to: &local) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(udpSocket, generic, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(udpSocket)
            return nil
        }

        var localAddress = sockaddr_in6()
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        _ = withUnsafeMutablePointer(to: &localAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                getsockname(udpSocket, generic, &length)
            }
        }

        let relay = UDPRelay(server: server)
        relay.fd = udpSocket
        relay.port = Int(UInt16(bigEndian: localAddress.sin6_port))
        // A thread of Foundation has no pool of its own: what the system hands
        // over is given back when a pool is emptied, and a thread without a
        // pool never empties one. The relay has a pool of its own, so what it
        // read while it was running is given back when it is over.
        relay.thread = Thread { autoreleasepool { relay.loop() } }
        relay.thread?.stackSize = 512 * 1024
        relay.thread?.start()
        return relay
    }

    func close() {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            return
        }
        closed = true
        let sockets = targets
        targets.removeAll()
        clients.removeAll()
        stateLock.unlock()
        for target in sockets.values {
            Darwin.close(target.socket)
            if let control = target.control {
                Darwin.close(control)
            }
        }
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    // The loop: the datagrams of the client come in on one socket, and every
    // target has a socket of its own.
    private func loop() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            stateLock.lock()
            if closed {
                stateLock.unlock()
                return
            }
            let targetsNow = targets.values.sorted { $0.socket < $1.socket }
            stateLock.unlock()

            var fds: [pollfd] = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0)]
            for target in targetsNow {
                fds.append(pollfd(fd: target.socket, events: Int16(POLLIN), revents: 0))
            }

            let ready = poll(&fds, nfds_t(fds.count), 1000)
            if ready < 0 {
                if errno == EINTR { continue }
                return
            }
            if ready == 0 { continue }

            if fds[0].revents & Int16(POLLIN) != 0 {
                var from = sockaddr_in6()
                var fromLength = socklen_t(MemoryLayout<sockaddr_in6>.size)
                let n = withUnsafeMutablePointer(to: &from) { pointer -> Int in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        recvfrom(fd, &buffer, buffer.count, 0, generic, &fromLength)
                    }
                }
                // WP02: a datagram is only carried when its sender is allowed
                // by the server access policy. The association itself only
                // exists on a tcp connection that passed the policy and the
                // authentication.
                if n > 0,
                   let peer = LocalProxyAccess.peerAddress(from),
                   server.accessDecision(forPeer: peer) == .allow {
                    self.handle(datagram: Data(buffer[0..<n]),
                                client: ClientAddress(address: from, length: fromLength),
                                peer: peer)
                }
            }

            // the answers of the targets
            if fds.count > 1 {
                for index in 1..<fds.count where fds[index].revents & Int16(POLLIN) != 0 {
                    let target = targetsNow[index - 1]
                    let n = recv(target.socket, &buffer, buffer.count, 0)
                    if n > 0 {
                        var payload = Data(buffer[0..<n])
                        if target.header != nil {
                            guard let bare = LocalProxyDialer.stripUDPHeader(payload) else { continue }
                            payload = bare
                        }
                        sendBack(payload: payload, socket: target.socket)
                    }
                }
            }
        }
    }

    // The header of a socks5 udp datagram: RSV RSV FRAG ATYP ADDR PORT DATA
    private func handle(datagram: Data, client: ClientAddress, peer: String) {
        guard datagram.count >= 5 else { return }
        let addressType = datagram[3]
        var host = ""
        var port = 0
        var offset = 4

        switch addressType {
        case 0x01:
            guard datagram.count >= 4 + 4 + 2 else { return }
            host = datagram[4..<8].map { String($0) }.joined(separator: ".")
            port = (Int(datagram[8]) << 8) | Int(datagram[9])
            offset = 10
        case 0x03:
            guard datagram.count >= 5 else { return }
            let length = Int(datagram[4])
            guard datagram.count >= 5 + length + 2 else { return }
            host = String(decoding: datagram[5..<(5 + length)], as: UTF8.self)
            let portOffset = 5 + length
            port = (Int(datagram[portOffset]) << 8) | Int(datagram[portOffset + 1])
            offset = portOffset + 2
        case 0x04:
            guard datagram.count >= 4 + 16 + 2 else { return }
            host = textualIPv6(datagram.subdata(in: 4..<20))
            port = (Int(datagram[20]) << 8) | Int(datagram[21])
            offset = 22
        default:
            return
        }

        guard datagram.count > offset else { return }
        let payload = datagram.subdata(in: offset..<datagram.count)
        let key = "\(host):\(port)|\(client.identity)"

        // the client is remembered for the target: the answer goes back to it
        stateLock.lock()
        clients.note(client, for: key)
        stateLock.unlock()

        guard let target = targetFor(host: host, port: port, key: key, peer: peer) else { return }
        if let header = target.header, let relay = target.relay {
            var datagram = header
            datagram.append(payload)
            var to = relay
            let length = target.relayLength
            datagram.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = withUnsafePointer(to: &to) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        sendto(target.socket, base, raw.count, 0, generic, length)
                    }
                }
            }
        } else {
            _ = LocalProxySocket.sendAll(target.socket, payload)
        }
    }

    // The socket of a target, made when it is needed for the first time.
    private func targetFor(host: String, port: Int, key: String, peer: String) -> Target? {
        stateLock.lock()
        if let existing = targets[key] {
            stateLock.unlock()
            return existing
        }
        stateLock.unlock()

        let upstream = server.upstreamForUDP(host: host, port: port, peer: peer)
        let made: Target?
        switch upstream {
        case .blocked:
            return nil
        case .direct:
            made = directTarget(host: host, port: port)
        case .proxy(let endpoint):
            if endpoint.type.lowercased() == "socks5" {
                made = associationTarget(endpoint: endpoint, host: host, port: port, key: key)
            } else {
                server.log("The datagrams for \(host):\(port) were dropped: \(endpoint.type) cannot carry UDP",
                           level: "WARN")
                made = nil
            }
        case .chain:
            server.log("The datagrams for \(host):\(port) were dropped: a chain cannot carry UDP",
                       level: "WARN")
            made = nil
        }
        guard let target = made else { return nil }

        stateLock.lock()
        if let existing = targets[key] {
            stateLock.unlock()
            Darwin.close(target.socket)
            if let control = target.control {
                Darwin.close(control)
            }
            return existing
        }
        targets[key] = target
        stateLock.unlock()
        return target
    }

    private func directTarget(host: String, port: Int) -> Target? {
        guard let socket = LocalProxySocket.connectUDP(host: host, port: port) else {
            server.log("The datagrams for \(host):\(port) have nowhere to go", level: "ERROR")
            return nil
        }
        return Target(socket: socket, control: nil, host: host, port: port,
                      header: nil, relay: nil, relayLength: 0)
    }

    private func associationTarget(endpoint: ProxyEndpoint, host: String, port: Int, key: String) -> Target? {
        let opened = LocalProxyDialer.udpAssociate(endpoint: endpoint)
        guard let association = opened.association else {
            let reason = opened.failure?.words ?? "the association failed"
            server.log("The datagrams for \(key) cannot use the proxy \(endpoint.host):\(endpoint.port): \(reason)",
                       level: "ERROR")
            return nil
        }
        guard let relay = UDPRelay.relayAddress(host: association.host,
                                                port: association.port,
                                                socket: association.socket) else {
            Darwin.close(association.socket)
            Darwin.close(association.control)
            server.log("The relay of the proxy \(endpoint.host):\(endpoint.port) could not be resolved", level: "ERROR")
            return nil
        }
        let header = LocalProxyDialer.udpHeader(host: host, port: port)
        return Target(socket: association.socket, control: association.control,
                      host: host, port: port, header: header,
                      relay: relay.storage, relayLength: relay.length)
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
        if named == 0 {
            family = Int32(local.ss_family)
        }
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

    // The answer goes back to the client, in the same header.
    //
    // It goes back to every client that asked for this target: the relay
    // cannot tell the answers apart - the header carries the destination and
    // nothing else - and every client knows whether the answer is its own.
    // It used to go back to one client only, and the answer of the second
    // association went to the first one.
    private func sendBack(payload: Data, socket: Int32) {
        stateLock.lock()
        var info: (host: String, port: Int)?
        var waiting: [ClientAddress] = []
        for (key, value) in targets where value.socket == socket {
            info = (value.host, value.port)
            waiting = clients.clients(for: key)
            break
        }
        stateLock.unlock()
        guard let info = info else { return }
        guard !waiting.isEmpty else { return }

        var datagram = Data([0x00, 0x00, 0x00])
        if let ipv4 = IPv4Address(info.host) {
            datagram.append(0x01)
            datagram.append(contentsOf: ipv4.rawValue)
        } else {
            datagram.append(0x03)
            let name = Array(info.host.utf8)
            datagram.append(UInt8(name.count))
            datagram.append(contentsOf: name)
        }
        datagram.append(UInt8((info.port >> 8) & 0xFF))
        datagram.append(UInt8(info.port & 0xFF))
        datagram.append(payload)

        for client in waiting {
            guard var to = client.sockaddr() else { continue }
            let length = socklen_t(client.length)
            _ = withUnsafePointer(to: &to) { pointer -> Int in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    datagram.withUnsafeBytes { raw in
                        sendto(fd, raw.baseAddress, raw.count, 0, generic, length)
                    }
                }
            }
        }
    }
}
