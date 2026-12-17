// The lines of the extension that name a proxy of a chain.
//
// The label of a chain and the hop that a chain is walked without name the
// proxy by its id and not by its address: the log of the machine is read by
// other people sometimes, and the address of a remote proxy is not theirs to
// read.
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

// the label of a chain
let chainLabelBody = section(of: provider, from: "private func chainLabel(", to: "\n    }\n")
t("the label of a chain was found", !chainLabelBody.isEmpty)
t("the label of a chain names every proxy by its id",
  chainLabelBody.contains("\"the proxy \\($0.id)\""))
t("the label of a chain does not name a proxy by its address",
  !chainLabelBody.contains("proxyLabel($0.config)"))

// the hop that a chain is walked without
t("the hop that is left out is named by its id",
  provider.contains(".map { \"the proxy \\($0.id)\" }"))
t("the hop that is left out is not named by its address",
  !provider.contains("$0.config.host + \":\" + String($0.config.port)"))

// no line that writes a chain down carries the address of a hop
let chainLines = provider.split(separator: "\n").filter { $0.contains("chainLabel") || $0.contains("Chain ") }
t("the lines that write a chain down were found", !chainLines.isEmpty)
t("no line that writes a chain down carries the address of a hop",
  !chainLines.contains { $0.contains("config.host") || $0.contains("config.port") })

print(fails == 0 ? "chain label tests: ALL PASS" : "chain label tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
