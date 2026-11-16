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
    if got != expected { fails += 1; print("FAIL", name) }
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

if fails == 0 {
    print("dns remote answer tests: ALL PASS")
} else {
    print("dns remote answer tests:", fails, "FAILED")
    exit(1)
}
