// The lines of the extension that name a proxy.
//
// The log of the machine must not hold the address of a remote proxy, so every
// line that says which proxy a connection went through names it by its id.
// The extension writes that id in one place, so that the two sides cannot
// drift apart.
//
// The extension is not compiled as a whole by the runner, so these tests read
// its source and ask what it says.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

let extensionDir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? ""
func source(_ name: String) -> String {
    guard let text = try? String(contentsOfFile: extensionDir + "/" + name, encoding: .utf8) else { return "" }
    return text
}

// a piece of a source, from one mark to the next one
func section(of source: String, from start: String, to end: String) -> String {
    guard let a = source.range(of: start),
          let b = source.range(of: end, range: a.upperBound..<source.endIndex) else { return "" }
    return String(source[a.lowerBound..<b.lowerBound])
}

let provider = source("AppProxyProvider.swift")
t("the source was found", !provider.isEmpty)

// the one place that writes the id
let helper = section(of: provider, from: "private func proxyIdLabel(", to: "\n    }\n")
t("the helper that names a proxy by its id was found", !helper.isEmpty)
t("the helper says the proxy and its id",
  helper.contains("\"the proxy \\(id)\""))

// the label of a chain
let chainLabelBody = section(of: provider, from: "private func chainLabel(", to: "\n    }\n")
t("the label of a chain was found", !chainLabelBody.isEmpty)
t("the label of a chain names every proxy by its id",
  chainLabelBody.contains("proxyIdLabel($0.id)"))
t("the label of a chain does not name a proxy by its address",
  !chainLabelBody.contains("proxyLabel($0.config)"))

// the hop that a chain is walked without
t("the hop that is left out is named by its id",
  provider.contains(".map { proxyIdLabel($0.id) }"))
t("the hop that is left out is not named by its address",
  !provider.contains("$0.config.host + \":\" + String($0.config.port)"))

// the connection line of a rule that points straight at a proxy
t("the connection line of a rule that names a proxy says its id",
  provider.contains("proxy: proxyIdLabel(action), rule: decidingRuleId"))
t("the connection line of a rule that names a proxy does not say its address",
  !provider.contains("proxy: proxyLabel(config), rule: decidingRuleId"))

// the udp way
t("the counter of the udp way counts by the id",
  provider.contains("self.countConnection(proxy: self.proxyIdLabel(action))"))
t("the udp association carries the id",
  provider.contains("proxyLabel: self.proxyIdLabel(action),"))
t("the udp way does not carry the address of the proxy",
  !provider.contains("self.proxyLabel(socks5Config)"))

// no connection is counted by the address of a proxy: the totals of the
// proxies are written to the unified log, and the key of a counter is what
// is written there
let counted = provider.split(separator: "\n").filter { $0.contains("countConnection(proxy:") }
t("the places that count a connection were found", !counted.isEmpty)
t("no connection is counted by the address of a proxy",
  !counted.contains { $0.contains("proxyLabel(") })

// the address of a proxy is written in one place only: the map of the names
// that the messages of the channel carry.  The log of the machine does not
// get it.
let addressWriters = provider.split(separator: "\n").filter {
    $0.contains("proxyLabel(") && !$0.contains("func proxyLabel(")
}
t("the places that write the address of a proxy were found", !addressWriters.isEmpty)
t("the map of the names is the only one of them",
  addressWriters.count == 1 && addressWriters[0].contains("out[id] = proxyLabel(config)"))

print(fails == 0 ? "proxy id label tests: ALL PASS" : "proxy id label tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
