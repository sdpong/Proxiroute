// DNSRelayStore: the list of the servers the dns proxy may use to reach a
// resolver that is somewhere else.
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

let local = Socks5RelayEndpoint(host: "127.0.0.1", port: 9991, username: "", password: "")
let far = Socks5RelayEndpoint(host: "10.0.0.1", port: 1080, username: "user", password: "secret")

// the list that is published is the list that is there
DNSRelayStore.shared.publish([local, far])
let published = DNSRelayStore.shared.endpoints
t("the list that is published is the list that is there", published.count == 2)
t("the servers keep their address", published.contains(local) && published.contains(far))

// a list that is published again is the list that is there
DNSRelayStore.shared.publish([local])
let replaced = DNSRelayStore.shared.endpoints
t("a list that is published again replaces the old one", replaced == [local])

// The list is read again from the shared container every now and then. A
// container that is not there - a build that is signed ad-hoc has none - must
// not empty the list: the servers are the ones of the profile, and the dns
// proxy provider needs them whether the tunnel is up or not.
Thread.sleep(forTimeInterval: 2.5)
let afterRefresh = DNSRelayStore.shared.endpoints
t("the list survives being read again", afterRefresh == [local])

print(fails == 0 ? "dns relay store tests: ALL PASS" : "dns relay store tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
