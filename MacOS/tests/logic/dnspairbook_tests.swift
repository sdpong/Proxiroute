// The book of the pairs, and the two pairs at a time.
//
// The extension asked one name of every resolver of every server at the same
// time: eight datagrams in the air for every name. The road does not like
// that many questions at once - measured on this machine with the budget of
// the extension, a tenth of the questions are lost when one of them is in the
// air and a quarter of them when eight are - and that was the whole of the
// forty one per cent that the extension counted.
//
// So the extension asks two pairs at a time now, and the pair that answered
// last is asked first. The book of the pairs is what remembers that.
//
// The tests here need no network: the book is a book of numbers, and the
// shape of the change is read out of the sources.
//
// Compiled as main.swift by run.sh.

import Foundation

var fails = 0
func t(_ name: String, _ got: Bool, _ expected: Bool) {
    if got != expected { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") }
}
func ti(_ name: String, _ got: Int, _ expected: Int) {
    if got != expected { fails += 1; print("  FAIL \(name): got \(got), expected \(expected)") }
    else { print("  ok   \(name)") }
}

let server = Socks5RelayEndpoint(host: "127.0.0.1", port: 9991, username: "", password: "")
let other = Socks5RelayEndpoint(host: "127.0.0.1", port: 7991, username: "", password: "")
let pairA = DNSPair(server: server, host: "223.5.5.5", port: 53)
let pairB = DNSPair(server: server, host: "9.9.9.9", port: 53)
let pairC = DNSPair(server: other, host: "223.5.5.5", port: 53)

// The pair is the server and the resolver.
t("a pair is the server and the resolver", pairA != pairC, true)
t("the same server and the same resolver are the same pair",
  DNSPair(server: server, host: "223.5.5.5", port: 53) == pairA, true)
t("another resolver is another pair",
  DNSPair(server: server, host: "8.8.8.8", port: 53) == pairA, false)
t("another port is another pair",
  DNSPair(server: server, host: "223.5.5.5", port: 853) == pairA, false)
t("the name of a pair names the tunnel and the resolver",
  pairA.safeLabel == "\(server.safeLabel) -> 223.5.5.5:53", true)

// The book of the pairs.
DNSPairBook.reset()
ti("a pair that was never asked has no score", DNSPairBook.score(pairA), 0)
t("the order of the pairs that were never asked is the order they came in",
  DNSPairBook.order([pairA, pairB, pairC]) == [pairA, pairB, pairC], true)

DNSPairBook.note(pairB, answered: true)
ti("the pair that answered has a score of one", DNSPairBook.score(pairB), 1)
t("the pair that answered is asked first",
  DNSPairBook.order([pairA, pairB, pairC]).first == pairB, true)

DNSPairBook.note(pairB, answered: false)
ti("a pair that did not answer loses two of its score", DNSPairBook.score(pairB), -1)
t("the pair that did not answer is asked last",
  DNSPairBook.order([pairA, pairB, pairC]).last == pairB, true)

DNSPairBook.note(pairC, answered: false)
ti("a pair that missed twice is below the pairs that were never asked",
  DNSPairBook.score(pairC), -2)
t("the pair that missed twice is asked last",
  DNSPairBook.order([pairA, pairB, pairC]).last == pairC, true)

// The score is held between eight and minus eight, so that a pair that was
// good for a long time does not stay in the first place for ever.
DNSPairBook.reset()
for _ in 0..<30 { DNSPairBook.note(pairB, answered: true) }
ti("the score of a pair that keeps answering is held at eight", DNSPairBook.score(pairB), 8)
for _ in 0..<30 { DNSPairBook.note(pairB, answered: false) }
ti("the score of a pair that keeps missing is held at minus eight", DNSPairBook.score(pairB), -8)
t("a pair that is held at minus eight is asked last",
  DNSPairBook.order([pairA, pairB]).last == pairB, true)

// The pair that answered last is asked first: the tie is broken by the order
// the answers came in.
DNSPairBook.reset()
DNSPairBook.note(pairA, answered: true)
DNSPairBook.note(pairB, answered: true)
t("the pair that answered last is asked first", DNSPairBook.order([pairA, pairB]).first == pairB, true)
DNSPairBook.note(pairA, answered: true)
t("the pair that answered again is asked first", DNSPairBook.order([pairA, pairB]).first == pairA, true)

// The book can be emptied.
DNSPairBook.reset()
ti("the book is empty after a reset", DNSPairBook.score(pairA), 0)
t("the order of the pairs is the order they came in after a reset",
  DNSPairBook.order([pairB, pairA, pairC]) == [pairB, pairA, pairC], true)

// The pairs of the tunnel are counted one by one, so that the loss of the
// tunnel is not one number for the whole of it.
DNSTunnelCosts.shared.note(socket: 0, trip: 0.01, total: 0.02,
                           answered: true, retried: false,
                           pair: "127.0.0.1:9991 -> 223.5.5.5:53")
DNSTunnelCosts.shared.note(socket: 0, trip: 0, total: 0.02,
                           answered: false, retried: false,
                           pair: "127.0.0.1:9991 -> 9.9.9.9:53")
DNSTunnelCosts.shared.note(socket: 0, trip: 0, total: 0.02,
                           answered: true, retried: false,
                           pair: "127.0.0.1:9991 -> 9.9.9.9:53")
let pairs = DNSTunnelCosts.shared.pairsSummary()
t("the pair that answered is said with its two numbers",
  pairs.contains("127.0.0.1:9991 -> 223.5.5.5:53 1 asked, 1 answered"), true)
t("the pair that missed is said with its two numbers",
  pairs.contains("127.0.0.1:9991 -> 9.9.9.9:53 2 asked, 1 answered"), true)
t("the pair that missed the most comes first",
  pairs.hasPrefix("127.0.0.1:9991 -> 9.9.9.9:53"), true)

// The shape of the change in the sources.
let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
let remoteSource = (try? String(contentsOf: extensionDir.appendingPathComponent("RemoteDNS.swift"),
                                 encoding: .utf8)) ?? ""
let relaySource = (try? String(contentsOf: extensionDir.appendingPathComponent("Socks5UDPRelay.swift"),
                                 encoding: .utf8)) ?? ""
let providerSource = (try? String(contentsOf: extensionDir.appendingPathComponent("DNSProxyProvider.swift"),
                                   encoding: .utf8)) ?? ""
t("the source of the remote dns is there", !remoteSource.isEmpty, true)

t("the pairs are asked two at a time",
  remoteSource.contains("private static let pairsAtOnce = 2"), true)
t("the pairs are ordered by the book",
  remoteSource.contains("DNSPairBook.order(RemoteDNS.pairs("), true)
t("the round waits for the slice of the pair",
  remoteSource.contains("RemoteDNS.pairSlice"), true)
t("the book learns which pair answered",
  remoteSource.contains("DNSPairBook.note(pair, answered: result.answer != nil)"), true)
t("the old way of asking every resolver of every server at once is gone",
  remoteSource.contains("for resolver in resolvers {\n                    group.enter()"), false)
t("the relay says which pair the question went through",
  relaySource.contains("pair: \"\\(endpoint.safeLabel) -> \\(destination):\\(port)\""), true)
t("the pairs of the tunnel are counted",
  relaySource.contains("func pairsSummary() -> String"), true)
t("the pairs are written into the status of the provider",
  providerSource.contains("DNS tunnel pairs: "), true)
t("the other side of the world says how many of the questions it answered",
  providerSource.contains("of the questions of the other side of the world were answered"), true)

if fails == 0 {
    print("dns pair book tests: ALL PASS")
} else {
    print("dns pair book tests:", fails, "FAILED")
    exit(1)
}
