// The name of a place, and the address the clients are given for it.
//
// The gateway mode gives the clients of the network the address of the
// machine, so that the filter of the system only has to change the port of
// the traffic and not its address: a filter that changes an address leaves
// the checksum of the transport wrong, and the machine throws the packet
// away without a word.
//
// Two things make that work:
//
//   - the answer of the resolver is changed, so that the client asks for
//     the address of the machine;
//   - the name the client wanted is said in the first message it sends, and
//     it is read out of there.
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("FAIL", name) } }

// MARK: - the answers of a resolver

// a dns header: id, flags and the four counters
func header(id: UInt16, flags: UInt16, qd: UInt16, an: UInt16) -> [UInt8] {
    return [
        UInt8(id >> 8), UInt8(id & 0xFF),
        UInt8(flags >> 8), UInt8(flags & 0xFF),
        UInt8(qd >> 8), UInt8(qd & 0xFF),
        UInt8(an >> 8), UInt8(an & 0xFF),
        0, 0, 0, 0
    ]
}

// a name in the wire form: length prefixed labels and a zero byte
func wireName(_ name: String) -> [UInt8] {
    var out: [UInt8] = []
    for label in name.split(separator: ".") {
        out.append(UInt8(label.count))
        out.append(contentsOf: Array(label.utf8))
    }
    out.append(0)
    return out
}

// a response that answers the query with an A record and an optional AAAA record
func response(_ name: String, ipv4: String, ipv6: String?) -> Data {
    var bytes = header(id: 0x1234, flags: 0x8180, qd: 1, an: ipv6 == nil ? 1 : 2)
    bytes += wireName(name)
    bytes += [0x00, 0x01, 0x00, 0x01]
    // answer 1: a pointer back to the question name, type A, ttl 60, four bytes
    bytes += [0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C, 0x00, 0x04]
    bytes += ipv4.split(separator: ".").compactMap { UInt8($0) }
    if let v6 = ipv6 {
        // answer 2: type AAAA, sixteen bytes
        bytes += [0xC0, 0x0C, 0x00, 0x1C, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C, 0x00, 0x10]
        bytes += v6.split(separator: ":").compactMap { UInt16($0, radix: 16) }.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }
    return Data(bytes)
}

// the number of answers a message says it has
func answerCount(_ data: Data) -> Int {
    let b = [UInt8](data)
    guard b.count >= 8 else { return -1 }
    return Int(b[6]) << 8 | Int(b[7])
}

// the answer is changed: the client is given the address of the machine
if let rewritten = DNSParser.rewriteAddresses(response("example.com", ipv4: "1.2.3.4", ipv6: nil),
                                               to: "192.168.1.134") {
    if let parsed = DNSParser.parse(rewritten) {
        t("the address in the answer becomes the address of the machine",
          parsed.ips == ["192.168.1.134"])
        t("the answer still names the place", parsed.domain == "example.com")
    } else {
        t("the changed answer is still an answer", false)
    }
    t("the number of the answers is the number that are left", answerCount(rewritten) == 1)
} else {
    t("the answer is changed", false)
}

// an answer of a kind the machine does not have on this network is left out,
// and the client falls back to the other kind
if let rewritten = DNSParser.rewriteAddresses(
    response("example.com", ipv4: "1.2.3.4", ipv6: "2606:4700:0000:0000:0000:0000:0000:1111"),
    to: "192.168.1.134") {
    t("the answer of the other kind is left out", answerCount(rewritten) == 1)
    if let parsed = DNSParser.parse(rewritten) {
        t("only the address of the machine is left", parsed.ips == ["192.168.1.134"])
    } else {
        t("the changed answer is still an answer", false)
    }
    t("the answer is not longer than it was",
      rewritten.count <= response("example.com", ipv4: "1.2.3.4",
                                  ipv6: "2606:4700:0000:0000:0000:0000:0000:1111").count)
} else {
    t("the answer with two kinds is changed", false)
}

// the question is left alone: the client asked for a name and must get the
// same question back
if let rewritten = DNSParser.rewriteAddresses(response("a.b.example.com", ipv4: "1.2.3.4", ipv6: nil),
                                               to: "192.168.1.134") {
    t("the question is left alone",
      DNSParser.questionName(rewritten) == "a.b.example.com")
} else {
    t("the answer is changed", false)
}

// a message that is not an answer is not changed
t("a short message is not changed",
  DNSParser.rewriteAddresses(Data([0x01, 0x02]), to: "192.168.1.134") == nil)
t("an empty message is not changed",
  DNSParser.rewriteAddresses(Data(), to: "192.168.1.134") == nil)

// an address that is not an address is refused
t("an address that is not an address is refused",
  DNSParser.rewriteAddresses(response("example.com", ipv4: "1.2.3.4", ipv6: nil), to: "not-an-address") == nil)

// MARK: - the name in the first message

// the greeting of a client of tls, with or without a name
func clientHello(_ name: String?) -> Data {
    var body: [UInt8] = []
    body += [0x03, 0x03]                            // the version of the client
    body += [UInt8](repeating: 0x41, count: 32)    // the random
    body += [0x00]                                  // no session
    body += [0x00, 0x02, 0x13, 0x01]                // one cipher suite
    body += [0x01, 0x00]                            // one way of compressing

    var extensions: [UInt8] = []
    if let name {
        let bytes = Array(name.utf8)
        var entry: [UInt8] = [0x00]                // the kind of the name: the host
        entry += [UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)]
        entry += bytes
        var list: [UInt8] = [UInt8(entry.count >> 8), UInt8(entry.count & 0xFF)]
        list += entry
        extensions += [0x00, 0x00, UInt8(list.count >> 8), UInt8(list.count & 0xFF)]
        extensions += list
    }
    body += [UInt8(extensions.count >> 8), UInt8(extensions.count & 0xFF)]
    body += extensions

    var handshake: [UInt8] = [0x01]
    handshake += [UInt8(body.count >> 16), UInt8((body.count >> 8) & 0xFF), UInt8(body.count & 0xFF)]
    handshake += body

    var record: [UInt8] = [0x16, 0x03, 0x01]
    record += [UInt8(handshake.count >> 8), UInt8(handshake.count & 0xFF)]
    record += handshake
    return Data(record)
}

t("the name in the greeting is read",
  TLSClientHello.serverName(in: clientHello("example.com")) == "example.com")
t("the name in the greeting of a deep name is read",
  TLSClientHello.serverName(in: clientHello("a.b.example.com")) == "a.b.example.com")
t("a greeting that says no name has no name",
  TLSClientHello.serverName(in: clientHello(nil)) == nil)

// something that is not the greeting of a client has no name in it
t("a request of http has no name in the greeting",
  TLSClientHello.serverName(in: Data("GET / HTTP/1.1\r\nHost: example.com\r\n\r\n".utf8)) == nil)
t("an empty message has no name",
  TLSClientHello.serverName(in: Data()) == nil)

// a greeting that is cut off has no name in it: a client that says nothing
// that can be read is a client that cannot be sent anywhere
let cutGreeting = clientHello("example.com").prefix(20)
t("a cut off greeting has no name", TLSClientHello.serverName(in: cutGreeting) == nil)

print(fails == 0 ? "gateway fake dns tests: ALL PASS" : "gateway fake dns tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
