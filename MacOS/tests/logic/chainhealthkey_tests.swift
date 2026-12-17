// The key of the health of a hop.
//
// The extension does not write the address of a remote proxy down, so the app
// keys the health of a hop by the id of the proxy and not by its address.
//
// The app and the window of the chains are not compiled by the runner, so
// this test reads their sources and asks what they say.  It checks the shape
// of the program and not the running of it.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

func source(_ name: String, in folder: String) -> String {
    guard let text = try? String(contentsOfFile: folder + "/" + name, encoding: .utf8) else { return "" }
    return text
}

// a piece of a source, from one mark to the next one
func section(of source: String, from start: String, to end: String) -> String {
    guard let a = source.range(of: start),
          let b = source.range(of: end, range: a.upperBound..<source.endIndex) else { return "" }
    return String(source[a.lowerBound..<b.lowerBound])
}

let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
let extensionDir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? ""
let viewModelSource = source("ProxiRouteViewModel.swift", in: appDir)
let chainsViewSource = source("ProxyChainsView.swift", in: appDir)
let providerSource = source("AppProxyProvider.swift", in: extensionDir)
let chainSource = source("ChainHealth.swift", in: extensionDir)

t("the sources were found",
  !viewModelSource.isEmpty && !chainsViewSource.isEmpty && !providerSource.isEmpty && !chainSource.isEmpty)

// MARK: - the extension writes the id of the proxy and not its address

t("the name that is written down is the id of the proxy",
  chainSource.contains("var safeLabel: String")
  && chainSource.contains("return \"the proxy \\(id)\""))
t("the name with the address is still there",
  chainSource.contains("var label: String"))

// every line of the health that is written down goes through that name
let healthLines = providerSource.split(separator: "\n").filter { $0.contains("Chain health:") }
t("the lines of the health that are written down were found", !healthLines.isEmpty)
t("no line of the health names the proxy by its address",
  !healthLines.contains { $0.contains("hop.label") || $0.contains("hop.host") || $0.contains("hop.port") })
t("the name that is written down is the one that holds no address",
  providerSource.contains("let label = hop.safeLabel"))

// MARK: - the app keys the health by the id of the proxy

let healthKeyBody = section(of: viewModelSource, from: "private func healthKey(for label: String)", to: "\n    }\n")
t("the key of the health was found", !healthKeyBody.isEmpty)
t("the key of the health is the id of the proxy",
  healthKeyBody.contains("return \"the proxy \\(id)\""))
t("a line that was written before the change is read as well",
  healthKeyBody.contains("proxyConfigs.first") && healthKeyBody.contains("host"))
t("the health is written down under that key",
  viewModelSource.contains("chainHealth[healthKey(for: health.label)] = health.alive"))

// MARK: - the window of the chains

t("the window looks the health up by the id of the proxy",
  chainsViewSource.contains("viewModel.chainHealth[\"the proxy \\(config.id)\"]")
  && chainsViewSource.contains("viewModel.chainHealth[\"the proxy \\(id)\"]"))
t("the window still shows the address of the proxy that is down",
  chainsViewSource.contains("\\(config.type.uppercased()) \\(config.host):\\(config.port)"))

print(fails == 0 ? "chain health key tests: ALL PASS" : "chain health key tests: \\(fails) FAILED")
exit(fails == 0 ? 0 : 1)
