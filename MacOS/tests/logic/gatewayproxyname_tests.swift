// The lines of the gateway that say which way out a connection went.
//
// The log of the machine is read by other people sometimes, and the address of
// a remote proxy is not theirs to read: so the gateway names the proxy by its
// id, and the window of the app puts the name back.
//
// The gateway is not compiled as a whole by the runner, so these tests read
// its source and ask what it says.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
func source(_ path: String) -> String {
    guard let text = try? String(contentsOfFile: appDir + "/" + path, encoding: .utf8) else { return "" }
    return text
}

// a piece of a source, from one mark to the next one
func section(of source: String, from start: String, to end: String) -> String {
    guard let a = source.range(of: start),
          let b = source.range(of: end, range: a.upperBound..<source.endIndex) else { return "" }
    return String(source[a.lowerBound..<b.lowerBound])
}

let plane = source("GatewayDataPlane.swift")
t("the source of the gateway was found", !plane.isEmpty)

// the line that says which way out a connection went
let description = section(of: plane, from: "private func description(of upstream:", to: "\n    }\n")
t("the line that says which way out was found", !description.isEmpty)
t("a proxy is named by its id",
  description.contains("\"through the proxy \\(endpoint.id)\""))
t("a chain is named hop by hop by its id",
  description.contains("hops.map { \"the proxy \\($0.id)\" }"))
t("no line of the gateway says the address of a proxy",
  !description.contains("endpoint.label") && !description.contains("$0.label"))

// the line that says the way out of the gateway is not open
let session = source("GatewayUDPSession.swift")
t("the source of the session of the gateway was found", !session.isEmpty)
t("the line that says the way out is not open names the proxy by its id",
  session.contains("\"the proxy \\(endpoint.id): \\(failure.words)\""))
t("the line that says the way out is not open does not say its address",
  !session.contains("\"\\(endpoint.label): \\(failure.words)\""))

// the dns of the app goes out through a proxy of the app: the two lines that
// say which one it is carry the address of that proxy
let channel = source("GatewayDNSChannel.swift")
t("the source of the dns channel was found", !channel.isEmpty)
t("the line that says the dns cannot answer names the proxy by its id",
  channel.contains("cannot answer: the proxy \\(endpoint.id): \\(failure.words)"))
t("the line that says the dns answers names the proxy by its id",
  channel.contains("answers through the proxy \\(endpoint.id):"))
t("no line of the dns channel says the address of a proxy",
  !channel.contains("endpoint.label"))

// the window shows the name, the log of the machine keeps the id
let view = source("ProxiRouteViewModel.swift")
t("the source of the app was found", !view.isEmpty)
let handler = section(of: view, from: "gateway.logHandler = {", to: "\n        }\n")
t("the way the gateway tells the window was found", !handler.isEmpty)
t("the window puts the name back",
  handler.contains("ProxyLabelText.resolvedIn(message, labels: self.proxyLabelsById)"))

print(fails == 0 ? "gateway proxy name tests: ALL PASS" : "gateway proxy name tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
