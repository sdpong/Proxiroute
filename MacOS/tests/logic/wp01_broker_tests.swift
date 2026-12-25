// WP01: the loopback broker for the DNS relay credentials. Compiled as
// main.swift by run.sh; only shared sources are needed.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) {
    if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") }
}

let descriptor = DNSRelayBrokerDescriptor(brokerPort: 45678, token: "abc", count: 2)
let descriptorJSON = try! JSONEncoder().encode(descriptor)
let descriptorBack = try! JSONDecoder().decode(DNSRelayBrokerDescriptor.self, from: descriptorJSON)
t("broker descriptor round trips", descriptorBack == descriptor)
t("broker descriptor is valid", descriptor.isValid)
t("broker descriptor refuses an empty token", !DNSRelayBrokerDescriptor(brokerPort: 1, token: "", count: 0).isValid)
t("broker descriptor refuses port zero", !DNSRelayBrokerDescriptor(brokerPort: 0, token: "t", count: 0).isValid)
let legacyObject = try! JSONDecoder().decode(DNSRelayBrokerDescriptor.self, from: Data(#"{"brokerPort":1234,"token":"t"}"#.utf8))
t("broker descriptor defaults version and count", legacyObject.version == 1 && legacyObject.count == 0)
t("token comparison accepts equal strings", DNSRelayBrokerWire.constantTimeEqual("token-123", "token-123"))
t("token comparison rejects different strings", !DNSRelayBrokerWire.constantTimeEqual("token-123", "token-124"))
t("token comparison rejects a different length", !DNSRelayBrokerWire.constantTimeEqual("token", "token-1"))

let server = DNSRelayBrokerServer()
let published = server.start()
t("the broker starts on a loopback port", published?.brokerPort ?? 0 > 0)
t("the broker has a random token", (published?.token.count ?? 0) >= 32)
let payload = Data(#"[{"id":"p1","host":"127.0.0.1","port":1080,"username":"u","password":"secret"}]"#.utf8)
server.update(payload: payload)
let fetched = DNSRelayBrokerClient.fetch(descriptor: published!)
t("the broker returns the relay list", fetched == payload)
t("the returned list carries the secret", (String(data: fetched ?? Data(), encoding: .utf8) ?? "").contains("secret"))
let wrong = DNSRelayBrokerDescriptor(brokerPort: published!.brokerPort, token: "wrong-token", count: 1)
t("the broker refuses a wrong token", DNSRelayBrokerClient.fetch(descriptor: wrong, timeout: 0.2) == nil)
t("the client refuses an invalid descriptor",
  DNSRelayBrokerClient.fetch(descriptor: DNSRelayBrokerDescriptor(brokerPort: 0, token: "t", count: 0)) == nil)
let updated = Data(#"[{"id":"p2","host":"127.0.0.1","port":1081,"username":"u2","password":"secret2"}]"#.utf8)
server.update(payload: updated)
t("updating the list changes what the broker serves", DNSRelayBrokerClient.fetch(descriptor: published!) == updated)
server.stop()
t("a stopped broker does not answer", DNSRelayBrokerClient.fetch(descriptor: published!, timeout: 0.2) == nil)
server.stop()

print(fails == 0 ? "wp01 broker tests: ALL PASS" : "wp01 broker tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
