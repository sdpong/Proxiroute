// Whether the answer of the resolver of this Mac has to be asked again from a
// resolver that is reached through the proxy (AppProxyProvider.needsRemoteAnswer).
//
// The case that matters: the resolver of this Mac answered well, but the answer
// carried no address - a cname, a text record, a service record. Before, that
// was taken for an answer that says nothing, and the name was asked again from
// the other side of the world and waited for there. A browser asks a cname for
// nearly every name it looks up, so every lookup paid for it.
//
// The answers here are built by hand, so the test needs no network and no
// resolver: what matters is the shape of the answer, not who sent it.
//
// Compiled as main.swift by run.sh.

import Foundation

var fails = 0
func t(_ name: String, _ got: Bool, _ expected: Bool) {
    if got != expected { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") }
}

// A tiny builder of dns answers.
struct Answer {
    enum Record {
        case a(UInt8, UInt8, UInt8, UInt8)
        case aaaa([UInt8])
        case cname(String)
        case txt(String)
    }

    var name: String
    var questionType: UInt16
    var rcode: Int = 0
    var records: [Record] = []

    static let typeA: UInt16 = 1
    static let typeAAAA: UInt16 = 28
    static let typeCNAME: UInt16 = 5
    static let typeTXT: UInt16 = 16
    static let typePTR: UInt16 = 12

    private func encodeName(_ n: String) -> [UInt8] {
        var out: [UInt8] = []
        for label in n.split(separator: ".") {
            out.append(UInt8(label.count))
            out += Array(label.utf8)
        }
        out.append(0)
        return out
    }

    func data() -> Data {
        var bytes: [UInt8] = []
        bytes += [0x12, 0x34]
        let flags: UInt16 = 0x8180 | UInt16(rcode & 0x0F)
        bytes += [UInt8(flags >> 8), UInt8(flags & 0xff)]
        bytes += [0x00, 0x01]                                   // qdcount
        bytes += [UInt8(records.count >> 8), UInt8(records.count & 0xff)]
        bytes += [0x00, 0x00]                                   // nscount
        bytes += [0x00, 0x00]                                   // arcount
        bytes += encodeName(name)
        bytes += [UInt8(questionType >> 8), UInt8(questionType & 0xff)]
        bytes += [0x00, 0x01]                                   // qclass IN
        for record in records {
            bytes += [0xc0, 0x0c]                               // the name of the question
            var type: UInt16 = 0
            var rdata: [UInt8] = []
            switch record {
            case .a(let b1, let b2, let b3, let b4):
                type = 1
                bytes += [0x00, 0x01, 0x00, 0x01]               // type, class
                bytes += [0x00, 0x00, 0x00, 0x3c]               // ttl
                bytes += [0x00, 0x04]                           // rdlength
                bytes += [b1, b2, b3, b4]
                continue
            case .aaaa(let v6):
                type = 28
                rdata = v6
            case .cname(let target):
                type = 5
                rdata = encodeName(target)
            case .txt(let text):
                type = 16
                rdata = [UInt8(text.count)] + Array(text.utf8)
            }
            bytes += [UInt8(type >> 8), UInt8(type & 0xff), 0x00, 0x01]
            bytes += [0x00, 0x00, 0x00, 0x3c]
            bytes += [UInt8(rdata.count >> 8), UInt8(rdata.count & 0xff)]
            bytes += rdata
        }
        return Data(bytes)
    }
}

func needsRemote(_ a: Answer) -> Bool {
    return AppProxyProvider.needsRemoteAnswer(response: a.data())
}

// 1. an answer with a normal address: the resolver answered, nothing to ask
t("an answer with an address is not asked again",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeA,
                      records: [.a(183, 131, 184, 199)])), false)

// 2. an ipv6 answer: the same
t("an ipv6 answer is not asked again",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeAAAA,
                      records: [.aaaa([UInt8](repeating: 0x20, count: 16))])), false)

// 3. an address that only means something on this machine: the traffic could
//    never arrive, so the name is asked somewhere else
t("an address that only means something here is asked again",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeA,
                      records: [.a(0, 0, 0, 0)])), true)

// 4. a cname and no address, asked about a cname: the resolver answered
//
//    This is the case the whole round is about: the question was "what is this
//    name", the answer was "it is called that", and that is a complete answer
//    to the question that was asked. Asking a resolver somewhere else the same
//    question gives the same kind of answer.
t("a cname answer to a cname question is not asked again",
  needsRemote(Answer(name: "eq.10jqka.com.cn", questionType: Answer.typeCNAME,
                      records: [.cname("webcache.10jqka.com.cn")])), false)

// 5. a text record: the same
t("a text answer is not asked again",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeTXT,
                      records: [.txt("hello")])), false)

// 6. a cname and no address, asked about an address: the answer is not
//    complete, the address behind the cname is missing
t("a cname without an address is asked again when the question was about an address",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeA,
                      records: [.cname("target.example.net")])), true)

// 7. no record at all: the resolver of this Mac knows nothing about this name,
//    and a resolver somewhere else may well know it
t("an answer without any record is asked again",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeA)), true)

// 8. the name does not exist: asked again
t("an answer that says the name does not exist is asked again",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeA, rcode: 3)), true)

// 9. the server failed: asked again
t("an answer that says the server failed is asked again",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeA, rcode: 2)), true)

// 10. the server refuses: asked again
t("an answer that says the server refuses is asked again",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeA, rcode: 5)), true)

// 11. an empty answer is not an answer at all, but it is still something to
//     ask somewhere else
t("an answer that is not even a header is asked again",
  AppProxyProvider.needsRemoteAnswer(response: Data([0x00])), true)

// 12. the reverse of an address of this network
//
//     192.168.0.109 belongs to the network of this machine and 224.5.5.5 is a
//     multicast address that only means something here. The resolvers of the
//     world answer "no such name" for both of them - measured on 1.1.1.1,
//     8.8.8.8 and 223.5.5.5 - so asking them is a round trip and four
//     queries for nothing.
t("the reverse of a private address is not asked again",
  needsRemote(Answer(name: "109.0.168.192.in-addr.arpa", questionType: Answer.typePTR)), false)
t("the reverse of a multicast address is not asked again",
  needsRemote(Answer(name: "5.5.5.224.in-addr.arpa", questionType: Answer.typePTR)), false)
t("the reverse of a multicast address of the local network is not asked again",
  needsRemote(Answer(name: "31.100.0.239.in-addr.arpa", questionType: Answer.typePTR)), false)

// 13. the reverse of an address that is out in the world is left alone: the
//     world does know those, and a resolver somewhere may answer them
t("the reverse of a public address is asked again",
  needsRemote(Answer(name: "40.140.239.115.in-addr.arpa", questionType: Answer.typePTR)), true)

// 14. the names of the services of the local network
t("the name of the dns resolver of the local network is not asked again",
  needsRemote(Answer(name: "_dns.resolver.arpa", questionType: Answer.typePTR)), false)
t("a service instance of the local network is not asked again",
  needsRemote(Answer(name: "b._dns-sd._udp.0.0.168.192.in-addr.arpa", questionType: Answer.typePTR)), false)
t("a service of the local network is not asked again",
  needsRemote(Answer(name: "_services._dns-sd._udp.local", questionType: Answer.typePTR)), false)

// 15. the same, asked directly
t("a private reverse lookup is local", AppProxyProvider.isLocalOnlyLookup("109.0.168.192.in-addr.arpa"), true)
t("a multicast reverse lookup is local", AppProxyProvider.isLocalOnlyLookup("5.5.5.224.in-addr.arpa"), true)
t("a public reverse lookup is not local", !AppProxyProvider.isLocalOnlyLookup("40.140.239.115.in-addr.arpa"), true)
t("a plain name is not a local lookup", !AppProxyProvider.isLocalOnlyLookup("www.example.com"), true)
t("a normal name with no records is still asked again",
  needsRemote(Answer(name: "www.example.com", questionType: Answer.typeA)), true)

// 17. a question about the ipv6 address of a name, on a machine that can use
//     ipv6 and on one that cannot
//
//     This is the setting the user asked for: a machine that cannot use ipv6
//     gains nothing from a question about the ipv6 address of a name, no
//     matter what shape the answer of the resolver of this machine has.
//
//     The two answers that are used here are the ones the resolver of this
//     machine really gives: an empty one, and a cname that was not walked to
//     the end. The second one is the bigger half of the questions about ipv6
//     addresses - measured over ten minutes on this machine, every one of the
//     48 questions about ipv6 addresses that still went to the other side of
//     the world was of that kind.
//
//     The policy is set by hand here, so that the test says the same thing on
//     a machine with ipv6 and on a machine without.
func policyWith(_ choice: IPv6Support.Choice) -> DNSPolicy {
    var policy = DNSPolicy()
    policy.ipv6 = choice
    return policy
}

let keptPolicy = DNSPolicyStore.shared.policy

DNSPolicyStore.shared.set(policyWith(.enabled))
t("an ipv6 question with a cname is asked again when this machine can use ipv6",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeAAAA,
                      records: [.cname("target.example.net")])), true)
t("an ipv6 question without a record is asked again when this machine can use ipv6",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeAAAA)), true)

DNSPolicyStore.shared.set(policyWith(.disabled))
t("an ipv6 question with a cname is not asked again when this machine cannot use ipv6",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeAAAA,
                      records: [.cname("target.example.net")])), false)
t("an ipv6 question without a record is not asked again when this machine cannot use ipv6",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeAAAA)), false)
t("an ipv4 question is still asked again when this machine cannot use ipv6",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeA)), true)
t("an ipv4 question with a cname is still asked again when this machine cannot use ipv6",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeA,
                      records: [.cname("target.example.net")])), true)
t("a cname question is still not asked again when this machine cannot use ipv6",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeCNAME,
                      records: [.cname("target.example.net")])), false)
t("a text question is still not asked again when this machine cannot use ipv6",
  needsRemote(Answer(name: "example.com", questionType: Answer.typeTXT,
                      records: [.txt("hello")])), false)

DNSPolicyStore.shared.set(keptPolicy)

// 16. the reverse lookups that come with a space in them
//
// The resolver of this machine hands the reverse lookups of this network
// over with a space in front of the last number of the address: the name
// it builds is "1.1.168. 192.in-addr.arpa". They are still reverse lookups,
// and they are still judged by where the address they ask about is.
t("a private reverse lookup with a space in it is local",
  AppProxyProvider.isLocalOnlyLookup("1.1.168. 192.in-addr.arpa"), true)
t("a multicast reverse lookup with a space in it is local",
  AppProxyProvider.isLocalOnlyLookup("250.255.255. 239.in-addr.arpa"), true)
t("a public reverse lookup with a space in it is not local",
  !AppProxyProvider.isLocalOnlyLookup("115.239.140. 40.in-addr.arpa"), true)
t("a private reverse lookup with a space in it is not asked again",
  needsRemote(Answer(name: "1.1.168. 192.in-addr.arpa", questionType: Answer.typePTR)), false)
t("a public reverse lookup with a space in it is asked again",
  needsRemote(Answer(name: "115.239.140. 40.in-addr.arpa", questionType: Answer.typePTR)), true)
t("a url with a space in it is not a reverse lookup",
  !AppProxyProvider.isLocalOnlyLookup("http://foo bar.com"), true)

// 17. the answer that says the name does not exist, made out of an answer
//     that says "format error"
//
// The resolver of this machine answers "format error" for every reverse
// lookup of an address that is not of this network. That is not a better
// answer than "no such name", and a program that reads it may ask again.
let formatError = Answer(name: "1.1.168. 192.in-addr.arpa", questionType: Answer.typePTR, rcode: 1).data()
t("a format error is read as a format error", DNSParser.responseCode(formatError) == 1, true)
if let none = DNSParser.nameError(formatError) {
    t("the answer for a format error says the name does not exist", DNSParser.responseCode(none) == 3, true)
    t("the answer for a format error keeps the id of the question", Array(none[0..<2]) == [0x12, 0x34], true)
    t("the answer for a format error asks the same name", DNSParser.questionName(none) == "1.1.168. 192.in-addr.arpa", true)
    t("the answer for a format error is a response", none[2] & 0x80 == 0x80, true)
} else {
    t("the answer for a format error is built", false, true)
}

// The provider has to use them.
//
// The decisions above are only worth something if the provider of the dns
// asks them. The provider is a class of the network extension and cannot be
// built without a system around it, so what is tested here is that it calls
// the two functions - the same way the tests of the helper read its source.
let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
let dnsProviderSource = (try? String(contentsOf: extensionDir.appendingPathComponent("DNSProxyProvider.swift"),
                                      encoding: .utf8)) ?? ""
t("the source of the dns provider is there", !dnsProviderSource.isEmpty, true)
// the whole condition, and not only the name of the function: a test that
// looks for a name in the source passes even when the condition was made
// false. The condition is written over three lines, so the spaces and the
// line breaks are taken away before it is looked for.
let flatSource = dnsProviderSource.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
    .joined(separator: " ")
t("the dns provider answers a name that is not a name itself",
  flatSource.contains("if let name, !DNSParser.isAnswerableName(name), DNSParser.reverseLookupAddress(name) == nil {"), true)
t("the dns provider writes the answer that says the name does not exist",
  dnsProviderSource.contains("DNSParser.nameError(query)"), true)
// the answer of the resolver of this machine that says "format error" is
// turned into the answer that says the name does not exist, when the question
// was about an address
t("the dns provider turns a format error into the answer that says the name does not exist",
  dnsProviderSource.contains("DNSParser.responseCode(response) == 1")
  && dnsProviderSource.contains("DNSParser.reverseLookupAddress(asked) != nil")
  && dnsProviderSource.contains("DNSParser.nameError(response)"), true)
// The answer that the provider made itself has to go back to the client.
//
// The name of the variable that holds the answer is not the point: the point
// is that the branch that makes the answer writes it to the flow of the
// client, and that it writes one answer there and nothing else.
//
// This test looked for the word "reply" for a long time. The variable was
// renamed when the way the answers leave this way out was changed (the
// answers of the resolvers that speak tls are now kept, and the failure has
// an answer of its own), and the test kept the old name. A test that looks
// for a name says nothing about the thing it was written for, and it breaks
// the day the name is changed - on a day when nothing is wrong.
let providerLines = dnsProviderSource.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
var writesItsOwnAnswer = false
if let i = providerLines.firstIndex(where: { $0.contains("DNSParser.nameError(query)") }) {
    // the branch that makes the answer is short: it makes the answer, it
    // counts it, it writes it down, and it writes it back to the client
    for line in providerLines[(i + 1)...].prefix(20) {
        if line.range(of: #"flow\.writeDatagrams\(\[[A-Za-z_][A-Za-z0-9_]*\]"#,
                     options: .regularExpression) != nil {
            writesItsOwnAnswer = true
            break
        }
        if line.contains("return") { break }
    }
}
t("the dns provider writes the answer it made", writesItsOwnAnswer, true)

// Every answer that goes back to the client has to say where it came from.
// A client that asked a resolver and gets an answer from another address
// does not take it, and asks again.
let writeLines = providerLines.filter { $0.contains("flow.writeDatagrams(") }
t("every answer that goes back to the client is written with the address it came from",
  !writeLines.isEmpty
  && writeLines.allSatisfy { $0.contains("repeating: server, count: 1)") }, true)

if fails == 0 {
    print("dns remote answer tests: ALL PASS")
} else {
    print("dns remote answer tests:", fails, "FAILED")
    exit(1)
}
