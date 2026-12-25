// WP10a: HTTPS proxy (TLS to the proxy).
//
// The https proxy type travels through the same config, profile, CLI, chain
// and rule paths as http, but the connection to the proxy is TLS with the
// system trust verified by default and optional certificate pinning on top.
// There is no plaintext fallback and no switch that skips verification.
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) {
    if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") }
}

func jsonData(_ text: String) -> Data { Data(text.utf8) }

// A real-shaped SHA-256 fingerprint: 64 hex characters.
let fingerprint = String(repeating: "a1", count: 32)
let colonFingerprint = stride(from: 0, to: fingerprint.count, by: 2).map { index -> String in
    let start = fingerprint.index(fingerprint.startIndex, offsetBy: index)
    let end = fingerprint.index(start, offsetBy: 2)
    return String(fingerprint[start..<end])
}.joined(separator: ":")

// MARK: - ProxyConfigRecord and the TLS shape

let legacyData = jsonData("""
[
  {"id":"p1","name":"one","type":"socks5","host":"127.0.0.1","port":1080,
   "username":"u","password":"old-secret","sendDomain":false},
  {"id":"p2","name":"two","type":"http","host":"127.0.0.1","port":8080,
   "credentialRef":{"account":"proxyPassword.p2.cred","kind":"proxyPassword"},"sendAppId":true}
]
""")
let legacyConfigs = try! JSONDecoder().decode([ProxyConfigRecord].self, from: legacyData)
t("old configs decode with no TLS shape", legacyConfigs[0].tls == nil && legacyConfigs[1].tls == nil)
t("old socks5 and http configs keep their fields",
  legacyConfigs[0].type == "socks5" && legacyConfigs[0].sendDomain == false && legacyConfigs[1].type == "http"
    && legacyConfigs[1].credentialRef?.account == "proxyPassword.p2.cred")
t("old configs still carry the legacy password only in memory", legacyConfigs[0].password == "old-secret")

let tlsShape = ProfileSchema.ProxyTLS(serverName: "proxy.example.com", trust: .pinned,
                                      pinnedCertificateSHA256: [fingerprint])
let ref = CredentialRef.make(kind: .proxyPassword, ownerId: "p3", label: "secure")
let httpsConfig = ProxyConfigRecord(id: "p3", name: "secure", type: "https", host: "proxy.example.com",
                                    port: 443, username: "u", password: "secret-in-memory",
                                    credentialRef: ref, sendDomain: true, sendAppId: false, tls: tlsShape)
let encodedConfig = try! JSONEncoder().encode(httpsConfig)
let encodedConfigText = String(data: encodedConfig, encoding: .utf8) ?? ""
t("an https config encodes its type and TLS shape",
  encodedConfigText.contains("\"type\":\"https\"") && encodedConfigText.contains("\"tls\"")
    && encodedConfigText.contains("\"serverName\":\"proxy.example.com\""))
t("an https config never encodes the password",
  !encodedConfigText.contains("secret-in-memory") && !encodedConfigText.contains("\"password\""))
t("an https config keeps the credential reference", encodedConfigText.contains(ref.account))
let backConfig = try! JSONDecoder().decode(ProxyConfigRecord.self, from: encodedConfig)
t("an https config survives the round trip",
  backConfig.tls == tlsShape && backConfig.type == "https" && backConfig.credentialRef == ref)
t("the display name shows HTTPS", httpsConfig.displayName.contains("HTTPS proxy.example.com:443"))

// MARK: - ProfileSchema.ProxyTLS defaults and fallbacks

let defaultTLS = try! JSONDecoder().decode(ProfileSchema.ProxyTLS.self, from: jsonData("{}"))
t("TLS defaults to system trust with no pins",
  defaultTLS.trust == .system && defaultTLS.serverName == nil && defaultTLS.pinnedCertificateSHA256.isEmpty)
let unknownTrust = try! JSONDecoder().decode(ProfileSchema.ProxyTLS.self, from: jsonData(#"{"trust":"something"}"#))
t("an unknown trust falls back to system, never to skipping verification", unknownTrust.trust == .system)
let systemShape = ProfileSchema.ProxyTLS(serverName: nil, trust: .system, pinnedCertificateSHA256: [])
t("system trust without pins is valid", systemShape.validationErrors.isEmpty)

// MARK: - fingerprint normalization and validation

t("a 64 hex fingerprint is accepted as it is", ProxyTLS.normalizeFingerprint(fingerprint) == fingerprint)
t("uppercase hex is normalized to lowercase",
  ProxyTLS.normalizeFingerprint(fingerprint.uppercased()) == fingerprint)
t("colons are removed", ProxyTLS.normalizeFingerprint(colonFingerprint.uppercased()) == fingerprint)
t("dashes and white space are removed",
  ProxyTLS.normalizeFingerprint("  " + stride(from: 0, to: 64, by: 8).map { _ in "" }.joined()
    + fingerprint.map { String($0) }.joined(separator: "-") + "  ") == fingerprint)
t("a short fingerprint is refused", ProxyTLS.normalizeFingerprint(String(fingerprint.dropLast())) == nil)
t("a long fingerprint is refused", ProxyTLS.normalizeFingerprint(fingerprint + "0") == nil)
t("a non-hex fingerprint is refused", ProxyTLS.normalizeFingerprint(String(repeating: "zz", count: 32)) == nil)
t("a fingerprint with another character is refused",
  ProxyTLS.normalizeFingerprint(String(repeating: "g", count: 64)) == nil)

let pinnedValid = ProfileSchema.ProxyTLS(serverName: "proxy.example.com", trust: .pinned,
                                         pinnedCertificateSHA256: [colonFingerprint.uppercased()])
t("a valid pinned configuration has no validation errors", pinnedValid.validationErrors.isEmpty)
t("the normalized pin list is lowercase hex", pinnedValid.normalizedPinnedSHA256 == [fingerprint])
let pinnedEmpty = ProfileSchema.ProxyTLS(trust: .pinned, pinnedCertificateSHA256: [])
t("pinned trust without a fingerprint is refused",
  pinnedEmpty.validationErrors.contains { $0.contains("at least one") })
let pinnedInvalid = ProfileSchema.ProxyTLS(trust: .pinned, pinnedCertificateSHA256: ["not-a-fingerprint"])
t("a pinned configuration with a non-hex fingerprint is refused",
  pinnedInvalid.validationErrors.contains { $0.contains("64 hexadecimal") })
t("a server name with white space is refused",
  ProfileSchema.ProxyTLS(serverName: "proxy example", trust: .system, pinnedCertificateSHA256: [])
    .validationErrors.contains { $0.contains("serverName") })

let wire = pinnedValid.wireObject
t("the wire object uses the frozen contract keys",
  (wire["trust"] as? String) == "pinned" && (wire["serverName"] as? String) == "proxy.example.com"
    && (wire["pinnedCertificateSHA256"] as? [String]) == [colonFingerprint.uppercased()])
t("the wire of system trust has no server name when none is set",
  !(systemShape.wireObject.keys.contains("serverName")) && (systemShape.wireObject["trust"] as? String) == "system")

t("the SNI defaults to the proxy host",
  ProxyTLS.effectiveServerName(configured: nil, host: "proxy.example.com") == "proxy.example.com")
t("a configured SNI wins", ProxyTLS.effectiveServerName(configured: " sni.example.com ", host: "proxy.example.com") == "sni.example.com")
t("an empty SNI falls back to the proxy host",
  ProxyTLS.effectiveServerName(configured: "   ", host: "proxy.example.com") == "proxy.example.com")

// MARK: - the CLI

let cliData = jsonData("""
{
  "name": "https-work",
  "proxyConfigs": [
    {"id":"h1","name":"Secure","type":"https","host":"proxy.example.com","port":443,"username":"u",
     "credentialRef":{"account":"proxyPassword.h1.cred","kind":"proxyPassword"},
     "tls":{"serverName":"proxy.example.com","trust":"pinned","pinnedCertificateSHA256":["\(colonFingerprint.uppercased())"]}}
  ],
  "proxyRules": []
}
""")
let cliProfile = try! CLIProfileLoader.parse(json: cliData)
t("the CLI reads an https proxy and its TLS shape",
  cliProfile.proxies.count == 1 && cliProfile.proxies[0].type == "https"
    && cliProfile.proxies[0].tls?.trust == .pinned && cliProfile.proxies[0].tls?.serverName == "proxy.example.com")
t("the CLI accepts a valid https proxy", CLIProfileLoader.errors(for: cliProfile).isEmpty)

func cliProxy(_ json: String) -> CLIProxy {
    return try! JSONDecoder().decode(CLIProxy.self, from: jsonData(json))
}
let cliBadFingerprint = CLIProfile(name: "w", proxies: [
    cliProxy(#"{"id":"h","type":"https","host":"h","port":443,"tls":{"trust":"pinned","pinnedCertificateSHA256":["not-hex"]}}"#)
], rules: [])
t("the CLI refuses a non-hex pinned fingerprint",
  CLIProfileLoader.errors(for: cliBadFingerprint).contains { $0.contains("TLS problem") && $0.contains("64 hexadecimal") })
let cliPinnedEmpty = CLIProfile(name: "w", proxies: [
    cliProxy(#"{"id":"h","type":"https","host":"h","port":443,"tls":{"trust":"pinned","pinnedCertificateSHA256":[]}}"#)
], rules: [])
t("the CLI refuses pinned trust without fingerprints",
  CLIProfileLoader.errors(for: cliPinnedEmpty).contains { $0.contains("TLS problem") && $0.contains("at least one") })
let cliUnknownType = CLIProfile(name: "w", proxies: [
    cliProxy(#"{"id":"z","type":"ftp","host":"h","port":1}"#)
], rules: [])
t("the CLI still refuses an unknown proxy type and names https",
  CLIProfileLoader.errors(for: cliUnknownType).contains { $0.contains("socks5, socks4 or http") && $0.contains("https") })
let cliClassic = CLIProfile(name: "w", proxies: [
    cliProxy(#"{"id":"s","type":"socks5","host":"127.0.0.1","port":1080}"#),
    cliProxy(#"{"id":"h","type":"http","host":"127.0.0.1","port":8080}"#)
], rules: [])
t("the CLI still accepts http and socks5 without a TLS shape", CLIProfileLoader.errors(for: cliClassic).isEmpty)

// MARK: - chains, rules and UDP

let socks = ProxyEndpoint(id: "s", name: "", type: "socks5", host: "127.0.0.1", port: 1080,
                          username: nil, password: nil)
let socks2 = ProxyEndpoint(id: "s2", name: "", type: "socks5", host: "127.0.0.1", port: 1081,
                           username: nil, password: nil)
let httpProxy = ProxyEndpoint(id: "p", name: "", type: "http", host: "127.0.0.1", port: 8080,
                              username: nil, password: nil)
let httpsProxy = ProxyEndpoint(id: "h", name: "", type: "https", host: "proxy.example.com", port: 443,
                               username: nil, password: nil, tls: tlsShape)

t("an https proxy keeps its TLS shape on the endpoint", httpsProxy.tls == tlsShape)
t("a chain may end in an https proxy",
  ProxyRuleEngine.chainProblems([socks, httpsProxy]).isEmpty
    && ProxyChain(name: "c", proxyIds: ["s", "h"]).problems(proxyTypes: ["s": "socks5", "h": "https"]).isEmpty)
t("an https proxy in the middle is refused by the engine",
  ProxyRuleEngine.chainProblems([httpsProxy, socks]).contains { $0.contains("https") })
t("an https proxy in the middle is refused by the app chain",
  ProxyChain(name: "c", proxyIds: ["h", "s"]).problems(proxyTypes: ["h": "https", "s": "socks5"])
    .contains { $0.contains("HTTPS") })
t("the extension and the app agree on an https last hop",
  ChainPlan.problems(withProxyIds: ["s", "h"], proxyTypes: ["s": "socks5", "h": "https"]).isEmpty
    && ProxyChain(name: "c", proxyIds: ["s", "h"]).problems(proxyTypes: ["s": "socks5", "h": "https"]).isEmpty)
t("the extension and the app agree on an https middle hop",
  ChainPlan.problems(withProxyIds: ["h", "s"], proxyTypes: ["h": "https", "s": "socks5"]).count
    == ProxyChain(name: "c", proxyIds: ["h", "s"]).problems(proxyTypes: ["h": "https", "s": "socks5"]).count)
t("http last hop and socks-only chains still pass",
  ProxyRuleEngine.chainProblems([socks, httpProxy]).isEmpty
    && ProxyRuleEngine.chainProblems([socks, socks2]).isEmpty)
t("http in the middle is still refused",
  ProxyRuleEngine.chainProblems([httpProxy, socks]).contains { $0.contains("http") })

let chainRules = [EngineRule(action: "chain:c1")]
let chainWalk = ProxyRuleEngine.decide(rules: chainRules,
                                       target: FlowTarget(name: "example.com", port: 443),
                                       proxies: [socks, httpsProxy],
                                       chains: ["c1": ["s", "h"]])
t("a TCP flow walks a chain ending in https", chainWalk.upstream == .chain([socks, httpsProxy]))
let udpChain = ProxyRuleEngine.decide(rules: chainRules,
                                      target: FlowTarget(name: "example.com", port: 443, transport: .udp),
                                      proxies: [socks, httpsProxy],
                                      chains: ["c1": ["s", "h"]])
t("UDP never walks a chain ending in https", udpChain.upstream == .direct && udpChain.note != nil)
t("https cannot carry UDP", !GatewayCoverage.canCarryUDP(httpsProxy))
t("http still cannot carry UDP", !GatewayCoverage.canCarryUDP(httpProxy))
t("socks5 still carries UDP", GatewayCoverage.canCarryUDP(socks))

// MARK: - source guards: TLS is always used and verification is never skipped

func sourceText(_ env: String, _ file: String) -> String {
    guard let dir = ProcessInfo.processInfo.environment[env] else { return "" }
    let path = (dir as NSString).appendingPathComponent(file)
    return (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}

let extensionUpstream = sourceText("PROXIRoute_EXTENSION", "UpstreamConnection.swift")
t("the extension source was read", !extensionUpstream.isEmpty)
t("the extension builds TLS with NWProtocolTLS", extensionUpstream.contains("NWProtocolTLS.Options()"))
t("the extension sets the TLS server name (SNI)",
  extensionUpstream.contains("sec_protocol_options_set_tls_server_name"))
t("the extension installs a TLS verify block",
  extensionUpstream.contains("sec_protocol_options_set_verify_block"))
t("the extension verifies the system trust",
  extensionUpstream.contains("SecTrustCreateWithCertificates")
    && extensionUpstream.contains("SecTrustEvaluateWithError"))
t("the extension checks pinned SHA-256 fingerprints on top of system trust",
  extensionUpstream.contains("SecTrustCopyCertificateChain")
    && extensionUpstream.contains("SecCertificateCopyData") && extensionUpstream.contains("SHA256.hash"))
t("the extension completes the verification with its verdict",
  extensionUpstream.contains("complete(ok)") && extensionUpstream.contains("guard requirePinned else { return true }"))
t("the extension has no switch that skips verification",
  !extensionUpstream.contains("allowInsecure") && !extensionUpstream.contains("skipVerify")
    && !extensionUpstream.contains("insecureSkipVerify") && !extensionUpstream.contains("disableTLS"))

let provider = sourceText("PROXIRoute_EXTENSION", "AppProxyProvider.swift")
t("the provider connects an https proxy with its TLS configuration",
  provider.contains("first.config.tlsConfig") && provider.contains("case \"https\":"))
t("the provider refuses https as a later hop of a chain",
  provider.contains("TLS inside another proxy's tunnel is not supported"))
t("the provider keeps UDP socks5-only",
  provider.contains("socks5Config.type.lowercased() == \"socks5\"")
    && provider.contains("return config.type.lowercased() == \"socks5\""))

let appTLS = sourceText("PROXIRoute_APP", "ProxyTLS.swift")
t("the app TLS source was read", !appTLS.isEmpty)
t("the app TLS sets the SNI server name", appTLS.contains("SSLSetPeerDomainName"))
t("the app TLS verifies the system trust",
  appTLS.contains("SecTrustCreateWithCertificates") && appTLS.contains("SecTrustEvaluateWithError"))
t("the app TLS checks pinned fingerprints on top of system trust",
  appTLS.contains("SecTrustCopyCertificateChain") && appTLS.contains("SHA256.hash"))
t("the app TLS has no switch that skips verification",
  !appTLS.contains("allowInsecure") && !appTLS.contains("skipVerify")
    && !appTLS.contains("insecureSkipVerify") && !appTLS.contains("disableTLS"))

let appUpstream = sourceText("PROXIRoute_APP", "LocalProxyUpstream.swift")
t("the app never sends an https CONNECT through the plain handshake",
  !appUpstream.contains("case \"http\", \"https\"")
    && appUpstream.contains("case \"https\":") && appUpstream.contains("return false"))
t("the app opens an https proxy through ProxyTLS",
  appUpstream.contains("ProxyTLS.connect(") && appUpstream.contains("connectUpstream("))
t("the plain descriptor dialer refuses https instead of downgrading",
  appUpstream.contains("guard endpoint.type.lowercased() != \"https\" else { return nil }")
    && appUpstream.contains("guard !hops.contains(where: { $0.type.lowercased() == \"https\" }) else { return nil }"))

let configSource = sourceText("PROXIRoute_APP", "ProxyConfig.swift")
t("ProxyConfigRecord saves the TLS shape and never the password",
  configSource.contains("sendDomain, sendAppId, tls") && configSource.contains("encodeIfPresent(tls")
    && !configSource.contains("try c.encode(password") && !configSource.contains("encode(password"))
let cliSource = sourceText("PROXIRoute_APP", "CLIProfile.swift")
t("the CLI source lists https in its type check", cliSource.contains("type != \"https\""))
let l10nSource = sourceText("PROXIRoute_APP", "L10n.swift")
t("the new HTTPS texts have Chinese translations",
  L10n.translate("Server Name (SNI)", language: .chinese) != "Server Name (SNI)"
    && L10n.translate("Pinned Certificate SHA-256", language: .chinese) != "Pinned Certificate SHA-256"
    && l10nSource.contains("Pinned Certificate SHA-256"))

print(fails == 0 ? "wp10a https proxy tests: ALL PASS" : "wp10a https proxy tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
