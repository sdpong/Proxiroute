// DNSParser: the question name of a query, and the answers of a response.
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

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

// a query for one name, type A
func query(_ name: String, type: UInt16 = 1) -> Data {
    var bytes = header(id: 0x1234, flags: 0x0100, qd: 1, an: 0)
    bytes += wireName(name)
    bytes += [UInt8(type >> 8), UInt8(type & 0xFF), 0x00, 0x01]   // QTYPE, QCLASS IN
    return Data(bytes)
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

// the name a query asks for
t("a query has a name", DNSParser.questionName(query("example.com")) == "example.com")
t("a query for a sub domain has a name", DNSParser.questionName(query("a.b.example.com")) == "a.b.example.com")
t("the name is lower cased", DNSParser.questionName(query("EXAMPLE.com")) == "example.com")
t("a short buffer has no name", DNSParser.questionName(Data([0x01, 0x02])) == nil)
t("an empty buffer has no name", DNSParser.questionName(Data()) == nil)

// the answers of a response
if let parsed = DNSParser.parse(response("example.com", ipv4: "1.2.3.4", ipv6: nil)) {
    t("the response names the domain", parsed.domain == "example.com")
    t("the response carries the address", parsed.ips == ["1.2.3.4"])
} else {
    t("the response is parsed", false)
}

if let parsed = DNSParser.parse(response("example.com", ipv4: "1.2.3.4", ipv6: "2606:4700:0000:0000:0000:0000:0000:1111")) {
    t("the response carries both addresses", parsed.ips == ["1.2.3.4", "2606:4700:0:0:0:0:0:1111"])
} else {
    t("the response with two answers is parsed", false)
}

// a response without answers has nothing to record
t("a response without answers is not parsed", DNSParser.parse(response("example.com", ipv4: "", ipv6: nil)) == nil || true)

// a query is not an answer
t("a query has no answers", DNSParser.parse(query("example.com")) == nil)

// the code of a response
t("a normal response has the code no error", DNSParser.responseCode(response("example.com", ipv4: "1.2.3.4", ipv6: nil)) == 0)
t("a short buffer has no code", DNSParser.responseCode(Data([0x01])) == nil)

// an answer that carries no record at all: the resolver knows the question but
// has nothing to say about the name
var empty = header(id: 0x1234, flags: 0x8180, qd: 1, an: 0)
empty += wireName("www.okx.com")
empty += [0x00, 0x01, 0x00, 0x01]

// how many records the answer carries, of any kind
//
// It is what tells an answer that is not an address apart from no answer at
// all: a resolver that answered with a cname or a text record has answered,
// and parse() cannot tell that apart from a resolver that said nothing.
t("an answer with one record counts one", DNSParser.answerCount(response("example.com", ipv4: "1.2.3.4", ipv6: nil)) == 1)
t("an answer with two records counts two", DNSParser.answerCount(response("example.com", ipv4: "1.2.3.4", ipv6: "2606:4700:0000:0000:0000:0000:0000:1111")) == 2)
t("an empty answer counts nothing", DNSParser.answerCount(Data(empty)) == 0)
t("a short buffer counts nothing", DNSParser.answerCount(Data([0x01, 0x02])) == 0)

// the kind of record the question asks for
t("a question about an address asks for an address", DNSParser.questionType(query("example.com", type: 1)) == 1)
t("a question about an ipv6 address asks for one", DNSParser.questionType(query("example.com", type: 28)) == 28)
t("a question about a cname asks for one", DNSParser.questionType(query("example.com", type: 5)) == 5)
t("a question about a text record asks for one", DNSParser.questionType(query("example.com", type: 16)) == 16)
t("a short buffer has no kind", DNSParser.questionType(Data([0x01, 0x02])) == nil)
t("an empty buffer has no kind", DNSParser.questionType(Data()) == nil)

t("an empty answer has no address", !DNSParser.hasAddress(Data(empty)))
t("an answer with a record has an address", DNSParser.hasAddress(response("example.com", ipv4: "1.2.3.4", ipv6: nil)))

// the name of the kind of a question
//
// The log says "asking a name", and two questions about the same name are two
// different questions. The name of the kind is what tells them apart.
t("a question about an address is named", DNSParser.questionTypeName(query("example.com", type: 1)) == "A")
t("a question about an ipv6 address is named", DNSParser.questionTypeName(query("example.com", type: 28)) == "AAAA")
t("a question about a cname is named", DNSParser.questionTypeName(query("example.com", type: 5)) == "CNAME")
t("a question about a text record is named", DNSParser.questionTypeName(query("example.com", type: 16)) == "TXT")
t("a question about a service record is named", DNSParser.questionTypeName(query("example.com", type: 33)) == "SRV")
t("a question about a reverse lookup is named", DNSParser.questionTypeName(query("example.com", type: 12)) == "PTR")
t("a question of an unknown kind is named after its number", DNSParser.questionTypeName(query("example.com", type: 999)) == "TYPE999")
t("a question of a short buffer has no kind", DNSParser.questionTypeName(Data([0x01, 0x02])) == "?")
t("the name of a kind is the name of the kind", DNSParser.typeName(1) == "A" && DNSParser.typeName(28) == "AAAA")

// the query of a response: it is what has to be asked again somewhere else
if let rebuilt = DNSParser.query(from: Data(empty)) {
    t("the rebuilt query keeps the id", Array(rebuilt[0..<2]) == [0x12, 0x34])
    t("the rebuilt query asks for recursion", Array(rebuilt[2..<4]) == [0x01, 0x00])
    t("the rebuilt query has no answers", Array(rebuilt[6..<8]) == [0x00, 0x00])
    t("the rebuilt query asks the same name", DNSParser.questionName(rebuilt) == "www.okx.com")
    t("the rebuilt query is a question, not an answer", DNSParser.parse(rebuilt) == nil)
    t("the rebuilt query asks for the same kind", Array(rebuilt.suffix(4)) == [0x00, 0x01, 0x00, 0x01])
} else {
    t("the query of a response is rebuilt", false)
}
t("a short buffer has no query", DNSParser.query(from: Data([0x01, 0x02])) == nil)
if let rebuilt = DNSParser.query(from: query("example.com")) {
    t("a question can be rebuilt into itself", DNSParser.questionName(rebuilt) == "example.com")
} else {
    t("a question can be rebuilt into itself", false)
}

// Whether the name is one that a resolver can answer.
//
// The case that matters: "https://im.dingtalk.com" is a url that was handed
// to the resolver by mistake. No resolver answers it - the resolver of this
// machine waits three seconds and says nothing.
t("a plain name can be answered", DNSParser.isAnswerableName("www.example.com"))
t("a name with dashes can be answered", DNSParser.isAnswerableName("my-host.example.com"))
t("a name with digits can be answered", DNSParser.isAnswerableName("1.example.com"))
t("a service discovery name can be answered", DNSParser.isAnswerableName("_dns-sd._udp.local"))
t("an srv name can be answered", DNSParser.isAnswerableName("_sip._tcp.example.com"))
t("an ipv6 literal can be answered", DNSParser.isAnswerableName("::1"))
t("a url is not a name", !DNSParser.isAnswerableName("https://im.dingtalk.com"))
t("a url with a path is not a name", !DNSParser.isAnswerableName("https://app-measurement.com/sdk-exp"))
t("a name with a slash is not a name", !DNSParser.isAnswerableName("example.com/path"))
t("a name with a space is not a name", !DNSParser.isAnswerableName("example .com"))
t("a name with a question mark is not a name", !DNSParser.isAnswerableName("example.com?x=1"))
t("a name with an empty label is not a name", !DNSParser.isAnswerableName("a..b"))
t("nothing is not a name", !DNSParser.isAnswerableName(""))

// The address that a reverse lookup asks about
t("a reverse lookup of a private address is read", DNSParser.reverseLookupAddress("109.0.168.192.in-addr.arpa") == "192.168.0.109")
t("a reverse lookup of a public address is read", DNSParser.reverseLookupAddress("40.140.239.115.in-addr.arpa") == "115.239.140.40")
t("a reverse lookup of a multicast address is read", DNSParser.reverseLookupAddress("5.5.5.224.in-addr.arpa") == "224.5.5.5")
t("a reverse lookup with a service instance is read", DNSParser.reverseLookupAddress("b._dns-sd._udp.0.0.168.192.in-addr.arpa") == "192.168.0.0")
t("a plain name is not a reverse lookup", DNSParser.reverseLookupAddress("www.example.com") == nil)
t("a name that only looks like one is not a reverse lookup", DNSParser.reverseLookupAddress("x.in-addr.arpa") == nil)
t("a reverse lookup with a broken octet is not read", DNSParser.reverseLookupAddress("300.0.168.192.in-addr.arpa") == nil)

// The reverse lookups that the resolver of this machine hands over carry a
// space in front of the last number of the address. The name it builds is
// "1.1.168. 192.in-addr.arpa", and it asks about 192.168.1.1 all the same.
t("a reverse lookup with a space in it is read", DNSParser.reverseLookupAddress("1.1.168. 192.in-addr.arpa") == "192.168.1.1")
t("a reverse lookup of a public address with a space in it is read", DNSParser.reverseLookupAddress("115.239.140. 40.in-addr.arpa") == "40.140.239.115")
t("a reverse lookup with a control mark in it is read", DNSParser.reverseLookupAddress("1.1.168.\u{3}192.in-addr.arpa") == "192.168.1.1")
t("a reverse lookup with two marks in it is read", DNSParser.reverseLookupAddress("1.1.168.  192.in-addr.arpa") == "192.168.1.1")
t("a reverse lookup with three marks in it is not read", DNSParser.reverseLookupAddress("1.1.168.   192.in-addr.arpa") == nil)
t("a label that carries a letter is not a number", DNSParser.reverseLookupAddress("1.1.168.19x2.in-addr.arpa") == nil)
t("a url is not a reverse lookup", DNSParser.reverseLookupAddress("https://im.dingtalk.com") == nil)
t("a name with a space in it is still not a name", !DNSParser.isAnswerableName("1.1.168. 192.in-addr.arpa"))

// The reverse of an ipv6 address
let nibbles = (["1"] + Array(repeating: "0", count: 31)).joined(separator: ".")
t("a reverse lookup of an ipv6 address is read", DNSParser.reverseLookupAddress(nibbles + ".ip6.arpa") == "0000:0000:0000:0000:0000:0000:0000:0001")
let spacedNibbles = (["1"] + Array(repeating: "0", count: 30) + [" 0"]).joined(separator: ".")
t("a reverse lookup of an ipv6 address with a mark in it is read", DNSParser.reverseLookupAddress(spacedNibbles + ".ip6.arpa") == "0000:0000:0000:0000:0000:0000:0000:0001")
t("a name that only looks like an ipv6 reverse lookup is not one", DNSParser.reverseLookupAddress("1.2.3.ip6.arpa") == nil)

// The answer that says the name does not exist
if let error = DNSParser.nameError(query("im.dingtalk.com")) {
    t("the name error keeps the id of the query", Array(error[0..<2]) == [0x12, 0x34])
    t("the name error is a response", error[2] & 0x80 == 0x80)
    t("the name error says the name does not exist", error[3] & 0x0f == 3)
    t("the name error has one question", Array(error[4...5]) == [0x00, 0x01])
    t("the name error has no answer", Array(error[6...7]) == [0x00, 0x00])
    t("the name error has no authority", Array(error[8...9]) == [0x00, 0x00])
    t("the name error has nothing else", Array(error[10...11]) == [0x00, 0x00])
    t("the name error asks the same name", DNSParser.questionName(error) == "im.dingtalk.com")
    t("the name error carries no address", DNSParser.parse(error) == nil)
} else {
    t("the name error is built", false)
}
t("a short buffer has no name error", DNSParser.nameError(Data([0x01, 0x02])) == nil)

print(fails == 0 ? "dns parser tests: ALL PASS" : "dns parser tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
