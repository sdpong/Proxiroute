import Foundation
import Darwin
import Network

// The handshake with the proxy.
//
// The rules that say where the traffic goes are in ProxyRuleEngine.swift:
// the model of a rule, of a flow and of a proxy lives there, so that the
// helper of the gateway mode reads them the same way.

// MARK: - the upstream connection

// What reading from an upstream connection returned.
enum ProxyUpstreamRead {
    case data(Data)
    case wouldBlock
    case closed
}

// The connection to the proxy, plain or wrapped in TLS.
//
// The relay polls the socket by its descriptor and reads and writes through
// this wrapper. For an https proxy the wrapper carries the whole tunnel
// inside TLS, so neither the CONNECT request nor the traffic after it is
// ever written in plaintext.
final class ProxyUpstream {
    let fd: Int32
    private let tls: ProxyTLS.Connection?

    init(fd: Int32, tls: ProxyTLS.Connection?) {
        self.fd = fd
        self.tls = tls
    }

    func write(_ data: Data) -> Bool {
        if let tls { return tls.write(data) }
        return LocalProxySocket.sendAll(fd, data)
    }

    func readSome() -> ProxyUpstreamRead {
        if let tls {
            switch tls.readSome() {
            case .data(let data): return .data(data)
            case .wouldBlock: return .wouldBlock
            case .closed: return .closed
            }
        }
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = recv(fd, &buffer, buffer.count, 0)
        if count > 0 { return .data(Data(buffer[0..<count])) }
        if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) { return .wouldBlock }
        return .closed
    }

    func clearTimeout() {
        LocalProxySocket.clearTimeout(fd)
    }

    func close() {
        tls?.close()
        Darwin.close(fd)
    }
}

// MARK: - the handshake with the proxy

// The proxy handshake, on top of the socket that reaches it.
//
// The socket is already open when the handshake starts: the dialer made it,
// and the answer of the proxy says whether the target may be reached.
enum LocalProxyDialer {

    // The connection to a proxy, with the greeting done.
    //
    // The timeout of the connection stays on while the greeting goes on: a
    // proxy that takes the connection and says nothing would keep the flow of
    // the client waiting for ever. The timeout goes off when the greeting is
    // done, because the connection lives as long as the flow does and it is
    // idle most of the time.
    //
    // An https proxy is TLS and is opened through connectUpstream: a raw
    // descriptor cannot carry the TLS session, and returning one would send
    // the CONNECT and the traffic in plaintext. It is refused here instead.
    static func connectAndGreet(endpoint: ProxyEndpoint,
                                 target: FlowTarget,
                                 timeout: TimeInterval = 15) -> Int32? {
        guard endpoint.type.lowercased() != "https" else { return nil }
        let result = LocalProxySocket.connect(host: endpoint.host, port: endpoint.port, timeout: timeout)
        guard let fd = result.fd else { return nil }
        guard handshake(fd: fd, through: endpoint, target: target) else {
            Darwin.close(fd)
            return nil
        }
        LocalProxySocket.clearTimeout(fd)
        return fd
    }

    // A chain of proxies, walked through one at a time.
    //
    // Every proxy but the last one is asked to reach the next one, and the
    // last one is asked to reach the place the client wanted to go. The
    // timeout is on for the whole of it, for the same reason as above.
    //
    // A chain whose last hop is https needs a TLS session on top of the
    // tunnel, which only connectUpstreamChain can carry; this plain
    // descriptor path refuses it instead of talking in plaintext.
    static func connectAndGreetChain(hops: [ProxyEndpoint],
                                     target: FlowTarget,
                                     timeout: TimeInterval = 15) -> Int32? {
        guard !hops.contains(where: { $0.type.lowercased() == "https" }) else { return nil }
        guard let first = hops.first else { return nil }
        let result = LocalProxySocket.connect(host: first.host, port: first.port, timeout: timeout)
        guard let fd = result.fd else { return nil }
        for i in 0..<(hops.count - 1) {
            let next = hops[i + 1]
            guard handshake(fd: fd, through: hops[i],
                            target: FlowTarget(host: next.host, port: next.port)) else {
                Darwin.close(fd)
                return nil
            }
        }
        let last = hops[hops.count - 1]
        guard handshake(fd: fd, through: last, target: target) else {
            Darwin.close(fd)
            return nil
        }
        LocalProxySocket.clearTimeout(fd)
        return fd
    }

    // The connection to a proxy that the relay can carry, plain or TLS.
    static func connectUpstream(endpoint: ProxyEndpoint,
                                target: FlowTarget,
                                timeout: TimeInterval = 15) -> ProxyUpstream? {
        if endpoint.type.lowercased() == "https" {
            return connectHTTPS(endpoint: endpoint, target: target, timeout: timeout)
        }
        guard let fd = connectAndGreet(endpoint: endpoint, target: target, timeout: timeout) else { return nil }
        return ProxyUpstream(fd: fd, tls: nil)
    }

    // A chain whose last hop may be an https proxy.
    static func connectUpstreamChain(hops: [ProxyEndpoint],
                                     target: FlowTarget,
                                     timeout: TimeInterval = 15) -> ProxyUpstream? {
        guard let last = hops.last else { return nil }
        if last.type.lowercased() == "https" {
            return connectHTTPSChain(hops: hops, target: target, timeout: timeout)
        }
        guard let fd = connectAndGreetChain(hops: hops, target: target, timeout: timeout) else { return nil }
        return ProxyUpstream(fd: fd, tls: nil)
    }

    // An https proxy: open the socket, wrap it in TLS, verify the certificate
    // (system trust always, pinned fingerprints on top), then CONNECT inside
    // the TLS session.
    private static func connectHTTPS(endpoint: ProxyEndpoint,
                                     target: FlowTarget,
                                     timeout: TimeInterval) -> ProxyUpstream? {
        let result = LocalProxySocket.connect(host: endpoint.host, port: endpoint.port, timeout: timeout)
        guard let fd = result.fd else { return nil }
        guard let tls = ProxyTLS.connect(fd: fd, host: endpoint.host, tls: endpoint.tls, timeout: timeout) else {
            Darwin.close(fd)
            return nil
        }
        guard httpConnectTLS(tls, endpoint: endpoint, target: target) else {
            tls.close()
            Darwin.close(fd)
            return nil
        }
        LocalProxySocket.clearTimeout(fd)
        return ProxyUpstream(fd: fd, tls: tls)
    }

    // A chain whose last hop is an https proxy. The hops before it open the
    // tunnel to the next proxy; the last hop's TLS session runs inside that
    // tunnel and is verified the same way as a direct https proxy.
    private static func connectHTTPSChain(hops: [ProxyEndpoint],
                                          target: FlowTarget,
                                          timeout: TimeInterval) -> ProxyUpstream? {
        guard let last = hops.last, last.type.lowercased() == "https", let first = hops.first else { return nil }
        let result = LocalProxySocket.connect(host: first.host, port: first.port, timeout: timeout)
        guard let fd = result.fd else { return nil }
        for i in 0..<(hops.count - 1) {
            let next = hops[i + 1]
            let type = hops[i].type.lowercased()
            guard type != "http" && type != "https",
                  handshake(fd: fd, through: hops[i],
                            target: FlowTarget(host: next.host, port: next.port)) else {
                Darwin.close(fd)
                return nil
            }
        }
        guard let tls = ProxyTLS.connect(fd: fd, host: last.host, tls: last.tls, timeout: timeout) else {
            Darwin.close(fd)
            return nil
        }
        guard httpConnectTLS(tls, endpoint: last, target: target) else {
            tls.close()
            Darwin.close(fd)
            return nil
        }
        LocalProxySocket.clearTimeout(fd)
        return ProxyUpstream(fd: fd, tls: tls)
    }

    // The CONNECT request of an https proxy, sent inside the TLS session.
    // WP10b: the authentication exchange runs the same inside TLS.
    private static func httpConnectTLS(_ tls: ProxyTLS.Connection, endpoint: ProxyEndpoint, target: FlowTarget) -> Bool {
        let exchange = httpAuthExchange(endpoint: endpoint, target: target)
        return httpConnectLoop(exchange: exchange, target: target,
                               send: { tls.write($0) },
                               readHead: { tls.readUntil(Data("\r\n\r\n".utf8)) })
    }

    // The state of the proxy authentication of one HTTP/HTTPS connection.
    private static func httpAuthExchange(endpoint: ProxyEndpoint, target: FlowTarget) -> ProxyAuthExchange {
        return ProxyAuthExchange(auth: endpoint.auth, proxyId: endpoint.id, host: endpoint.host,
                                 requestURI: "\(target.proxyHost):\(target.port)",
                                 username: endpoint.username, password: endpoint.password)
    }

    // The CONNECT with the configured authentication. A 407/401 asks the
    // exchange for the next header (Digest, NTLM, Negotiate); a method the
    // proxy does not offer fails instead of falling back to Basic.
    private static func httpConnectLoop(exchange: ProxyAuthExchange, target: FlowTarget,
                                        send: (Data) -> Bool, readHead: () -> Data?) -> Bool {
        var header: String?
        do {
            header = try exchange.initialHeader()
        } catch {
            return false
        }
        var rounds = 0
        while rounds < 4 {
            let request = ProxyHTTPConnect.request(host: target.proxyHost, port: target.port,
                                                   username: nil, password: nil, authorization: header)
            guard send(request) else { return false }
            guard let head = readHead() else { return false }
            guard let parsed = ProxyAuthHTTP.parseHead(head) else { return false }
            if (200...299).contains(parsed.status) { return true }
            guard parsed.status == 407 || parsed.status == 401 else { return false }
            let diagnosis = exchange.diagnose(status: parsed.status,
                                              authenticateHeaders: parsed.challengeHeaders)
            guard diagnosis.retryable else { return false }
            do {
                header = try exchange.nextHeader(authenticateHeaders: parsed.challengeHeaders,
                                                 status: parsed.status)
            } catch {
                return false
            }
            rounds += 1
        }
        return false
    }

    static func handshake(fd: Int32, through endpoint: ProxyEndpoint, target: FlowTarget) -> Bool {
        switch endpoint.type.lowercased() {
        case "socks5":
            return socks5(fd: fd, endpoint: endpoint, target: target)
        case "socks4":
            return socks4(fd: fd, endpoint: endpoint, target: target)
        case "http":
            return httpConnect(fd: fd, endpoint: endpoint, target: target)
        case "https":
            // An https proxy is TLS and must go through connectUpstream; a
            // plain handshake here would put the CONNECT on the wire in clear.
            return false
        default:
            return false
        }
    }

    private static func socks5(fd: Int32, endpoint: ProxyEndpoint, target: FlowTarget) -> Bool {
        guard socks5Greeting(fd: fd, endpoint: endpoint) else { return false }
        return socks5Request(fd: fd, target: target)
    }

    // The greeting of a socks5 proxy.
    //
    // The proxy says which ways of saying who it is it takes, and the way of
    // the user name and the password is taken when it asks for it. The
    // greeting of an association of udp is the same as the greeting of a
    // connection.
    static func socks5Greeting(fd: Int32, endpoint: ProxyEndpoint) -> Bool {
        // WP10b: an explicit `none` method never offers the stored credential.
        let hasAuth = endpoint.username != nil && endpoint.password != nil && endpoint.auth?.method != ProfileSchema.ProxyAuth.Method.none
        // The greeting says how many ways of saying who it is there are, and
        // then the ways themselves.
        //
        // The way without a name is offered together with the way with a
        // name: the proxy takes the one it likes best, and a proxy that takes
        // the one without a name asks for nothing.
        //
        // The number of the ways and the ways themselves have to agree: a
        // proxy that is told of two ways waits for two of them, and the
        // greeting of a proxy with a user name hung there for ever.
        let methods: [UInt8] = hasAuth ? [0x00, 0x02] : [0x00]
        var greeting = Data([0x05, UInt8(methods.count)])
        greeting.append(contentsOf: methods)
        guard LocalProxySocket.sendAll(fd, greeting) else { return false }
        guard let answer = LocalProxySocket.recvExact(fd, 2), answer.count == 2, answer[0] == 0x05 else {
            return false
        }
        if answer[1] == 0x02 {
            guard socks5Auth(fd: fd, endpoint: endpoint) else { return false }
        } else if answer[1] != 0x00 {
            return false
        }
        return true
    }

    private static func socks5Auth(fd: Int32, endpoint: ProxyEndpoint) -> Bool {
        let user = Array((endpoint.username ?? "").utf8)
        let pass = Array((endpoint.password ?? "").utf8)
        guard user.count <= 255, pass.count <= 255 else { return false }
        var request = Data([0x01, UInt8(user.count)])
        request.append(contentsOf: user)
        request.append(UInt8(pass.count))
        request.append(contentsOf: pass)
        guard LocalProxySocket.sendAll(fd, request) else { return false }
        guard let answer = LocalProxySocket.recvExact(fd, 2), answer.count == 2 else { return false }
        return answer[1] == 0x00
    }

    private static func socks5Request(fd: Int32, target: FlowTarget) -> Bool {
        var request = Data([0x05, 0x01, 0x00])
        if let ipv4 = IPv4Address(target.proxyHost) {
            request.append(0x01)
            request.append(contentsOf: ipv4.rawValue)
        } else {
            request.append(0x03)
            let name = Array(target.proxyHost.utf8)
            guard name.count <= 255 else { return false }
            request.append(UInt8(name.count))
            request.append(contentsOf: name)
        }
        request.append(UInt8((target.port >> 8) & 0xFF))
        request.append(UInt8(target.port & 0xFF))
        guard LocalProxySocket.sendAll(fd, request) else { return false }
        return socks5Reply(fd: fd) != nil
    }

    // The answer of a socks5 proxy: the address it says.
    //
    // The address may be a number, a name or a number of the sixth version,
    // and how long it is is only known after the kind of it has been read.
    // The answer of a proxy that says it did not work says nothing else: the
    // reason of the refusal is in the second byte, and the caller says it in
    // its own words.
    static func socks5Reply(fd: Int32) -> (host: String, port: Int)? {
        guard let head = LocalProxySocket.recvExact(fd, 4), head.count == 4 else { return nil }
        guard head[1] == 0x00 else { return nil }
        switch head[3] {
        case 0x01:
            guard let body = LocalProxySocket.recvExact(fd, 6), body.count == 6 else { return nil }
            return (addressText(Array(body[0..<4])), portText(Array(body[4..<6])))
        case 0x04:
            guard let body = LocalProxySocket.recvExact(fd, 18), body.count == 18 else { return nil }
            return (addressText(Array(body[0..<16])), portText(Array(body[16..<18])))
        case 0x03:
            guard let length = LocalProxySocket.recvExact(fd, 1), let count = length.first else { return nil }
            guard let body = LocalProxySocket.recvExact(fd, Int(count) + 2),
                  body.count == Int(count) + 2 else { return nil }
            return (String(decoding: body[0..<(body.count - 2)], as: UTF8.self),
                    portText(Array(body[(body.count - 2)...])))
        default:
            return nil
        }
    }

    // The text of an address of the answer of a socks5 proxy.
    private static func addressText(_ bytes: [UInt8]) -> String {
        if bytes.count == 4 {
            return bytes.map { String($0) }.joined(separator: ".")
        }
        if bytes.count == 16 {
            let groups = stride(from: 0, to: 16, by: 2).map { index -> String in
                let value = (UInt16(bytes[index]) << 8) | UInt16(bytes[index + 1])
                return String(value, radix: 16)
            }
            return groups.joined(separator: ":")
        }
        return ""
    }

    // The number of a port of the answer of a socks5 proxy.
    private static func portText(_ bytes: [UInt8]) -> Int {
        guard bytes.count >= 2 else { return 0 }
        return (Int(bytes[0]) << 8) | Int(bytes[1])
    }

    // MARK: - the association of udp

    // The association of udp of a socks5 proxy.
    //
    // A socks5 proxy carries udp in an association: one tcp control connection
    // that asks for it, and one udp socket that the datagrams go through. The
    // address of the real destination travels in the header of every
    // datagram, so one association can carry the datagrams of many
    // destinations.
    //
    // The control connection has to stay open: a proxy that sees it closed
    // takes the association away.
    struct UDPAssociation {
        // the socket the datagrams go out of
        let socket: Int32
        // the connection that holds the association open
        let control: Int32
        // where the datagrams have to go
        let host: String
        let port: Int
    }

    // Why a way out could not be opened.
    //
    // The reasons are told apart, because the person who reads the log has to
    // be able to tell them apart: a server that refuses is not there, a
    // server whose greeting does not go through is there and does not speak
    // the language, and a server that gives no relay is there and does not do
    // this.
    //
    // They were one sentence before: every failure of the association was
    // "did not give a udp relay", and a server that was not there said the
    // same thing as a server that was there and broken.
    enum Failure {
        case refused       // the connection was refused
        case notThere     // the server did not answer
        case handshake    // the greeting or the request did not go through
        case noRelay      // the proxy answered and gave no relay
        case notSocks5    // the server is not a socks5 proxy
        case noSocket     // the socket of the datagrams could not be made

        // The words of it, for the log.
        var words: String {
            switch self {
            case .refused:   return "the connection was refused"
            case .notThere:  return "the server did not answer"
            case .handshake: return "the handshake did not go through"
            case .noRelay:   return "the server did not give a udp relay"
            case .notSocks5: return "the server is not a socks5 proxy"
            case .noSocket:  return "the socket of the datagrams could not be made"
            }
        }

        // Whether the server is gone.
        //
        // A server that refuses and a server that does not answer are both
        // gone: every question that is asked of them pays for it. A server
        // that is there and does not speak the language, or that gives no
        // relay, may be asked again at once.
        var isTheServerGone: Bool {
            switch self {
            case .refused, .notThere: return true
            default: return false
            }
        }
    }

    // The association of udp of a socks5 proxy.
    //
    // The proxy says where its relay is, and the datagrams go there. The
    // request carries no address of its own: the proxy does not need one,
    // and the address the datagrams come from is the one it remembers.
    //
    // The reason of a failure comes back with it: the caller has to be able
    // to say which of the failures it was, and to know whether the server is
    // gone or only broken.
    static func udpAssociate(endpoint: ProxyEndpoint,
                             timeout: TimeInterval = 15) -> (association: UDPAssociation?, failure: Failure?) {
        guard endpoint.type.lowercased() == "socks5" else { return (nil, .notSocks5) }

        let result = LocalProxySocket.connect(host: endpoint.host, port: endpoint.port, timeout: timeout)
        guard let control = result.fd else {
            return (nil, result.code == ECONNREFUSED ? .refused : .notThere)
        }

        // The timeout of the connection stays on while the greeting goes on.
        // A proxy that takes the connection and says nothing would keep the
        // session of the datagram waiting for ever, and the client of the
        // network would wait with it.
        guard socks5Greeting(fd: control, endpoint: endpoint) else {
            Darwin.close(control)
            return (nil, .handshake)
        }

        let request = Data([0x05, 0x03, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
        guard LocalProxySocket.sendAll(control, request) else {
            Darwin.close(control)
            return (nil, .handshake)
        }

        guard let relay = socks5Reply(fd: control), relay.port != 0 else {
            Darwin.close(control)
            return (nil, .noRelay)
        }
        // The greeting is done, and the control connection lives as long as
        // the association does. It is idle most of the time, so the timeout
        // goes off now.
        LocalProxySocket.clearTimeout(control)
        // many proxies answer with the address that means "the place you
        // reached me at", and the relay is there
        let host = (relay.host == "0.0.0.0" || relay.host == "::" || relay.host.isEmpty)
            ? endpoint.host
            : relay.host

        // the socket of the datagrams
        let relayFamily: Int32 = IPv6Address(host) != nil ? AF_INET6 : AF_INET
        guard let socket = LocalProxySocket.bindUDP(family: relayFamily) else {
            Darwin.close(control)
            return (nil, .noSocket)
        }

        return (UDPAssociation(socket: socket, control: control, host: host, port: relay.port), nil)
    }

    // The header of a socks5 datagram: RSV RSV FRAG ATYP ADDR PORT DATA
    //
    // The address of the real destination is in it, and the header is what
    // says which destination a datagram is for.
    static func udpHeader(host: String, port: Int) -> Data {
        var header = Data([0x00, 0x00, 0x00])
        if let ipv4 = IPv4Address(host) {
            header.append(0x01)
            header.append(contentsOf: ipv4.rawValue)
        } else if let ipv6 = IPv6Address(host) {
            header.append(0x04)
            header.append(contentsOf: ipv6.rawValue)
        } else {
            let name = Array(host.utf8)
            header.append(0x03)
            header.append(UInt8(name.count))
            header.append(contentsOf: name)
        }
        header.append(UInt8((port >> 8) & 0xFF))
        header.append(UInt8(port & 0xFF))
        return header
    }

    // A datagram of a socks5 proxy without its header.
    //
    // The answer of the proxy carries the address the datagram came from, and
    // the part that is behind the header is the datagram itself.
    static func stripUDPHeader(_ datagram: Data) -> Data? {
        guard datagram.count >= 4 else { return nil }
        switch datagram[3] {
        case 0x01:
            guard datagram.count >= 10 else { return nil }
            return datagram.subdata(in: 10..<datagram.count)
        case 0x04:
            guard datagram.count >= 22 else { return nil }
            return datagram.subdata(in: 22..<datagram.count)
        case 0x03:
            guard datagram.count >= 5 else { return nil }
            let offset = 5 + Int(datagram[4]) + 2
            guard datagram.count >= offset else { return nil }
            return datagram.subdata(in: offset..<datagram.count)
        default:
            return nil
        }
    }

    private static func socks4(fd: Int32, endpoint: ProxyEndpoint, target: FlowTarget) -> Bool {
        var request = Data([0x04, 0x01])
        request.append(UInt8((target.port >> 8) & 0xFF))
        request.append(UInt8(target.port & 0xFF))
        let isAddress = IPv4Address(target.proxyHost) != nil
        if let ipv4 = IPv4Address(target.proxyHost) {
            request.append(contentsOf: ipv4.rawValue)
        } else {
            request.append(contentsOf: [0, 0, 0, 1])
        }
        let socksUser = endpoint.auth?.method == ProfileSchema.ProxyAuth.Method.none ? nil : endpoint.username
        let user = Array((socksUser ?? "").utf8)
        guard user.count <= 255 else { return false }
        request.append(contentsOf: user)
        request.append(0)
        if !isAddress {
            let name = Array(target.proxyHost.utf8)
            guard name.count <= 255 else { return false }
            request.append(contentsOf: name)
            request.append(0)
        }
        guard LocalProxySocket.sendAll(fd, request) else { return false }
        guard let answer = LocalProxySocket.recvExact(fd, 8), answer.count == 8 else { return false }
        return answer[1] == 90
    }

    private static func httpConnect(fd: Int32, endpoint: ProxyEndpoint, target: FlowTarget) -> Bool {
        let exchange = httpAuthExchange(endpoint: endpoint, target: target)
        return httpConnectLoop(exchange: exchange, target: target,
                               send: { LocalProxySocket.sendAll(fd, $0) },
                               readHead: { LocalProxySocket.recvUntil(fd, Data("\r\n\r\n".utf8)) })
    }
}
