import Foundation
import Darwin

// The proxy server that runs inside ProxiRoute.
//
// The extension sends the traffic of this machine out. This server does the
// other half: it lets the other machines of the network send their traffic
// out through this one, by talking SOCKS5 or HTTP to them.
//
// It runs in the app and not in the extension. The extension is the one that
// is allowed to touch the traffic of the machine, and a server that other
// machines talk to has to be an ordinary program.
//
// The sockets are the app's own, so that the server can listen on one
// address and on one network card. See LocalProxySocket for why.
final class LocalProxyServer {

    // One connection of a client, with the traffic it has carried so far.
    //
    // The tables of the window - the statistics and the live connections - are
    // fed by the system extension, which counts the traffic of this machine,
    // and by the server, which counts the traffic of the clients of the
    // network. In the server mode both are shown together, because this
    // machine is a client of its own proxy as well.
    struct ServerFlow {
        let id: UInt64
        // the address of the client, and not the name of a program: a client
        // on the network has no program
        let client: String
        let destination: String
        let port: Int
        let proxy: String
        var bytesUp: Int64
        var bytesDown: Int64
        let startedAt: Date
        var lastActivity: Date
    }

    // The traffic that went through one proxy of the app, for one client.
    struct ServerProxyTotal {
        // the address of the client the traffic came from
        let client: String
        let proxy: String
        let connections: Int
        let bytesUp: Int64
        let bytesDown: Int64
    }

    // what happened when the server was started
    enum StartResult {
        case started(String)      // the address it listens on
        case failed(String)       // why it did not start
    }

    private let stateLock = NSLock()
    private var listenFD: Int32 = -1
    private var running = false
    private var settings = LocalProxySettings.default
    // how many clients are connected right now
    private var clientCount = 0
    // how many connections have been accepted, for the log
    private var acceptedCount = 0

    // the traffic it has carried. it has a lock of its own, so that the
    // threads of the clients do not wait for the lock of the settings.
    private let trafficLock = NSLock()
    // the connections that are open right now
    private var liveFlows: [UInt64: ServerFlow] = [:]
    // the number of the last flow, so that every flow has its own name
    private var flowCounter: UInt64 = 0
    // The traffic of every proxy the traffic went through, per client.
    //
    // The clients are counted apart: each of them has an address of its own,
    // and the table of the window says who carried what.
    private var proxyTotals: [String: [String: (connections: Int, up: Int64, down: Int64)]] = [:]

    // where the password of the server authentication is read from. The
    // tests give a fake store so that no Keychain is needed.
    var credentialStore: CredentialStoring = KeychainCredentialStore.shared

    // the proxy list of the app, for the upstream that names one
    var proxyConfigs: [ProxyEndpoint] = []
    // the rules of the app, for the upstream that follows them
    var rules: [EngineRule] = []
    // the chains of the app: the id of a chain and the proxies it walks
    // through, in order
    var chains: [String: [String]] = [:]

    // The WLOC interception, when the WLOC portal is on in the proxy server
    // mode. The proxy server is the proxy named by the PAC file.
    private let wlocLock = NSLock()
    private var wlocConfiguration: WLocProxyConfiguration?

    func setWLocConfiguration(_ configuration: WLocProxyConfiguration?) {
        // The forwarded WLOC requests take the same way out as the other
        // traffic of the phone: the upstream proxy of the server settings.
        var prepared = configuration
        if prepared != nil {
            prepared?.upstreamProxy = { [weak self] host in
                guard let self else { return nil }
                let target = FlowTarget(host: host, port: 443, transport: .tcp)
                switch self.upstreamChoice(for: target, peer: "") {
                case .proxy(let endpoint):
                    return WLocUpstreamProxy(type: endpoint.type,
                                             host: endpoint.host,
                                             port: endpoint.port)
                case .direct, .blocked, .chain:
                    return nil
                }
            }
        }
        wlocLock.lock()
        wlocConfiguration = prepared
        wlocLock.unlock()
    }

    private func currentWLocConfiguration() -> WLocProxyConfiguration? {
        wlocLock.lock()
        defer { wlocLock.unlock() }
        return wlocConfiguration
    }

    // MARK: - the life of the server

    func start(settings newSettings: LocalProxySettings, completion: @escaping (StartResult) -> Void) {
        stop()
        stateLock.lock()
        settings = newSettings
        stateLock.unlock()

        // The network card, when one is named. The kind is what is stored
        // ("wifi"), the name of the interface is what the socket needs, and
        // the name changes when the network changes.
        var interfaceName: String? = nil
        if !newSettings.listenInterface.isEmpty {
            interfaceName = LocalProxyServer.interfaceName(ofKind: newSettings.listenInterface)
            if interfaceName == nil {
                log("The interface \(newSettings.listenInterface) is not there, the server listens on every address")
            }
        }

        let address = newSettings.listenAddress.isEmpty ? "::" : newSettings.listenAddress
        let result = LocalProxySocket.listen(address: address, port: newSettings.port, interfaceName: interfaceName)
        guard let fd = result.fd else {
            let reason = result.reason ?? "The socket could not be made."
            // the reason is in the log as well: the status line of the window
            // is only there while the window is open
            log("The proxy server did not start: \(reason)", level: "ERROR")
            if reason == "in use" {
                // the port is the usual reason. the person wants to know who
                // has it, not that something went wrong.
                if let owner = PortOwner.listener(ofPort: newSettings.port) {
                    completion(.failed("The port \(newSettings.port) is taken by \(owner)."))
                } else {
                    completion(.failed("The port \(newSettings.port) is taken by another program."))
                }
            } else {
                completion(.failed(reason))
            }
            return
        }

        stateLock.lock()
        listenFD = fd
        running = true
        stateLock.unlock()

        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.stackSize = 512 * 1024
        thread.start()

        let shown = newSettings.listenAddress.isEmpty ? "every address" : newSettings.listenAddress
        log("The proxy server listens on \(shown):\(newSettings.port)")
        completion(.started("\(shown):\(newSettings.port)"))
    }

    func stop() {
        stateLock.lock()
        let wasRunning = running
        running = false
        let fd = listenFD
        listenFD = -1
        stateLock.unlock()
        if wasRunning, fd >= 0 {
            // the accept in the thread comes back with an error, and the
            // thread ends
            shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    // how many clients are connected right now
    var connectionCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return clientCount
    }

    // MARK: - accepting

    private func acceptLoop() {
        while isRunning {
            // A thread of Foundation has no pool of its own: what the system
            // hands over is given back when a pool is emptied, and a thread
            // without a pool never empties one. Every client that comes in
            // starts a thread of its own, and the round runs inside a pool of
            // its own, so what the round made is given back when it is over.
            var keepGoing = true
            autoreleasepool {
                stateLock.lock()
                let fd = listenFD
                let overLimit = clientCount >= settings.maxConnections
                stateLock.unlock()
                if fd < 0 { keepGoing = false; return }

                var address = sockaddr_in6()
                var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
                let client = withUnsafeMutablePointer(to: &address) { pointer -> Int32 in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        Darwin.accept(fd, generic, &length)
                    }
                }
                if client < 0 {
                    if errno == EINTR { return }
                    keepGoing = false
                    return
                }
                if overLimit {
                    // Too many clients. The oldest one would be the one to go, but
                    // a queue of waiters costs more than it is worth.
                    log("A client was turned away, there are already \(settings.maxConnections) connections")
                    Darwin.close(client)
                    return
                }

                let peer = LocalProxyServer.peerAddress(of: address)

                stateLock.lock()
                clientCount += 1
                acceptedCount += 1
                let number = acceptedCount
                stateLock.unlock()

                // The log is sampled: a server that is used by a lot of clients
                // would write a line per connection and fill the log with noise.
                if number <= 10 || number % 50 == 0 {
                    log("A client connected (\(number) so far)")
                }

                let thread = Thread { [weak self] in
                    // The thread of the client has a pool of its own as well:
                    // what it reads while it serves the client is given back
                    // when the client is gone.
                    autoreleasepool {
                        self?.handle(client: client, peer: peer)
                    }
                }
                thread.stackSize = 512 * 1024
                thread.start()
            }
            if !keepGoing { break }
        }
    }

    private func clientLeft() {
        stateLock.lock()
        clientCount = max(0, clientCount - 1)
        stateLock.unlock()
    }

    // MARK: - one client

    private func handle(client fd: Int32, peer: String) {
        defer {
            Darwin.close(fd)
            clientLeft()
        }
        // the handshake may take a while: a client that connects and says
        // nothing is given up after half a minute
        LocalProxySocket.setTimeout(fd, 30)

        // Who is on the port is decided before the first byte is read. A
        // denied client is closed without an answer.
        stateLock.lock()
        let policy = settings.accessControl
        stateLock.unlock()
        guard LocalProxyAccess.decision(forPeer: peer, policy: policy) == .allow else {
            if policy.auditDenied {
                log(LocalProxyAccess.deniedAuditMessage(peer: peer), level: "WARN")
            }
            return
        }
        if policy.enabled && policy.auditAllowed {
            log(LocalProxyAccess.allowedAuditMessage(peer: peer))
        }

        guard let first = LocalProxySocket.recvExact(fd, 1), let byte = first.first else {
            return
        }
        if byte == 0x05 {
            handleSOCKS5(fd: fd, peer: peer)
        } else {
            handleHTTP(fd: fd, first: byte, peer: peer)
        }
    }

    // the authentication the server asks for right now.
    private func authenticationPolicy() -> ServerAuthenticationPolicy {
        stateLock.lock()
        defer { stateLock.unlock() }
        return settings.accessControl.authentication
    }

    // Whether a client address is allowed by the policy right now. The udp
    // relay asks it for every datagram, so a sender that is not allowed does
    // not reach the relay even if it knows the port.
    func accessDecision(forPeer peer: String) -> AccessDecision {
        stateLock.lock()
        let policy = settings.accessControl
        stateLock.unlock()
        return LocalProxyAccess.decision(forPeer: peer, policy: policy)
    }

    // MARK: socks5

    private func handleSOCKS5(fd: Int32, peer: String) {
        // the version byte was read already. what is left is the number of
        // the methods and the methods themselves.
        guard let head = LocalProxySocket.recvExact(fd, 1), head.count == 1 else { return }
        let methodCount = Int(head[0])
        guard methodCount > 0, let offered = LocalProxySocket.recvExact(fd, methodCount) else { return }
        let auth = authenticationPolicy()
        // no authentication is the old answer; when a password is asked for,
        // the client has to offer the username/password method (RFC 1929).
        guard let method = LocalProxyAccess.socks5Method(forOffered: Array(offered), policy: auth) else {
            _ = LocalProxySocket.sendAll(fd, Data([0x05, 0xFF]))
            return
        }
        guard LocalProxySocket.sendAll(fd, Data([0x05, method])) else { return }
        if method == 0x02 {
            guard let credentials = readSOCKS5Credentials(fd: fd),
                  LocalProxyAccess.verify(username: credentials.username,
                                          password: credentials.password,
                                          policy: auth,
                                          store: credentialStore) else {
                _ = LocalProxySocket.sendAll(fd, LocalProxyAccess.socks5AuthResponse(success: false))
                return
            }
            guard LocalProxySocket.sendAll(fd, LocalProxyAccess.socks5AuthResponse(success: true)) else { return }
        }

        // the request has a version of its own: VER CMD RSV ATYP
        guard let request = LocalProxySocket.recvExact(fd, 4), request.count == 4 else { return }
        let command = request[1]
        let addressType = request[3]

        guard let target = readAddress(fd: fd, type: addressType) else {
            _ = LocalProxySocket.sendAll(fd, Data([0x05, 0x08, 0x00, 0x01, 0, 0, 0, 0, 0, 0]))
            return
        }

        switch command {
        case 0x01:
            connect(fd: fd, target: target, peer: peer)
        case 0x03:
            udpAssociate(fd: fd)
        default:
            _ = LocalProxySocket.sendAll(fd, Data([0x05, 0x07, 0x00, 0x01, 0, 0, 0, 0, 0, 0]))
        }
    }

    // The username and the password of a socks5 subnegotiation (RFC 1929):
    // VER ULEN UNAME PLEN PASSWD.
    private func readSOCKS5Credentials(fd: Int32) -> (username: String, password: String)? {
        guard let version = LocalProxySocket.recvExact(fd, 1)?.first, version == 0x01 else { return nil }
        guard let userLength = LocalProxySocket.recvExact(fd, 1)?.first, userLength > 0,
              let user = LocalProxySocket.recvExact(fd, Int(userLength)) else { return nil }
        guard let passLength = LocalProxySocket.recvExact(fd, 1)?.first,
              let pass = LocalProxySocket.recvExact(fd, Int(passLength)) else { return nil }
        return (String(decoding: user, as: UTF8.self), String(decoding: pass, as: UTF8.self))
    }

    // the address of a socks5 request: an ip, or a name with its length
    private func readAddress(fd: Int32, type: UInt8) -> FlowTarget? {
        switch type {
        case 0x01:
            guard let ip = LocalProxySocket.recvExact(fd, 4), ip.count == 4,
                  let port = LocalProxySocket.recvExact(fd, 2), port.count == 2 else { return nil }
            let host = ip.map { String($0) }.joined(separator: ".")
            return FlowTarget(address: host, port: (Int(port[0]) << 8) | Int(port[1]))
        case 0x03:
            guard let length = LocalProxySocket.recvExact(fd, 1), let count = length.first,
                  let name = LocalProxySocket.recvExact(fd, Int(count)),
                  let port = LocalProxySocket.recvExact(fd, 2), port.count == 2 else { return nil }
            return FlowTarget(name: String(decoding: name, as: UTF8.self),
                              port: (Int(port[0]) << 8) | Int(port[1]))
        case 0x04:
            guard let ip = LocalProxySocket.recvExact(fd, 16), ip.count == 16,
                  let port = LocalProxySocket.recvExact(fd, 2), port.count == 2 else { return nil }
            return FlowTarget(address: textualIPv6(ip), port: (Int(port[0]) << 8) | Int(port[1]))
        default:
            return nil
        }
    }

    // The answer of the server: the code, and the port it is bound to. The
    // port is the one of the udp relay when the client asked for udp.
    private func reply(fd: Int32, code: UInt8, port: Int = 0) {
        var answer = Data([0x05, code, 0x00, 0x01, 0, 0, 0, 0])
        answer.append(UInt8((port >> 8) & 0xFF))
        answer.append(UInt8(port & 0xFF))
        _ = LocalProxySocket.sendAll(fd, answer)
    }

    // MARK: http

    private func handleHTTP(fd: Int32, first: UInt8, peer: String) {
        guard let head = LocalProxySocket.recvUntil(fd, Data("\r\n\r\n".utf8)) else { return }
        let text = String(decoding: [first] + head, as: UTF8.self)
        // the head that was read is the request, and it goes on to the far
        // side as it is
        var request = Data([first])
        request.append(head)

        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return }

        // The WLOC portal shares this listener: a direct origin-form request
        // for the PAC, the profile or the root CA is answered before the
        // proxy authentication check, because a browser cannot answer 407.
        if let wloc = currentWLocConfiguration(),
           let portalRequest = WLocPortalHTTP.parseRequest(request),
           WLocProtocol.route(forPath: portalRequest.path) != .notFound {
            _ = LocalProxySocket.sendAll(fd, wloc.portal.response(for: portalRequest))
            return
        }

        // HTTP proxy authentication is answered before anything else, with a
        // 407 that names Basic, and the connection is closed.
        let auth = authenticationPolicy()
        let header = LocalProxyAccess.headerValue(named: "Proxy-Authorization", in: lines)
        guard LocalProxyAccess.httpBasicAuthorized(authorization: header,
                                                    policy: auth,
                                                    store: credentialStore) else {
            _ = LocalProxySocket.sendAll(fd, LocalProxyAccess.proxyAuthenticationRequiredResponse())
            return
        }

        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return }
        let method = parts[0].uppercased()
        let url = parts[1]

        if method == "CONNECT" {
            guard let target = FlowTarget.parse(hostPort: url) else {
                _ = LocalProxySocket.sendAll(fd, Data("HTTP/1.1 400 Bad Request\r\n\r\n".utf8))
                return
            }
            if target.port == 443,
               let wloc = currentWLocConfiguration(),
               WLocProtocol.hostMatches(target.proxyHost, hosts: wloc.hosts) {
                if LocalProxySocket.sendAll(fd,
                                            Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8)) {
                    WLocProxyTunnel(configuration: wloc).handle(clientFD: fd, host: target.proxyHost)
                }
                return
            }
            connect(fd: fd, target: target, http: true, peer: peer)
            return
        }

        // a plain request: the url says where it goes
        guard let target = FlowTarget.parse(url: url) else {
            _ = LocalProxySocket.sendAll(fd, Data("HTTP/1.1 400 Bad Request\r\n\r\n".utf8))
            return
        }
        // the choice reads the settings on its own: locking here as well
        // would be a lock inside a lock, and the second one would wait for
        // ever
        let upstream = upstreamChoice(for: target, peer: peer)
        guard let upstreamConnection = dial(upstream, target: target) else {
            _ = LocalProxySocket.sendAll(fd, Data("HTTP/1.1 502 Bad Gateway\r\n\r\n".utf8))
            return
        }
        guard upstreamConnection.write(request) else {
            upstreamConnection.close()
            return
        }
        // no answer of its own: the client gets the answer of the far side,
        // which is relayed to it
        let flow = openFlow(peer: peer, target: target, upstream: upstream)
        relay(client: fd, upstream: upstreamConnection, flow: flow)
    }

    // MARK: the way out

    private func connect(fd: Int32, target: FlowTarget, http: Bool = false, peer: String) {
        // the choice reads the settings on its own: locking here as well
        // would be a lock inside a lock, and the second one would wait for
        // ever
        let upstream = upstreamChoice(for: target, peer: peer)

        switch upstream {
        case .blocked:
            if http {
                _ = LocalProxySocket.sendAll(fd, Data("HTTP/1.1 403 Forbidden\r\n\r\n".utf8))
            } else {
                reply(fd: fd, code: 0x02)
            }
            return
        default:
            break
        }

        guard let upstreamConnection = dial(upstream, target: target) else {
            if http {
                _ = LocalProxySocket.sendAll(fd, Data("HTTP/1.1 502 Bad Gateway\r\n\r\n".utf8))
            } else {
                reply(fd: fd, code: 0x05)
            }
            log("The connection to \(target.text) failed", level: "ERROR")
            return
        }
        if http {
            _ = LocalProxySocket.sendAll(fd, Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8))
        } else {
            reply(fd: fd, code: 0x00)
        }
        let flow = openFlow(peer: peer, target: target, upstream: upstream)
        relay(client: fd, upstream: upstreamConnection, flow: flow)
    }

    // The upstream is decided by the setting: straight out, through one of
    // the proxies of the app, or through the rules of the app.
    //
    // WP08: the rules are read with the address of the client, so that a
    // rule that names the client of the proxy server matches it. The client
    // of this server is a client of the network (or this machine when it
    // connects to its own server), and has no MAC here.
    private func upstreamChoice(for target: FlowTarget, peer: String) -> RuleUpstream {
        stateLock.lock()
        let mode = settings.upstream
        let proxies = proxyConfigs
        let allRules = rules
        let allChains = chains
        stateLock.unlock()

        switch mode {
        case .direct:
            return .direct
        case .proxy(let id):
            guard let config = proxies.first(where: { $0.id == id }) else {
                log("The proxy \(id) is not in the list, the traffic goes straight out", level: "WARN")
                return .direct
            }
            return .proxy(config)
        case .rules:
            let decision = ProxyRuleEngine.decide(rules: allRules, target: target,
                                                   proxies: proxies, chains: allChains,
                                                   clientAddress: peer)
            // the reason the traffic did not go where the rule said is worth
            // a line in the log: a rule that points at something that is not
            // there is a rule that does not do what it says
            if let note = decision.note {
                warnOnce(note)
            }
            return decision.upstream
        }
    }

    // Where a datagram of the proxy server goes. The udp relay asks this for
    // every target so that WFC (UDP 500/4500) can use a socks5 association.
    func upstreamForUDP(host: String, port: Int, peer: String) -> RuleUpstream {
        let target = FlowTarget(host: host, port: port, transport: .udp)
        return upstreamChoice(for: target, peer: peer)
    }

    // The connection to the far side: straight out, or through a proxy.
    private func dial(_ upstream: RuleUpstream, target: FlowTarget) -> ProxyUpstream? {
        switch upstream {
        case .blocked:
            return nil
        case .direct:
            let result = LocalProxySocket.connect(host: target.proxyHost, port: target.port, timeout: 15)
            guard let fd = result.fd else { return nil }
            return ProxyUpstream(fd: fd, tls: nil)
        case .proxy(let endpoint):
            return LocalProxyDialer.connectUpstream(endpoint: endpoint, target: target)
        case .chain(let hops):
            return dialChain(hops, target: target)
        }
    }

    // A chain is walked through one proxy at a time: every proxy but the
    // last one is asked to reach the next one, and the last one is asked
    // to reach the place the client wants to go.
    private func dialChain(_ hops: [ProxyEndpoint], target: FlowTarget) -> ProxyUpstream? {
        return LocalProxyDialer.connectUpstreamChain(hops: hops, target: target)
    }

    // MARK: the relay

    // The traffic goes both ways until one of the sides stops. The idle
    // time is the limit of the wait: a client that goes away without
    // closing the connection does not stay in the list for ever.
    private func relay(client fd: Int32, upstream: ProxyUpstream, flow: UInt64?) {
        defer {
            upstream.close()
            // the flow is over, and what it carried goes into the total of
            // its proxy
            if let flow { closeFlow(flow) }
        }
        LocalProxySocket.clearTimeout(fd)
        upstream.clearTimeout()

        var lastActivity = Date()
        let idle = Double(settings.idleTimeout)
        var fds = [
            pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: upstream.fd, events: Int16(POLLIN), revents: 0)
        ]

        relayLoop: while isRunning {
            fds[0].revents = 0
            fds[1].revents = 0
            let ready = poll(&fds, 2, 1000)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 {
                if Date().timeIntervalSince(lastActivity) > idle { break }
                continue
            }
            if fds[0].revents & Int16(POLLIN) != 0 {
                guard let data = readSome(fd) else { break }
                guard upstream.write(data) else { break }
                // what the client sends goes out to the far side
                countBytes(flow, up: Int64(data.count))
                lastActivity = Date()
            } else if fds[0].revents & (Int16(POLLHUP) | Int16(POLLERR)) != 0 {
                break
            }
            if fds[1].revents & Int16(POLLIN) != 0 {
                switch upstream.readSome() {
                case .data(let data):
                    guard LocalProxySocket.sendAll(fd, data) else { break relayLoop }
                    // and what comes back goes to the client
                    countBytes(flow, down: Int64(data.count))
                    lastActivity = Date()
                case .wouldBlock:
                    continue
                case .closed:
                    break relayLoop
                }
            } else if fds[1].revents & (Int16(POLLHUP) | Int16(POLLERR)) != 0 {
                break
            }
        }
    }

    private func readSome(_ fd: Int32) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let r = recv(fd, &buffer, buffer.count, 0)
        if r > 0 { return Data(buffer[0..<r]) }
        return nil
    }

    // MARK: the udp association

    // A client that wants udp opens an association over tcp and is told the
    // address its datagrams have to go to. The datagrams themselves are
    // carried by the relay.
    private func udpAssociate(fd: Int32) {
        stateLock.lock()
        let udpEnabled = settings.udpEnabled
        stateLock.unlock()
        guard udpEnabled else {
            reply(fd: fd, code: 0x07)
            log("A client asked for udp, but udp is off")
            return
        }
        guard let relay = UDPRelay.start(server: self) else {
            reply(fd: fd, code: 0x07)
            return
        }
        reply(fd: fd, code: 0x00, port: relay.port)
        log("A client opened a udp association on port \(relay.port)")

        // the tcp connection stays open as long as the client wants it
        var buffer = [UInt8](repeating: 0, count: 1)
        while isRunning {
            let r = recv(fd, &buffer, 1, 0)
            if r <= 0 { break }
        }
        relay.close()
    }

    // MARK: the traffic it carries

    // The name a proxy is shown under. The names of the extension are used
    // here as well, so that the table of the window reads the same way in
    // both modes.
    static func proxyName(_ upstream: RuleUpstream) -> String {
        return upstream.proxyName
    }

    // A connection opens a flow, and the flow is closed when it is over.
    private func openFlow(peer: String, target: FlowTarget, upstream: RuleUpstream) -> UInt64 {
        let now = Date()
        trafficLock.lock()
        flowCounter += 1
        let id = flowCounter
        let name = LocalProxyServer.proxyName(upstream)
        liveFlows[id] = ServerFlow(id: id, client: peer, destination: target.proxyHost,
                                   port: target.port, proxy: name, bytesUp: 0, bytesDown: 0,
                                   startedAt: now, lastActivity: now)
        proxyTotals[peer, default: [:]][name, default: (connections: 0, up: 0, down: 0)].connections += 1
        trafficLock.unlock()
        return id
    }

    // The bytes of a flow that is still open.
    private func countBytes(_ flow: UInt64?, up: Int64 = 0, down: Int64 = 0) {
        guard let flow else { return }
        trafficLock.lock()
        if var entry = liveFlows[flow] {
            entry.bytesUp += up
            entry.bytesDown += down
            entry.lastActivity = Date()
            liveFlows[flow] = entry
        }
        trafficLock.unlock()
    }

    // The flow is over: it leaves the list of the open ones, and what it
    // carried goes into the total of its proxy, under its own client.
    private func closeFlow(_ flow: UInt64) {
        trafficLock.lock()
        defer { trafficLock.unlock() }
        guard let entry = liveFlows.removeValue(forKey: flow) else { return }
        var byProxy = proxyTotals[entry.client] ?? [:]
        var total = byProxy[entry.proxy, default: (connections: 0, up: 0, down: 0)]
        total.up += entry.bytesUp
        total.down += entry.bytesDown
        byProxy[entry.proxy] = total
        proxyTotals[entry.client] = byProxy
    }

    // The traffic of the server, as the window shows it.
    //
    // Every client has a line of its own: the clients of the network are
    // counted apart from each other and from the traffic of this machine.
    func trafficSnapshot() -> (flows: [ServerFlow], totals: [ServerProxyTotal]) {
        trafficLock.lock()
        defer { trafficLock.unlock() }
        let flows = liveFlows.values.sorted { $0.id > $1.id }

        // The flows that are open right now still have to be counted: their
        // bytes have not been added to the total yet, they only go there when
        // they end. The extension counts it the same way, so the numbers of
        // the two are of the same kind.
        //
        // The closed totals are not copied and changed any more: the bytes of
        // the open flows are added up here, and the rows are built from the
        // two client by client and proxy by proxy in order. The copy of the
        // whole table every second is gone, and the rows come out sorted
        // without a second sort of the rows.
        var open: [String: [String: (up: Int64, down: Int64)]] = [:]
        for flow in flows {
            var byProxy = open[flow.client] ?? [:]
            var extra = byProxy[flow.proxy, default: (up: 0, down: 0)]
            extra.up += flow.bytesUp
            extra.down += flow.bytesDown
            byProxy[flow.proxy] = extra
            open[flow.client] = byProxy
        }

        var rows: [ServerProxyTotal] = []
        var clients = Set(proxyTotals.keys)
        clients.formUnion(open.keys)
        for client in clients.sorted() {
            let closed = proxyTotals[client] ?? [:]
            let opened = open[client] ?? [:]
            var proxies = Set(closed.keys)
            proxies.formUnion(opened.keys)
            for proxy in proxies.sorted() {
                let total = closed[proxy] ?? (connections: 0, up: 0, down: 0)
                let extra = opened[proxy] ?? (up: 0, down: 0)
                rows.append(ServerProxyTotal(client: client, proxy: proxy,
                                             connections: total.connections,
                                             bytesUp: total.up + extra.up,
                                             bytesDown: total.down + extra.down))
            }
        }
        return (flows, rows)
    }

    // The address of the client that connected.
    //
    // A client on the network has no program, so the address is what the
    // window can say about it.
    private static func peerAddress(of address: sockaddr_in6) -> String {
        return LocalProxyAccess.peerAddress(address) ?? "?"
    }

    // MARK: what the log says

    var logHandler: ((String, String) -> Void)?

    func log(_ message: String, level: String = "INFO") {
        logHandler?(message, level)
    }

    // A warning that is given once.
    //
    // A rule that points at something that is not there is wrong for every
    // connection that comes along, and the log is no use when it says the
    // same thing a hundred times.
    private var warned: Set<String> = []
    private let warnLock = NSLock()

    func warnOnce(_ message: String) {
        warnLock.lock()
        let first = warned.insert(message).inserted
        warnLock.unlock()
        if first {
            log(message, level: "WARN")
        }
    }

    // MARK: the interface to listen on

    // The name of the interface of this kind, right now. The kind is what
    // is stored ("wifi"), the name is what the socket needs.
    private static let interfacesLock = NSLock()
    private static var interfaceNames: [String: String] = [:]

    static func setInterfaces(_ list: [(kind: String, name: String)]) {
        interfacesLock.lock()
        var store: [String: String] = [:]
        for entry in list where store[entry.kind] == nil {
            store[entry.kind] = entry.name
        }
        interfaceNames = store
        interfacesLock.unlock()
    }

    static func interfaceName(ofKind kind: String) -> String? {
        interfacesLock.lock()
        defer { interfacesLock.unlock() }
        return interfaceNames[kind]
    }
}

// The text of an ipv6 address, out of the sixteen bytes of one.
func textualIPv6(_ bytes: Data) -> String {
    var groups: [String] = []
    for index in stride(from: 0, to: bytes.count, by: 2) {
        let high = Int(bytes[index])
        let low = Int(bytes[index + 1])
        groups.append(String(format: "%x", (high << 8) | low))
    }
    return groups.joined(separator: ":")
}
