import Foundation
import Darwin

// WP14: the ipv6 and udp side of the gateway mode.
//
// The gateway mode is written for the ipv4 clients of a network: the rules of
// the packet filter, the lookup of the original destination, the dns answers
// and the flows of the datagrams all name one address at a time. This test
// pins down what is there for the ipv6 clients and for the datagrams:
//
//   - the rules of the filter of the ipv6 family, and the fail-closed block
//     when the app does not wait on an ipv6 address;
//   - the ipv6 network of an interface;
//   - the dns answers of both families;
//   - the resolvers of the dns policy that are ipv6 addresses;
//   - the keys and the endpoints of the flows of datagrams;
//   - the ends of an ipv6 connection, as the kernel says them.
//
// Compiled as main.swift by run.sh.

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

func check(_ ok: Bool, _ name: String) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

setvbuf(stdout, nil, _IONBF, 0)

let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
let helperDir = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
func source(_ name: String, in directory: String) -> String {
    return (try? String(contentsOfFile: directory + "/" + name, encoding: .utf8)) ?? ""
}

// ---------------------------------------------------------------------------
// The ipv6 network and addresses.
// ---------------------------------------------------------------------------

print("the ipv6 network of the helper:")

check(GatewayNetwork.isIPv4Address("192.168.1.10"), "an ipv4 address is known as ipv4")
check(GatewayNetwork.isIPv6Address("2001:db8::1"), "an ipv6 address is known as ipv6")
check(!GatewayNetwork.isIPv6Address("192.168.1.10"), "an ipv4 address is not an ipv6 address")
check(GatewayNetwork.isAddress("2001:db8::1") && GatewayNetwork.isAddress("192.168.1.10"),
      "both families are addresses")
check(!GatewayNetwork.isAddress("not an address"), "a sentence is not an address")

check(GatewayNetwork.subnetV6(address: "2001:db8:1:2::5", mask: "ffff:ffff:ffff:ffff::")
      == "2001:db8:1:2::/64", "the network of an ipv6 address and a mask is the network")
check(GatewayNetwork.subnetV6(address: "2001:db8:1:2::5", prefix: 64) == "2001:db8:1:2::/64",
      "the network of an ipv6 address and a prefix is the network")
check(GatewayNetwork.subnetV6(address: "2001:db8::1", prefix: 128) == "2001:db8::1/128",
      "one ipv6 address is a network of all its bits")
check(GatewayNetwork.subnetV6(address: "not-an-address", prefix: 64) == nil,
      "something that is not an ipv6 address is not a network")
check(GatewayNetwork.subnetV6(address: "2001:db8::1", prefix: 129) == nil,
      "a prefix longer than the address is not a network")
check(GatewayNetwork.prefixLengthV6(GatewayNetwork.ipv6Bytes("ffff:ffff:ffff:ffff::") ?? []) == 64,
      "the prefix of a mask is the number of its leading bits")
check(GatewayNetwork.ipv6Text(GatewayNetwork.ipv6Bytes("2001:db8::1") ?? []) == "2001:db8::1",
      "the text of an ipv6 address comes back the way it went in")

// ---------------------------------------------------------------------------
// The policy of the clients.
// ---------------------------------------------------------------------------

print("the policy of the ipv6 clients:")

let ipv6Policy = GatewayAccessControl(enabled: true, defaultPolicy: .deny,
                                      trustedClients: [AccessClientRule(cidr: "2001:db8:1::/64")])
check(ipv6Policy.validationErrors().isEmpty, "an ipv6 network is a valid gateway policy")
check(!GatewayAccessControl(trustedClients: [AccessClientRule(cidr: "not-an-address")])
        .validationErrors().isEmpty, "an invalid network is still refused")
check(ipv6Policy.decision(forIP: "2001:db8:1::20") == .allow,
      "an ipv6 client in the trusted network is allowed")
check(ipv6Policy.decision(forIP: "2001:db8:2::20") == .deny,
      "an ipv6 client outside the trusted network is denied")
check(GatewayClientAdmission.decision(clientAddress: "2001:db8:1::20",
                                      ownAddresses: ["192.168.1.134"],
                                      policy: ipv6Policy) == .allow,
      "the second line of admission allows the ipv6 client")
check(GatewayClientLimit.limit(for: "2001:db8:1::20",
                               in: [GatewayClientLimit(client: "2001:db8:1::/64", maxConnections: 4)])?.maxConnections == 4,
      "the limit of an ipv6 client is read from its network")

// ---------------------------------------------------------------------------
// The rules of the filter, for both families.
// ---------------------------------------------------------------------------

print("the rules of the filter of the ipv6 family:")

let subnet = "192.168.1.0/24"
let ownAddress = "192.168.1.134"
let ownAddressV6 = "2001:db8:1::10"
let subnetV6 = "2001:db8:1::/64"
let policy = GatewayAccessControl(enabled: true, defaultPolicy: .deny,
                                  trustedClients: [AccessClientRule(cidr: "192.168.1.0/24"),
                                                   AccessClientRule(cidr: "2001:db8:1::/64")],
                                  deniedClients: [AccessClientRule(cidr: "192.168.1.50"),
                                                  AccessClientRule(cidr: "2001:db8:1::50")],
                                  rejectAction: .reject)
let dual = GatewayFilter.Rules(interface: "en0",
                               address: ownAddress,
                               subnet: subnet,
                               redirectPort: 18081,
                               ownAddresses: [ownAddress, ownAddressV6],
                               proxyAddresses: ["203.0.113.10", "2001:db8:ffff::5"],
                               addressV6: ownAddressV6,
                               subnetV6: subnetV6,
                               accessPolicy: policy)
let dualText = dual.text
let dualLines = dualText.components(separatedBy: .newlines).filter { !$0.isEmpty }

check(dualLines.contains("no rdr on en0 inet6 from \(ownAddressV6) to any"),
      "the ipv6 traffic of this machine is not redirected")
check(dualLines.contains("no nat on en0 inet6 from \(ownAddressV6) to any"),
      "the ipv6 traffic of this machine is not translated")
check(dualLines.contains("no rdr on en0 inet6 from 2001:db8:1::50/128 to any"),
      "the denied ipv6 client is kept out of the redirect")
check(dualLines.contains("no nat on en0 inet6 from 2001:db8:1::50/128 to any"),
      "the denied ipv6 client is kept out of the translation")
check(!dualLines.contains("rdr pass on en0 inet6 proto tcp from \(subnet) to"),
      "an ipv4 network is not in an ipv6 redirect")
check(dualLines.contains("rdr pass on en0 inet6 proto udp from \(subnetV6) to \(ownAddressV6) port 53 -> \(ownAddressV6) port 18081"),
      "the dns of the ipv6 clients is redirected to the app")
check(dualLines.contains("rdr pass on en0 inet6 proto tcp from \(subnetV6) to \(ownAddressV6) port 53 -> \(ownAddressV6) port 18081"),
      "the dns of the ipv6 clients over tcp is redirected to the app")
check(dualLines.contains("rdr pass on en0 inet6 proto tcp from \(subnetV6) to \(ownAddressV6) port 443 -> \(ownAddressV6) port 18081"),
      "the web traffic of the ipv6 clients is taken in")
check(dualLines.contains("rdr pass on en0 inet6 proto udp from \(subnetV6) to \(ownAddressV6) port 443 -> \(ownAddressV6) port 18081"),
      "the datagrams of the web of the ipv6 clients are taken in")
check(dualLines.contains("rdr pass on en0 inet6 proto udp from \(subnetV6) to ! \(subnetV6) port 443 -> \(ownAddressV6) port 18081"),
      "the datagrams of the web of the ipv6 clients that use another resolver are taken in")
check(dualLines.contains("rdr pass on en0 inet6 proto tcp from \(subnetV6) to ! \(subnetV6) port 443 -> \(ownAddressV6) port 18081"),
      "the connections of the web of the ipv6 clients that use another resolver are taken in")
check(dualLines.contains("no rdr on en0 inet6 to \(ownAddressV6)"),
      "the traffic of the ipv6 clients meant for this machine is not redirected")
check(dualLines.contains("no rdr on en0 inet6 from \(subnetV6) to 2001:db8:ffff::5"),
      "the ipv6 traffic to an ipv6 proxy does not go through the proxy")
check(dualLines.contains("nat on en0 inet6 from \(subnetV6) to any -> (en0)"),
      "the ipv6 traffic of the clients goes out with the address of this machine")
check(dualLines.contains("block return in quick on en0 inet6 from 2001:db8:1::50/128 to any"),
      "the denied ipv6 client is refused by the filtering part")
check(dualLines.contains("rdr pass on en0 proto tcp from \(subnet) to \(ownAddress) port 443 -> \(ownAddress) port 18081"),
      "the ipv4 rules are still there beside the ipv6 ones")
check(!dualLines.contains("rdr pass on en0 inet6 proto tcp from \(subnet)"), "an ipv4 network is not in an ipv6 rule")
check(!dualLines.contains("rdr pass on en0 proto tcp from \(subnetV6)"), "an ipv6 network is not in an ipv4 rule")

// The translation rules of both families have to come before the filtering
// rules: the filter refuses a file where a translation rule comes after a
// filtering rule.
let firstBlock = dualLines.firstIndex { $0.hasPrefix("block ") } ?? Int.max
let lastTranslation = dualLines.lastIndex { line in
    line.hasPrefix("rdr ") || line.hasPrefix("nat ") || line.hasPrefix("no rdr ")
        || line.hasPrefix("no nat ")
} ?? Int.min
check(firstBlock != Int.max && lastTranslation != Int.min && lastTranslation < firstBlock,
      "every translation rule of both families comes before the filtering rules")

// The rules are seen in place for both families when both redirects are there.
check(GatewayFilter.rulesInPlace(text: dualText, address: ownAddress, port: 18081,
                                 addressV6: ownAddressV6),
      "the rules of both families are seen in place")
check(!GatewayFilter.rulesInPlace(text: dualText, address: ownAddress, port: 18081,
                                  addressV6: "2001:db8:1::11"),
      "the rules are not seen in place for another ipv6 address")

// With the default deny and no trusted ipv6 network, the whole ipv6 subnet is
// kept out of the translation.
let denyAllV6 = GatewayAccessControl(enabled: true, defaultPolicy: .deny,
                                     trustedClients: [AccessClientRule(cidr: "192.168.1.0/24")])
let denyAllV6Text = GatewayFilter.Rules(interface: "en0", address: ownAddress, subnet: subnet,
                                        redirectPort: 18081, ownAddresses: [ownAddress],
                                        proxyAddresses: [], addressV6: ownAddressV6,
                                        subnetV6: subnetV6, accessPolicy: denyAllV6).text
check(denyAllV6Text.contains("no rdr on en0 inet6 from \(subnetV6) to any"),
      "with no trusted ipv6 client the whole ipv6 subnet is kept out of the redirect")
check(denyAllV6Text.contains("no nat on en0 inet6 from \(subnetV6) to any"),
      "with no trusted ipv6 client the whole ipv6 subnet is kept out of the translation")

// Fail-closed: the card has an ipv6 network, but the app does not wait on an
// ipv6 address. No translation rule is written for ipv6 and the ipv6 traffic
// of the clients is dropped rather than let straight out.
let noListenerV6 = GatewayFilter.Rules(interface: "en0", address: ownAddress, subnet: subnet,
                                       redirectPort: 18081, ownAddresses: [ownAddress],
                                       proxyAddresses: [], addressV6: nil,
                                       subnetV6: subnetV6, accessPolicy: policy)
let noListenerText = noListenerV6.text
check(!noListenerText.contains("rdr pass on en0 inet6"), "no ipv6 traffic is redirected when nobody waits on ipv6")
check(noListenerText.contains("block drop in quick on en0 inet6 from \(subnetV6) to any"),
      "the ipv6 traffic of the clients is dropped when nobody waits on ipv6")
check(noListenerText.contains("block return in quick on en0 inet6 from 2001:db8:1::50/128 to any"),
      "the denied ipv6 client is still refused in the same policy")

// A card without an ipv6 network writes no ipv6 rule at all: the ipv4 rules
// are the rules of the old shape.
let v4Only = GatewayFilter.Rules(interface: "en0", address: ownAddress, subnet: subnet,
                                 redirectPort: 18081, ownAddresses: [ownAddress],
                                 proxyAddresses: ["203.0.113.10"])
check(!v4Only.text.contains("inet6"), "a card without ipv6 has no ipv6 rule")
check(!GatewayFilter.rulesInPlace(text: v4Only.text, address: ownAddress, port: 18081,
                                  addressV6: ownAddressV6),
      "the ipv4 redirect alone is not enough when ipv6 is expected")

// ---------------------------------------------------------------------------
// The dns answers of both families.
// ---------------------------------------------------------------------------

print("the dns answers of both families:")

func dnsHeader(id: UInt16, flags: UInt16, qd: UInt16, an: UInt16) -> [UInt8] {
    return [
        UInt8(id >> 8), UInt8(id & 0xFF),
        UInt8(flags >> 8), UInt8(flags & 0xFF),
        UInt8(qd >> 8), UInt8(qd & 0xFF),
        UInt8(an >> 8), UInt8(an & 0xFF),
        0, 0, 0, 0
    ]
}

func dnsWireName(_ name: String) -> [UInt8] {
    var out: [UInt8] = []
    for label in name.split(separator: ".") {
        out.append(UInt8(label.count))
        out.append(contentsOf: Array(label.utf8))
    }
    out.append(0)
    return out
}

func dnsResponse(_ name: String, ipv4: String, ipv6: String?) -> Data {
    var bytes = dnsHeader(id: 0x2233, flags: 0x8180, qd: 1, an: ipv6 == nil ? 1 : 2)
    bytes += dnsWireName(name)
    bytes += [0x00, 0x01, 0x00, 0x01]
    bytes += [0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C, 0x00, 0x04]
    bytes += ipv4.split(separator: ".").compactMap { UInt8($0) }
    if let ipv6 {
        bytes += [0xC0, 0x0C, 0x00, 0x1C, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C, 0x00, 0x10]
        bytes += DNSParser.ipv6Bytes(of: ipv6) ?? []
    }
    return Data(bytes)
}

func canonicalSet(_ ips: [String]) -> Set<String> {
    return Set(ips.compactMap { DNSParser.canonicalAddress($0) })
}

let answerBoth = dnsResponse("example.com", ipv4: "203.0.113.7", ipv6: "2001:db8:2::7")
let rewrittenBoth = DNSParser.rewriteAddresses(answerBoth,
                                                toIPv4: "192.168.1.134",
                                                toIPv6: "2001:db8:1::10")
check(rewrittenBoth != nil, "an answer of both families is rewritten")
if let rewrittenBoth, let parsed = DNSParser.parse(rewrittenBoth) {
    check(canonicalSet(parsed.ips) == ["192.168.1.134", "2001:db8:1::10"],
          "the a records get the ipv4 address and the aaaa records the ipv6 address")
    check(parsed.domain == "example.com", "the rewritten answer still names the place")
} else {
    check("the rewritten answer with both families is parsed", false)
}

if let rewritten = DNSParser.rewriteAddresses(answerBoth, to: "192.168.1.134"),
   let parsed = DNSParser.parse(rewritten) {
    check(parsed.ips == ["192.168.1.134"], "the aaaa records are left out when no ipv6 address is given")
} else {
    check("the ipv4-only rewritten answer is parsed", false)
}

if let rewritten = DNSParser.rewriteAddresses(answerBoth, toIPv4: nil, toIPv6: "2001:db8:1::10"),
   let parsed = DNSParser.parse(rewritten) {
    check(canonicalSet(parsed.ips) == ["2001:db8:1::10"], "the a records are left out when no ipv4 address is given")
} else {
    check("the ipv6-only rewritten answer is parsed", false)
}

check(DNSParser.rewriteAddresses(answerBoth, toIPv4: "192.168.1.134", toIPv6: "not-an-address") == nil,
      "a broken ipv6 address is refused")
check(DNSParser.rewriteAddresses(answerBoth, to: "2001:db8:1::10") != nil,
      "the old door rewrites an ipv6 address as well")

// The name of an ipv6 address is found whichever way the address is written.
let recordedV6 = GatewayDNS.record(answer: dnsResponse("ipv6.example.com", ipv4: "203.0.113.8",
                                                       ipv6: "2001:db8:2::8"))
check(recordedV6?.domain == "ipv6.example.com", "the answer of an ipv6 name is remembered")
check(GatewayDNS.names(for: "2001:db8:2::8").contains("ipv6.example.com"),
      "the name of an ipv6 address is found in the short form")
check(GatewayDNS.names(for: "2001:db8:2:0:0:0:0:8").contains("ipv6.example.com"),
      "the name of an ipv6 address is found in the long form")

// The clients of both families are given the addresses of this machine.
GatewayDNS.giveAddressesToClients("192.168.1.134", "2001:db8:1::10")
if let rewritten = GatewayDNS.rewriteAnswer(answerBoth), let parsed = DNSParser.parse(rewritten) {
    check(canonicalSet(parsed.ips) == ["192.168.1.134", "2001:db8:1::10"],
          "the answer of a client is given the addresses of this machine")
} else {
    check("the answer of a client is rewritten", false)
}
GatewayDNS.giveAddressesToClients("192.168.1.134", nil)
if let rewritten = GatewayDNS.rewriteAnswer(answerBoth), let parsed = DNSParser.parse(rewritten) {
    check(parsed.ips == ["192.168.1.134"],
          "without an ipv6 listener the ipv6 clients fall back to the ipv4 address")
} else {
    check("the answer without an ipv6 listener is rewritten", false)
}
GatewayDNS.giveAddressToClients(nil)
check(GatewayDNS.rewriteAnswer(answerBoth) == nil, "no address given means no rewrite")

// ---------------------------------------------------------------------------
// The resolvers of the policy that are ipv6 addresses.
// ---------------------------------------------------------------------------

print("the dns resolvers and endpoints of the ipv6 family:")

var remotePolicy = DNSPolicySettings()
remotePolicy.mode = .remote
remotePolicy.remoteResolvers = ["[2001:db8::53]:5353", "2001:db8::54"]
let parsedResolvers = GatewayDNSChannel.resolvers(of: remotePolicy)
check(parsedResolvers.count == 2, "two ipv6 resolvers are read")
check(parsedResolvers.first?.host == "2001:db8::53" && parsedResolvers.first?.port == 5353,
      "an ipv6 resolver in brackets keeps its port")
check(parsedResolvers.last?.host == "2001:db8::54" && parsedResolvers.last?.port == 53,
      "an ipv6 resolver without a port is asked on port 53")
check(DNSOverTLS.addressPart(of: "[2001:db8::53]:853") == "2001:db8::53",
      "the address of a tls resolver in brackets is the address")
check(DNSOverTLS.addressPart(of: "2001:db8::53") == "2001:db8::53",
      "the colons of an ipv6 literal are not a port")
check(DNSOverTLS.addressPart(of: "1.1.1.1:853") == "1.1.1.1",
      "an ipv4 resolver with a port is still the address")

// ---------------------------------------------------------------------------
// The flows of datagrams and the ends of a connection.
// ---------------------------------------------------------------------------

print("the datagram flows and the ends of an ipv6 connection:")

var clientV6 = sockaddr_in6()
clientV6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
clientV6.sin6_family = sa_family_t(AF_INET6)
clientV6.sin6_port = in_port_t(5353).bigEndian
_ = "2001:db8::5".withCString { Darwin.inet_pton(AF_INET6, $0, &clientV6.sin6_addr) }
let storageV6 = GatewayDataPlane.storage(of: clientV6)
check(GatewayDataPlane.text(of: storageV6) == "2001:db8::5", "the text of an ipv6 client is the address")
check(GatewayDataPlane.port(of: storageV6) == 5353, "the port of an ipv6 client is the port")
check(GatewayDataPlane.family(of: storageV6) == AF_INET6, "the family of an ipv6 client is ipv6")
check(GatewayUDPSession.key(for: clientV6) == "[2001:db8::5]:5353",
      "the key of an ipv6 flow keeps the address and the port apart")

var clientV4 = sockaddr_in()
clientV4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
clientV4.sin_family = sa_family_t(AF_INET)
clientV4.sin_port = in_port_t(5353).bigEndian
_ = "192.168.1.20".withCString { Darwin.inet_pton(AF_INET, $0, &clientV4.sin_addr) }
let storageV4 = GatewayDataPlane.storage(of: clientV4)
check(GatewayDataPlane.text(of: storageV4) == "192.168.1.20", "the text of an ipv4 client is the address")
check(GatewayDataPlane.port(of: storageV4) == 5353, "the port of an ipv4 client is the port")
check(GatewayUDPSession.key(for: storageV4) == "192.168.1.20:5353",
      "the key of an ipv4 flow is the same as it was")
check(GatewayUDPSession.key(for: clientV4) == "192.168.1.20:5353",
      "the key of an ipv4 flow is read from the v4 address as well")

let relayV6 = GatewayUDPSession.address(host: "2001:db8::1", port: 53)
check(GatewayDataPlane.family(of: relayV6) == AF_INET6, "the relay of an ipv6 host is an ipv6 address")
check(GatewayDataPlane.text(of: relayV6) == "2001:db8::1", "the relay of an ipv6 host is the host")
check(GatewayDataPlane.port(of: relayV6) == 53, "the relay of an ipv6 host is the port")
let relayV4 = GatewayUDPSession.address(host: "127.0.0.1", port: 53)
check(GatewayDataPlane.family(of: relayV4) == AF_INET, "the relay of an ipv4 host is an ipv4 address")

// The rules of the app match an ipv6 destination and send its datagrams.
// The language between the app and the helper carries the ipv6 address.
let enableV6 = GatewayProtocol.Request.enable(interface: "en0", redirectPort: 18081,
                                              redirectAddress: "192.168.1.134",
                                              redirectAddressV6: "2001:db8:1::10")
if let encoded = GatewayProtocol.encode(enableV6),
   let decoded = GatewayProtocol.decodeRequest(encoded) {
    check(decoded.redirectAddressV6 == "2001:db8:1::10", "the ipv6 redirect address goes with the question")
    check(decoded.redirectAddress == "192.168.1.134", "the ipv4 redirect address goes with it as well")
} else {
    check("the question with an ipv6 address is read back", false)
}
var responseV6 = GatewayProtocol.Response.success()
responseV6.redirectAddressV6 = "2001:db8:1::10"
responseV6.supportsIPv6 = true
if let encoded = GatewayProtocol.encode(responseV6),
   let decoded = GatewayProtocol.decodeResponse(encoded) {
    check(decoded.redirectAddressV6 == "2001:db8:1::10", "the ipv6 address comes back in the answer")
    check(decoded.supportsIPv6 == true, "the helper says that it speaks ipv6 in its answer")
} else {
    check("the answer with an ipv6 address is read back", false)
}

let proxy = ProxyEndpoint(id: "108", name: "Local socks5", type: "socks5",
                          host: "127.0.0.1", port: 9991,
                          username: nil, password: nil)
let byV6Address = EngineRule(action: "108", hosts: ["2001:db8::2"], ports: ["443"])
let v6Plan = GatewayDataPlane.plan(rules: [byV6Address], proxies: [proxy], chains: [:],
                                   originalAddress: "2001:db8::2", originalPort: 443,
                                   transport: .udp)
check(v6Plan.upstream == .proxy(proxy), "a rule that names an ipv6 address sends its datagrams through the proxy")
check(v6Plan.target.address == "2001:db8::2", "the target is the ipv6 address of the datagram")
check(v6Plan.target.transport == .udp, "the target of the datagram is udp")

// A rule that names a host covers a datagram of the web when the name was
// read out of the greeting of QUIC: the proxy is asked for the name, and a
// direct flow goes to the address the name stood for.
let byUDPHost = EngineRule(action: "108", hosts: ["*.example.com"], ports: ["443"], protocolMode: "UDP")
let udpHostPlan = GatewayDataPlane.plan(rules: [byUDPHost], proxies: [proxy], chains: [:],
                                        originalAddress: "203.0.113.10", originalPort: 443,
                                        transport: .udp, names: ["www.example.com"])
check(udpHostPlan.upstream == .proxy(proxy), "a udp rule that names a host takes the datagram with its name")
check(udpHostPlan.target.name == "www.example.com", "the name of the datagram is kept for the rules")
check(udpHostPlan.target.proxyHost == "www.example.com", "the proxy is asked for the name of the datagram")
check(udpHostPlan.target.directHost == "203.0.113.10", "a direct datagram goes to the address of the name")
let tcpOnlyHost = EngineRule(action: "108", hosts: ["*.example.com"], ports: ["443"], protocolMode: "TCP")
let udpUncovered = GatewayDataPlane.plan(rules: [tcpOnlyHost], proxies: [proxy], chains: [:],
                                         originalAddress: "203.0.113.10", originalPort: 443,
                                         transport: .udp, names: ["www.example.com"])
check(udpUncovered.upstream == .direct, "a rule that only says tcp does not take the datagram")

// The ends of a real ipv6 connection, as the kernel says them.
let listener6 = LocalProxySocket.listen(address: "::1", port: 0, interfaceName: nil)
if let listenFD6 = listener6.fd {
    var named = sockaddr_storage()
    var namedLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let gotNamed = withUnsafeMutablePointer(to: &named) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            Darwin.getsockname(listenFD6, generic, &namedLength)
        }
    }
    check(gotNamed == 0, "the ipv6 socket knows its own address")
    let port6 = GatewayDataPlane.port(of: named)
    check(port6 > 0, "the ipv6 socket was given a port")
    if let clientFD = LocalProxySocket.connect(host: "::1", port: port6, timeout: 5).fd {
        let accepted = Darwin.accept(listenFD6, nil, nil)
        if accepted >= 0 {
            let peer6 = GatewayDataPlane.peer(of: accepted)
            let local6 = GatewayDataPlane.local(of: accepted)
            check(peer6?.address == "::1", "the other end of an ipv6 connection is the ipv6 client")
            check(local6?.address == "::1", "this end of an ipv6 connection is the ipv6 loopback")
            check(local6?.port == port6, "this end of an ipv6 connection is the port it was taken in on")
            Darwin.close(accepted)
        } else {
            check("the ipv6 connection was accepted", false)
        }
        Darwin.close(clientFD)
    } else {
        check("the ipv6 connection was made", false)
    }
    Darwin.close(listenFD6)
} else {
    check("an ipv6 socket could be made", false)
}

// The plane can wait on an ipv6 address of the loopback, for both the
// connections and the datagrams.
let plane6 = GatewayDataPlane()
let started6 = plane6.start(port: 0, address: "::1")
if case .success = started6 {
    check(plane6.datagramPort > 0, "the plane waits for the ipv6 datagrams on a port")
    check(plane6.tcpPort > 0, "the plane waits for the ipv6 connections on a port")
} else {
    check("the plane starts on an ipv6 address", false)
}
plane6.stop()

// ---------------------------------------------------------------------------
// The helper speaks the ipv6 language.
// ---------------------------------------------------------------------------

print("the helper speaks the ipv6 language:")

let filterSource = source("GatewayFilter.swift", in: helperDir)
let helperSource = source("GatewayHelper.swift", in: helperDir)
let networkSource = source("GatewayNetwork.swift", in: helperDir)
check(filterSource.contains("rdr pass on \\(interface) inet6"), "the filter writes ipv6 translation rules")
check(filterSource.contains("net.inet6.ip6.forwarding=1"), "the forwarding of ipv6 is turned on")
check(filterSource.contains("net.inet6.ip6.forwarding=0"), "the forwarding of ipv6 is turned off again")
check(filterSource.contains("block drop in quick on \\(interface) inet6"), "the filter has the fail-closed drop of ipv6")
check(helperSource.contains("proxiroute_natlook_v6"), "the helper asks the kernel for an ipv6 destination")
check(helperSource.contains("supportsIPv6 = true"), "the helper says that it speaks ipv6")
check(networkSource.contains("ipv6Address(ofInterface"), "the helper reads the ipv6 address of the card")

if fails == 0 {
    print("gateway ipv6 and udp tests: ALL PASS")
} else {
    print("gateway ipv6 and udp tests: \(fails) FAILED")
    exit(1)
}
