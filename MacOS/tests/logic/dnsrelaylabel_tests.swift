// The lines of the extension that name a proxy that carries a dns question.
//
// The log of the machine is read by other people sometimes, and the address
// of a remote proxy is not theirs to read.  The lines of the dns that go
// through a proxy said that address: the road over udp, the road over tcp
// and the relay of the socks5 server wrote it down.
//
// A proxy is named by its id now, and the id travels with the list of the
// relays from the app to the extension.  A proxy that came without an id is
// named by a short digest of its address, so that two proxies are not
// written down as one and the address is not written down at all.
//
// The extension is not compiled as a whole by the runner, so the lines
// themselves are read from the sources and asked what they say.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

let extensionDir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? ""
let sharedDir = ProcessInfo.processInfo.environment["PROXIRoute_SHARED"] ?? ""
func source(_ name: String, _ dir: String) -> String {
    guard let text = try? String(contentsOfFile: dir + "/" + name, encoding: .utf8) else { return "" }
    return text
}
func source(_ name: String) -> String { return source(name, extensionDir) }

// a piece of a source, from one mark to the next one
func section(of source: String, from start: String, to end: String) -> String {
    guard let a = source.range(of: start),
          let b = source.range(of: end, range: a.upperBound..<source.endIndex) else { return "" }
    return String(source[a.lowerBound..<b.lowerBound])
}

// MARK: - what the log says about a proxy

// A proxy that the app named is named by that name.
let named = Socks5RelayEndpoint(host: "203.0.113.7", port: 1080,
                                username: "", password: "", id: "125")
t("a proxy with an id is named by its id", named.safeLabel == "the proxy 125")
t("the name of a proxy with an id does not hold its address",
  !named.safeLabel.contains("203.0.113.7") && !named.safeLabel.contains(":"))

// A proxy that came without an id is named by a digest of its address.
let unnamed = Socks5RelayEndpoint(host: "203.0.113.7", port: 1080,
                                   username: "", password: "")
let digest = RelayIdentity.digest(of: "203.0.113.7:1080")
t("the digest is sixteen digits of hex",
  digest.count == 16 && digest.allSatisfy { $0.isHexDigit })
t("a proxy without an id is named by the digest of its address",
  unnamed.safeLabel == "the proxy #" + digest)
t("the name of a proxy without an id does not hold its address",
  !unnamed.safeLabel.contains("203.0.113.7") && !unnamed.safeLabel.contains(":"))

// Two proxies with the same address are one proxy, and two proxies with
// another address are two.
t("two proxies with the same address have the same name",
  unnamed.safeLabel == Socks5RelayEndpoint(host: "203.0.113.7", port: 1080,
                                            username: "", password: "").safeLabel)
t("two proxies with another address have another name",
  unnamed.safeLabel != Socks5RelayEndpoint(host: "203.0.113.8", port: 1080,
                                            username: "", password: "").safeLabel)
t("two proxies with another port have another name",
  unnamed.safeLabel != Socks5RelayEndpoint(host: "203.0.113.7", port: 1081,
                                            username: "", password: "").safeLabel)

// The digest is the fnv-1a of the address, and it is the same in every
// process: the book of the questions over tcp is written by the provider of
// the dns and read in the tunnel, and the two are two processes.
t("the digest is the fnv-1a of the address",
  RelayIdentity.digest(of: "203.0.113.7:1080") == "534df8c7ff103927")
t("the digest of the same address is the same every time",
  RelayIdentity.digest(of: "203.0.113.7:1080") == RelayIdentity.digest(of: "203.0.113.7:1080"))

// MARK: - the id travels with the list

// The app writes the list of the relays and the extension reads it back.
// The id of the proxy has to travel with it, or the log has nothing to
// name the proxy by.
let proxies = [RelaySelection.Proxy(id: "125", type: "socks5", host: "203.0.113.7",
                                    port: 1080, username: "", password: "")]
let wire = RelaySelection.wire(proxies, chains: [:], actions: ["125"])
t("the list of the relays of the app carries the id",
  (wire.first?["id"] as? String) == "125")
let back = DNSRelayStore.decode(wire)
t("the list of the relays that comes back carries the id", back.first?.id == "125")
t("the proxy of the list that comes back is named by its id",
  back.first?.safeLabel == "the proxy 125")
t("the list of the relays that goes into the file carries the id",
  (DNSRelayStore.wire(back).first?["id"] as? String) == "125")

// A list that was written before the id was in it is still read, and the
// proxy of it is named by a digest and not by its address.
let old = DNSRelayStore.decode([["host": "203.0.113.7", "port": 1080,
                                 "username": "", "password": ""]])
t("a list without an id is still read", old.count == 1)
t("a proxy of a list without an id is named by a digest",
  old.first?.safeLabel == "the proxy #" + digest)

// MARK: - the lines of the log

let relaySource = source("Socks5UDPRelay.swift")
let overTCPSource = source("Socks5DNSOverTCP.swift")
let remoteSource = source("RemoteDNS.swift")
let providerSource = source("DNSProxyProvider.swift")
let storeSource = source("DNSRelayStore.swift")
let selectionSource = source("RelaySelection.swift", sharedDir)

t("the source of the relay is there", !relaySource.isEmpty)
t("the source of the road over tcp is there", !overTCPSource.isEmpty)
t("the source of the remote dns is there", !remoteSource.isEmpty)
t("the source of the provider of the dns is there", !providerSource.isEmpty)
t("the source of the list of the relays is there", !storeSource.isEmpty)
t("the source of the selection of the relays is there", !selectionSource.isEmpty)

// Every piece of a source that is one call of a note.
//
// The call is often more than one line, and the address of a proxy can be
// written in any line of it.
func calls(of source: String) -> [String] {
    let lines = source.components(separatedBy: "\n")
    var out: [String] = []
    var current: [String] = []
    var depth = 0
    var inside = false
    for line in lines {
        if !inside {
            guard line.contains("ProviderDiagnostics.note(") else { continue }
            inside = true
            current = []
            depth = 0
        }
        current.append(line)
        depth += balance(of: line)
        if depth <= 0 {
            out.append(current.joined(separator: "\n"))
            inside = false
            current = []
            depth = 0
        }
    }
    return out
}

// The brackets that are not in a string.
//
// A bracket in a string is a picture of a bracket, and the calls of the
// notes hold strings with brackets in them.
func balance(of line: String) -> Int {
    var depth = 0
    var inString = false
    var escaped = false
    for ch in line {
        if escaped { escaped = false; continue }
        if ch == "\\" { escaped = true; continue }
        if ch == "\"" { inString.toggle(); continue }
        if inString { continue }
        if ch == "(" { depth += 1 }
        if ch == ")" { depth -= 1 }
    }
    return depth
}

// The names that carry the address of a proxy.
//
// The provider of the dns is not in this list: the endpoint it writes down
// there is a resolver that speaks tls and not a proxy, and the address of a
// resolver is said on purpose.
let forbidden = ["endpoint.label", "endpoint.address", "endpoint.host", "endpoint.port",
                 "pair.label", "pair.server.host", "server.label", "server.host",
                 "server.port", "boundHost", "peerHost"]

// Every call of a note was found.
//
// The number of the calls in the source and the number of the pieces that
// were read are the same, so nothing was left out of the reading.
for (name, text) in [("the relay", relaySource), ("the road over tcp", overTCPSource),
                      ("the remote dns", remoteSource), ("the provider of the dns", providerSource)] {
    let said = text.components(separatedBy: "ProviderDiagnostics.note(").count - 1
    t("every call of a note of \(name) was found", said == calls(of: text).count)
}

// No line of the log holds the address of a proxy.
for (name, text) in [("the relay", relaySource), ("the road over tcp", overTCPSource),
                      ("the remote dns", remoteSource)] {
    let bad = calls(of: text).filter { piece in forbidden.contains { piece.contains($0) } }
    t("no line of \(name) holds the address of a proxy", bad.isEmpty)
}

// The relay and the road over tcp name the proxy by its id and by nothing
// else.
t("the relay does not name the proxy by its address",
  !relaySource.contains("endpoint.label") && !relaySource.contains("endpoint.address"))
t("the road over tcp does not name the proxy by its address",
  !overTCPSource.contains("endpoint.label") && !overTCPSource.contains("endpoint.address"))
t("the relay does not write down the address the relay was given",
  !relaySource.contains("\\(boundHost)"))

// The remote dns names the pair by the id of the proxy and not by its
// address.
t("the remote dns does not name the pair by the address of the proxy",
  !remoteSource.contains("pair.label") && !remoteSource.contains("server.label"))
t("the remote dns names the pair by the id of the proxy",
  remoteSource.contains("pair.safeLabel") && remoteSource.contains("server.safeLabel"))
t("the remote dns orders the servers by their address",
  remoteSource.contains("$0.address < $1.address") && remoteSource.contains("lhs.address < rhs.address"))

// The line of the policy of the dns names the servers by their id.
let policyBody = section(of: providerSource,
                          from: "private static func policySummary(of policy: DNSPolicy) -> String {",
                          to: "\n    }\n")
t("the line of the policy was found", !policyBody.isEmpty)
t("the line of the policy names the servers of the dns by their id",
  policyBody.contains("$0.safeLabel"))
t("the line of the policy does not name the servers of the dns by their address",
  !policyBody.contains("$0.label") && !policyBody.contains("$0.address"))

// The list of the relays of the dns is the one place of the provider where a
// proxy could be named by its address.
t("the provider of the dns does not name the relays of the dns by their address",
  !providerSource.contains("DNSRelayStore.shared.endpoints.map { $0.label }")
  && !providerSource.contains("DNSRelayStore.shared.endpoints.map { $0.address }"))

// The id is in the list of the relays, on both sides.
t("the list of the relays that goes into the file carries the id",
  storeSource.contains("\"id\": endpoint.id"))
t("the list of the relays that comes back reads the id",
  storeSource.contains("item[\"id\"] as? String"))
t("the list of the relays of the app carries the id",
  selectionSource.contains("\"id\": proxy.id"))

print(fails == 0 ? "dns relay label tests: ALL PASS" : "dns relay label tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
