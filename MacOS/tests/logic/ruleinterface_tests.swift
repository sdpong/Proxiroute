import Foundation

// WP13a: the outbound network interface of one rule.
//
// What this test pins:
//
//   - a rule carries an optional outbound interface through the rule model,
//     the engine rules of the preferences, the payload to the extension and
//     the dry run;
//   - the rule's interface wins when it names one, and the global Outgoing
//     Interface option answers when it does not; a rule without one keeps
//     the old shape and the old identity;
//   - the engine carries the interface of the deciding rule on every action
//     and through a chain;
//   - the diagnostic of a missing interface is safe, names only the
//     interface, and is keyed so that it is written once per interface;
//   - the extension decodes the field, keeps the old fallback of the global
//     option, and refuses a flow whose rule names a missing interface;
//   - the source guards of the app and the extension.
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

func checkEqual<T: Equatable>(_ name: String, _ got: T, _ expected: T) {
    check(name, got == expected)
}

func jsonData(_ text: String) -> Data {
    return Data(text.utf8)
}

func occurrences(of needle: String, in text: String) -> Int {
    var count = 0
    var rest = text
    while let range = rest.range(of: needle) {
        count += 1
        rest = String(rest[range.upperBound...])
    }
    return count
}

// The text of one function of a source file, from its name to its closing brace.
func functionBody(_ name: String, in text: String) -> String? {
    guard let start = text.range(of: "func \(name)") else { return nil }
    let after = text[start.upperBound...]
    guard let open = after.firstIndex(of: "{") else { return nil }
    var depth = 0
    var inString = false
    var escaped = false
    var index = open
    while index < text.endIndex {
        let ch = text[index]
        if escaped {
            escaped = false
        } else if inString {
            if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
        } else if ch == "\"" {
            inString = true
        } else if ch == "{" {
            depth += 1
        } else if ch == "}" {
            depth -= 1
            if depth == 0 { return String(text[start.lowerBound...index]) }
        }
        index = text.index(after: index)
    }
    return nil
}

func source(_ name: String, in directory: String?) -> String {
    guard let directory = directory else { return "" }
    let path = (directory as NSString).appendingPathComponent(name)
    return (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}

let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"]
let extensionDir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"]
let providerSource = source("AppProxyProvider.swift", in: extensionDir)
let rulesViewSource = source("ProxyRulesView.swift", in: appDir)
let ruleManagerSource = source("RuleManager.swift", in: appDir)
let testerSource = source("RuleTesterView.swift", in: appDir)
check("the sources of the program were read",
      !providerSource.isEmpty && !rulesViewSource.isEmpty
        && !ruleManagerSource.isEmpty && !testerSource.isEmpty)

// MARK: - the pure helper of the interface

checkEqual("an interface name is trimmed", RuleInterface.name(" en0 "), "en0")
check("an empty or blank interface name is no interface",
      RuleInterface.name("") == nil && RuleInterface.name("   ") == nil && RuleInterface.name(nil) == nil)

let ruleWins = RuleInterface.choice(rule: "en0", global: "wifi")
check("the interface of the rule wins over the global one",
      ruleWins == RuleInterface.Choice(name: "en0", fromRule: true))
let globalAnswers = RuleInterface.choice(rule: nil, global: "wifi")
check("the global interface answers when the rule names none",
      globalAnswers == RuleInterface.Choice(name: "wifi", fromRule: false))
let blankRule = RuleInterface.choice(rule: "   ", global: " en1 ")
check("a blank rule interface leaves the global interface to answer",
      blankRule == RuleInterface.Choice(name: "en1", fromRule: false))
let noInterface = RuleInterface.choice(rule: "", global: "")
check("no interface at all leaves the route to the system",
      noInterface == RuleInterface.Choice(name: nil, fromRule: false))

let routeOptions = RouteOptions.fromDictionary(["outboundInterface": "wifi"])
check("the extension options still carry the global interface",
      routeOptions.outboundInterface == "wifi")
check("the rule's interface wins over the extension global option",
      RuleInterface.choice(rule: "en0", global: routeOptions.outboundInterface)
        == RuleInterface.Choice(name: "en0", fromRule: true))
check("the extension global option answers a rule without an interface",
      RuleInterface.choice(rule: nil, global: routeOptions.outboundInterface)
        == RuleInterface.Choice(name: "wifi", fromRule: false))

check("an ordinary interface name is valid",
      RuleInterface.isValidName("en0") && RuleInterface.isValidName("utun3")
        && RuleInterface.isValidName("bridge-0"))
check("an empty interface name is the system route and is valid",
      RuleInterface.isValidName("") && RuleInterface.isValidName("   "))
check("a name with a space is not valid", !RuleInterface.isValidName("en 0"))
check("a name longer than fifteen characters is not valid",
      !RuleInterface.isValidName("abcdefghijklmnop"))
check("a name with a strange character is not valid", !RuleInterface.isValidName("en0;rm"))

// MARK: - the missing interface line

let missingKey = RuleInterface.missingKey("en9")
check("the key of a missing interface names the interface",
      missingKey == "rule-interface:en9")
check("the key is the same every time the same interface is asked for",
      RuleInterface.missingKey("en9") == missingKey)
check("another interface has another key",
      RuleInterface.missingKey("en0") != missingKey)
let missingLine = RuleInterface.missingMessage("en9")
check("the line says which interface is not there",
      missingLine.contains("en9") && missingLine.lowercased().contains("not there"))
check("the line says the connection is refused",
      missingLine.lowercased().contains("refused"))
check("the line carries no proxy address or credential",
      !missingLine.contains("proxy.example") && !missingLine.contains("socks5")
        && !missingLine.lowercased().contains("password"))

// The same gate the extension uses: one line per key.
var warnedKeys = Set<String>()
func firstWarning(for interface: String) -> Bool {
    return warnedKeys.insert(RuleInterface.missingKey(interface)).inserted
}
check("the first flow of a missing interface writes the line",
      firstWarning(for: "en9"))
check("the second flow of the same missing interface writes nothing",
      !firstWarning(for: "en9"))
check("another missing interface writes its own line once",
      firstWarning(for: "en8") && !firstWarning(for: "en8"))

// MARK: - the rule in the preferences

func ruleDict(processes: String = "com.example.Safari", hosts: String = "example.com",
              ports: String = "443", proto: String = "TCP", action: String = "p1",
              enabled: Bool = true, interface: String? = nil) -> [String: Any] {
    var dict: [String: Any] = [
        "id": "rule-1",
        "name": "synthetic rule",
        "processNames": processes,
        "targetHosts": hosts,
        "targetPorts": ports,
        "protocol": proto,
        "action": action,
        "enabled": enabled
    ]
    if let interface { dict["outboundInterface"] = interface }
    return dict
}

let fromPrefs = EngineRulesFromPreferences.rules(of: [ruleDict(interface: " en0 ")])
checkEqual("the interface of a rule is read out of the preferences",
          fromPrefs.first?.outboundInterface, "en0")
let legacyPrefs = EngineRulesFromPreferences.rules(of: [ruleDict()])
check("a rule without an interface has none in the engine",
      legacyPrefs.first?.outboundInterface == nil)
let blankPrefs = EngineRulesFromPreferences.rules(of: [ruleDict(interface: "   ")])
check("a blank interface is no interface in the engine",
      blankPrefs.first?.outboundInterface == nil)

// MARK: - the engine carries the interface of the deciding rule

func proxy(_ id: String, _ type: String = "socks5") -> ProxyEndpoint {
    return ProxyEndpoint(id: id, name: "", type: type, host: "proxy.example", port: 1080,
                         username: nil, password: nil)
}

let socks = proxy("p1")
let target = FlowTarget(name: "example.com", port: 443)

let directDecision = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "DIRECT", outboundInterface: "en0")],
    target: target, proxies: [socks], chains: [:])
check("a DIRECT rule decision carries the interface",
      directDecision.upstream == .direct && directDecision.outboundInterface == "en0")

let blockDecision = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "BLOCK", outboundInterface: "en0")],
    target: target, proxies: [socks], chains: [:])
check("a BLOCK rule decision carries the interface",
      blockDecision.upstream == .blocked && blockDecision.outboundInterface == "en0")

let proxyDecision = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "p1", outboundInterface: "en0")],
    target: target, proxies: [socks], chains: [:])
check("a proxy rule decision carries the interface",
      proxyDecision.upstream == .proxy(socks) && proxyDecision.outboundInterface == "en0")

let chainDecision = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "chain:c1", outboundInterface: "en0")],
    target: target, proxies: [socks], chains: ["c1": ["p1"]])
check("a chain rule decision carries the interface",
      chainDecision.upstream == .chain([socks]) && chainDecision.outboundInterface == "en0")

let brokenChain = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "chain:missing", outboundInterface: "en0")],
    target: target, proxies: [socks], chains: [:])
check("a chain that cannot work still says the rule's interface and why it fell back",
      brokenChain.upstream == .direct && brokenChain.outboundInterface == "en0"
        && brokenChain.note != nil)

let missingProxy = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "gone", outboundInterface: "en0")],
    target: target, proxies: [socks], chains: [:])
check("a rule that names a missing proxy carries its interface and its note",
      missingProxy.upstream == .direct && missingProxy.outboundInterface == "en0"
        && missingProxy.note != nil)

let withoutInterface = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "p1")],
    target: target, proxies: [socks], chains: [:])
check("a rule without an interface decides as before and carries none",
      withoutInterface.upstream == .proxy(socks) && withoutInterface.outboundInterface == nil)

let noMatch = ProxyRuleEngine.decide(
    rules: [EngineRule(action: "BLOCK", hosts: ["other.example"], outboundInterface: "en0")],
    target: target, proxies: [socks], chains: [:])
check("the default decision has no interface",
      noMatch.upstream == .direct && noMatch.action == nil && noMatch.outboundInterface == nil)

// MARK: - the dry run and the tester

let dryRule = RuleDryRunRule(dict: ruleDict(interface: "en0"))
check("the dry run rule keeps the interface in its engine rule",
      dryRule.engineRule.outboundInterface == "en0")
let localInput = RuleDryRunInput(bundleId: "com.example.Safari", processName: "Safari",
                                 host: "example.com", port: 443, transport: .tcp,
                                 hasProgramIdentity: true)
let localResult = RuleDryRun.evaluate(input: localInput, rules: [dryRule],
                                      settings: RouteSettings(), proxies: [socks], chains: [:])
check("the dry run shows the interface of the matched rule",
      localResult.matchedIndex == 0 && localResult.outboundInterface == "en0")

var globalSettings = RouteSettings()
globalSettings.outboundInterface = "wifi"
let globalOnlyRule = RuleDryRunRule(dict: ruleDict(interface: nil))
let globalOnlyResult = RuleDryRun.evaluate(input: localInput, rules: [globalOnlyRule],
                                           settings: globalSettings, proxies: [socks], chains: [:])
check("the dry run shows the global interface when the rule names none",
      globalOnlyResult.outboundInterface == "wifi")

let ruleOverGlobalResult = RuleDryRun.evaluate(input: localInput, rules: [dryRule],
                                               settings: globalSettings, proxies: [socks], chains: [:])
check("the dry run shows the rule's interface over the global one",
      ruleOverGlobalResult.outboundInterface == "en0")

let noProgramInput = RuleDryRunInput(host: "example.com", port: 443, transport: .tcp,
                                     hasProgramIdentity: false)
let noProgramRule = RuleDryRunRule(dict: ruleDict(processes: "", interface: "en0"))
let noProgramResult = RuleDryRun.evaluate(input: noProgramInput, rules: [noProgramRule],
                                          settings: globalSettings, proxies: [socks], chains: [:])
check("the dry run of the traffic without a program carries the rule's interface",
      noProgramResult.matchedIndex == 0 && noProgramResult.outboundInterface == "en0")

let emptyDefault = RuleDryRun.evaluate(input: localInput, rules: [globalOnlyRule],
                                       settings: RouteSettings(), proxies: [socks], chains: [:])
check("a rule and a machine without an interface show none",
      emptyDefault.outboundInterface == nil)

check("the tester shows the outbound interface",
      testerSource.contains("outcome.outboundInterface")
        && testerSource.contains("L10n.f(\"Outbound interface: %@\", outboundInterface)"))

// MARK: - the payload to the extension and the identity of the list

let oldRule = ruleDict(interface: nil)
let oldPayload = RuleManager.rulePayload([oldRule])
check("a rule without an interface writes no interface in the payload",
      oldPayload.first?["outboundInterface"] == nil)
let oldIdentity = RuleListIdentity.identity(of: oldPayload)

let blankPayload = RuleManager.rulePayload([ruleDict(interface: "  ")])
check("a blank interface is not written in the payload",
      blankPayload.first?["outboundInterface"] == nil
        && RuleListIdentity.identity(of: blankPayload) == oldIdentity)

let interfacePayload = RuleManager.rulePayload([ruleDict(interface: " en0 ")])
checkEqual("the interface is written in the payload, trimmed",
          interfacePayload.first?["outboundInterface"] as? String, "en0")
check("the identity of a list changes when a rule names an interface",
      RuleListIdentity.identity(of: interfacePayload) != oldIdentity)

// MARK: - the extension decodes the rule

func extensionRule(_ json: String) -> ProxyRule? {
    return try? JSONDecoder().decode(ProxyRule.self, from: jsonData(json))
}

let fullRuleJSON = """
{"ruleId":7,"ruleID":"rule-1","processNames":"com.example.Safari","targetHosts":"example.com","targetPorts":"443","ruleProtocol":"TCP","ruleAction":"p1","enabled":true,"outboundInterface":" en0 "}
"""
let decodedWithInterface = extensionRule(fullRuleJSON)
checkEqual("the extension decodes the interface of a rule",
          decodedWithInterface?.outboundInterface, "en0")
let legacyRuleJSON = """
{"ruleId":8,"processNames":"com.example.Safari","targetHosts":"example.com","targetPorts":"443","ruleProtocol":"TCP","ruleAction":"DIRECT"}
"""
let decodedLegacy = extensionRule(legacyRuleJSON)
checkEqual("an old rule without an interface decodes with an empty one",
          decodedLegacy?.outboundInterface, "")
let blankRuleJSON = """
{"ruleId":9,"processNames":"com.example.Safari","targetHosts":"example.com","targetPorts":"443","ruleProtocol":"TCP","ruleAction":"DIRECT","outboundInterface":"   "}
"""
checkEqual("a blank interface decodes as an empty one",
          extensionRule(blankRuleJSON)?.outboundInterface, "")
if let decoded = decodedWithInterface,
   let data = try? JSONEncoder().encode(decoded),
   let roundTrip = try? JSONDecoder().decode(ProxyRule.self, from: data) {
    checkEqual("the extension rule keeps the interface in a round trip",
              roundTrip.outboundInterface, "en0")
} else {
    check("the extension rule keeps the interface in a round trip", false)
}

// MARK: - the source guards of the app

check("the app rule has the interface and its coding key",
      rulesViewSource.contains("var outboundInterface: String")
        && rulesViewSource.contains("case outboundInterface"))
check("the app rule decodes and encodes the interface",
      rulesViewSource.contains("try c.decodeIfPresent(String.self, forKey: .outboundInterface) ?? \"\"")
        && rulesViewSource.contains("if !outboundInterface.isEmpty")
        && rulesViewSource.contains("try c.encode(outboundInterface, forKey: .outboundInterface)"))
check("the app rule reads and writes the interface in the preferences",
      rulesViewSource.contains("RuleInterface.name(dict[\"outboundInterface\"] as? String)")
        && rulesViewSource.contains("if let named = RuleInterface.name(outboundInterface)")
        && rulesViewSource.contains("out[\"outboundInterface\"] = named"))
check("the rule editor has the interface input and its validation",
      rulesViewSource.contains("@State private var outboundInterface: String")
        && rulesViewSource.contains("_outboundInterface = State(initialValue: existingRule?.outboundInterface ?? \"\")")
        && rulesViewSource.contains("text: $outboundInterface")
        && rulesViewSource.contains("L10n.t(\"Outbound Interface\")")
        && rulesViewSource.contains("RuleInterface.isValidName(outboundInterface)")
        && rulesViewSource.contains("outboundInterface: RuleInterface.name(outboundInterface) ?? \"\""))
check("the rule list shows the interface beside the action",
      rulesViewSource.contains("RuleInterface.name(rule.outboundInterface)")
        && rulesViewSource.contains("Leaves through interface %@"))
check("the rule payload sends a non-empty interface only",
      ruleManagerSource.contains("if let outboundInterface = RuleInterface.name(rule[\"outboundInterface\"] as? String)")
        && ruleManagerSource.contains("payload[\"outboundInterface\"] = outboundInterface"))

// MARK: - the source guards of the extension

if let make = functionBody("makeUpstreamConnection", in: providerSource) {
    check("the connection takes a per-flow interface parameter",
          make.contains("outboundInterface: String? = nil) -> UpstreamConnection?"))
    check("the connection uses the rule over the global option",
          make.contains("RuleInterface.choice(rule: outboundInterface, global: options.outboundInterface)"))
    check("a missing rule interface writes one safe line and refuses",
          make.contains("if choice.fromRule")
            && make.contains("warnOnce(RuleInterface.missingKey(wanted), RuleInterface.missingMessage(wanted))")
            && make.contains("return nil"))
    check("a missing global interface keeps the old fallback",
          make.contains("the system picks the way out")
            && make.contains("createTCPConnection(to: NWHostEndpoint"))
    check("the old connections are used when no interface is asked for",
          make.contains("return BoundUpstreamConnection(host: host, port: port, interface: interface, queue: connectionQueue)")
            && make.contains("return createTCPConnection(to: NWHostEndpoint(hostname: host, port: port)"))
} else {
    check("the connection helper was found", false)
}

if let flow = functionBody("proxyTCPFlow", in: providerSource) {
    check("the TCP flow passes the rule that names the interface",
          flow.contains("outboundInterface: String? = nil"))
    check("the TCP flow refuses a connection whose interface is missing",
          flow.contains("guard let proxyConnection = makeUpstreamConnection")
            && flow.contains("outboundInterface: outboundInterface")
            && flow.contains("flow.closeReadWithError(FlowFailure.refused)")
            && flow.contains("flow.closeWriteWithError(FlowFailure.refused)"))
    check("the TCP retry keeps the interface of the rule",
          flow.contains("outboundInterface: outboundInterface)"))
} else {
    check("the TCP flow helper was found", false)
}

let tcpFlowBody = functionBody("handleTCPFlow", in: providerSource) ?? ""
check("the TCP flow passes the interface of the matched rule",
      occurrences(of: "outboundInterface: RuleInterface.name(matchedRule?.outboundInterface)",
                  in: tcpFlowBody) == 2)

if let udpFlow = functionBody("handleUDPFlow", in: providerSource) {
    check("the UDP flow passes the interface of the matched rule",
          udpFlow.contains("outboundInterface: RuleInterface.name(matchedRule?.outboundInterface)"))
} else {
    check("the UDP flow helper was found", false)
}

if let handshake = functionBody("startUDPHandshake", in: providerSource) {
    check("the UDP handshake passes the interface to the connection",
          handshake.contains("outboundInterface: String? = nil")
            && handshake.contains("outboundInterface: outboundInterface)"))
    check("the UDP handshake closes waiting sockets when the interface is missing",
          handshake.contains("guard let tcpConnection = makeUpstreamConnection")
            && handshake.contains("self.failUDPPending(key: key)")
            && handshake.contains("return"))
    check("the UDP retries keep the interface",
          occurrences(of: "outboundInterface: outboundInterface)", in: handshake) >= 2)
} else {
    check("the UDP handshake helper was found", false)
}

if let pool = functionBody("udpPoolKey", in: providerSource) {
    check("a UDP association is kept apart by the rule's interface",
          pool.contains("outboundInterface: String? = nil")
            && pool.contains("RuleInterface.name(outboundInterface)")
            && pool.contains("return base + \"|\\(named)\""))
} else {
    check("the UDP pool key helper was found", false)
}

check("the extension rule decodes the interface field",
      providerSource.contains("case outboundInterface")
        && providerSource.contains("forKey: .outboundInterface")
        && providerSource.contains("RuleInterface.name(try container.decodeIfPresent(String.self, forKey: .outboundInterface)) ?? \"\""))

// MARK: - the end

if fails == 0 {
    print("rule interface tests: ALL PASS")
} else {
    print("rule interface tests: \(fails) FAILED")
    exit(1)
}
