// WP00 shared contracts: CredentialRef, AccessControlPolicy, RuleTelemetry,
// ChainPolicy and ProfileSchema vNext. Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) {
    if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") }
}

func jsonData(_ text: String) -> Data { Data(text.utf8) }

// MARK: - CredentialRef

let ref = CredentialRef.make(kind: .proxyPassword, ownerId: "proxy-1", itemId: "item-1", label: "work")
t("credential ref uses the keychain provider", ref.provider == "keychain")
t("credential ref uses the default service", ref.service == CredentialRef.defaultService)
t("credential ref version is 1", ref.version == 1)
t("credential ref kind is kept", ref.kind == .proxyPassword)
t("credential ref account follows the frozen convention",
  ref.account == "proxyPassword.proxy-1.item-1")
t("credential ref storage key has no secret", ref.storageKey == "keychain|\(CredentialRef.defaultService)|proxyPassword.proxy-1.item-1")
t("credential ref is valid", ref.isValid)
let refEncoded = try! JSONEncoder().encode(ref)
let refDecoded = try! JSONDecoder().decode(CredentialRef.self, from: refEncoded)
t("credential ref round trips", refDecoded == ref)
let minimalRef = try! JSONDecoder().decode(CredentialRef.self, from: jsonData(#"{"account":"a.1.2"}"#))
t("credential ref defaults provider, service, kind and version",
  minimalRef.provider == "keychain" && minimalRef.service == CredentialRef.defaultService
    && minimalRef.kind == .generic && minimalRef.version == 1)
let emptyRef = CredentialRef(account: "   ")
t("credential ref with a blank account is not valid", !emptyRef.isValid)
let refJSON = String(data: refEncoded, encoding: .utf8) ?? ""
t("credential ref has no password field", !refJSON.contains("password\""))

// MARK: - AccessControlPolicy

t("normalize a single IPv4 address to /32", AccessClientRule.normalizeCIDR("192.168.1.10") == "192.168.1.10/32")
t("normalize IPv4 CIDR clears the host bits", AccessClientRule.normalizeCIDR(" 192.168.1.77/24 ") == "192.168.1.0/24")
t("normalize rejects an IPv4 prefix above 32", AccessClientRule.normalizeCIDR("192.168.1.0/33") == nil)
t("normalize rejects an invalid IPv4 address", AccessClientRule.normalizeCIDR("300.1.1.1/24") == nil)
t("normalize a single IPv6 address to /128", AccessClientRule.normalizeCIDR("2001:db8::1") == "2001:db8::1/128")
t("normalize IPv6 CIDR clears the host bits", AccessClientRule.normalizeCIDR("2001:DB8::ABCD/64") == "2001:db8::/64")
t("normalize rejects an IPv6 prefix above 128", AccessClientRule.normalizeCIDR("2001:db8::1/129") == nil)
t("normalize MAC accepts hyphens and lowercases", AccessClientRule.normalizeMAC("AA-BB-CC-DD-EE-FF") == "aa:bb:cc:dd:ee:ff")
t("normalize MAC rejects a short address", AccessClientRule.normalizeMAC("aa:bb:cc") == nil)
let ruleBad = AccessClientRule(cidr: "192.168.1.0/24", mac: "not-a-mac")
t("a rule with an invalid MAC is invalid", !ruleBad.isValid)
t("a normalized rule clears the host bits", AccessClientRule(cidr: "10.0.0.77/8").normalized?.cidr == "10.0.0.0/8")
t("gateway rule knows an IPv4 CIDR", AccessClientRule(cidr: "192.168.1.0/24").isIPv4CIDR)
t("gateway rule knows an IPv6 CIDR", !AccessClientRule(cidr: "2001:db8::/64").isIPv4CIDR)

let defaultPolicy = AccessControlPolicy()
t("a missing policy allows everyone",
  defaultPolicy.decisionForGateway(ip: "10.1.2.3") == .allow
    && defaultPolicy.decisionForServer(ip: "10.1.2.3") == .allow)
t("a default policy has schemaVersion 1", defaultPolicy.schemaVersion == 1)
t("a default server authentication is none", defaultPolicy.server.authentication.mode == .none)
t("a default policy has no validation errors", defaultPolicy.validationErrors().isEmpty)

var gateway = GatewayAccessControl()
gateway.enabled = true
gateway.defaultPolicy = .deny
gateway.trustedClients = [AccessClientRule(cidr: "192.168.1.0/24")]
t("trusted client is allowed under default deny", gateway.decision(forIP: "192.168.1.9") == .allow)
t("other client is denied under default deny", gateway.decision(forIP: "192.168.2.9") == .deny)
gateway.deniedClients = [AccessClientRule(cidr: "192.168.1.50/32")]
t("deny wins over allow", gateway.decision(forIP: "192.168.1.50") == .deny)
var allowGateway = GatewayAccessControl()
allowGateway.enabled = true
allowGateway.trustedClients = [AccessClientRule(cidr: "192.168.1.0/24")]
allowGateway.deniedClients = [AccessClientRule(cidr: "192.168.1.50/32")]
t("an unlisted client is allowed under default allow", allowGateway.decision(forIP: "192.168.9.9") == .allow)
t("a denied client is still denied under default allow", allowGateway.decision(forIP: "192.168.1.50") == .deny)
allowGateway.enabled = false
t("a disabled gateway policy allows everyone", allowGateway.decision(forIP: "192.168.1.50") == .allow)

gateway = GatewayAccessControl(enabled: true,
                               defaultPolicy: .deny,
                               trustedClients: [AccessClientRule(cidr: "192.168.1.10/32", mac: "aa:bb:cc:dd:ee:ff")],
                               clientIdentity: .ipAndMAC)
t("ipAndMAC accepts a matching address and mac",
  gateway.decision(forIP: "192.168.1.10", mac: "AA-BB-CC-DD-EE-FF") == .allow)
t("ipAndMAC rejects a missing mac", gateway.decision(forIP: "192.168.1.10") == .deny)
t("ipAndMAC rejects a different mac",
  gateway.decision(forIP: "192.168.1.10", mac: "aa:bb:cc:dd:ee:00") == .deny)
t("gateway accepts an IPv6 CIDR in validation since WP14",
  GatewayAccessControl(trustedClients: [AccessClientRule(cidr: "2001:db8::/64")]).validationErrors().isEmpty)
t("server accepts an IPv6 CIDR in validation",
  ServerAccessControl(trustedClients: [AccessClientRule(cidr: "2001:db8::/64")]).validationErrors().isEmpty)
let server = ServerAccessControl(enabled: true, defaultPolicy: .deny,
                                 trustedClients: [AccessClientRule(cidr: "2001:db8::/64")])
t("server allows a trusted IPv6 client", server.decision(forIP: "2001:db8::1234") == .allow)
t("server denies an IPv6 client outside the rule", server.decision(forIP: "2001:db9::1234") == .deny)
let authRef = CredentialRef.make(kind: .serverPassword, ownerId: "localProxy", itemId: "auth-1")
let authPolicy = ServerAccessControl(authentication: ServerAuthenticationPolicy(mode: .usernamePassword,
                                                                              username: "client",
                                                                              passwordRef: authRef))
t("server auth with a username and ref is valid", authPolicy.validationErrors().isEmpty)
let authBroken = ServerAccessControl(authentication: ServerAuthenticationPolicy(mode: .usernamePassword, username: "client"))
t("server auth without a ref is reported", !authBroken.validationErrors().isEmpty)
let policyData = try! JSONEncoder().encode(AccessControlPolicy(gateway: allowGateway, server: authPolicy))
let policyBack = try! JSONDecoder().decode(AccessControlPolicy.self, from: policyData)
t("access control policy round trips", policyBack == AccessControlPolicy(gateway: allowGateway, server: authPolicy))
let policyEmpty = try! JSONDecoder().decode(AccessControlPolicy.self, from: jsonData("{}"))
t("an empty access control object decodes to defaults", policyEmpty == AccessControlPolicy())

// MARK: - RuleTelemetry

t("telemetry version is 1",
  RuleTelemetry.currentVersion == 1
    && RuleTelemetry.maxRecordsPerSnapshot == 5000
    && RuleTelemetry.maxRecordsPerBatch == 256
    && RuleTelemetry.minimumReportInterval == 1.0)
t("telemetry wire names are frozen",
  RuleTelemetry.Wire.getMessage == "getRuleTelemetry"
    && RuleTelemetry.Wire.resetMessage == "resetRuleTelemetry"
    && RuleTelemetry.Wire.batchMessage == "ruleTelemetryBatch"
    && RuleTelemetry.Wire.logLinePrefix == "RuleHits")
t("telemetry sources are local, gateway and server",
  RuleTelemetry.Source.allCases.map { $0.rawValue } == ["local", "gateway", "server"])
let hit = RuleTelemetry.Record(ruleID: "rule-1", ruleIndex: 0, process: "com.example.app",
                               host: "example.com", port: 443, transport: "TCP",
                               source: .local, hits: 3, firstHitAt: 100, lastHitAt: 200)
let hitData = try! JSONEncoder().encode(hit)
t("telemetry record round trips", try! JSONDecoder().decode(RuleTelemetry.Record.self, from: hitData) == hit)
let minimalHit = try! JSONDecoder().decode(RuleTelemetry.Record.self, from: jsonData(#"{"ruleID":"r"}"#))
t("telemetry record defaults source, hits and optionals",
  minimalHit.source == .local && minimalHit.hits == 1 && minimalHit.ruleIndex == nil && minimalHit.client == nil)
var hitWithoutID = false
do {
    _ = try JSONDecoder().decode(RuleTelemetry.Record.self, from: jsonData("{}"))
} catch {
    hitWithoutID = true
}
t("telemetry record without a ruleID is refused", hitWithoutID)
let gatewayHit = RuleTelemetry.Record(ruleID: "rule-2", source: .gateway, client: "192.168.1.20", hits: 5)
let snapshot = RuleTelemetry.Snapshot(sessionID: "session-1", generatedAt: 500, records: [hit, gatewayHit], droppedRecords: 2)
let snapData = try! JSONEncoder().encode(snapshot)
let snapBack = try! JSONDecoder().decode(RuleTelemetry.Snapshot.self, from: snapData)
t("telemetry snapshot round trips", snapBack == snapshot)
t("telemetry snapshot keeps the dropped count", snapBack.droppedRecords == 2)
let emptySnap = try! JSONDecoder().decode(RuleTelemetry.Snapshot.self, from: jsonData("{}"))
t("telemetry snapshot defaults version and records", emptySnap.version == 1 && emptySnap.records.isEmpty)
let batch = RuleTelemetry.Batch(sessionID: "session-1", generatedAt: 600, records: [hit])
let batchData = try! JSONEncoder().encode(batch)
t("telemetry batch round trips", try! JSONDecoder().decode(RuleTelemetry.Batch.self, from: batchData) == batch)

// MARK: - ChainPolicy

let chainDefault = ChainPolicy()
t("chain policy defaults to the existing ordered chain",
  chainDefault.schemaVersion == 1 && chainDefault.strategy == .chain && chainDefault.sticky == .none
    && chainDefault.skipUnhealthy && chainDefault.onAllUnhealthy == .tryAll)
t("chain policy probe defaults are 600 and 8",
  chainDefault.effectiveProbeInterval == 600 && chainDefault.effectiveProbeTimeout == 8)
t("chain policy weight defaults to 1 and clamps non-positive",
  chainDefault.weight(forProxyId: "a") == 1
    && ChainPolicy(weights: ["a": 5, "b": 0]).weight(forProxyId: "a") == 5
    && ChainPolicy(weights: ["b": 0]).weight(forProxyId: "b") == 1)
let weighted = ChainPolicy(strategy: .loadbalance, sticky: .destination,
                           weights: ["a": 3, "b": 1], probeInterval: 30,
                           probeTimeout: 2, onAllUnhealthy: .direct)
let chainData = try! JSONEncoder().encode(weighted)
t("chain policy round trips", try! JSONDecoder().decode(ChainPolicy.self, from: chainData) == weighted)
let unknownPolicy = try! JSONDecoder().decode(ChainPolicy.self, from: jsonData(#"{"strategy":"mystery","sticky":"pid"}"#))
t("unknown chain strategy falls back to chain", unknownPolicy.strategy == .chain)
t("sticky alias pid means process", unknownPolicy.sticky == .process)
let unknownFallback = try! JSONDecoder().decode(ChainPolicy.self, from: jsonData(#"{"onAllUnhealthy":"mystery"}"#))
t("unknown fallback falls back to tryAll", unknownFallback.onAllUnhealthy == .tryAll)
t("chain policy raw values are frozen",
  ChainPolicy.Strategy.allCases.map { $0.rawValue } == ["chain", "failover", "loadbalance"]
    && ChainPolicy.Sticky.allCases.map { $0.rawValue } == ["none", "process", "destination"]
    && ChainPolicy.UnhealthyFallback.allCases.map { $0.rawValue } == ["tryAll", "direct", "fail"])

// MARK: - ProfileSchema legacy migration

let legacyJSON = """
{
  "name": "Legacy",
  "dnsEnabled": false,
  "dnsPolicy": {"mode": "remote", "leakProtection": true},
  "trafficLoggingEnabled": false,
  "customTop": {"x": 7, "list": ["a", 2, true]},
  "proxyConfigs": [
    {
      "id": "p1",
      "name": "old proxy",
      "type": "SOCKS5",
      "host": "127.0.0.1",
      "port": 1080,
      "username": "u1",
      "password": "pbpass",
      "sendAppId": true
    }
  ],
  "proxyRules": [
    {
      "localId": "rule-1",
      "name": "first",
      "processNames": "curl",
      "targetHosts": "example.com",
      "targetPorts": "80;443",
      "protocol": "TCP",
      "action": "p1",
      "enabled": true,
      "customRuleField": "kept"
    },
    {
      "processNames": "nc",
      "targetHosts": "10.0.0.0/8",
      "targetPorts": "22",
      "protocol": "tcp",
      "action": "DIRECT"
    }
  ],
  "proxyChains": [
    {"id": "c1", "name": "old chain", "proxyIds": ["p1"]}
  ]
}
"""
let legacy = try! ProfileSchema.decode(jsonData(legacyJSON))
t("legacy profile migrates to schemaVersion 2",
  legacy.schemaVersion == 2 && ProfileSchema.currentVersion == 2 && ProfileSchema.legacyVersion == 1)
t("legacy profile name is kept", legacy.name == "Legacy")
t("legacy DNS settings are kept", legacy.dnsEnabled == false && legacy.dnsPolicy?.objectValue?["mode"]?.stringValue == "remote")
t("legacy logging flag is kept", legacy.trafficLoggingEnabled == false)
t("legacy proxy is migrated", legacy.proxyConfigs.count == 1 && legacy.proxyConfigs[0].id == "p1")
t("legacy proxy type is lowercased", legacy.proxyConfigs[0].type == "socks5")
t("legacy proxy port is an Int", legacy.proxyConfigs[0].port == 1080)
t("legacy proxy sendDomain defaults to true", legacy.proxyConfigs[0].sendDomain)
t("legacy proxy sendAppId is kept", legacy.proxyConfigs[0].sendAppId)
t("legacy plaintext password is available for migration only", legacy.proxyConfigs[0].legacyPassword == "pbpass")
t("legacy proxy has no credential ref yet", legacy.proxyConfigs[0].credentialRef == nil)
t("legacy rule localId becomes the stable rule id", legacy.proxyRules[0].id == "rule-1")
t("legacy rule without an id gets a generated one", !legacy.proxyRules[1].id.isEmpty)
t("legacy rule comments default to empty", legacy.proxyRules[0].comment.isEmpty)
t("legacy rule outbound interface defaults to empty", legacy.proxyRules[0].outboundInterface.isEmpty)
t("legacy rule client match defaults to nil", legacy.proxyRules[0].clientMatch == nil)
t("legacy rule protocol is uppercased", legacy.proxyRules[1].ruleProtocol == "TCP")
t("legacy rule unknown field is kept", legacy.proxyRules[0].additionalFields["customRuleField"]?.stringValue == "kept")
t("legacy chain hop alias proxyIds becomes proxies", legacy.proxyChains[0].proxies == ["p1"])
t("legacy chain has no policy", legacy.proxyChains[0].policy == nil)
t("legacy top-level unknown field is kept", legacy.additionalFields["customTop"]?.objectValue?["x"]?.intValue == 7)
let legacyEncoded = try! ProfileSchema.encode(legacy)
let legacyEncodedText = String(data: legacyEncoded, encoding: .utf8) ?? ""
t("encoded legacy migration is schemaVersion 2", legacyEncodedText.contains("\"schemaVersion\" : 2"))
t("encoded legacy migration drops the plaintext password", !legacyEncodedText.contains("pbpass") && !legacyEncodedText.contains("\"password\""))
t("encoded legacy migration keeps the unknown rule field", legacyEncodedText.contains("customRuleField"))
t("encoded legacy migration keeps the unknown top-level field", legacyEncodedText.contains("customTop"))
t("encoded legacy migration keeps the unknown proxy field out of known keys", !legacyEncodedText.contains("legacyPassword"))

// MARK: - ProfileSchema Windows layout migration

let windowsJSON = """
{
  "Version": "1.0",
  "Name": "WinProfile",
  "IsTrafficLoggingEnabled": true,
  "CloseToTray": true,
  "NextProxyConfigId": 103,
  "LogFilters": [{"x": 1}],
  "ProxyConfigs": [
    {"Id": 101, "Name": "win socks", "Type": "SOCKS5", "Host": "127.0.0.1", "Port": "1080",
     "Username": "u", "Password": "winpass", "SendDomainToProxy": false},
    {"Id": 102, "Name": "win http", "Type": "HTTP", "Host": "127.0.0.1", "Port": 8080}
  ],
  "ProxyRules": [
    {"Name": "r-proxy", "ProcessName": "app.exe", "TargetHosts": "*.example.com",
     "TargetDomains": "example.org", "TargetPorts": "80;443", "Protocol": "TCP",
     "Action": "PROXY", "ProxyConfigId": 101, "IsEnabled": true, "LocalhostViaProxy": false},
    {"Name": "r-chain", "ProcessName": "app.exe", "TargetHosts": "example.net",
     "TargetPorts": "443", "Protocol": "TCP", "Action": "PROXY",
     "ProxyConfigId": 1001, "IsEnabled": false}
  ],
  "proxyChains": [
    {"id": 1001, "name": "win chain", "proxies": [101, 102]}
  ],
  "dnsPolicy": {"mode": "local", "leakProtection": false}
}
"""
let windows = try! ProfileSchema.decode(jsonData(windowsJSON))
t("windows profile migrates to schemaVersion 2", windows.schemaVersion == 2)
t("windows profile name is kept", windows.name == "WinProfile")
t("windows numeric proxy id becomes a string", windows.proxyConfigs[0].id == "101")
t("windows string port becomes an Int", windows.proxyConfigs[0].port == 1080)
t("windows numeric port stays an Int", windows.proxyConfigs[1].port == 8080)
t("windows proxy type is lowercased", windows.proxyConfigs[0].type == "socks5")
t("windows SendDomainToProxy alias is read", windows.proxyConfigs[0].sendDomain == false)
t("windows password is kept only for migration", windows.proxyConfigs[0].legacyPassword == "winpass")
t("windows proxy without SendDomainToProxy defaults to true", windows.proxyConfigs[1].sendDomain)
t("windows proxy rule points at the proxy id", windows.proxyRules[0].action == "101")
t("windows chain rule gets the chain prefix", windows.proxyRules[1].action == "chain:1001")
t("windows target hosts and domains are merged", windows.proxyRules[0].targetHosts == "*.example.com;example.org")
t("windows IsEnabled false is kept", windows.proxyRules[1].enabled == false)
t("windows LocalhostViaProxy is kept in additional fields",
  windows.proxyRules[0].additionalFields["LocalhostViaProxy"]?.boolValue == false)
t("windows numeric chain ids become strings",
  windows.proxyChains[0].id == "1001" && windows.proxyChains[0].proxies == ["101", "102"])
t("windows unknown top-level field is kept", windows.additionalFields["LogFilters"] != nil)
t("windows NextProxyConfigId is kept in additional fields",
  windows.additionalFields["NextProxyConfigId"]?.intValue == 103)
t("windows DNS policy is kept", windows.dnsPolicy?.objectValue?["mode"]?.stringValue == "local")
t("windows CloseToTray alias maps to closeToMenuBar", windows.closeToMenuBar == true)
t("legacy Version marker is not kept as an unknown field", windows.additionalFields["Version"] == nil)

// MARK: - ProfileSchema vNext round trip

let credential = CredentialRef.make(kind: .proxyPassword, ownerId: "proxy-1", itemId: "cred-1", label: "work")
let v2 = ProfileSchema.Document(
    name: "vNext",
    proxyConfigs: [
        ProfileSchema.Proxy(id: "proxy-1", name: "p", type: "https", host: "proxy.example.com", port: 443,
                            username: "u", credentialRef: credential,
                            sendDomain: false, sendAppId: true,
                            auth: ProfileSchema.ProxyAuth(method: .externalURL, authenticationURL: "https://auth.example.com/token"),
                            tls: ProfileSchema.ProxyTLS(serverName: "proxy.example.com", trust: .pinned,
                                                        pinnedCertificateSHA256: ["abc123"]))
    ],
    proxyRules: [
        ProfileSchema.Rule(id: "rule-1", name: "r", comment: "note", processNames: "curl",
                           targetHosts: "example.com", targetPorts: "443", ruleProtocol: "TCP",
                           action: "proxy-1", enabled: true, outboundInterface: "en0",
                           clientMatch: ProfileSchema.RuleClientMatch(addresses: ["192.168.1.10"],
                                                                      subnets: ["192.168.1.0/24"],
                                                                      macs: ["aa:bb:cc:dd:ee:ff"]))
    ],
    proxyChains: [
        ProfileSchema.Chain(id: "chain-1", name: "c", proxies: ["proxy-1", "proxy-2"],
                            policy: weighted)
    ],
    dnsEnabled: true,
    dnsPolicy: .object(["mode": .string("remote")]),
    trafficLoggingEnabled: false,
    closeToMenuBar: true,
    runAtStartup: true,
    routing: ProfileSchema.Routing(globalMode: true, globalProxyId: "proxy-1"),
    additionalFields: ["futureField": .string("kept")]
)
let v2Encoded = try! ProfileSchema.encode(v2)
let v2Decoded = try! ProfileSchema.decode(v2Encoded)
t("vNext profile round trips", v2Decoded == v2)
t("vNext profile keeps the credential reference only",
  v2Decoded.proxyConfigs[0].credentialRef == credential && v2Decoded.proxyConfigs[0].legacyPassword == nil)
t("vNext profile keeps auth and tls", v2Decoded.proxyConfigs[0].auth?.method == .externalURL
    && v2Decoded.proxyConfigs[0].tls?.trust == .pinned)
t("vNext profile rule keeps the new fields",
  v2Decoded.proxyRules[0].outboundInterface == "en0" && v2Decoded.proxyRules[0].clientMatch?.subnets == ["192.168.1.0/24"])
t("vNext profile chain keeps its policy", v2Decoded.proxyChains[0].policy == weighted)
t("vNext profile keeps routing and unknown fields",
  v2Decoded.routing?.globalProxyId == "proxy-1" && v2Decoded.additionalFields["futureField"]?.stringValue == "kept")
let v2Text = String(data: v2Encoded, encoding: .utf8) ?? ""
t("vNext encoded profile has schemaVersion 2 and no password field",
  v2Text.contains("\"schemaVersion\" : 2") && !v2Text.contains("\"password\""))

// Flat chain policy keys are accepted as aliases of the nested policy object.
let flatChain = try! ProfileSchema.decode(jsonData(#"{"proxyChains":[{"id":"c","proxies":["a"],"strategy":"failover","sticky":"process"}]}"#))
t("flat chain policy keys migrate into a policy",
  flatChain.proxyChains[0].policy?.strategy == .failover && flatChain.proxyChains[0].policy?.sticky == .process)

var badVersion = false
do {
    _ = try ProfileSchema.decode(jsonData(#"{"schemaVersion":3,"proxyConfigs":[]}"#))
} catch ProfileSchema.SchemaError.unsupportedVersion(let v) {
    badVersion = (v == 3)
} catch {}
t("unsupported schemaVersion is refused", badVersion)

var badJSON = false
do {
    _ = try ProfileSchema.decode(jsonData("not json"))
} catch {
    badJSON = true
}
t("non-JSON data is refused", badJSON)

var missingProxyID = false
do {
    _ = try ProfileSchema.decode(jsonData(#"{"proxyConfigs":[{"host":"127.0.0.1","port":1}]}"#))
} catch ProfileSchema.SchemaError.missingField(let field) {
    missingProxyID = (field == "proxyConfigs[].id")
} catch {}
t("a proxy without an id is refused", missingProxyID)

print(fails == 0 ? "wp00 contract tests: ALL PASS" : "wp00 contract tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
