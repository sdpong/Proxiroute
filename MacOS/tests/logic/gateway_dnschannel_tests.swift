import Foundation
import Darwin

// The dns of this app, for the terminals of the network.
//
// A terminal of the network asks a resolver for a name. The answer it gets
// decides where its traffic goes, and the answer of the resolver of the
// network is an answer that was made for someone else: a name that the
// network blocks comes back with an address of no use anywhere, and the
// traffic of the terminal goes nowhere.
//
// So the query of a terminal is asked of the resolvers of the policy, and they
// are reached through the proxy. These tests send a real datagram through a
// real socket to a proxy that answers like a resolver, and they check that:
//
//   - the query goes to the proxy and not to the resolver of the network
//   - the answer comes back to the terminal as it is
//   - a name that is on the exclusion list is not asked of the proxy
//   - a question that is asked of several resolvers gets one answer, not four
//   - the name ends up in the rules afterwards

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("gateway dns channel tests:")

// ---------------------------------------------------------------- the dns

func header(id: UInt16, flags: UInt16, qd: UInt16, an: UInt16) -> [UInt8] {
    return [
        UInt8(id >> 8), UInt8(id & 0xFF),
        UInt8(flags >> 8), UInt8(flags & 0xFF),
        UInt8(qd >> 8), UInt8(qd & 0xFF),
        UInt8(an >> 8), UInt8(an & 0xFF),
        0, 0, 0, 0
    ]
}

func wireName(_ name: String) -> [UInt8] {
    var out: [UInt8] = []
    for label in name.split(separator: ".") {
        out.append(UInt8(label.count))
        out.append(contentsOf: Array(label.utf8))
    }
    out.append(0)
    return out
}

func query(_ name: String) -> Data {
    var bytes = header(id: 0x1234, flags: 0x0100, qd: 1, an: 0)
    bytes += wireName(name)
    bytes += [0x00, 0x01, 0x00, 0x01]
    return Data(bytes)
}

func answer(_ name: String, _ ipv4: String) -> Data {
    var bytes = header(id: 0x1234, flags: 0x8180, qd: 1, an: 1)
    bytes += wireName(name)
    bytes += [0x00, 0x01, 0x00, 0x01]
    bytes += [0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C, 0x00, 0x04]
    bytes += ipv4.split(separator: ".").compactMap { UInt8($0) }
    return Data(bytes)
}

// ---------------------------------------------------------------- the proxy

// A proxy that answers a query for a name with an answer.
//
// The control connection says the greeting and the association, and the relay
// answers the datagram that comes in with the answer of a resolver. The
// datagrams it is asked are counted: the count says whether the question went
// through the proxy or not.
final class ResolverProxy {

    let controlPort: Int
    private let controlFD: Int32

    // the answer the relay gives
    let reply: Data

    // The destinations that get an answer.
    //
    // A resolver that is not in this list is asked and stays quiet: that is
    // what a resolver of the network does with a name it does not know.
    var answering: Set<String> = []

    // how long the relay takes to answer
    var answerDelay: TimeInterval = 0.05

    // Whether the relay loses the questions that come at the same time.
    //
    // This is what a proxy of mihomo does: several questions that go out on
    // one socket at the same time are questions it does not answer, and the
    // name that was asked has no answer at all. The questions that go out one
    // after the other are answered.
    var breaksOnOverlap = false

    // how many datagrams came in through the relay
    private let countLock = NSLock()
    private var count = 0

    // the destinations the datagrams were for, so that the test can say which
    // resolver was asked
    private var destinations: [String] = []

    // The state of one association of udp.
    //
    // The state is of the association and not of the proxy: the questions
    // that come at the same time on one socket are the ones a proxy of
    // mihomo loses, and every association has a socket of its own.
    private final class Association {
        let socket: Int32
        var broken = false
        var lastArrival: Date?
        init(socket: Int32) { self.socket = socket }
    }

    init(reply: Data) {
        self.reply = reply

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
        _ = withUnsafeMutablePointer(to: &named) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                _ = getsockname(control, generic, &length)
            }
        }
        let controlPort = Int(UInt16(bigEndian: named.sin_port))

        controlFD = control
        self.controlPort = controlPort
    }

    func start() {
        let control = Thread { [weak self] in self?.serveControl() }
        control.start()
    }

    // how many datagrams came in
    var served: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return count
    }

    // the destinations the datagrams were for
    var asked: [String] {
        countLock.lock()
        defer { countLock.unlock() }
        return destinations
    }

    // The control connection of an association.
    //
    // Every connection is served by a thread of its own, and every one of
    // them gets a socket of its own for the datagrams, the way a socks5 proxy
    // does it: the address the proxy says in the answer of the request is the
    // address of that socket, and the questions of one association do not go
    // through the socket of another one.
    //
    // This proxy had one socket for all of them and served one connection at
    // a time. The app asks every resolver at the same time and every one of
    // them on an association of its own: the second association waited for
    // the first one to be closed, and the question of the terminal waited
    // with it. The wait was for ever, because nothing was going to close it.
    private func serveControl() {
        while true {
            let client = accept(controlFD, nil, nil)
            if client < 0 { continue }
            let worker = Thread { [weak self] in self?.serveAssociation(client) }
            worker.start()
        }
    }

    // One association of udp: the control connection and the socket that
    // carries its datagrams.
    private func serveAssociation(_ client: Int32) {
        var greeting = [UInt8](repeating: 0, count: 3)
        _ = read(client, &greeting, greeting.count)
        var answerBytes: [UInt8] = [0x05, 0x00]
        _ = write(client, answerBytes, answerBytes.count)
        var request = [UInt8](repeating: 0, count: 10)
        _ = read(client, &request, request.count)

        // The socket of this association, and the address of it that goes
        // back to the one that asked for it.
        var yes: Int32 = 1
        let relay = socket(AF_INET, SOCK_DGRAM, 0)
        setsockopt(relay, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = 0
        local.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        withUnsafePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                _ = bind(relay, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var named = sockaddr_in()
        var namedLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &named) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                _ = getsockname(relay, generic, &namedLength)
            }
        }
        let port = Int(UInt16(bigEndian: named.sin_port))
        var replyBytes: [UInt8] = [0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1,
                                   UInt8((port >> 8) & 0xFF), UInt8(port & 0xFF)]
        _ = write(client, replyBytes, replyBytes.count)

        // The datagrams of this association.
        let association = Association(socket: relay)
        var buffer = [UInt8](repeating: 0, count: 65535)
        while true {
            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { pointer -> Int in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    recvfrom(relay, &buffer, buffer.count, 0, generic, &length)
                }
            }
            guard n > 0 else { continue }

            let bytes = Array(buffer[0..<n])
            guard let head = ResolverProxy.headerLength(bytes) else { continue }
            let destination = ResolverProxy.destination(bytes)
            countLock.lock()
            count += 1
            destinations.append(destination)
            countLock.unlock()

            // Two questions that come at the same time on this socket are the
            // two questions this proxy loses. The questions that come at the
            // same time on another socket are none of its business.
            let now = Date()
            if breaksOnOverlap, let last = association.lastArrival,
               now.timeIntervalSince(last) < 0.005 {
                association.broken = true
            }
            association.lastArrival = now
            if association.broken { continue }

            var out = Data(bytes[0..<head])
            out.append(reply)
            let payload = out
            let isAnswered = answering.isEmpty || answering.contains(destination)
            let delay = answerDelay
            let fd = relay
            var source = from
            let sourceLength = length
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
                // the questions that came together are lost: the answer is not
                // given any more
                guard let self, !association.broken else { return }
                guard isAnswered else { return }
                payload.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    withUnsafePointer(to: &source) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                            _ = sendto(fd, base, raw.count, 0, generic, sourceLength)
                        }
                    }
                }
            }
        }
    }

    // how long the header of socks5 in front of the datagram is
    static func headerLength(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 5 else { return nil }
        switch bytes[3] {
        case 0x01:
            return bytes.count >= 10 ? 10 : nil
        case 0x04:
            return bytes.count >= 22 ? 22 : nil
        case 0x03:
            let name = Int(bytes[4])
            let total = 5 + name + 2
            return bytes.count >= total ? total : nil
        default:
            return nil
        }
    }

    // the destination the header says
    static func destination(_ bytes: [UInt8]) -> String {
        guard bytes.count >= 5 else { return "" }
        switch bytes[3] {
        case 0x01:
            guard bytes.count >= 10 else { return "" }
            return "\(bytes[4]).\(bytes[5]).\(bytes[6]).\(bytes[7])"
        case 0x03:
            let name = Int(bytes[4])
            guard bytes.count >= 5 + name else { return "" }
            return String(bytes: bytes[5..<(5 + name)], encoding: .utf8) ?? ""
        default:
            return ""
        }
    }
}

// ---------------------------------------------------------------- the decision

print("the channel answers a name:")

let relayProxy = ResolverProxy(reply: answer("www.google.com", "142.250.185.78"))
relayProxy.start()

let socks = ProxyEndpoint(id: "200", name: "Resolver socks5", type: "socks5",
                          host: "127.0.0.1", port: relayProxy.controlPort,
                          username: nil, password: nil)
let httpOnly = ProxyEndpoint(id: "201", name: "Http", type: "http",
                             host: "127.0.0.1", port: 8080,
                             username: nil, password: nil)

// the remote mode: the names are resolved from somewhere else
var remote = DNSPolicySettings()
remote.mode = .remote
remote.remoteResolvers = ["1.1.1.1"]

GatewayDNSChannel.apply(policy: remote, proxies: [socks])
check(GatewayDNSChannel.answers(name: "www.google.com"),
      "a name is answered by the channel in the remote mode")

// an excluded name is answered by the resolver of the network
var excluded = remote
excluded.excludedDomains = ["*.local"]
GatewayDNSChannel.apply(policy: excluded, proxies: [socks])
check(!GatewayDNSChannel.answers(name: "printer.local"),
      "a name on the exclusion list is not answered by the channel")
check(GatewayDNSChannel.answers(name: "www.google.com"),
      "a name that is not on the exclusion list is answered by the channel")

// the other modes say that a resolver of this machine answers
for mode in [DNSPolicySettings.Mode.system, .local] {
    var other = remote
    other.mode = mode
    GatewayDNSChannel.apply(policy: other, proxies: [socks])
    check(!GatewayDNSChannel.answers(name: "www.google.com"),
          "a name is not answered by the channel in the \(mode.rawValue) mode")
}

// there has to be a server that can carry the question
GatewayDNSChannel.apply(policy: remote, proxies: [httpOnly])
check(!GatewayDNSChannel.answers(name: "www.google.com"),
      "the channel does not answer when there is no server that can carry a datagram")

// the resolvers of the policy
let one = GatewayDNSChannel.resolvers(of: remote)
check(one.count == 1 && one[0].host == "1.1.1.1" && one[0].port == 53,
      "the resolver of the policy is asked on port 53")

var withPort = remote
withPort.remoteResolvers = ["9.9.9.9:5353"]
let ported = GatewayDNSChannel.resolvers(of: withPort)
check(ported.count == 1 && ported[0].host == "9.9.9.9" && ported[0].port == 5353,
      "a resolver with a port of its own keeps it")

var withIPv6 = remote
withIPv6.remoteResolvers = ["2001:db8::1"]
let six = GatewayDNSChannel.resolvers(of: withIPv6)
check(six.count == 1 && six[0].host == "2001:db8::1" && six[0].port == 53,
      "a resolver that is an ipv6 address keeps its colons")

var emptied = remote
emptied.remoteResolvers = []
let fallback = GatewayDNSChannel.resolvers(of: emptied)
check(fallback.count == DNSPolicySettings.defaultRemoteResolvers.count,
      "a list of no resolvers falls back to the ones of the app")

// the servers that are on this machine are asked first
let remoteProxy = ProxyEndpoint(id: "202", name: "Far socks5", type: "socks5",
                                host: "203.0.113.9", port: 1080,
                                username: nil, password: nil)
let ordered = GatewayDNSChannel.order([remoteProxy, socks])
check(ordered.first?.host == "127.0.0.1",
      "the server that is on this machine is asked first")

// the names on the exclusion list
check(DNSPolicySettings.matches(pattern: "*.example.com", name: "www.example.com"),
      "a pattern with a star matches the names below it")
check(!DNSPolicySettings.matches(pattern: "*.example.com", name: "example.com"),
      "a pattern with a star does not match the name itself")
check(DNSPolicySettings.matches(pattern: "*", name: "anything.at.all"),
      "a star matches every name")

// ---------------------------------------------------------------- the plane

print("a query of a terminal goes to the proxy and not to the network:")

var policy = remote
policy.remoteResolvers = ["1.1.1.1", "8.8.8.8"]
policy.excludedDomains = ["*.local"]
GatewayDNSChannel.apply(policy: policy, proxies: [socks])

let plane = GatewayDataPlane()
// the kernel says the query was going to 8.8.8.8:53. nothing is there, and
// the answer of the terminal can only come from the proxy
plane.lookupHandler = { clientAddress, clientPort, destinationAddress, destinationPort, transport in
    var response = GatewayProtocol.Response.success()
    // a place that is not there: the way out to the network is a way out that
    // stays quiet, so an answer that comes back can only come from the proxy
    response.originalAddress = "203.0.113.7"
    response.originalPort = 53
    return response
}
plane.update(rules: [], proxies: [socks], chains: [:])
plane.logHandler = { message, level in
    print("    [\(level)] \(message)")
}

guard case .success = plane.start(port: 0, address: "127.0.0.1") else {
    print("  FAIL the plane could not be started")
    exit(1)
}
let planePort = plane.datagramPort
check(planePort > 0, "the plane was given a port for the datagrams")

// a client of the network asks for a name
func ask(_ name: String, wait: TimeInterval) -> (Data?, Int32) {
    let client = socket(AF_INET, SOCK_DGRAM, 0)
    guard client >= 0 else { return (nil, -1) }
    var clientLocal = sockaddr_in()
    clientLocal.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    clientLocal.sin_family = sa_family_t(AF_INET)
    clientLocal.sin_port = 0
    clientLocal.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    _ = withUnsafePointer(to: &clientLocal) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            _ = bind(client, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    var timeout = timeval(tv_sec: Int(wait), tv_usec: 0)
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

    let asked = query(name)
    var to = sockaddr_in()
    to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    to.sin_family = sa_family_t(AF_INET)
    to.sin_port = in_port_t(UInt16(planePort)).bigEndian
    to.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    asked.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        withUnsafePointer(to: &to) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                _ = sendto(client, base, raw.count, 0, generic,
                           socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    var buffer = [UInt8](repeating: 0, count: 4096)
    var from = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let received = withUnsafeMutablePointer(to: &from) { pointer -> Int in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            recvfrom(client, &buffer, buffer.count, 0, generic, &length)
        }
    }
    guard received > 0 else { return (nil, client) }
    return (Data(buffer[0..<received]), client)
}

// The road that speaks tls is pointed at an address where nobody listens.
//
// The question of the terminal below is about the way out through the tunnel
// and the resolver of the policy behind it. On a machine where the road of
// the network answers, the question is answered over tls before it reaches
// the tunnel, and the tunnel is not tested at all. The test was written when
// the resolver of the network was the only road, and it has said nothing
// about the tunnel since.
GatewayDNSChannel.tlsEndpointsForTest = [DNSOverTLS.Endpoint(address: "127.0.0.1",
                                                               name: "127.0.0.1",
                                                               port: 1)]
// The words of the channel are worth hearing while the test runs: when the
// question does not come back, the reason is in them.
GatewayDNSChannel.logHandler = { message, level in
    print("    [\(level)] \(message)")
}

let before = relayProxy.served
let (answerBytes, client) = ask("www.google.com", wait: 10)
check(answerBytes != nil, "the answer of the proxy comes back to the terminal")
// The resolvers of the policy are asked at the same time, every one of them
// on an association of its own, and the answer that comes first is the
// answer.
//
// The test was written when they were asked one after the other: the number
// of the questions that went out was one, and the first resolver of the
// policy was asked first. They are asked at the same time now, and the
// question goes out to every one of them.
//
// The list of the resolvers is put in order before it is said: the questions
// go out at the same time, and the order in which they arrive is the order of
// the threads, and it is not the same in every run. The book of the tests
// marks what a test said, and a mark that moves in every run says that
// something changed when nothing changed.
check(relayProxy.served == before + policy.remoteResolvers.count,
      "every resolver of the policy is asked (it went \(relayProxy.served - before) times, to \(relayProxy.asked.sorted()))")
check(Set(relayProxy.asked) == Set(policy.remoteResolvers),
      "the resolvers of the policy are the ones that are asked")

// one question, one answer: the answer of the second resolver is not given to
// the terminal as well
if client >= 0 {
    defer { Darwin.close(client) }
    var extra = [UInt8](repeating: 0, count: 4096)
    var timeout = timeval(tv_sec: 2, tv_usec: 0)
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var extraFrom = sockaddr_in()
    var extraLength = socklen_t(MemoryLayout<sockaddr_in>.size)
    let extraCount = withUnsafeMutablePointer(to: &extraFrom) { pointer -> Int in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            recvfrom(client, &extra, extra.count, 0, generic, &extraLength)
        }
    }
    check(extraCount <= 0, "a question that was asked of one resolver gets one answer")
}

// ---------------------------------------------------------------- one at a time

print("the resolvers are asked at the same time:")

// a proxy that answers only the second resolver: the first one is asked and
// stays quiet, and the answer of the second one is the answer
//
// The name is one of its own: the answer of the question before it is kept
// for a while, and a question that is in the cache does not go to the proxy
// at all.
let quietProxy = ResolverProxy(reply: answer("www.quiet.example.com", "142.250.185.78"))
quietProxy.answering = ["8.8.8.8"]
quietProxy.start()
let quietSocks = ProxyEndpoint(id: "203", name: "Quiet socks5", type: "socks5",
                               host: "127.0.0.1", port: quietProxy.controlPort,
                               username: nil, password: nil)
GatewayDNSChannel.apply(policy: policy, proxies: [quietSocks])
plane.update(rules: [], proxies: [quietSocks], chains: [:])

let (quietAnswer, quietClient) = ask("www.quiet.example.com", wait: 6)
if quietClient >= 0 { Darwin.close(quietClient) }
check(quietAnswer != nil,
      "the answer of the second resolver comes back to the terminal")
// The order the two questions went out in is not the order of the list: they
// go out at the same time, each one on an association of its own.
check(Set(quietProxy.asked) == Set(policy.remoteResolvers),
      "both resolvers of the policy are asked, the quiet one among them")

// A proxy that loses the questions that come at the same time on one socket,
// the way the proxy of mihomo loses them.
//
// The two questions go out at the same time, and they go out on two sockets,
// one for every resolver. The proxy loses the questions that come together on
// one socket, and these do not come together on one socket: the answer comes
// back all the same.
let lossyProxy = ResolverProxy(reply: answer("www.lossy.example.com", "142.250.185.78"))
lossyProxy.breaksOnOverlap = true
lossyProxy.start()
let lossySocks = ProxyEndpoint(id: "204", name: "Lossy socks5", type: "socks5",
                               host: "127.0.0.1", port: lossyProxy.controlPort,
                               username: nil, password: nil)
GatewayDNSChannel.apply(policy: policy, proxies: [lossySocks])
plane.update(rules: [], proxies: [lossySocks], chains: [:])

let (lossyAnswer, lossyClient) = ask("www.lossy.example.com", wait: 6)
if lossyClient >= 0 { Darwin.close(lossyClient) }
check(lossyAnswer != nil,
      "the answer comes back even from a proxy that loses the questions that come together")
check(lossyProxy.served == policy.remoteResolvers.count,
      "every resolver is asked on an association of its own")

GatewayDNSChannel.apply(policy: policy, proxies: [socks])
plane.update(rules: [], proxies: [socks], chains: [:])

// the name is learned from the answer, and the rules match it afterwards
check(GatewayDNS.names(for: "142.250.185.78").contains("www.google.com"),
      "the gateway learned the name of the place from the answer")

let byHost = EngineRule(action: "200", hosts: ["*.google.com"], ports: [])
let withName = GatewayDataPlane.plan(rules: [byHost], proxies: [socks], chains: [:],
                                     originalAddress: "142.250.185.78", originalPort: 443,
                                     names: GatewayDNS.names(for: "142.250.185.78"))
check(withName.upstream == .proxy(socks), "the rule matches the traffic that has the name")

// a name on the exclusion list is not asked of the proxy
let excludedBefore = relayProxy.served
let (excludedAnswer, excludedClient) = ask("printer.local", wait: 3)
if excludedClient >= 0 { Darwin.close(excludedClient) }
check(relayProxy.served == excludedBefore,
      "a name on the exclusion list is not asked of the resolvers of the policy")

plane.stop()
print("gateway dns channel tests: ALL PASS")
