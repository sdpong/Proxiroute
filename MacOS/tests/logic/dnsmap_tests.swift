// DNSMapStore: lookups, newest-first, the 5 minute name age, caps, hostname safety. Compiled as main.swift by run.sh.
import Foundation

// The map is mirrored to a file so that the two providers can share it even
// when they are in two processes. The tests use a file of their own, so that
// they never touch the one the extension is using.
let mirrorFile = NSTemporaryDirectory() + "proxiroute-dnsmap-tests-\(ProcessInfo.processInfo.processIdentifier).json"
setenv("PROXIRoute_DNSMAP_FILE", mirrorFile, 1)
defer { try? FileManager.default.removeItem(atPath: mirrorFile) }

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }
let s = DNSMapStore.shared
s.clear()

s.record(domain: "A.Example.com", ips: ["1.1.1.1", "2606::1"], now: 100)
t("lookup is lowercased", s.domains(forIP: "1.1.1.1") == ["a.example.com"])
t("ipv6 key", s.domains(forIP: "2606::1") == ["a.example.com"])
s.record(domain: "b.example.com", ips: ["1.1.1.1"], now: 110)
t("newest first", s.domains(forIP: "1.1.1.1") == ["b.example.com", "a.example.com"])
s.record(domain: "a.example.com", ips: ["1.1.1.1"], now: 120)
t("seen again becomes newest without a duplicate", s.domains(forIP: "1.1.1.1") == ["a.example.com", "b.example.com"])
for i in 0..<20 { s.record(domain: "d\(i).test", ips: ["9.9.9.9"], now: 200) }
t("at most 8 names per ip, newest kept", s.domains(forIP: "9.9.9.9").count == 8 && s.domains(forIP: "9.9.9.9").first == "d19.test")
for i in 0..<3000 { s.record(domain: "x\(i).test", ips: ["10.\(i / 250).\(i % 250).1"], now: 300) }
t("map stays bounded, oldest evicted", s.domains(forIP: "10.0.0.1").isEmpty)
t("newest entries kept", s.domains(forIP: "10.11.249.1") == ["x2999.test"])
s.clear()
t("clear empties the map", s.domains(forIP: "1.1.1.1").isEmpty)

// the name handed to a proxy (Let proxy resolve DNS)
s.record(domain: "a.example.com", ips: ["1.1.1.1"], now: 100)
s.record(domain: "b.example.com", ips: ["1.1.1.1"], now: 110)
t("newest name wins", s.latestDomain(forIP: "1.1.1.1", maxAge: 300, now: 120) == "b.example.com")
t("still good at exactly 300 seconds", s.latestDomain(forIP: "1.1.1.1", maxAge: 300, now: 410) == "b.example.com")
t("expired after 300 seconds", s.latestDomain(forIP: "1.1.1.1", maxAge: 300, now: 411) == nil)
s.record(domain: "a.example.com", ips: ["1.1.1.1"], now: 500)
t("a fresh answer refreshes the age", s.latestDomain(forIP: "1.1.1.1", maxAge: 300, now: 600) == "a.example.com")
t("unknown address gives nil so the caller sends the ip", s.latestDomain(forIP: "8.8.4.4", maxAge: 300, now: 600) == nil)

// the newest name of an address and the age of the answer behind it.
//
// The name is there whatever the age of the answer: a rule that says
// "*.binance.com" is matched on it long after the answer came, and the proxy
// that carries the traffic has to be told the same name.
t("the newest name is there with its age", s.newestDomain(forIP: "1.1.1.1", now: 600)?.name == "a.example.com")
t("the age of the answer is told too", s.newestDomain(forIP: "1.1.1.1", now: 600)?.age == 100)
t("the newest name is there even when the answer is old", s.newestDomain(forIP: "1.1.1.1", now: 5000)?.name == "a.example.com")
t("the age grows with the time", s.newestDomain(forIP: "1.1.1.1", now: 5000)?.age == 4500)
t("an unknown address has no newest name", s.newestDomain(forIP: "8.8.4.4", now: 600) == nil)

// the same address can be written in more than one way. the dns answer spells
// an ipv6 address out in full, the flow spells it the short way, and both have
// to become the same key or the map is never found again
t("an ipv6 address is written the short way", DNSMapStore.canonicalAddress("fd00:696e:0:0:0:ffff:0:38") == "fd00:696e::ffff:0:38")
t("an ipv6 address stays the same when it is already short", DNSMapStore.canonicalAddress("fd00:696e::ffff:0:38") == "fd00:696e::ffff:0:38")
t("an ipv4 address is left alone", DNSMapStore.canonicalAddress("0.0.0.56") == "0.0.0.56")
t("an empty address is left alone", DNSMapStore.canonicalAddress("  ") == "")
s.record(domain: "api.dia.es", ips: ["fd00:696e:0:0:0:ffff:0:38"], now: 2000)
t("the map is found with the short form", s.latestDomain(forIP: "fd00:696e::ffff:0:38", maxAge: 300, now: 2000) == "api.dia.es")
t("the map is found with the long form", s.latestDomain(forIP: "fd00:696e:0:0:0:ffff:0:38", maxAge: 300, now: 2000) == "api.dia.es")
s.record(domain: "api.dia.es", ips: ["0.0.0.56"], now: 2000)
t("a fake ipv4 address is found", s.latestDomain(forIP: "0.0.0.56", maxAge: 300, now: 2000) == "api.dia.es")
t("the newest name of an ipv6 address is found as well", s.newestDomain(forIP: "fd00:696e::ffff:0:38", now: 2000)?.name == "api.dia.es")
t("the newest name of an ipv6 address has its age", s.newestDomain(forIP: "fd00:696e::ffff:0:38", now: 2100)?.age == 100)

// names come out of DNS packets, only plain host names may reach a proxy
let good = ["example.com", "a-b.c_d.example.org", "xn--bcher-kva.example", "localhost", "a"]
let bad = ["", "exa mple.com", "example.com\r\nHost: evil", "exam\u{0}ple.com", "ex\u{e9}ample.com", ".example.com", "example.com.",
           "1.2.3.4", "::1", "example.com:443", "a/b.com", "a@b.com", String(repeating: "a", count: 254)]
for g in good { t("safe name: \(g)", DNSMapStore.isSafeHostname(g)) }
for b in bad { t("unsafe name rejected: \(b.debugDescription.prefix(28))", !DNSMapStore.isSafeHostname(b)) }
s.record(domain: "bad name.com", ips: ["5.5.5.5"], now: 1000)
t("an unsafe newest name is never returned", s.latestDomain(forIP: "5.5.5.5", maxAge: 300, now: 1001) == nil)
s.record(domain: "1.2.3.4", ips: ["1.2.3.4"], now: 1000)
t("an ip literal is not a name", s.latestDomain(forIP: "1.2.3.4", maxAge: 300, now: 1001) == nil)

// several threads writing and reading at once
let group = DispatchGroup()
for w in 0..<8 {
    DispatchQueue.global().async(group: group) {
        for i in 0..<5000 { s.record(domain: "c\(w).test", ips: ["7.\(w).\(i % 200).1"]); _ = s.domains(forIP: "7.\(w).1.1") }
    }
}
group.wait()

// Two stores that stand for the two processes the providers can end up in.
//
// They share the file and nothing else, and that is the whole point: the dns
// proxy fills its map, the transparent proxy reads the map of the dns proxy,
// and a rule that names a host only matches when the two can see each other.
let writer = DNSMapStore()
let reader = DNSMapStore()
writer.record(domain: "www.okx.com", ips: ["104.18.43.174"], now: 1000)

// the file is written from another thread, so it is waited for
var waited = 0
while !FileManager.default.fileExists(atPath: mirrorFile) && waited < 40 {
    Thread.sleep(forTimeInterval: 0.05)
    waited += 1
}
t("the map is written to the file", FileManager.default.fileExists(atPath: mirrorFile))

Thread.sleep(forTimeInterval: 0.1)
let seen = reader.domains(forIP: "104.18.43.174")
t("the other process sees the name", seen == ["www.okx.com"])
t("the other process sees the age too",
  reader.latestDomain(forIP: "104.18.43.174", maxAge: 300, now: 1100) == "www.okx.com")
t("the other process knows when the name is old",
  reader.latestDomain(forIP: "104.18.43.174", maxAge: 300, now: 1400) == nil)

// the two maps are merged, not replaced: what the reader saw is still there
reader.record(domain: "reader.example.com", ips: ["104.18.43.174"], now: 1050)
writer.record(domain: "writer.example.com", ips: ["104.18.43.174"], now: 1060)
Thread.sleep(forTimeInterval: 1.2)
let merged = reader.domains(forIP: "104.18.43.174")
t("what the reader saw is kept", merged.contains("reader.example.com"))
t("what the writer saw arrives too", merged.contains("www.okx.com"))

// an address that only the writer knows is found by the reader
writer.record(domain: "only-writer.example.com", ips: ["203.0.113.7"], now: 1070)
Thread.sleep(forTimeInterval: 1.2)
t("the other process finds an address it never saw",
  reader.domains(forIP: "203.0.113.7").contains("only-writer.example.com"))

// the file is removed when the map is wiped: it holds the names of the sites
// that were visited
reader.clear()
t("clearing removes the file", !FileManager.default.fileExists(atPath: mirrorFile))

print(fails == 0 ? "dns map tests: ALL PASS" : "dns map tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
