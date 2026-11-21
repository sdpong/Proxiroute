// The name a proxy server is told about a destination (ProxyTargetName).
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ got: String?, _ expected: String?) {
    if got != expected { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") }
}
func tb(_ name: String, _ got: Bool, _ expected: Bool) { if got != expected { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// the policies the four settings make
func systemPolicy() -> DNSPolicy {
    var p = DNSPolicy()
    p.mode = .system
    return p
}
func localPolicy() -> DNSPolicy {
    var p = DNSPolicy()
    p.mode = .local
    return p
}
func remotePolicy() -> DNSPolicy {
    var p = DNSPolicy()
    p.mode = .remote
    return p
}
func leakPolicy() -> DNSPolicy {
    var p = DNSPolicy()
    p.mode = .system
    p.leakProtection = true
    return p
}
func excludedPolicy(_ name: String) -> DNSPolicy {
    var p = DNSPolicy()
    p.mode = .remote
    p.excludedDomains = [name]
    return p
}

let ip = "108.160.170.44"
let fresh = (name: "accounts.binance.com", age: 10.0)
let old = (name: "accounts.binance.com", age: 845.0)

// The destination is a name already: it goes as it is, and nothing is decided.
t("a name as the destination is left alone",
  ProxyTargetName.decide(destination: "accounts.binance.com", newest: fresh, policy: remotePolicy(), sendDomain: true),
  nil)
t("an ipv6 destination is named as well",
  ProxyTargetName.decide(destination: "2606:4700::1111", newest: (name: "api.binance.com", age: 900.0), policy: remotePolicy(), sendDomain: true),
  "api.binance.com")

// The remote mode says the proxy server resolves the name. The answer of this
// machine is then not used at all, so how old it is does not matter.
t("the remote mode sends a fresh name",
  ProxyTargetName.decide(destination: ip, newest: fresh, policy: remotePolicy(), sendDomain: true),
  "accounts.binance.com")
t("the remote mode sends an old name too",
  ProxyTargetName.decide(destination: ip, newest: old, policy: remotePolicy(), sendDomain: true),
  "accounts.binance.com")
t("the remote mode sends the name even when the proxy does not ask for it",
  ProxyTargetName.decide(destination: ip, newest: fresh, policy: remotePolicy(), sendDomain: false),
  "accounts.binance.com")

// The leak protection says the proxy server resolves the name, whatever the
// mode says.
t("the leak protection sends an old name",
  ProxyTargetName.decide(destination: ip, newest: old, policy: leakPolicy(), sendDomain: false),
  "accounts.binance.com")

// The local mode says the proxy server must not resolve names.
t("the local mode sends the address",
  ProxyTargetName.decide(destination: ip, newest: fresh, policy: localPolicy(), sendDomain: true),
  nil)
t("the local mode sends the address even when the rule named a domain",
  ProxyTargetName.decide(destination: ip, matchedByRule: "accounts.binance.com", newest: fresh, policy: localPolicy(), sendDomain: true),
  nil)

// The system mode leaves the question to the setting of the proxy, and there
// the name is only sent while the answer is fresh.
t("the system mode sends a fresh name when the proxy asks for it",
  ProxyTargetName.decide(destination: ip, newest: fresh, policy: systemPolicy(), sendDomain: true),
  "accounts.binance.com")
t("the system mode sends the address when the proxy does not ask for a name",
  ProxyTargetName.decide(destination: ip, newest: fresh, policy: systemPolicy(), sendDomain: false),
  nil)
t("the system mode does not send a name whose answer is old",
  ProxyTargetName.decide(destination: ip, newest: old, policy: systemPolicy(), sendDomain: true),
  nil)
t("the system mode sends a name that is exactly at the limit",
  ProxyTargetName.decide(destination: ip, newest: (name: "accounts.binance.com", age: 300.0), policy: systemPolicy(), sendDomain: true),
  "accounts.binance.com")
t("the system mode does not send a name that is past the limit",
  ProxyTargetName.decide(destination: ip, newest: (name: "accounts.binance.com", age: 300.1), policy: systemPolicy(), sendDomain: true),
  nil)

// The name a rule matched is the name the traffic is about. It is sent even
// when the answer behind it is old, and it wins over the name of the map.
t("the name a rule matched is sent, however old the answer is",
  ProxyTargetName.decide(destination: ip, matchedByRule: "accounts.binance.com", newest: old, policy: systemPolicy(), sendDomain: true),
  "accounts.binance.com")
t("the name a rule matched wins over the newest name of the map",
  ProxyTargetName.decide(destination: ip, matchedByRule: "api.binance.com", newest: (name: "cdn.binance.com", age: 5.0), policy: systemPolicy(), sendDomain: true),
  "api.binance.com")
t("the name a rule matched is not sent when the proxy does not ask for a name",
  ProxyTargetName.decide(destination: ip, matchedByRule: "accounts.binance.com", newest: fresh, policy: systemPolicy(), sendDomain: false),
  nil)

// A name that is on the exclusion list never becomes a proxy destination.
t("an excluded name is not sent",
  ProxyTargetName.decide(destination: ip, newest: (name: "secret.example.com", age: 5.0), policy: excludedPolicy("secret.example.com"), sendDomain: true),
  nil)
t("an excluded name is not sent even when a rule matched it",
  ProxyTargetName.decide(destination: ip, matchedByRule: "secret.example.com", newest: fresh, policy: excludedPolicy("secret.example.com"), sendDomain: true),
  nil)

// A name comes out of a dns packet: only a plain one may go to a proxy.
t("a name with a space in it is never sent",
  ProxyTargetName.decide(destination: ip, newest: (name: "bad name.com", age: 5.0), policy: remotePolicy(), sendDomain: true),
  nil)
t("a name with a newline in it is never sent",
  ProxyTargetName.decide(destination: ip, matchedByRule: "example.com\r\nHost: evil", newest: fresh, policy: remotePolicy(), sendDomain: true),
  nil)
t("an address is not a name",
  ProxyTargetName.decide(destination: ip, newest: (name: "1.2.3.4", age: 5.0), policy: remotePolicy(), sendDomain: true),
  nil)

// Nothing is known about the destination: the address is sent.
t("no name at all sends the address",
  ProxyTargetName.decide(destination: ip, newest: nil, policy: remotePolicy(), sendDomain: true),
  nil)
t("no name at all sends the address, rule or not",
  ProxyTargetName.decide(destination: ip, matchedByRule: nil, newest: nil, policy: systemPolicy(), sendDomain: true),
  nil)

print(fails == 0 ? "proxytargetname tests: ALL PASS" : "proxytargetname tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
