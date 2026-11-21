// DNSCache: the answers that are kept, for how long, and the ones that are
// not kept at all.
//
// The cache had no test of its own until now: every test of the list ran
// without it, and the table of the design - a good answer for a hundred and
// twenty seconds, a failure for five, a name that does not exist for none
// of it - was a table in a document and not a thing that was checked.
//
// The times are not written down in this file: they are asked of the cache
// itself, and they are said out loud in the name of every check, so that the
// book of the tests knows them too.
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

// a query for one name and one kind of record
func query(_ name: String, type: UInt16 = 1) -> Data {
    var bytes = header(id: 0x1234, flags: 0x0100, qd: 1, an: 0)
    bytes += wireName(name)
    bytes += [UInt8(type >> 8), UInt8(type & 0xFF), 0x00, 0x01]   // QTYPE, QCLASS IN
    return Data(bytes)
}

// a response that answers the query with an A record
func goodAnswer(_ name: String, ipv4: String = "203.0.113.7", ttl: UInt32 = 60) -> Data {
    var bytes = header(id: 0x1234, flags: 0x8180, qd: 1, an: 1)
    bytes += wireName(name)
    bytes += [0x00, 0x01, 0x00, 0x01]
    bytes += [0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01]
    bytes += [UInt8(ttl >> 24), UInt8(ttl >> 16), UInt8(ttl >> 8), UInt8(ttl & 0xFF)]
    bytes += [0x00, 0x04]
    bytes += ipv4.split(separator: ".").compactMap { UInt8($0) }
    return Data(bytes)
}

// the key of a question, or nothing when the question is not one
func key(_ name: String, type: UInt16 = 1) -> String? {
    return DNSCache.key(for: query(name, type: type))
}

// ------------------------------------------------------------------ the key of a question

t("the key of a question is the name and the kind", key("a.example.com") == "a.example.com|1")
t("the kind of the record is part of the key", key("a.example.com", type: 28) == "a.example.com|28")
t("two kinds of one name are two different keys",
  key("a.example.com") != key("a.example.com", type: 28))
t("the name in the key is lower cased", key("A.Example.COM") == "a.example.com|1")
t("a buffer that is not a question has no key", DNSCache.key(for: Data([0x01, 0x02])) == nil)

// ------------------------------------------------------------------ a good answer

DNSCache.clear()
let good = key("good.example.com")!
let goodBytes = goodAnswer("good.example.com")
DNSCache.remember(goodBytes, for: good, now: 1000)
t("a good answer is kept", DNSCache.answer(for: good, now: 1000) == goodBytes)
t("a good answer is kept for \(Int(DNSCache.ttl)) seconds",
  DNSCache.answer(for: good, now: 1000 + DNSCache.ttl - 1) == goodBytes)
t("a good answer is not kept after \(Int(DNSCache.ttl)) seconds",
  DNSCache.answer(for: good, now: 1000 + DNSCache.ttl) == nil)
t("an answer that is out of date is gone, and not stale",
  DNSCache.answer(for: good, now: 1000 + DNSCache.ttl + 1) == nil)

// the kinds of a name do not answer for one another
DNSCache.clear()
let one = key("both.example.com")!
let twentyEight = key("both.example.com", type: 28)!
DNSCache.remember(goodAnswer("both.example.com"), for: one, now: 2000)
t("an answer of one kind does not answer another kind",
  DNSCache.answer(for: twentyEight, now: 2000) == nil)

// ------------------------------------------------------------------ a failure

DNSCache.clear()
let failed = key("failed.example.com")!
DNSCache.remember(DNSParser.serverFailure(query("failed.example.com"))!, for: failed, now: 3000)
t("a failure is kept for \(Int(DNSCache.failureTTL)) seconds",
  DNSCache.answer(for: failed, now: 3000 + DNSCache.failureTTL - 1) != nil)
t("a failure is not kept after \(Int(DNSCache.failureTTL)) seconds",
  DNSCache.answer(for: failed, now: 3000 + DNSCache.failureTTL) == nil)

// The failure that both sides of the program make is kept by one call.
//
// The extension kept it and the app of the gateway mode did not, and the
// difference was not in the design: one side remembered the answer it had
// already made, and the other one threw it away. The same question asked
// twice in a few seconds paid the whole wait of the closed road again, on
// the app side only.
DNSCache.clear()
let both = query("bothsides.example.com")
let bothKey = key("bothsides.example.com")!
DNSCache.rememberFailure(DNSParser.serverFailure(both)!, for: both, now: 1000)
t("the failure that both sides make is kept", DNSCache.answer(for: bothKey, now: 1000) != nil)
t("the failure that both sides make is kept for \(Int(DNSCache.failureTTL)) seconds",
  DNSCache.answer(for: bothKey, now: 1000 + DNSCache.failureTTL - 1) != nil)
t("the failure that both sides make is not kept for long",
  DNSCache.answer(for: bothKey, now: 1000 + DNSCache.failureTTL) == nil)

// ------------------------------------------------------------------ the time the answer says

// The cache keeps an answer for its own time, and not for the time the
// answer says.
//
// The record of an answer carries the time it is good for, and the cache
// does not look at it: an answer that says "I am good for sixty seconds" is
// kept for the hundred and twenty seconds of the cache. That is what the
// design says, and it is said out loud here so that a change of it is a
// change that is seen.
DNSCache.clear()
let shortLived = key("shortlived.example.com")!
DNSCache.remember(goodAnswer("shortlived.example.com", ttl: 30), for: shortLived, now: 7000)
t("an answer that says it is good for 30 seconds is kept for \(Int(DNSCache.ttl)) seconds",
  DNSCache.answer(for: shortLived, now: 7000 + DNSCache.ttl - 1) != nil)
t("the time the answer says is not the time the cache keeps",
  DNSCache.answer(for: shortLived, now: 7000 + 30) != nil)

// ------------------------------------------------------------------ a name that does not exist

DNSCache.clear()
let nothing = key("nothing.example.com")!
DNSCache.remember(DNSParser.nameError(query("nothing.example.com"))!, for: nothing, now: 4000)
t("a name that does not exist is not kept at all",
  DNSCache.answer(for: nothing, now: 4000) == nil)
t("a name that does not exist is not kept a moment later either",
  DNSCache.answer(for: nothing, now: 4000 + 1) == nil)

// ------------------------------------------------------------------ the counters

DNSCache.clear()
let counted = key("counted.example.com")!
_ = DNSCache.answer(for: counted, now: 5000)
DNSCache.remember(goodAnswer("counted.example.com"), for: counted, now: 5000)
_ = DNSCache.answer(for: counted, now: 5000)
_ = DNSCache.answer(for: counted, now: 5000)
let counted_ = DNSCache.statistics()
t("the cache says how many answers it gave out of itself", counted_.hits == 2)
t("the cache says how many questions had to go to the network", counted_.misses == 1)

// ------------------------------------------------------------------ the answers are forgotten

DNSCache.clear()
let forgotten = key("forgotten.example.com")!
DNSCache.remember(goodAnswer("forgotten.example.com"), for: forgotten, now: 6000)
DNSCache.clear()
// the counters are read before the next question, because a question that
// finds nothing is a miss, and it would say so
let afterClear = DNSCache.statistics()
t("the counters are forgotten too", afterClear.hits == 0 && afterClear.misses == 0)
t("the answers are forgotten", DNSCache.answer(for: forgotten, now: 6000) == nil)

// ------------------------------------------------------------------ the limit of the cache

DNSCache.clear()
var full: [String] = []
for i in 0..<DNSCache.limit {
    let name = "n\(i).example.com"
    let k = key(name)!
    full.append(k)
    // every answer of this one expires later than the one before it, so the
    // oldest of them is the one that goes
    DNSCache.remember(goodAnswer(name), for: k, now: 10000 + TimeInterval(i))
}
let oneMore = key("onemore.example.com")!
DNSCache.remember(goodAnswer("onemore.example.com"), for: oneMore, now: 10000 + TimeInterval(DNSCache.limit))
t("the cache keeps at most \(DNSCache.limit) answers",
  DNSCache.answer(for: full[full.count - 1], now: 10000) != nil)
t("the oldest answer is the one that goes when the cache is full",
  DNSCache.answer(for: full[0], now: 10000) == nil)
t("the answer that came last is kept", DNSCache.answer(for: oneMore, now: 10000) != nil)

if fails == 0 { print("the cache of the answers: ALL PASS") } else { exit(1) }
