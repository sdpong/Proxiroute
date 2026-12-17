// The name of a proxy in the messages of the provider channel.
//
// The log of the machine carries the id of a proxy and not its address: the
// log is read by other people sometimes.  The messages of the channel are not
// that log: they are asked for and answered at once, and they are shown in
// the window and in the terminal, where the name of the proxy has always been
// shown.  So the extension turns the id back into the name when it answers.
//
// The extension is not compiled as a whole by the runner, so this test reads
// its source and asks what it says.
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

// the answer of the log
let getLogs = section(of: provider, from: "case \"getLogs\":", to: "case \"setTrafficLogging\":")
t("the answer of the log was found", !getLogs.isEmpty)
t("the proxy of a connection is named on the way out",
  getLogs.contains("toDict(resolve: proxyNameForDisplay)"))

// the answer of the flows
let getFlows = section(of: provider, from: "case \"getFlows\":", to: "case \"killFlow\":")
t("the answer of the flows was found", !getFlows.isEmpty)
t("the proxy of a flow is named on the way out",
  getFlows.contains("proxyNameForDisplay(flow.proxy)"))

// the name itself
let resolver = section(of: provider, from: "private func proxyNameForDisplay", to: "\n    }\n")
t("the resolver was found", !resolver.isEmpty)
t("the resolver uses the shared name of a proxy",
  resolver.contains("ProxyLabelText.resolved"))
let names = section(of: provider, from: "private func proxyNamesById", to: "\n    }\n")
t("the map of the names was found", !names.isEmpty)
t("the map is built from the list of the proxies of the extension",
  names.contains("storedProxyConfigs") && names.contains("proxyLabel("))

print(fails == 0 ? "channel proxy name tests: ALL PASS" : "channel proxy name tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
