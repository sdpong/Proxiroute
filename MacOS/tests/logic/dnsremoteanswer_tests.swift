// The answer of the road of the other side of the world.
//
// The case that matters: the road answered, and the answer carried no
// address. A question about the ipv6 address of a name that has none is
// answered with "there is none", and a question about a record that is not an
// address is answered with the records the name has. Both are answers, and
// both are the answer of the far side of the world.
//
// Before, the parser was asked whether the answer had an address, and the
// answer was thrown away when it did not - and the answer of the resolver of
// this Mac was written back over it. That is the leak the remote mode is
// there to prevent.
//
// Measured on the twenty third of November 2026: the road answered in a
// hundred and fifty milliseconds, and the log said that the other side of the
// world had no answer. Two thousand and ninety eight times in twelve hours.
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

// A tiny builder of dns messages.
struct Message {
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
    // a question instead of a response
    var isAQuestion: Bool = false

    static let typeA: UInt16 = 1
    static let typeAAAA: UInt16 = 28
    static let typeCNAME: UInt16 = 5
    static let typeTXT: UInt16 = 16
    static let typeHTTPS: UInt16 = 65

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
        var flags: UInt16 = 0x8180 | UInt16(rcode & 0x0F)
        if isAQuestion { flags = 0x0100 }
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

// 1. a message that is not a message
t("a message that is too short is not a response",
  DNSParser.isAResponse(Data([0x00])), false)
t("an empty message is not a response",
  DNSParser.isAResponse(Data()), false)

// 2. a question is not a response
//
//    The road of the other side of the world is asked a question, and a
//    question that comes back is not an answer.
t("a question is not a response",
  DNSParser.isAResponse(Message(name: "example.com", questionType: Message.typeA,
                                 isAQuestion: true).data()), false)

// 3. an answer with an address is a response
t("an answer with an address is a response",
  DNSParser.isAResponse(Message(name: "example.com", questionType: Message.typeA,
                                records: [.a(183, 131, 184, 199)]).data()), true)

// 4. an answer with no record at all is a response
//
//    This is the case of the round: the name has no ipv6 address, and the
//    resolver says so.
t("an answer without any record is a response",
  DNSParser.isAResponse(Message(name: "example.com", questionType: Message.typeAAAA).data()), true)

// 5. the answers that say no and the answer that says the server failed
t("an answer that says the name does not exist is a response",
  DNSParser.isAResponse(Message(name: "example.com", questionType: Message.typeA, rcode: 3).data()), true)
t("an answer that says the server failed is a response",
  DNSParser.isAResponse(Message(name: "example.com", questionType: Message.typeA, rcode: 2).data()), true)
t("an answer that says the server refuses is a response",
  DNSParser.isAResponse(Message(name: "example.com", questionType: Message.typeA, rcode: 5).data()), true)

// 6. the answer of the road, read out of the message that came back
//
//    nil means that the road said nothing at all.
t("the road said nothing when nothing came back",
  DNSParser.remoteAnswer(Data()) == nil, true)
t("the road said nothing when a question came back",
  DNSParser.remoteAnswer(Message(name: "example.com", questionType: Message.typeA,
                                 isAQuestion: true).data()) == nil, true)

// 7. an answer with an address: the name and the address
if let remote = DNSParser.remoteAnswer(Message(name: "example.com", questionType: Message.typeA,
                                               records: [.a(183, 131, 184, 199)]).data()) {
    t("an answer with an address gives the name", remote.name == "example.com", true)
    t("an answer with an address gives the address", remote.addresses == ["183.131.184.199"], true)
} else {
    t("an answer with an address is an answer of the road", false, true)
}

// 8. an answer without an address: the name, and no address
//
//    This is the whole round: the road answered, the answer carried no
//    address, and the answer was thrown away.
if let remote = DNSParser.remoteAnswer(Message(name: "agent.minimax.cn", questionType: Message.typeAAAA).data()) {
    t("an answer without an address is an answer of the road", true, true)
    t("an answer without an address gives the name", remote.name == "agent.minimax.cn", true)
    t("an answer without an address gives no address", remote.addresses.isEmpty, true)
} else {
    t("an answer without an address is an answer of the road", false, true)
}

// 9. the answers that carry records that are not addresses
if let remote = DNSParser.remoteAnswer(Message(name: "eq.10jqka.com.cn", questionType: Message.typeCNAME,
                                               records: [.cname("webcache.10jqka.com.cn")]).data()) {
    t("an answer with a cname gives the name", remote.name == "eq.10jqka.com.cn", true)
    t("an answer with a cname gives no address", remote.addresses.isEmpty, true)
} else {
    t("an answer with a cname is an answer of the road", false, true)
}
if let remote = DNSParser.remoteAnswer(Message(name: "example.com", questionType: Message.typeTXT,
                                               records: [.txt("hello")]).data()) {
    t("an answer with a text record gives the name", remote.name == "example.com", true)
    t("an answer with a text record gives no address", remote.addresses.isEmpty, true)
} else {
    t("an answer with a text record is an answer of the road", false, true)
}

// 10. the answers that say no
if let remote = DNSParser.remoteAnswer(Message(name: "example.com", questionType: Message.typeA, rcode: 3).data()) {
    t("an answer that says the name does not exist gives the name", remote.name == "example.com", true)
    t("an answer that says the name does not exist gives no address", remote.addresses.isEmpty, true)
} else {
    t("an answer that says the name does not exist is an answer of the road", false, true)
}

// 11. the question about the https record of a name
//
//    It is the kind of question that was asked the most in the log of the
//    twenty third of November 2026: the browser of the machine asked for it,
//    and the answer of the road of the other side of the world came back
//    without an address in it.
if let remote = DNSParser.remoteAnswer(Message(name: "agent.minimax.cn", questionType: Message.typeHTTPS).data()) {
    t("an answer to an https question gives the name", remote.name == "agent.minimax.cn", true)
    t("an answer to an https question gives no address", remote.addresses.isEmpty, true)
} else {
    t("an answer to an https question is an answer of the road", false, true)
}

// The provider has to use it.
//
// The provider of the dns is a class of the network extension and cannot be
// built without a system around it, so what is tested here is that it asks
// the message and not the address - the same way the tests of the helper read
// its source.
let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
let dnsProviderSource = (try? String(contentsOf: extensionDir.appendingPathComponent("DNSProxyProvider.swift"),
                                      encoding: .utf8)) ?? ""
t("the source of the dns provider is there", !dnsProviderSource.isEmpty, true)

// The body of the function that asks the road of the other side of the world.
//
// It is found by its braces and not by a line: a function that is written
// over more lines than one is still the same function. The braces are
// counted, because the first closing brace of a body is the end of the first
// block inside it and not the end of the body.
func body(of source: String, after marker: String) -> String {
    guard let start = source.range(of: marker) else { return "" }
    let rest = source[start.upperBound...]
    guard let open = rest.firstIndex(of: "{") else { return "" }
    var depth = 0
    var index = open
    while index < rest.endIndex {
        if rest[index] == "{" { depth += 1 }
        if rest[index] == "}" {
            depth -= 1
            if depth == 0 { return String(rest[open...index]) }
        }
        index = rest.index(after: index)
    }
    return ""
}

let flat = dnsProviderSource.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
    .joined(separator: " ")
// The question goes out in one function and the answer comes back in another:
// the one that asks the road of the other side of the world, and the one that
// turns what came back into an answer for the program.
let answerBody = body(of: dnsProviderSource, after: "private func answerRemotely(query: Data, excluded: Bool,")
t("the function that asks the road of the other side of the world is there",
  !answerBody.isEmpty, true)
// The road is really asked: the function that is there has to use it, and not
// only be there.
t("the road is asked for the answer of the question",
  answerBody.contains("RemoteDNS.answer("), true)

// The gate is the message and not the address. It is in the function that
// turns the answer of the road into the answer of the program.
let countingBody = body(of: dnsProviderSource, after: "private func theAnswerOfTheOtherSideOfTheWorld(")
t("the road is asked whether the message that came back is a response",
  countingBody.contains("DNSParser.remoteAnswer(answer)"), true)
t("the answer is not thrown away when the parser says nothing about it",
  !countingBody.contains("DNSParser.parse(answer)"), true)

// Nothing between the gate and the return may throw the answer away: the
// answer of the road has to go back to the program even when it carries no
// address.
if let gate = countingBody.range(of: "DNSParser.remoteAnswer(answer)") {
    var after = String(countingBody[gate.upperBound...])
    // the guard of the gate itself is allowed to say no: the road said
    // nothing at all, and that is the one way out of this function that does
    // not write an answer back.
    if let gateElse = after.range(of: "else { return nil }") {
        after = String(after[gateElse.upperBound...])
    }
    if let back = after.range(of: "return answer") {
        let between = String(after[after.startIndex..<back.lowerBound])
        t("the answer of the road is not thrown away on the way back",
          !between.contains("return nil"), true)
    } else {
        t("the answer of the road is written back", false, true)
    }
} else {
    t("the answer of the road is written back", false, true)
}

// The gate of the whole thing: the provider has to ask the road of the other
// side of the world at all, and it has to write back what came back.
//
// The answer comes back through the completion now: the question is not
// waited for where it is asked, and the answer of the road is given to the
// program when it is there.
t("the answer of the road of the other side of the world goes back to the program",
  flat.contains("answerRemotely(response: response, excluded: excluded)")
    && flat.contains("if let answered { completion(answered) return }"), true)

// The tunnel has to be named in the log.
//
// A datagram that was lost is a datagram that was lost on one of the tunnels,
// and a log that does not say which one cannot say which of the roads is the
// broken one. There are two tunnels on this machine, and the two are very
// different: the one on 9991 answered in 150 ms and the one on 7991 took
// 700 ms on the twenty third of November 2026.
let relaySource = (try? String(contentsOf: extensionDir.appendingPathComponent("Socks5UDPRelay.swift"),
                                 encoding: .utf8)) ?? ""
t("the source of the socks5 relay is there", !relaySource.isEmpty, true)
t("the relay says which tunnel a lost datagram went through",
  relaySource.contains("no answer for \\(destination):\\(port) in time through \\(endpoint.safeLabel)"), true)
t("the relay says which tunnel a datagram that went out went through",
  relaySource.contains("went out through \\(endpoint.safeLabel)"), true)

if fails == 0 {
    print("dns remote answer of the road tests: ALL PASS")
} else {
    print("dns remote answer of the road tests:", fails, "FAILED")
    exit(1)
}
