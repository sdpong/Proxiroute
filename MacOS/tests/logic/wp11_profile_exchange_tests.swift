// WP11: the cross-platform profile exchange (legacy macOS, Windows/Linux
// PascalCase, schemaVersion 2), the CLI profile of a document, and the signed
// profile subscription with an injected fetcher. Compiled as main.swift by run.sh.
import Foundation
import CryptoKit

var fails = 0
func t(_ name: String, _ ok: Bool) {
    if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") }
}
func jsonData(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value) }
func text(_ data: Data) -> String { String(data: data, encoding: .utf8) ?? "" }

final class FakeCredentialStore: CredentialStoring {
    var values: [String: String] = [:]
    var storedCount = 0

    func password(for ref: CredentialRef) throws -> String? {
        if ref.provider != CredentialRef.keychainProvider {
            throw CredentialStoreError(operation: "provider", status: -1)
        }
        return values[ref.storageKey]
    }

    func store(password: String, for ref: CredentialRef) throws {
        if password.isEmpty {
            try remove(ref)
            return
        }
        values[ref.storageKey] = password
        storedCount += 1
    }

    func remove(_ ref: CredentialRef) throws {
        values.removeValue(forKey: ref.storageKey)
    }
}

// MARK: - Windows PascalCase layout

let windowsJSON = """
{
  "Version": "1.0",
  "Name": "WinProfile",
  "IsTrafficLoggingEnabled": true,
  "CloseToTray": true,
  "NextProxyConfigId": 103,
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
let winDocument = try! ProfileExchange.decode(Data(windowsJSON.utf8))
t("windows document migrates to schemaVersion 2", winDocument.schemaVersion == 2 && winDocument.name == "WinProfile")
t("windows numeric proxy ids become strings and ports become Ints",
  winDocument.proxyConfigs.map { $0.id } == ["101", "102"] && winDocument.proxyConfigs[0].port == 1080 && winDocument.proxyConfigs[1].port == 8080)
t("windows proxy aliases are read", winDocument.proxyConfigs[0].type == "socks5"
  && winDocument.proxyConfigs[0].sendDomain == false && winDocument.proxyConfigs[1].sendDomain)
t("windows password is kept only for migration", winDocument.proxyConfigs[0].legacyPassword == "winpass"
  && winDocument.proxyConfigs[0].credentialRef == nil)
t("windows rules are migrated", winDocument.proxyRules[0].action == "101"
  && winDocument.proxyRules[1].action == "chain:1001"
  && winDocument.proxyRules[0].targetHosts == "*.example.com;example.org"
  && winDocument.proxyRules[1].enabled == false)
t("windows rule unknown fields are kept", winDocument.proxyRules[0].additionalFields["LocalhostViaProxy"]?.boolValue == false)
t("windows chain and DNS policy are migrated", winDocument.proxyChains.count == 1
  && winDocument.proxyChains[0].id == "1001" && winDocument.proxyChains[0].proxies == ["101", "102"]
  && winDocument.proxyChains[0].policy == nil
  && winDocument.dnsPolicy?.objectValue?["mode"]?.stringValue == "local")
t("windows CloseToTray maps to closeToMenuBar", winDocument.closeToMenuBar == true)

let winCLI = try! CLIProfileLoader.parse(json: Data(windowsJSON.utf8))
t("the CLI reads the windows layout", winCLI.name == "WinProfile" && winCLI.proxies.count == 2)
t("the CLI proxy keeps the migrated fields", winCLI.proxies[0].id == "101" && winCLI.proxies[0].type == "socks5"
  && winCLI.proxies[0].port == 1080 && winCLI.proxies[0].password == "winpass"
  && winCLI.proxies[0].sendDomain == false && winCLI.proxies[0].credentialRef == nil)
t("the CLI rules keep the migrated actions and extras",
  winCLI.rules.count == 2 && winCLI.rules[0]["action"] as? String == "101"
  && winCLI.rules[1]["action"] as? String == "chain:1001"
  && winCLI.rules[0]["LocalhostViaProxy"] as? Bool == false)
t("the CLI chains keep the hops", winCLI.chains.count == 1
  && winCLI.chains[0]["id"] as? String == "1001" && winCLI.chains[0]["proxies"] as? [String] == ["101", "102"])
t("the CLI DNS policy is read", winCLI.dnsPolicy?["mode"] as? String == "local")
t("the windows profile has no errors", CLIProfileLoader.errors(for: winCLI).isEmpty)

// MARK: - Linux PascalCase layout (no chain policy, no chains)

let linuxJSON = """
{
  "Version": "1.0",
  "Name": "LinuxWork",
  "IsTrafficLoggingEnabled": false,
  "ProxyConfigs": [
    {"Id": 7, "Name": "edge", "Type": "SOCKS5", "Host": "10.0.0.5", "Port": "1080"}
  ],
  "ProxyRules": [
    {"Name": "web", "ProcessName": "curl", "TargetHosts": "10.0.0.0/8",
     "TargetDomains": "*.linux.test", "TargetPorts": "443", "Protocol": "TCP",
     "Action": "PROXY", "ProxyConfigId": 7, "IsEnabled": true}
  ]
}
"""
let linuxCLI = try! CLIProfileLoader.parse(json: Data(linuxJSON.utf8))
t("the CLI reads the linux PascalCase layout", linuxCLI.name == "LinuxWork"
  && linuxCLI.proxies.count == 1 && linuxCLI.proxies[0].id == "7" && linuxCLI.proxies[0].host == "10.0.0.5")
t("the linux rule merges hosts and domains", linuxCLI.rules.count == 1
  && linuxCLI.rules[0]["action"] as? String == "7"
  && linuxCLI.rules[0]["targetHosts"] as? String == "10.0.0.0/8;*.linux.test")
t("linux without chains and policy parses cleanly", linuxCLI.chains.isEmpty && linuxCLI.dnsPolicy == nil
  && linuxCLI.dnsEnabled == true && CLIProfileLoader.errors(for: linuxCLI).isEmpty)
let linuxDocument = try! ProfileExchange.decode(Data(linuxJSON.utf8))
t("linux Boolean and flags are migrated", linuxDocument.trafficLoggingEnabled == false
  && linuxDocument.runAtStartup == false && linuxDocument.closeToMenuBar == false)

// MARK: - Legacy macOS layout

let legacyJSON = """
{
  "name": "Legacy",
  "dnsEnabled": false,
  "dnsPolicy": {"mode": "remote", "leakProtection": true},
  "proxyConfigs": [
    {"id": "p1", "name": "old proxy", "type": "SOCKS5", "host": "127.0.0.1", "port": 1080,
     "username": "u1", "password": "pbpass", "sendAppId": true}
  ],
  "proxyRules": [
    {"localId": "rule-1", "name": "first", "processNames": "curl", "targetHosts": "example.com",
     "targetPorts": "80;443", "protocol": "TCP", "action": "p1", "enabled": true,
     "customRuleField": "kept"}
  ],
  "proxyChains": [{"id": "c1", "name": "old chain", "proxyIds": ["p1"]}]
}
"""
let legacyCLI = try! CLIProfileLoader.parse(json: Data(legacyJSON.utf8))
t("the CLI reads the legacy macOS layout", legacyCLI.name == "Legacy" && legacyCLI.proxies.count == 1
  && legacyCLI.proxies[0].type == "socks5" && legacyCLI.proxies[0].password == "pbpass"
  && legacyCLI.proxies[0].sendAppId == true && legacyCLI.dnsEnabled == false)
t("legacy rules keep their stable id as localId and their unknown field",
  legacyCLI.rules[0]["id"] as? String == "rule-1" && legacyCLI.rules[0]["customRuleField"] as? String == "kept")
t("legacy chain hops are read under the canonical key",
  legacyCLI.chains[0]["proxies"] as? [String] == ["p1"] && legacyCLI.chains[0]["policy"] == nil)
t("legacy DNS policy is read", legacyCLI.dnsPolicy?["mode"] as? String == "remote")

// MARK: - schemaVersion 2 round trip, credentialRef, policy, clientMatch, unknown fields

let sharedRef = CredentialRef.make(kind: .proxyPassword, ownerId: "p1", itemId: "cred-1", label: "work")
let weighted = ChainPolicy(strategy: .loadbalance, sticky: .destination, weights: ["p1": 4, "p2": 1],
                           skipUnhealthy: false, probeInterval: 45, probeTimeout: 3, onAllUnhealthy: .fail)
let v2 = ProfileSchema.Document(
    name: "V2",
    proxyConfigs: [
        ProfileSchema.Proxy(id: "p1", name: "one", type: "socks5", host: "proxy.example.com", port: 1080,
                            username: "u", credentialRef: sharedRef, sendDomain: false, sendAppId: true)
    ],
    proxyRules: [
        ProfileSchema.Rule(id: "r1", name: "web", comment: "the web", processNames: "curl",
                           targetHosts: "example.com", targetPorts: "443", ruleProtocol: "TCP",
                           action: "p1", enabled: true, outboundInterface: "en0",
                           clientMatch: ProfileSchema.RuleClientMatch(addresses: ["192.168.1.10"],
                                                                      subnets: ["192.168.1.0/24"],
                                                                      macs: ["aa:bb:cc:dd:ee:ff"]),
                           additionalFields: ["futureRuleField": .string("kept")])
    ],
    proxyChains: [
        ProfileSchema.Chain(id: "c1", name: "chain", proxies: ["p1", "p2"], policy: weighted)
    ],
    dnsEnabled: true,
    dnsPolicy: .object(["mode": .string("remote"), "leakProtection": .bool(true)]),
    trafficLoggingEnabled: false,
    closeToMenuBar: true,
    runAtStartup: true,
    routing: ProfileSchema.Routing(globalMode: true, globalProxyId: "p1"),
    additionalFields: ["futureTopField": .bool(true)])
let v2Encoded = try! ProfileSchema.encode(v2)
let v2EncodedText = text(v2Encoded)
t("the v2 export is schemaVersion 2 and carries no plaintext password",
  v2EncodedText.contains("\"schemaVersion\" : 2") && !v2EncodedText.contains("\"password\"")
    && !v2EncodedText.contains("legacyPassword"))
t("the v2 export keeps the credential reference", v2EncodedText.contains("credentialRef") && v2EncodedText.contains("cred-1"))
let v2Decoded = try! ProfileExchange.decode(v2Encoded)
t("the v2 document round trips through ProfileExchange", v2Decoded == v2)
t("the round trip keeps credentialRef", v2Decoded.proxyConfigs[0].credentialRef == sharedRef && v2Decoded.proxyConfigs[0].legacyPassword == nil)
t("the round trip keeps the chain policy", v2Decoded.proxyChains[0].policy == weighted)
t("the round trip keeps clientMatch and outbound interface",
  v2Decoded.proxyRules[0].clientMatch?.subnets == ["192.168.1.0/24"]
    && v2Decoded.proxyRules[0].outboundInterface == "en0" && v2Decoded.proxyRules[0].comment == "the web")
t("the round trip keeps unknown rule and top level fields",
  v2Decoded.proxyRules[0].additionalFields["futureRuleField"]?.stringValue == "kept"
    && v2Decoded.additionalFields["futureTopField"]?.boolValue == true
    && v2Decoded.routing?.globalProxyId == "p1")

// The app's stored pieces go through ProfileExchange.document and keep everything.
let stored = ProfileExchange.StoredProfile(
    name: "V2",
    proxyConfigs: [ProxyConfigRecord(id: "p1", name: "one", type: "socks5", host: "proxy.example.com", port: 1080,
                                     username: "u", password: "must-not-leak", credentialRef: sharedRef,
                                     sendDomain: false, sendAppId: true)],
    rules: [ProfileExchange.ruleDictionary(from: v2.proxyRules[0])],
    chains: [ProxyChain(id: "c1", name: "chain", proxyIds: ["p1", "p2"], policy: weighted)],
    dnsEnabled: true,
    dnsPolicy: ["mode": "remote", "leakProtection": true],
    trafficLoggingEnabled: false,
    closeToMenuBar: true,
    runAtStartup: true,
    routing: ProfileSchema.Routing(globalMode: true, globalProxyId: "p1"))
let storedData = try! ProfileSchema.encode(ProfileExchange.document(from: stored))
let storedText = text(storedData)
let storedDecoded = try! ProfileExchange.decode(storedData)
t("the stored profile exports as v2 without the in-memory password",
  storedText.contains("\"schemaVersion\" : 2") && !storedText.contains("must-not-leak")
    && !storedText.contains("\"password\"") && storedDecoded.proxyConfigs[0].credentialRef == sharedRef)
t("the stored profile export keeps rule extras, clientMatch and outbound interface",
  storedDecoded.proxyRules[0].additionalFields["futureRuleField"]?.stringValue == "kept"
    && storedDecoded.proxyRules[0].clientMatch?.macs == ["aa:bb:cc:dd:ee:ff"]
    && storedDecoded.proxyRules[0].outboundInterface == "en0")
t("the stored profile export keeps the policy and DNS policy",
  storedDecoded.proxyChains[0].policy == weighted
    && storedDecoded.dnsPolicy?.objectValue?["mode"]?.stringValue == "remote")
t("the stored profile export keeps routing and flags",
  storedDecoded.routing?.globalProxyId == "p1" && storedDecoded.trafficLoggingEnabled == false
    && storedDecoded.closeToMenuBar == true && storedDecoded.runAtStartup == true)

// MARK: - unsupported schemaVersion

var versionThree = false
do {
    _ = try ProfileExchange.decode(jsonData(["schemaVersion": 3, "proxyConfigs": []]))
} catch let error as ProfileExchangeError {
    versionThree = error == .unsupportedVersion(3) && error.message.contains("schemaVersion 3") && error.message.contains("2")
} catch {}
t("schemaVersion 3 is refused with a clear error", versionThree)
var cliVersionThree: String? = nil
do {
    _ = try CLIProfileLoader.parse(json: jsonData(["schemaVersion": 3, "proxyConfigs": []]))
} catch let error as CLIProfileError {
    cliVersionThree = error.message
} catch {}
t("the CLI refuses schemaVersion 3 with the same explanation",
  cliVersionThree?.contains("schemaVersion 3") == true && cliVersionThree?.contains("reads up to") == true)
var badJSON = false
do { _ = try ProfileExchange.decode(Data("nope".utf8)) } catch ProfileExchangeError.notJSONObject { badJSON = true } catch {}
t("non-JSON is refused as not JSON", badJSON)
var missingID = false
do { _ = try ProfileExchange.decode(jsonData(["proxyConfigs": [["host": "h", "port": 1]]])) }
catch ProfileExchangeError.missingField(let field) { missingID = field == "proxyConfigs[].id" } catch {}
t("a proxy without an id keeps the frozen missing-field error", missingID)
var noHost: String? = nil
do { _ = try CLIProfileLoader.parse(json: jsonData(["proxyConfigs": [["id": "x"]]])) }
catch let error as CLIProfileError { noHost = error.message } catch {}
t("the CLI still refuses a proxy without a host", noHost?.contains("no host") == true)
var notProfile: String? = nil
do { _ = try CLIProfileLoader.parse(json: jsonData(["hello": 1])) }
catch let error as CLIProfileError { notProfile = error.message } catch {}
t("the CLI still refuses JSON that is not a profile", notProfile?.contains("does not look like") == true)

// MARK: - CLI profile of a document and validation limits

let cliOfV2 = ProfileExchange.cliProfile(from: v2)
t("the CLI profile of a document keeps the credentialRef and no plaintext password",
  cliOfV2.proxies[0].credentialRef == sharedRef && cliOfV2.proxies[0].password == nil)
t("the CLI profile of a document keeps the rule fields the CLI sends",
  cliOfV2.rules[0]["id"] as? String == "r1" && cliOfV2.rules[0]["protocol"] as? String == "TCP"
    && (cliOfV2.rules[0]["clientMatch"] as? [String: Any])?["subnets"] as? [String] == ["192.168.1.0/24"]
    && cliOfV2.rules[0]["outboundInterface"] as? String == "en0"
    && cliOfV2.rules[0]["futureRuleField"] as? String == "kept")
let cliPolicy = cliOfV2.chains[0]["policy"] as? [String: Any] ?? [:]
let cliPolicyWeights = cliPolicy["weights"] as? [String: Any] ?? [:]
t("the CLI profile of a document keeps the chain policy",
  cliPolicy["strategy"] as? String == "loadbalance" && cliPolicyWeights["p1"] as? Int == 4)
t("the CLI profile of a document is valid", CLIProfileLoader.errors(for: cliOfV2).isEmpty)

let longPassword = String(repeating: "x", count: 256)
let longSocks = try! CLIProfileLoader.parse(json: jsonData([
    "proxyConfigs": [["id": "p1", "type": "socks5", "host": "h", "port": 1080, "username": "u", "password": longPassword]]
]))
t("a 256 byte SOCKS5 password is still an error after the migration",
  CLIProfileLoader.errors(for: longSocks).contains { $0.contains("255 bytes") })
let longHTTP = try! CLIProfileLoader.parse(json: jsonData([
    "proxyConfigs": [["id": "p1", "type": "http", "host": "h", "port": 8080, "username": "u", "password": longPassword]]
]))
t("a long password is still fine for an HTTP proxy after the migration",
  CLIProfileLoader.errors(for: longHTTP).isEmpty)
let badPort = try! CLIProfileLoader.parse(json: jsonData([
    "proxyConfigs": [["id": "p1", "type": "socks5", "host": "h", "port": 0]]
]))
t("a port out of range is still an error after the migration",
  CLIProfileLoader.errors(for: badPort).contains { $0.contains("port 0") })
let badProto = try! CLIProfileLoader.parse(json: jsonData([
    "proxyRules": [["protocol": "ICMP", "action": "BLOCK"]]
]))
t("an unknown rule protocol is still an error after the migration",
  CLIProfileLoader.errors(for: badProto).contains { $0.contains("TCP, UDP or BOTH") })
let badChainPolicy = try! CLIProfileLoader.parse(json: jsonData([
    "proxyConfigs": [], "proxyRules": [],
    "proxyChains": [["id": "c1", "proxies": ["p1"], "policy": ["strategy": "mystery"]]]
]))
t("an unknown chain policy strategy still produces a CLI warning",
  CLIProfileLoader.warnings(for: badChainPolicy).contains { $0.contains("chain c1") && $0.contains("mystery") })

// the saved profile path still reads a credentialRef without a password
let savedStore: [String: Any] = [
    "profiles": ["Work"], "activeProfile": "Work",
    "proxyConfigs": jsonData([["id": "p1", "type": "http", "host": "h", "port": 8080,
                               "credentialRef": ["account": "proxyPassword.p1.cred", "kind": "proxyPassword"] as [String: Any]]]),
    "proxyRules": [[String: Any]]()
]
let savedCLI = try! CLIProfileLoader.saved(named: "Work", read: { savedStore[$0] })
t("the saved profile path reads the credentialRef and no password",
  savedCLI.proxies[0].credentialRef?.account == "proxyPassword.p1.cred" && savedCLI.proxies[0].password == nil)

// MARK: - Document to the app's internal profile

let fakeStore = FakeCredentialStore()
let existingRef = CredentialRef.make(kind: .proxyPassword, ownerId: "old", itemId: "item-old")
fakeStore.values[existingRef.storageKey] = "copied-secret"
let missingRef = CredentialRef.make(kind: .proxyPassword, ownerId: "gone", itemId: "item-gone")
let importDocument = ProfileSchema.Document(
    name: "Imported",
    proxyConfigs: [
        ProfileSchema.Proxy(id: "legacy", name: "legacy", type: "socks5", host: "h1", port: 1080,
                            username: "u", legacyPassword: "legacy-pass"),
        ProfileSchema.Proxy(id: "copy", name: "copy", type: "http", host: "h2", port: 8080,
                            credentialRef: existingRef),
        ProfileSchema.Proxy(id: "unresolved", name: "unresolved", type: "http", host: "h3", port: 8080,
                            credentialRef: missingRef)
    ],
    proxyRules: v2.proxyRules,
    proxyChains: [ProfileSchema.Chain(id: "c1", name: "chain", proxies: ["legacy"], policy: weighted),
                  ProfileSchema.Chain(id: "c2", name: "bad", proxies: ["legacy"],
                                      policy: ChainPolicy(strategy: .failover))],
    dnsEnabled: false,
    dnsPolicy: .object(["mode": .string("local")]),
    trafficLoggingEnabled: false,
    closeToMenuBar: true,
    runAtStartup: true)
let imported = ProfileExchange.imported(from: importDocument, credentialStore: fakeStore)
t("a legacy plaintext password is moved to the credential store",
  imported.proxies[0].credentialRef != nil && imported.proxies[0].password == "legacy-pass"
    && fakeStore.values[imported.proxies[0].credentialRef!.storageKey] == "legacy-pass")
let encodedImported = ProxyCredentialVault.encode(imported.proxies)!
let encodedImportedText = text(encodedImported)
t("the stored records of an import carry no plaintext password",
  !encodedImportedText.contains("legacy-pass") && !encodedImportedText.contains("\"password\"")
    && encodedImportedText.contains("credentialRef"))
t("a resolvable credentialRef is copied to an item of its own",
  imported.proxies[1].credentialRef != nil && imported.proxies[1].credentialRef != existingRef
    && imported.proxies[1].password == "copied-secret"
    && fakeStore.values[imported.proxies[1].credentialRef!.storageKey] == "copied-secret"
    && fakeStore.values[existingRef.storageKey] == "copied-secret")
t("an unresolved credentialRef is dropped so the password is asked again",
  imported.proxies[2].credentialRef == nil && imported.proxies[2].password == nil)
t("imported rules keep id, comment, clientMatch and unknown fields",
  imported.rules[0]["id"] as? String == "r1" && imported.rules[0]["comment"] as? String == "the web"
    && (imported.rules[0]["clientMatch"] as? [String: Any])?["addresses"] as? [String] == ["192.168.1.10"]
    && imported.rules[0]["futureRuleField"] as? String == "kept")
t("imported chains keep the hops and the policy",
  imported.chains.count == 2 && imported.chains[0].proxyIds == ["legacy"] && imported.chains[0].policy == weighted
    && imported.chains[1].policy == ChainPolicy(strategy: .failover))
t("imported profile keeps DNS and the other flags",
  imported.name == "Imported" && imported.dnsEnabled == false && imported.dnsPolicy?["mode"] as? String == "local"
    && imported.trafficLoggingEnabled == false && imported.closeToMenuBar == true && imported.runAtStartup == true)
t("no chain policy problems are reported for a known policy", imported.notes.isEmpty)

// MARK: - Signed subscription

func manifestData(payload: Data, keyId: String, privateKey: Curve25519.Signing.PrivateKey,
                  version: Int = 1, algorithm: String = "ed25519",
                  publishedAt: String? = "2026-12-25T00:00:00Z",
                  tamperSignature: Bool = false,
                  signOver: Data? = nil) -> Data {
    let signature = try! privateKey.signature(for: signOver ?? payload)
    var sigData = signature
    if tamperSignature { sigData[0] ^= 0xff }
    var object: [String: Any] = [
        "version": version,
        "keyId": keyId,
        "algorithm": algorithm,
        "payload": payload.base64EncodedString(),
        "signature": sigData.base64EncodedString()
    ]
    if let publishedAt { object["publishedAt"] = publishedAt }
    return jsonData(object)
}

final class FakeSubscriptionFetcher: ProfileSubscriptionFetching {
    var responses: [Result<ProfileSubscriptionHTTPResponse, Error>] = []
    var seenETags: [String?] = []
    var seenTimeouts: [TimeInterval] = []
    var seenURLs: [URL] = []

    func get(_ url: URL, ifNoneMatch: String?, timeout: TimeInterval, maxBytes: Int) throws -> ProfileSubscriptionHTTPResponse {
        seenURLs.append(url)
        seenETags.append(ifNoneMatch)
        seenTimeouts.append(timeout)
        guard !responses.isEmpty else { throw ProfileSubscriptionError.transport("no answer") }
        return try responses.removeFirst().get()
    }
}

let privateKey = Curve25519.Signing.PrivateKey()
let publicBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
let subscriptionPayload = try! ProfileSchema.encode(ProfileSchema.Document(
    name: "Subscribed",
    proxyConfigs: [ProfileSchema.Proxy(id: "sp1", name: "sub", type: "socks5", host: "sub.example.com", port: 1080)],
    proxyRules: [ProfileSchema.Rule(id: "sr1", name: "all", processNames: "*", targetHosts: "*",
                                    targetPorts: "*", ruleProtocol: "BOTH", action: "sp1")]))
let trustText = """
# comment line is ignored
work=\(publicBase64)
other = AAAA
broken line
"""
let parsedTrust = ProfileSubscriptionTrust.parse(trustText)
t("trusted keys are parsed from keyId=base64 lines",
  parsedTrust["work"] == publicBase64 && parsedTrust["other"] == "AAAA" && parsedTrust.count == 2)
t("the trust store key is the app's defaults key",
  ProfileSubscriptionTrust.defaultsKey == "profileSubscriptionTrustedKeys")

func goodResponse(_ body: Data, etag: String? = "\"v1\"") -> ProfileSubscriptionHTTPResponse {
    var headers: [String: String] = ["Content-Type": "application/json"]
    if let etag { headers["ETag"] = etag }
    return ProfileSubscriptionHTTPResponse(statusCode: 200, headers: headers, body: body)
}

let fetcher = FakeSubscriptionFetcher()
let manifest = manifestData(payload: subscriptionPayload, keyId: "work", privateKey: privateKey)
fetcher.responses = [.success(goodResponse(manifest))]
let client = ProfileSubscriptionClient(trustedKeys: ["work": publicBase64], fetcher: fetcher)
let first = try! client.check(urlString: "https://profiles.example.com/work.json?token=SECRET", etag: nil)
if case .verified(let verified) = first {
    t("a first signed 200 answer is verified", verified.document.name == "Subscribed"
      && verified.document.proxyConfigs.count == 1 && verified.document.proxyRules.count == 1
      && verified.keyId == "work" && verified.etag == "\"v1\""
      && verified.publishedAt == "2026-12-25T00:00:00Z")
    t("the verified payload is the exact signed bytes", verified.payload == subscriptionPayload)
} else {
    t("a first signed 200 answer is verified", false)
    t("the verified payload is the exact signed bytes", false)
}
t("the first request sends no If-None-Match and the configured timeout",
  fetcher.seenETags == [nil] && fetcher.seenTimeouts == [ProfileSubscriptionClient.defaultTimeout]
    && fetcher.seenURLs.first?.scheme == "https")

// ETag / 304: not modified, nothing to apply
let etagFetcher = FakeSubscriptionFetcher()
etagFetcher.responses = [
    .success(goodResponse(manifest, etag: "\"v1\"")),
    .success(ProfileSubscriptionHTTPResponse(statusCode: 304, headers: ["ETag": "\"v1\""], body: Data()))
]
let etagClient = ProfileSubscriptionClient(trustedKeys: ["work": publicBase64], fetcher: etagFetcher)
let checkOne = try! etagClient.check(urlString: "https://profiles.example.com/work.json", etag: nil)
let checkTwo = try! etagClient.check(urlString: "https://profiles.example.com/work.json", etag: "\"v1\"")
t("the second check sends If-None-Match with the last ETag", etagFetcher.seenETags == [nil, "\"v1\""])
t("a 304 answer is reported as not modified with its ETag",
  checkTwo == .notModified(etag: "\"v1\"") && checkOne != checkTwo)
var appliedFrom304 = false
let apply304 = ProfileSubscriptionClient.apply(checkTwo) { _ in appliedFrom304 = true; return true }
t("a 304 answer is never applied", !apply304 && !appliedFrom304)

// bad signature, tampered profile, unknown key, invalid public key, wrong algorithm/version
func rejection(_ label: String, response: ProfileSubscriptionHTTPResponse,
               keys: [String: String] = ["work": publicBase64]) -> ProfileSubscriptionError? {
    let fake = FakeSubscriptionFetcher()
    fake.responses = [.success(response)]
    let c = ProfileSubscriptionClient(trustedKeys: keys, fetcher: fake)
    do {
        _ = try c.check(urlString: "https://profiles.example.com/work.json?token=SECRET", etag: nil)
        return nil
    } catch let error as ProfileSubscriptionError {
        t("\(label) is refused with a structured error", !error.code.isEmpty && !error.message.isEmpty)
        return error
    } catch {
        return nil
    }
}

let badSignature = rejection("a bad signature", response: goodResponse(manifestData(payload: subscriptionPayload, keyId: "work", privateKey: privateKey, tamperSignature: true)))
t("a bad signature is refused", badSignature == .invalidSignature)
t("a bad signature error carries no URL or token",
  !(badSignature?.message.contains("SECRET") ?? true) && !(badSignature?.message.contains("https://") ?? true)
    && !(badSignature?.message.contains("token") ?? true))

var tamperedProfile = subscriptionPayload
if let range = tamperedProfile.range(of: Data("sub.example.com".utf8)) {
    tamperedProfile.replaceSubrange(range, with: Data("evil.example.com".utf8))
}
let tampered = rejection("a tampered profile with the old signature",
                         response: goodResponse(manifestData(payload: tamperedProfile, keyId: "work",
                                                             privateKey: privateKey, signOver: subscriptionPayload)))
t("a tampered profile is refused as a bad signature", tampered == .invalidSignature)

let unknownKey = rejection("an unknown keyId", response: goodResponse(manifestData(payload: subscriptionPayload, keyId: "stranger", privateKey: privateKey)))
t("an unknown keyId is refused without trusting any embedded key", unknownKey == .unknownKeyId("stranger"))
let invalidKey = rejection("an invalid trusted key", response: goodResponse(manifest), keys: ["work": "not-base64!!"])
t("an invalid trusted public key is refused", invalidKey == .invalidPublicKey("work"))
let wrongAlgorithm = rejection("an unsupported algorithm", response: goodResponse(manifestData(payload: subscriptionPayload, keyId: "work", privateKey: privateKey, algorithm: "rsa")))
t("an unsupported signature algorithm is refused", wrongAlgorithm == .unsupportedAlgorithm)
let wrongVersion = rejection("an unsupported manifest version", response: goodResponse(manifestData(payload: subscriptionPayload, keyId: "work", privateKey: privateKey, version: 2)))
t("an unsupported manifest version is refused", wrongVersion == .unsupportedManifestVersion(2))
let invalidManifest = rejection("a malformed manifest", response: goodResponse(Data("not json".utf8)))
t("a malformed manifest is refused", invalidManifest == .invalidManifest)
let badStatus = rejection("a 500 answer", response: ProfileSubscriptionHTTPResponse(statusCode: 500, headers: [:], body: Data()))
t("an unexpected HTTP status is refused with its code", badStatus == .unexpectedStatus(500) && badStatus?.code == "unexpected_status")
let futureProfile = try! ProfileSchema.encode(ProfileSchema.Document(schemaVersion: 3, name: "Future", proxyConfigs: []))
let futureSigned = rejection("a signed profile of schemaVersion 3", response: goodResponse(manifestData(payload: futureProfile, keyId: "work", privateKey: privateKey)))
if case .invalidProfile(let detail)? = futureSigned {
    t("a signed profile of a newer schemaVersion is refused by the frozen schema", detail.contains("schemaVersion 3"))
} else {
    t("a signed profile of a newer schemaVersion is refused by the frozen schema", false)
}

// size limits
let bigFetcher = FakeSubscriptionFetcher()
bigFetcher.responses = [.success(goodResponse(Data(repeating: 0x20, count: 4096)))]
var bigClient = ProfileSubscriptionClient(trustedKeys: ["work": publicBase64], fetcher: bigFetcher)
bigClient.maxResponseBytes = 1024
var responseTooLarge: ProfileSubscriptionError? = nil
do { _ = try bigClient.check(urlString: "https://profiles.example.com/work.json", etag: nil) }
catch let error as ProfileSubscriptionError { responseTooLarge = error }
t("a response above the size limit is response_too_large", responseTooLarge == .responseTooLarge)

let hugePayload = Data(repeating: 0x61, count: 64)
let hugeFetcher = FakeSubscriptionFetcher()
hugeFetcher.responses = [.success(goodResponse(manifestData(payload: hugePayload, keyId: "work", privateKey: privateKey)))]
var payloadClient = ProfileSubscriptionClient(trustedKeys: ["work": publicBase64], fetcher: hugeFetcher)
payloadClient.maxPayloadBytes = 32
var payloadTooLarge: ProfileSubscriptionError? = nil
do { _ = try payloadClient.check(urlString: "https://profiles.example.com/work.json", etag: nil) }
catch let error as ProfileSubscriptionError { payloadTooLarge = error }
t("a decoded payload above the size limit is payload_too_large", payloadTooLarge == .payloadTooLarge)

// timeout and transport errors
let timeoutFetcher = FakeSubscriptionFetcher()
timeoutFetcher.responses = [.failure(ProfileSubscriptionError.transport("The subscription request timed out."))]
var timeoutClient = ProfileSubscriptionClient(trustedKeys: ["work": publicBase64], fetcher: timeoutFetcher)
timeoutClient.timeout = 2.5
var timeoutError: ProfileSubscriptionError? = nil
do { _ = try timeoutClient.check(urlString: "https://profiles.example.com/work.json", etag: nil) }
catch let error as ProfileSubscriptionError { timeoutError = error }
t("a timeout surfaces as a transport error and passes the configured timeout",
  timeoutError?.code == "transport" && timeoutError?.message.contains("timed out") == true
    && timeoutFetcher.seenTimeouts == [2.5])
let leakFetcher = FakeSubscriptionFetcher()
leakFetcher.responses = [.failure(NSError(domain: "test", code: 1,
                                          userInfo: [NSLocalizedDescriptionKey: "https://profiles.example.com/work.json?token=SECRET failed"]))]
let leakClient = ProfileSubscriptionClient(trustedKeys: ["work": publicBase64], fetcher: leakFetcher)
var leakError: ProfileSubscriptionError? = nil
do { _ = try leakClient.check(urlString: "https://profiles.example.com/work.json?token=SECRET", etag: nil) }
catch let error as ProfileSubscriptionError { leakError = error }
t("an unknown transport failure is reported without the URL, query or token",
  leakError?.code == "transport" && !(leakError?.message.contains("SECRET") ?? true)
    && !(leakError?.message.contains("https://") ?? true) && !(leakError?.message.contains("token") ?? true))

// non-HTTPS and malformed URLs never reach the fetcher
let unencryptedFetcher = FakeSubscriptionFetcher()
let unencryptedClient = ProfileSubscriptionClient(trustedKeys: ["work": publicBase64], fetcher: unencryptedFetcher)
var insecure: ProfileSubscriptionError? = nil
do { _ = try unencryptedClient.check(urlString: "http://profiles.example.com/work.json", etag: nil) }
catch let error as ProfileSubscriptionError { insecure = error }
t("an http subscription URL is refused before any request", insecure == .insecureURL && unencryptedFetcher.seenURLs.isEmpty)
var invalidURL: ProfileSubscriptionError? = nil
do { _ = try unencryptedClient.check(urlString: "not a url", etag: nil) }
catch let error as ProfileSubscriptionError { invalidURL = error }
t("a malformed subscription URL is refused before any request", invalidURL == .invalidURL && unencryptedFetcher.seenURLs.isEmpty)
var urlWithCredentials: ProfileSubscriptionError? = nil
do { _ = try unencryptedClient.check(urlString: "https://user:secret@profiles.example.com/work.json", etag: nil) }
catch let error as ProfileSubscriptionError { urlWithCredentials = error }
t("a URL carrying user info is refused and no secret is echoed",
  urlWithCredentials == .invalidURL && !(urlWithCredentials?.message.contains("secret") ?? true)
    && unencryptedFetcher.seenURLs.isEmpty)

// error structure: every failure has a stable code and a non-empty message without the URL
let structureSamples: [ProfileSubscriptionError] = [
    .invalidURL, .insecureURL, .transport("x"), .responseTooLarge, .payloadTooLarge,
    .unexpectedStatus(503), .invalidManifest, .unsupportedManifestVersion(9),
    .unsupportedAlgorithm, .unknownKeyId("k"), .invalidPublicKey("k"), .invalidSignature,
    .invalidProfile("detail")
]
let codes = Set(structureSamples.map { $0.code })
t("every subscription error case has its own stable code", codes.count == structureSamples.count
  && !codes.contains(""))
t("every subscription error message is non-empty and carries no URL",
  structureSamples.allSatisfy { !$0.message.isEmpty && !$0.message.contains("://") })
let formulas: [ProfileSubscriptionError] = [.unexpectedStatus(503), .unknownKeyId("bad\nkey\tid"),
                                            .unsupportedManifestVersion(7), .invalidProfile("detail")]
t("formatted subscription errors name the status, version or sanitized key",
  formulas.contains { $0.message.contains("503") } && formulas.contains { $0.message.contains("7") }
    && formulas.contains { $0.message.contains("detail") }
    && formulas.contains { $0.message.contains("badkeyid") && !$0.message.contains("\n") })

// manual apply: a verified profile is imported as a new profile, existing ones are untouched
let existingProfile = try! ProfileSchema.encode(ProfileSchema.Document(
    name: "Work",
    proxyConfigs: [ProfileSchema.Proxy(id: "old", name: "old", type: "http", host: "10.0.0.1", port: 8080)],
    proxyRules: []))
var profilesInStore: [String: Data] = ["Work": existingProfile]
let appliedVerified = ProfileSubscriptionClient.apply(first) { data in
    guard let document = try? ProfileExchange.decode(data) else { return false }
    var base = document.name.trimmingCharacters(in: .whitespaces)
    if base.isEmpty { base = "Imported" }
    var newName = base
    var index = 2
    while profilesInStore[newName] != nil {
        newName = "\(base) (\(index))"
        index += 1
    }
    // same as the app: the imported profile's data is the verified bytes
    profilesInStore[newName] = data
    return true
}
t("apply imports a verified profile as a new profile", appliedVerified && profilesInStore.count == 2
  && profilesInStore["Subscribed"] == subscriptionPayload)
t("apply never overwrites an existing profile", profilesInStore["Work"] == existingProfile)
t("apply refuses a result that is not verified", !ProfileSubscriptionClient.apply(first, importProfile: { _ in false }))

print(fails == 0 ? "wp11 profile exchange tests: ALL PASS" : "wp11 profile exchange tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
