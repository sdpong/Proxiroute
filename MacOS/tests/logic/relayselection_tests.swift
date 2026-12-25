// The proxies a dns question may go through.
//
// The list of a profile holds every proxy it ever knew. Most of them are in no
// rule at all: the traffic of the machine does not go through them, and a dns
// question is traffic.
//
// So the servers the dns proxy may use are the ones the rules name - and a
// proxy that no rule names is not one of them, whether it is there or not.
//
// The rule is in one place (RelaySelection in shared/), and the app and the
// extension build their list with it.
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// a proxy of a profile
func proxy(_ id: String, _ type: String = "socks5", _ host: String = "127.0.0.1", _ port: Int = 1080) -> RelaySelection.Proxy {
    RelaySelection.Proxy(id: id, type: type, host: host, port: port, username: "", password: "")
}

// MARK: - the rule: the ids the actions name

let known: Set<String> = ["122", "108", "117", "125"]

t("a rule that names a proxy names that proxy",
  RelaySelection.proxyIds(actions: ["108"], chains: [:], among: known) == ["108"])
t("a rule that names a chain names the way out of the chain",
  RelaySelection.proxyIds(actions: ["chain:126"], chains: ["126": ["125", "117"]], among: known) == ["117"])
t("a proxy that no rule names is not in the list",
  !RelaySelection.proxyIds(actions: ["108"], chains: [:], among: known).contains("122"))
t("a name that is no proxy is not in the list",
  RelaySelection.proxyIds(actions: ["DIRECT", "BLOCK"], chains: [:], among: known).isEmpty)
t("a chain that does not exist names no proxy",
  RelaySelection.proxyIds(actions: ["chain:999"], chains: [:], among: known).isEmpty)
t("the way out of a chain that is not there names no proxy",
  RelaySelection.proxyIds(actions: ["chain:9"], chains: ["9": ["999"]], among: known).isEmpty)
t("an empty action names no proxy",
  RelaySelection.proxyIds(actions: [""], chains: [:], among: known).isEmpty)
t("two rules that name the same proxy name it once",
  RelaySelection.proxyIds(actions: ["108", "108"], chains: [:], among: known) == ["108"])
t("the rules of two chains name both ways out",
  RelaySelection.proxyIds(actions: ["chain:126", "chain:127"],
                           chains: ["126": ["125", "117"], "127": ["108"]],
                           among: known) == ["117", "108"])

// MARK: - the list the dns proxy is given

// The proxies of a profile: one that a rule names, one that no rule names,
// one that is not socks5, and the way out of a chain.
let proxies = [
    proxy("108", "socks5", "127.0.0.1", 1080),
    proxy("122", "socks5", "127.0.0.1", 10080),
    proxy("55", "http", "127.0.0.1", 8080),
    proxy("125", "socks5", "127.0.0.1", 10808)
]
let chains = ["126": ["125"]]

// the ports of the list, so that the checks can talk about what they see
func ports(_ list: [[String: Any]]) -> Set<Int> {
    var out = Set<Int>()
    for item in list {
        if let port = item["port"] as? Int { out.insert(port) }
    }
    return out
}

// a rule that names a proxy
let byRule = RelaySelection.wire(proxies, chains: chains, actions: ["108"])
t("a proxy that no rule names is not on the list", !ports(byRule).contains(10080))
t("the proxy a rule names is on the list", ports(byRule).contains(1080))
t("a proxy that is not socks5 is not on the list", !ports(byRule).contains(8080))

// a rule that names a chain
let byChain = RelaySelection.wire(proxies, chains: chains, actions: ["chain:126"])
t("the way out of a chain is on the list", ports(byChain).contains(10808))
t("a proxy that no rule names is not on the list of a chain either", !ports(byChain).contains(10080))

// no rule at all
let byNothing = RelaySelection.wire(proxies, chains: chains, actions: [])
t("a list that no rule asks for is empty", byNothing.isEmpty)

// MARK: - the two places that build the list

// The list is built in two places: the app writes it into the configuration
// of the dns proxy, and the extension writes it into the container the dns
// proxy reads it back from.
//
// A list that is built in one place and not in the other is a list that says
// one thing in the window before the tunnel comes up and another thing after
// it, and the dns proxy is running all the time.
func source(of folder: String?, _ file: String) -> String {
    guard let folder else { return "" }
    let url = URL(fileURLWithPath: folder).appendingPathComponent(file)
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
}

let extensionSource = source(of: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"], "AppProxyProvider.swift")
t("the extension builds the list of the dns proxy with the rules",
  extensionSource.contains("RelaySelection.wire"))
let appSource = source(of: ProcessInfo.processInfo.environment["PROXIRoute_APP"], "ProxiRouteViewModel.swift")
// WP01: the passwords no longer travel in the DNS provider configuration
// (the system stores it); the tunnel provider serves the relay list on a
// loopback broker and the DNS provider fetches it from there.
t("the app no longer puts the relay passwords into the DNS provider configuration",
  !appSource.contains("dnsRelays"))

if fails > 0 {
    print("relay selection tests: \(fails) FAILED")
    exit(1)
} else {
    print("relay selection tests: ALL PASS")
}
