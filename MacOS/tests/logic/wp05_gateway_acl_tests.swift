import Foundation

// WP05: the access control of the gateway clients.
//
// The tests here are the parts that need no root and no machine that is a
// gateway: the store of the policy, the language between the app and the
// helper, the rules the filter is given, the second line of admission in the
// app, and the places in the source that keep a policy from being lost when
// the watchdog puts the rules back.
//
// Compiled as main.swift by run.sh.

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

func jsonData(_ text: String) -> Data { Data(text.utf8) }

// ---------------------------------------------------------------------------
// The store of the policy
// ---------------------------------------------------------------------------

let suite = "com.sdpong.proxiroute.wp05.tests.\(ProcessInfo.processInfo.processIdentifier)"
let defaults = UserDefaults(suiteName: suite)!
defaults.removePersistentDomain(forName: suite)

check("the policy has a key of its own", GatewayAccessPolicyStore.storageKey == "gatewayAccessControl")
check("the policy is not kept in the routing options", GatewayAccessPolicyStore.storageKey != RouteSettings.storageKey)

let fresh = GatewayAccessPolicyStore.load(from: defaults)
check("a policy that was never written is off", !fresh.enabled)
check("a policy that was never written allows every client", fresh.defaultPolicy == .allow)
check("a policy that was never written has no rules",
      fresh.trustedClients.isEmpty && fresh.deniedClients.isEmpty)

let saved = GatewayAccessControl(enabled: true,
                                 defaultPolicy: .deny,
                                 trustedClients: [AccessClientRule(cidr: "192.168.1.10")],
                                 deniedClients: [AccessClientRule(cidr: "192.168.1.50")],
                                 clientIdentity: .ip,
                                 rejectAction: .reject,
                                 auditDenied: true,
                                 auditAllowed: true)
GatewayAccessPolicyStore.save(saved, to: defaults)
check("a saved policy comes back the way it went in", GatewayAccessPolicyStore.load(from: defaults) == saved)

defaults.set(jsonData("{}"), forKey: GatewayAccessPolicyStore.storageKey)
let emptyObject = GatewayAccessPolicyStore.load(from: defaults)
check("an empty policy object is the old behaviour",
      !emptyObject.enabled && emptyObject.defaultPolicy == .allow)

defaults.set(Data("not json at all".utf8), forKey: GatewayAccessPolicyStore.storageKey)
check("a policy that cannot be read is the old behaviour",
      GatewayAccessPolicyStore.load(from: defaults) == GatewayAccessControl())

defaults.removePersistentDomain(forName: suite)

// The text of the list of clients in the window.
let parsed = GatewayAccessPolicyStore.parseClientList("192.168.1.10\n192.168.1.0/24, 10.0.0.5 aa-bb-cc-dd-ee-ff")
check("the list of clients is read from lines and commas", parsed.count == 3)
check("the first CIDR of the list is kept", parsed.first?.cidr == "192.168.1.10")
check("the MAC of a rule is kept", parsed.last?.mac == "aa-bb-cc-dd-ee-ff")
let parsedText = GatewayAccessPolicyStore.formatClientList(parsed)
check("the list of clients is written back", parsedText.contains("192.168.1.10"))
check("the MAC is written back with its rule", parsedText.contains("10.0.0.5 aa-bb-cc-dd-ee-ff"))

// ---------------------------------------------------------------------------
// What the frozen contract refuses
// ---------------------------------------------------------------------------

let validPolicy = GatewayAccessControl(enabled: true, defaultPolicy: .deny,
                                       trustedClients: [AccessClientRule(cidr: "192.168.1.0/24")],
                                       deniedClients: [AccessClientRule(cidr: "192.168.1.50")])
check("a valid gateway policy has no validation error", validPolicy.validationErrors().isEmpty)
check("an invalid CIDR is reported",
      !GatewayAccessControl(trustedClients: [AccessClientRule(cidr: "not-an-address")]).validationErrors().isEmpty)
check("an IPv6 CIDR is accepted by the gateway since WP14",
      GatewayAccessControl(trustedClients: [AccessClientRule(cidr: "2001:db8::/64")]).validationErrors().isEmpty)
check("an invalid MAC is reported by the gateway",
      !GatewayAccessControl(deniedClients: [AccessClientRule(cidr: "192.168.1.5", mac: "aa:bb")]).validationErrors().isEmpty)

// ---------------------------------------------------------------------------
// The language between the app and the helper
// ---------------------------------------------------------------------------

check("the protocol is version 2", GatewayProtocol.version == "2")
check("the access control language is version 1", GatewayProtocol.accessControlVersion == 1)

let enableWithPolicy = GatewayProtocol.Request.enable(interface: "en0", redirectPort: 18081,
                                                       redirectAddress: "192.168.1.134",
                                                       proxyHosts: ["203.0.113.10"],
                                                       accessPolicy: validPolicy)
guard let enableData = GatewayProtocol.encode(enableWithPolicy),
      let enableBack = GatewayProtocol.decodeRequest(enableData) else {
    print("FAIL the question with a policy could not be read back")
    exit(1)
}
check("a question with a policy comes back the way it went out", enableBack == enableWithPolicy)
check("the policy of the question is kept", enableBack.accessPolicy == validPolicy)

let oldQuestion = try! JSONDecoder().decode(GatewayProtocol.Request.self,
                                            from: jsonData(#"{"command":"enable","interface":"en0","redirectPort":18081}"#))
check("a question of an older app has no policy", oldQuestion.accessPolicy == nil)
check("a question of an older app still asks to turn the gateway on", oldQuestion.command == .enable)

var answerWithPolicy = GatewayProtocol.Response.success(message: "The gateway is on.", version: "2")
answerWithPolicy.accessControlVersion = GatewayProtocol.accessControlVersion
answerWithPolicy.supportsAccessControl = true
answerWithPolicy.accessPolicyFingerprint = GatewayProtocol.accessPolicyFingerprint(validPolicy)
guard let answerData = GatewayProtocol.encode(answerWithPolicy),
      let answerBack = GatewayProtocol.decodeResponse(answerData) else {
    print("FAIL the answer with a policy could not be read back")
    exit(1)
}
check("an answer with the capability comes back the way it went out", answerBack == answerWithPolicy)
check("the capability of the answer is kept", answerBack.supportsAccessControl == true)
check("the policy fingerprint of the answer is kept",
      answerBack.accessPolicyFingerprint == GatewayProtocol.accessPolicyFingerprint(validPolicy))

let oldAnswer = try! JSONDecoder().decode(GatewayProtocol.Response.self,
                                          from: jsonData(#"{"ok":true,"version":"1","gatewayEnabled":true}"#))
check("an answer of an older helper has no capability", oldAnswer.supportsAccessControl == nil)
check("an answer of an older helper has no access control version", oldAnswer.accessControlVersion == nil)
check("an answer of an older helper has no fingerprint", oldAnswer.accessPolicyFingerprint == nil)

check("the fingerprint of a policy is stable",
      GatewayProtocol.accessPolicyFingerprint(validPolicy) == GatewayProtocol.accessPolicyFingerprint(validPolicy))
check("a missing policy and a default policy have the same fingerprint",
      GatewayProtocol.accessPolicyFingerprint(nil) == GatewayProtocol.accessPolicyFingerprint(GatewayAccessControl()))
check("another policy has another fingerprint",
      GatewayProtocol.accessPolicyFingerprint(validPolicy) != GatewayProtocol.accessPolicyFingerprint(GatewayAccessControl()))

check("a policy that is off does not need enforcement",
      !GatewayProtocol.policyNeedsEnforcement(GatewayAccessControl(enabled: false, defaultPolicy: .deny)))
check("a policy that allows every client and denies none does not need enforcement",
      !GatewayProtocol.policyNeedsEnforcement(GatewayAccessControl(enabled: true, defaultPolicy: .allow)))
check("a policy that denies by default needs enforcement",
      GatewayProtocol.policyNeedsEnforcement(GatewayAccessControl(enabled: true, defaultPolicy: .deny)))
check("a policy with a denied client needs enforcement",
      GatewayProtocol.policyNeedsEnforcement(GatewayAccessControl(enabled: true,
                                                                  deniedClients: [AccessClientRule(cidr: "192.168.1.50")])))

check("an older helper is not taken for a helper that can enforce a policy",
      !GatewayProtocol.helperSupportsAccessControl(oldAnswer))
check("a helper that says that it can enforce a policy is believed",
      GatewayProtocol.helperSupportsAccessControl(answerBack))
var wrongVersion = answerBack
wrongVersion.accessControlVersion = 0
check("a helper with another access control version is not believed",
      !GatewayProtocol.helperSupportsAccessControl(wrongVersion))
var noSupport = answerBack
noSupport.supportsAccessControl = false
check("a helper that says it does not support the policy is not believed",
      !GatewayProtocol.helperSupportsAccessControl(noSupport))
check("a helper that says that it applied the policy of now is believed",
      GatewayProtocol.helperAppliesPolicy(answerBack, policy: validPolicy))
check("a helper that says that it applied another policy is not believed",
      !GatewayProtocol.helperAppliesPolicy(answerBack, policy: GatewayAccessControl()))
check("an older helper does not say that it applied a policy",
      !GatewayProtocol.helperAppliesPolicy(oldAnswer, policy: nil))

// ---------------------------------------------------------------------------
// The rules of the filter
// ---------------------------------------------------------------------------

let ownAddress = "192.168.1.134"
let subnet = "192.168.1.0/24"
let proxyAddress = "203.0.113.10"

func rules(_ policy: GatewayAccessControl?) -> GatewayFilter.Rules {
    return GatewayFilter.Rules(interface: "en0",
                               address: ownAddress,
                               subnet: subnet,
                               redirectPort: 18081,
                               ownAddresses: [ownAddress, "127.0.0.1"],
                               proxyAddresses: [proxyAddress],
                               accessPolicy: policy)
}

func place(of needle: String, in text: String) -> Int? {
    guard let range = text.range(of: needle) else { return nil }
    return text.distance(from: text.startIndex, to: range.lowerBound)
}

let baseline = rules(nil)
let baselineText = baseline.text
check("the rules without a policy are the old rules",
      baselineText.hasPrefix("no rdr on en0 from 192.168.1.134 to any\n")
        && baselineText.contains("rdr pass on en0 proto tcp from 192.168.1.0/24 to 192.168.1.134 port 443 -> 192.168.1.134 port 18081"))
check("the rules without a policy have no rule of the filtering part",
      !baselineText.contains("\nblock ") && !baselineText.contains("\npass ") && !baselineText.contains("\nmatch "))
check("a policy that is off keeps the old rules word for word",
      rules(GatewayAccessControl(enabled: false, defaultPolicy: .deny,
                                 deniedClients: [AccessClientRule(cidr: "192.168.1.50")])).text == baselineText)

let denyByDefault = GatewayAccessControl(enabled: true,
                                         defaultPolicy: .deny,
                                         trustedClients: [AccessClientRule(cidr: "192.168.1.0/25")],
                                         deniedClients: [AccessClientRule(cidr: "192.168.1.10")],
                                         rejectAction: .drop)
let denyText = rules(denyByDefault).text
check("the traffic of this machine is still let go of first",
      denyText.hasPrefix("no rdr on en0 from 192.168.1.134 to any\nno nat on en0 from 192.168.1.134 to any\n"))
if let ownPlace = place(of: "no rdr on en0 to 192.168.1.134", in: denyText),
   let firstRdr = place(of: "rdr pass on en0", in: denyText) {
    check("the traffic meant for this machine is still let go of", ownPlace > firstRdr)
}
check("a denied client is kept out of the redirect",
      denyText.contains("no rdr on en0 from 192.168.1.10/32 to any"))
check("a denied client is kept out of the translation",
      denyText.contains("no nat on en0 from 192.168.1.10/32 to any"))
if let deniedRdr = place(of: "no rdr on en0 from 192.168.1.10/32 to any", in: denyText),
   let firstRdr = place(of: "rdr pass on en0", in: denyText) {
    check("the denied client is kept out before any client is taken in", deniedRdr < firstRdr)
}
check("with the default deny only the trusted client is taken in",
      denyText.contains("rdr pass on en0 proto tcp from 192.168.1.0/25 to 192.168.1.134 port 443 -> 192.168.1.134 port 18081"))
check("no redirect is made for the whole subnet under the default deny",
      !denyText.contains("rdr pass on en0 proto tcp from 192.168.1.0/24"))
check("the trusted client is translated", denyText.contains("nat on en0 from 192.168.1.0/25 to any -> (en0)"))
check("the proxy of the app is still left alone",
      denyText.contains("no rdr on en0 from 192.168.1.0/25 to 203.0.113.10"))
check("a denied client is dropped", denyText.contains("block drop in quick on en0 from 192.168.1.10/32 to any"))
if let natPlace = place(of: "nat on en0 from 192.168.1.0/25 to any -> (en0)", in: denyText),
   let blockPlace = place(of: "block drop in quick on en0", in: denyText) {
    check("the rule of the filtering part comes after the translation part", natPlace < blockPlace)
}
check("the rules of the policy are seen as the rules of the gateway in place",
      GatewayFilter.rulesInPlace(text: denyText, address: ownAddress, port: 18081))

var rejectPolicy = denyByDefault
rejectPolicy.rejectAction = .reject
let rejectText = rules(rejectPolicy).text
check("the reject action refuses with a return",
      rejectText.contains("block return in quick on en0 from 192.168.1.10/32 to any"))
check("the reject action does not drop", !rejectText.contains("block drop in quick"))

let allowWithDenied = GatewayAccessControl(enabled: true,
                                           defaultPolicy: .allow,
                                           deniedClients: [AccessClientRule(cidr: "192.168.1.50")],
                                           rejectAction: .reject)
let allowDeniedText = rules(allowWithDenied).text
check("with the default allow every other client is taken in",
      allowDeniedText.contains("rdr pass on en0 proto tcp from 192.168.1.0/24 to 192.168.1.134 port 443 -> 192.168.1.134 port 18081"))
check("with the default allow the subnet is still translated",
      allowDeniedText.contains("nat on en0 from 192.168.1.0/24 to any -> (en0)"))
check("a denied client under the default allow is kept out before the others are taken in",
      (place(of: "no rdr on en0 from 192.168.1.50/32 to any", in: allowDeniedText) ?? Int.max)
        < (place(of: "rdr pass on en0", in: allowDeniedText) ?? Int.min))
check("a denied client under the default allow is still refused",
      allowDeniedText.contains("block return in quick on en0 from 192.168.1.50/32 to any"))

let denyEveryClient = GatewayAccessControl(enabled: true, defaultPolicy: .deny)
let denyAllText = rules(denyEveryClient).text
check("with no trusted client the whole subnet is kept out of the redirect",
      denyAllText.contains("no rdr on en0 from 192.168.1.0/24 to any"))
check("with no trusted client the whole subnet is kept out of the translation",
      denyAllText.contains("no nat on en0 from 192.168.1.0/24 to any"))
check("with no trusted client the rules are still seen in place",
      GatewayFilter.rulesInPlace(text: denyAllText, address: ownAddress, port: 18081))
check("with no trusted client no client is taken in before the subnet is kept out",
      (place(of: "no rdr on en0 from 192.168.1.0/24 to any", in: denyAllText) ?? Int.max)
        < (place(of: "rdr pass on en0", in: denyAllText) ?? Int.min))

let mixedRules = GatewayAccessControl(enabled: true,
                                      defaultPolicy: .deny,
                                      trustedClients: [AccessClientRule(cidr: "2001:db8::/64"),
                                                       AccessClientRule(cidr: "not-an-address"),
                                                       AccessClientRule(cidr: "192.168.1.20")])
let mixedText = rules(mixedRules).text
check("an IPv6 rule is not written into the rules of the gateway", !mixedText.contains("2001:db8"))
check("an invalid rule is not written into the rules of the gateway", !mixedText.contains("not-an-address"))
check("the valid trusted rule is written into the rules of the gateway",
      mixedText.contains("rdr pass on en0 proto tcp from 192.168.1.20/32 to 192.168.1.134 port 443"))

// The policy is part of the rules, so the rules made again for another
// address can carry the policy with them.
let armed = rules(denyByDefault)
let rebuilt = GatewayFilter.Rules(interface: armed.interface,
                                  address: "192.168.1.200",
                                  subnet: subnet,
                                  redirectPort: armed.redirectPort,
                                  ownAddresses: ["192.168.1.200"],
                                  proxyAddresses: armed.proxyAddresses,
                                  accessPolicy: armed.accessPolicy)
check("the rules carry the policy they were made with", armed.accessPolicy == denyByDefault)
check("the rules made again keep the policy", rebuilt.accessPolicy == denyByDefault)
check("the rules made again still keep the denied client out",
      rebuilt.text.contains("block drop in quick on en0 from 192.168.1.10/32 to any"))
check("two rules with different policies are not the same rules",
      armed != GatewayFilter.Rules(interface: armed.interface, address: armed.address,
                                   subnet: armed.subnet, redirectPort: armed.redirectPort,
                                   ownAddresses: armed.ownAddresses,
                                   proxyAddresses: armed.proxyAddresses))

// ---------------------------------------------------------------------------
// The second line of admission in the app
// ---------------------------------------------------------------------------

let ownSet: Set<String> = [ownAddress, "127.0.0.1"]
check("a client the policy denies is denied by the second line",
      GatewayClientAdmission.decision(clientAddress: "192.168.1.10", ownAddresses: ownSet, policy: denyByDefault) == .deny)
check("a trusted client is allowed by the second line",
      GatewayClientAdmission.decision(clientAddress: "192.168.1.20", ownAddresses: ownSet, policy: denyByDefault) == .allow)
check("the traffic of this machine is never denied by the policy of the clients",
      GatewayClientAdmission.decision(clientAddress: ownAddress, ownAddresses: ownSet, policy: denyByDefault) == .allow)
check("the loopback is never denied by the policy of the clients",
      GatewayClientAdmission.decision(clientAddress: "127.0.0.1", ownAddresses: ownSet, policy: denyByDefault) == .allow)
check("a disabled policy allows everyone through the second line",
      GatewayClientAdmission.decision(clientAddress: "192.168.1.10", ownAddresses: ownSet,
                                      policy: GatewayAccessControl(enabled: false, defaultPolicy: .deny)) == .allow)

let denyAudit = GatewayClientAdmission.auditMessage(clientAddress: "192.168.1.10", transport: "TCP",
                                                     decision: .deny, policy: denyByDefault)
check("a denied client is audited when the policy asks for it", denyAudit != nil)
check("the line of the audit names the client and the transport",
      denyAudit?.contains("192.168.1.10") == true && denyAudit?.contains("TCP") == true)
check("the line of the audit carries no proxy address", denyAudit?.contains(proxyAddress) != true)
check("a denied client is not audited when the policy does not ask for it",
      GatewayClientAdmission.auditMessage(clientAddress: "192.168.1.10", transport: "TCP",
                                          decision: .deny,
                                          policy: GatewayAccessControl(enabled: true, defaultPolicy: .deny,
                                                                       auditDenied: false)) == nil)
check("an allowed client is not audited by default",
      GatewayClientAdmission.auditMessage(clientAddress: "192.168.1.20", transport: "UDP",
                                          decision: .allow, policy: denyByDefault) == nil)
var auditAllow = denyByDefault
auditAllow.auditAllowed = true
check("an allowed client is audited when the policy asks for it",
      GatewayClientAdmission.auditMessage(clientAddress: "192.168.1.20", transport: "UDP",
                                          decision: .allow, policy: auditAllow)?.contains("192.168.1.20") == true)
check("a disabled policy writes nothing in the audit",
      GatewayClientAdmission.auditMessage(clientAddress: "192.168.1.10", transport: "TCP",
                                          decision: .allow,
                                          policy: GatewayAccessControl(enabled: false, auditAllowed: true)) == nil)

// ---------------------------------------------------------------------------
// The places in the source that keep the policy from being lost
// ---------------------------------------------------------------------------

let helperDir = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
let helperSource = (try? String(contentsOfFile: helperDir + "/GatewayHelper.swift", encoding: .utf8)) ?? ""
let filterSource = (try? String(contentsOfFile: helperDir + "/GatewayFilter.swift", encoding: .utf8)) ?? ""
let protocolSource = (try? String(contentsOfFile: appDir + "/GatewayProtocol.swift", encoding: .utf8)) ?? ""
let controllerSource = (try? String(contentsOfFile: appDir + "/GatewayController.swift", encoding: .utf8)) ?? ""
let planeSource = (try? String(contentsOfFile: appDir + "/GatewayDataPlane.swift", encoding: .utf8)) ?? ""

check("the source of the helper is there", !helperSource.isEmpty)
check("the source of the filter is there", !filterSource.isEmpty)
check("the source of the controller is there", !controllerSource.isEmpty)
check("the source of the data plane is there", !planeSource.isEmpty)

check("the helper and the protocol speak the same version",
      helperSource.contains("static let version = \"2\"")
        && protocolSource.contains("static let version = \"2\""))
check("the helper says that it supports the access policy in its status",
      helperSource.contains("answer.supportsAccessControl = true")
        && helperSource.contains("answer.accessControlVersion = GatewayProtocol.accessControlVersion"))
check("the helper says which policy its rules were armed with",
      helperSource.contains("answer.accessPolicyFingerprint = GatewayProtocol.accessPolicyFingerprint(accessPolicy)"))
check("the helper checks the policy before it touches the machine",
      helperSource.contains("policy.validationErrors()"))
check("the helper puts the policy into the rules",
      helperSource.contains("accessPolicy: accessPolicy)"))
check("the helper keeps the policy when the watchdog puts the rules back",
      helperSource.contains("accessPolicy: armed.accessPolicy)"))

check("the controller checks the capability of the helper before a policy that denies",
      controllerSource.contains("helperSupportsAccessControl("))
check("the controller checks that the helper applied the policy of now",
      controllerSource.contains("helperAppliesPolicy("))
check("the controller keeps the fingerprint of the policy among the conditions of the gateway being on",
      controllerSource.contains("&& policyInPlace"))
check("the controller gives the policy to the helper when it turns the gateway on",
      controllerSource.contains("accessPolicy: accessPolicy)"))
check("the controller saves the policy in its own store",
      controllerSource.contains("GatewayAccessPolicyStore.save("))

var decisionsInPlane = 0
for line in planeSource.split(separator: "\n") {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("//") { continue }
    if trimmed.contains("GatewayClientAdmission.decision(") { decisionsInPlane += 1 }
}
check("the app checks the policy after the connection is taken in and after the datagram comes in",
      decisionsInPlane >= 2)
check("the app does not ask the kernel where a denied connection was going",
      (place(of: "GatewayClientAdmission.decision(", in: planeSource) ?? Int.max)
        < (place(of: "askWhereItWasGoing(peer: peer", in: planeSource) ?? Int.min))
check("the app audits the denied client",
      planeSource.contains("GatewayClientAdmission.auditMessage("))

if fails > 0 {
    print("wp05 gateway ACL tests: \(fails) FAIL")
    exit(1)
}
print("wp05 gateway ACL tests: all pass")
