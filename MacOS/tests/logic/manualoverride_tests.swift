import Foundation

// WP13b: the temporary manual override.
//
// What this test pins:
//
//   - the validation of a request (ttl bounds, selector, action, patterns);
//   - the override rule has the fields of the rule model, sits in front of
//     the original list, is deterministic, and is read by the existing rule
//     engine with the existing semantics (host, port, protocol, chain);
//   - the expiry is decided by the supplied `now`, the remaining time counts
//     down without a sleep, and the expired state is handed back once;
//   - cancel and expiry leave the original list exactly as it was;
//   - the log lines name proxies and chains by id and carry no address, no
//     credential and no user label;
//   - the sources: the logic has no preference store, timer, queue or sleep,
//     and the app hooks start, cancel, the banner, the timer and the restore.
//
// Compiled as main.swift by run.sh. Synthetic values only.

setvbuf(stdout, nil, _IONBF, 0)

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

func sameRules(_ a: [[String: Any]], _ b: [[String: Any]]) -> Bool {
    guard a.count == b.count else { return false }
    for (x, y) in zip(a, b) {
        guard NSDictionary(dictionary: x).isEqual(NSDictionary(dictionary: y)) else { return false }
    }
    return true
}

let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
let proxyCatalog = ManualOverrideCatalog(proxyIds: ["p1", "p2"],
                                         chains: ["c1": ["p1"], "c2": ["p1", "p2"],
                                                  "empty": [], "ghost": ["missing"]])

// MARK: - validation

let validProxy = ManualOverrideRequest(processNames: "TestApp",
                                       targetHosts: "proxy.example.com",
                                       targetPorts: "443",
                                       transport: .tcp,
                                       action: "p1",
                                       ttlSeconds: 60)
check("a valid proxy request passes", ManualOverride.validate(validProxy, catalog: proxyCatalog) == nil)

let validChain = ManualOverrideRequest(targetHosts: "*.proxy.example.com",
                                       targetPorts: "443,8443",
                                       transport: .tcp,
                                       action: "chain:c1",
                                       ttlSeconds: 120)
check("a valid chain request passes", ManualOverride.validate(validChain, catalog: proxyCatalog) == nil)

let validHostOnly = ManualOverrideRequest(targetHosts: "127.0.0.1",
                                          targetPorts: "8000-9000",
                                          transport: .both,
                                          action: "p2",
                                          ttlSeconds: 30)
check("a host and port request with no process passes",
      ManualOverride.validate(validHostOnly, catalog: proxyCatalog) == nil)

check("a ttl of zero is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "p1", ttlSeconds: 0),
                              catalog: proxyCatalog) == .ttlOutOfRange)
check("a negative ttl is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "p1", ttlSeconds: -5),
                              catalog: proxyCatalog) == .ttlOutOfRange)
check("a ttl above the limit is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "p1",
                                                    ttlSeconds: ManualOverride.maximumTTLSeconds + 1),
                              catalog: proxyCatalog) == .ttlOutOfRange)
check("the smallest ttl is accepted",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "p1", ttlSeconds: 1),
                              catalog: proxyCatalog) == nil)
check("the largest ttl is accepted",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "p1",
                                                    ttlSeconds: ManualOverride.maximumTTLSeconds),
                              catalog: proxyCatalog) == nil)

check("a request with no selector is refused",
      ManualOverride.validate(ManualOverrideRequest(action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .missingSelector)
check("a request with only blank selectors is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "   ", targetHosts: " ", targetPorts: "\t",
                                                    action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .missingSelector)

check("an empty action is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidAction)
check("DIRECT is not a manual override action",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "DIRECT", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidAction)
check("BLOCK is not a manual override action",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "BLOCK", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidAction)
check("an action with an address is refused as an action",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp",
                                                    action: "http://127.0.0.1:8080", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidAction)
check("an action with a host and port is refused as an action",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp",
                                                    action: "127.0.0.1:1080", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidAction)
check("a proxy id that is not in the list is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "ghost", ttlSeconds: 60),
                              catalog: proxyCatalog) == .proxyNotFound)
check("a chain that is not in the list is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "chain:nope", ttlSeconds: 60),
                              catalog: proxyCatalog) == .chainNotFound)
check("a chain with no hop is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "chain:empty", ttlSeconds: 60),
                              catalog: proxyCatalog) == .chainHasNoProxy)
check("a chain with a missing hop is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "chain:missing-hop", ttlSeconds: 60),
                              catalog: ManualOverrideCatalog(proxyIds: ["p1"], chains: ["missing-hop": ["p1", "p9"]]))
        == .proxyNotFound)
check("a chain on UDP is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", transport: .udp,
                                                    action: "chain:c1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .chainCannotCarryUDP)
check("a chain on BOTH is accepted, the chain carrying its TCP part",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", transport: .both,
                                                    action: "chain:c2", ttlSeconds: 60),
                              catalog: proxyCatalog) == nil)

check("a newline in the process names is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp\nOther", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidCharacters)
check("a newline in the hosts is refused",
      ManualOverride.validate(ManualOverrideRequest(targetHosts: "proxy.example.com\nhost", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidCharacters)
check("a newline in the label is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "p1", ttlSeconds: 60,
                                                    label: "one\ntwo"),
                              catalog: proxyCatalog) == .invalidCharacters)
check("a label that is too long is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp", action: "p1", ttlSeconds: 60,
                                                    label: String(repeating: "a",
                                                                  count: ManualOverride.maximumLabelLength + 1)),
                              catalog: proxyCatalog) == .labelTooLong)

check("an empty process entry is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: "TestApp,,Other", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidProcessPattern)
check("a process list of only separators is refused",
      ManualOverride.validate(ManualOverrideRequest(processNames: ",;", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidProcessPattern)
check("a host entry with a space is refused",
      ManualOverride.validate(ManualOverrideRequest(targetHosts: "bad host", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidHostPattern)
check("a host list with an empty entry is refused",
      ManualOverride.validate(ManualOverrideRequest(targetHosts: "a.example.com;;b.example.com", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidHostPattern)
check("a cidr host is refused because the extension does not match it",
      ManualOverride.validate(ManualOverrideRequest(targetHosts: "127.0.0.0/8", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidHostPattern)
check("a port of zero is refused",
      ManualOverride.validate(ManualOverrideRequest(targetPorts: "0", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidPortPattern)
check("a port above 65535 is refused",
      ManualOverride.validate(ManualOverrideRequest(targetPorts: "443,70000", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidPortPattern)
check("a backwards range is refused",
      ManualOverride.validate(ManualOverrideRequest(targetPorts: "9000-8000", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidPortPattern)
check("a text port is refused",
      ManualOverride.validate(ManualOverrideRequest(targetPorts: "https", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidPortPattern)
check("an empty port entry is refused",
      ManualOverride.validate(ManualOverrideRequest(targetPorts: "443,,80", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == .invalidPortPattern)
check("a star port is accepted",
      ManualOverride.validate(ManualOverrideRequest(targetPorts: "*", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == nil)
check("a star host and star process are accepted",
      ManualOverride.validate(ManualOverrideRequest(processNames: "*", targetHosts: "*", action: "p1", ttlSeconds: 60),
                              catalog: proxyCatalog) == nil)

// MARK: - the rule and the existing engine

let rule = ManualOverride.ruleDictionary(for: validProxy)
check("the rule has the stable id of the override", rule["id"] as? String == "manual-override")
check("the rule is enabled", rule["enabled"] as? Bool == true)
check("the rule carries the fields of the rule model",
      rule["processNames"] as? String == "TestApp"
        && rule["targetHosts"] as? String == "proxy.example.com"
        && rule["targetPorts"] as? String == "443"
        && rule["protocol"] as? String == "TCP"
        && rule["action"] as? String == "p1")
check("the rule is deterministic",
      NSDictionary(dictionary: rule).isEqual(NSDictionary(dictionary: ManualOverride.ruleDictionary(for: validProxy))))

let originalRules: [[String: Any]] = [
    ["id": "r1", "name": "First", "processNames": "", "targetHosts": "proxy.example.com",
     "targetPorts": "443", "protocol": "TCP", "action": "DIRECT", "enabled": true],
    ["id": "r2", "name": "Second", "processNames": "TestApp", "targetHosts": "",
     "targetPorts": "", "protocol": "BOTH", "action": "p2", "enabled": true]
]
let originalSnapshot = originalRules.map { NSDictionary(dictionary: $0) }

var tracker = ManualOverrideTracker()
let startOutcome = tracker.start(validProxy, at: baseTime, id: "ov-1", catalog: proxyCatalog)
guard case .started(let proxyState) = startOutcome else {
    check("the valid request starts", false)
    exit(1)
}
check("the valid request starts", true)
check("the active state is the started state", tracker.active == proxyState)
check("the expiry is the start plus the ttl",
      proxyState.expiresAt == baseTime.addingTimeInterval(60))
check("the remaining ttl at the start is the whole ttl",
      proxyState.remainingTTL(at: baseTime) == 60
        && proxyState.remainingSeconds(at: baseTime) == 60)
check("the remaining ttl counts down with the supplied now",
      proxyState.remainingTTL(at: baseTime.addingTimeInterval(20)) == 40
        && proxyState.remainingSeconds(at: baseTime.addingTimeInterval(20)) == 40)
check("the remaining ttl is never negative",
      proxyState.remainingTTL(at: baseTime.addingTimeInterval(1000)) == 0
        && proxyState.remainingSeconds(at: baseTime.addingTimeInterval(1000)) == 0)
check("the override is not expired before its moment", !proxyState.isExpired(at: baseTime.addingTimeInterval(59.999)))
check("the override is expired at its moment", proxyState.isExpired(at: baseTime.addingTimeInterval(60)))
check("the override is expired after its moment", proxyState.isExpired(at: baseTime.addingTimeInterval(61)))
check("the state names the rule and the proxy by id",
      proxyState.ruleID == "manual-override" && proxyState.actionLabel == "proxy:p1")
check("the default label names the selector and the proxy by id",
      proxyState.label.contains("TestApp") && proxyState.label.contains("proxy:p1")
        && !proxyState.label.contains("1080"))

let effective = ManualOverride.effectiveRules(original: originalRules, active: proxyState)
check("the override rule is put in front of the original list",
      effective.count == originalRules.count + 1
        && effective[0]["id"] as? String == "manual-override"
        && effective[1]["id"] as? String == "r1"
        && effective[2]["id"] as? String == "r2")
check("the original rules are not edited in place",
      originalRules.count == originalSnapshot.count
        && zip(originalRules, originalSnapshot).allSatisfy { NSDictionary(dictionary: $0.0).isEqual($0.1) })
check("the original rule ids are untouched",
      effective.dropFirst().compactMap { $0["id"] as? String } == ["r1", "r2"])

// The existing engine reads the override rule the way it reads any rule.
// A rule that names a program is skipped by the client engine (it is the
// extension that matches the process of this machine), so the target-only
// request is the one that engine sees.
let selectorRequest = ManualOverrideRequest(targetHosts: "proxy.example.com",
                                            targetPorts: "443",
                                            transport: .tcp,
                                            action: "p1",
                                            ttlSeconds: 60)
var selectorTracker = ManualOverrideTracker()
guard case .started(let selectorState) = selectorTracker.start(selectorRequest, at: baseTime,
                                                               id: "ov-engine", catalog: proxyCatalog) else {
    check("the target-only request starts", false)
    exit(1)
}
let selectorRules = ManualOverride.effectiveRules(original: originalRules, active: selectorState)
let engineRules = EngineRulesFromPreferences.rules(of: selectorRules)
let endpoints = [
    ProxyEndpoint(id: "p1", name: "Proxy One", type: "socks5", host: "127.0.0.1",
                  port: 1080, username: "user", password: "secret"),
    ProxyEndpoint(id: "p2", name: "Proxy Two", type: "socks5", host: "127.0.0.1",
                  port: 1081, username: nil, password: nil)
]
let chains = ["c1": ["p1"], "c2": ["p1", "p2"]]
let matchedTCP = ProxyRuleEngine.decide(rules: engineRules,
                                        target: FlowTarget(host: "proxy.example.com", port: 443, transport: .tcp),
                                        proxies: endpoints, chains: chains)
check("the engine sends the selected target through the chosen proxy",
      matchedTCP.upstream == .proxy(endpoints[0]) && matchedTCP.action == "p1")
let unselectedPort = ProxyRuleEngine.decide(rules: engineRules,
                                            target: FlowTarget(host: "proxy.example.com", port: 8443, transport: .tcp),
                                            proxies: endpoints, chains: chains)
check("a port outside the override is not taken by it",
      unselectedPort.upstream == .direct && unselectedPort.action == nil)
let unselectedTransport = ProxyRuleEngine.decide(rules: engineRules,
                                                 target: FlowTarget(host: "proxy.example.com", port: 443, transport: .udp),
                                                 proxies: endpoints, chains: chains)
check("a transport outside the override is not taken by it",
      unselectedTransport.upstream == .direct && unselectedTransport.action == nil)

let processRule = EngineRulesFromPreferences.rules(of: [ManualOverride.ruleDictionary(for: validProxy)])[0]
check("a process override stays a process rule, skipped by the client engine",
      processRule.hasProgram && processRule.action == "p1")
check("the client engine does not take a process override for network traffic",
      ProxyRuleEngine.decide(rules: [processRule],
                             target: FlowTarget(host: "proxy.example.com", port: 443, transport: .tcp),
                             proxies: endpoints, chains: chains,
                             clientAddress: "192.0.2.10").upstream == .direct)

let chainRequest = ManualOverrideRequest(targetHosts: "proxy.example.com", targetPorts: "443",
                                         transport: .tcp, action: "chain:c2", ttlSeconds: 60)
let chainRule = ManualOverride.ruleDictionary(for: chainRequest)
check("the chain rule carries the chain action", chainRule["action"] as? String == "chain:c2")
let chainDecision = ProxyRuleEngine.decide(rules: EngineRulesFromPreferences.rules(of: [chainRule]),
                                           target: FlowTarget(host: "proxy.example.com", port: 443, transport: .tcp),
                                           proxies: endpoints, chains: chains)
check("the engine walks the chosen chain",
      chainDecision.upstream == .chain(endpoints) && chainDecision.action == "chain:c2")

// The restore is the original list, exactly.
var restoreTracker = ManualOverrideTracker()
_ = restoreTracker.start(validProxy, at: baseTime, id: "ov-2", catalog: proxyCatalog)
let restoredState = restoreTracker.cancel()
check("cancel hands back the state that was ended", restoredState?.id == "ov-2")
check("nothing is active after cancel", restoreTracker.active == nil)
check("the list after cancel is the original list exactly",
      sameRules(ManualOverride.effectiveRules(original: originalRules, active: restoreTracker.active), originalRules))
check("a second cancel finds nothing", restoreTracker.cancel() == nil)
check("the tick of an empty tracker is idle", restoreTracker.tick(at: baseTime) == .idle)

// MARK: - expiry driven by the supplied now

var tickTracker = ManualOverrideTracker()
_ = tickTracker.start(validProxy, at: baseTime, id: "ov-3", catalog: proxyCatalog)
check("a tick before the expiry says the remaining seconds",
      tickTracker.tick(at: baseTime.addingTimeInterval(15.2)) == .active(remainingSeconds: 45))
check("the tick before the expiry keeps the override active", tickTracker.active?.id == "ov-3")
guard case .expired(let expiredState) = tickTracker.tick(at: baseTime.addingTimeInterval(60)) else {
    check("a tick at the expiry expires the override", false)
    exit(1)
}
check("a tick at the expiry expires the override", expiredState.id == "ov-3")
check("the tracker is empty after the expiry", tickTracker.active == nil)
check("the expiry is handed back once only", tickTracker.tick(at: baseTime.addingTimeInterval(61)) == .idle)
check("the list after the expiry is the original list exactly",
      sameRules(ManualOverride.effectiveRules(original: originalRules, active: tickTracker.active), originalRules))

let refusedOutcome = tickTracker.start(ManualOverrideRequest(action: "p1", ttlSeconds: 60),
                                       at: baseTime, id: "ov-4", catalog: proxyCatalog)
check("a refused start is refused", refusedOutcome == .refused(.missingSelector))
check("a refused start leaves nothing active", tickTracker.active == nil)

let badOutcome = tickTracker.start(ManualOverrideRequest(processNames: "TestApp", action: "p1", ttlSeconds: 0),
                                   at: baseTime, id: "ov-5", catalog: proxyCatalog)
check("a refused ttl is refused", badOutcome == .refused(.ttlOutOfRange))

let secondStart = tickTracker.start(validChain, at: baseTime.addingTimeInterval(5), id: "ov-6", catalog: proxyCatalog)
check("a new override starts after an expiry", {
    if case .started(let state) = secondStart { return state.id == "ov-6" }
    return false
}())

// MARK: - the lines of the log

let startedLine = ManualOverrideLog.started(proxyState)
let expiredLine = ManualOverrideLog.expired(proxyState, at: baseTime.addingTimeInterval(60))
let cancelledLine = ManualOverrideLog.cancelled(proxyState, at: baseTime.addingTimeInterval(12))
let restoredLine = ManualOverrideLog.restored(id: "ov-1", ruleCount: 2, extensionUpdated: true)
let restoredNotSent = ManualOverrideLog.restored(id: "ov-1", ruleCount: 2, extensionUpdated: false)
let sentLine = ManualOverrideLog.sent(id: "ov-1", ruleCount: 3)
let unavailableLine = ManualOverrideLog.channelUnavailable(id: "ov-1", ruleCount: 3)
let failedLine = ManualOverrideLog.deliveryFailed(id: "ov-1")
let refusedLine = ManualOverrideLog.refused(.invalidPortPattern)

check("the started line is structured and safe",
      startedLine.contains("manual override started:")
        && startedLine.contains("id=ov-1")
        && startedLine.contains("action=proxy:p1")
        && startedLine.contains("transport=TCP")
        && startedLine.contains("ttl=60s")
        && startedLine.contains("rule=manual-override"))
check("the expired line names the id and the moment",
      expiredLine.contains("manual override expired:") && expiredLine.contains("id=ov-1")
        && expiredLine.contains("at=1800000060"))
check("the cancelled line names the id and the moment",
      cancelledLine.contains("manual override cancelled:") && cancelledLine.contains("id=ov-1")
        && cancelledLine.contains("at=1800000012"))
check("the restored line says whether the extension was updated",
      restoredLine.contains("extension=updated") && restoredNotSent.contains("extension=not updated"))
check("the sent line carries the count",
      sentLine.contains("manual override rules sent:") && sentLine.contains("rules=3"))
check("the unavailable line says the rules were not sent",
      unavailableLine.contains("provider channel unavailable") && unavailableLine.contains("not sent"))
check("the failed line names only the id",
      failedLine.contains("did not confirm") && failedLine.contains("id=ov-1"))
check("the refused line carries the reason code and no user text",
      refusedLine.contains("reason=invalidPortPattern") && !refusedLine.contains("443"))

let chainStateCandidate = tickTracker.active
let chainLog = chainStateCandidate.map { ManualOverrideLog.started($0) } ?? ""
check("a chain is named by its id in the log",
      chainLog.contains("action=chain:c1") && chainLog.contains("transport=TCP"))

// The user label is shown in the window and never in a log line.
let labelled = ManualOverrideRequest(processNames: "TestApp", targetHosts: "proxy.example.com",
                                     transport: .tcp, action: "p1", ttlSeconds: 30,
                                     label: "demo at proxy.example.com")
let labelledRule = ManualOverride.ruleDictionary(for: labelled)
check("the user label does not become part of the rule",
      !(labelledRule.values.contains { ($0 as? String)?.contains("demo") == true }))
var labelTracker = ManualOverrideTracker()
if case .started(let labelledState) = labelTracker.start(labelled, at: baseTime, id: "ov-7", catalog: proxyCatalog) {
    let line = ManualOverrideLog.started(labelledState)
    check("the state keeps the label for the window", labelledState.label == "demo at proxy.example.com")
    check("the log does not carry the label, the proxy address or a credential",
          !line.contains("demo") && !line.contains("proxy.example.com")
            && !line.contains("127.0.0.1") && !line.contains("secret") && !line.contains("user"))
} else {
    check("the labelled request starts", false)
}

// MARK: - the sources

let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
func appSource(_ name: String) -> String {
    guard !appDir.isEmpty else { return "" }
    return (try? String(contentsOfFile: appDir + "/" + name, encoding: .utf8)) ?? ""
}

let logicSource = appSource("ManualOverride.swift")
let viewModelSource = appSource("ProxiRouteViewModel.swift")
let contentSource = appSource("ContentView.swift")
let l10nSource = appSource("L10n.swift")
check("the sources of the app were found",
      !logicSource.isEmpty && !viewModelSource.isEmpty && !contentSource.isEmpty && !l10nSource.isEmpty)
check("the logic is pure: no preferences, file store, timer, queue, network or sleep",
      !logicSource.contains("UserDefaults") && !logicSource.contains("FileManager")
        && !logicSource.contains("Timer") && !logicSource.contains("DispatchQueue")
        && !logicSource.contains("URLSession") && !logicSource.contains("sleep(")
        && !logicSource.contains(".set("))
check("the view model keeps the override in memory and starts, cancels and expires it",
      viewModelSource.contains("ManualOverrideTracker()")
        && viewModelSource.contains("func startManualOverride(")
        && viewModelSource.contains("func cancelManualOverride()")
        && viewModelSource.contains("manualOverrideTracker.tick(at: now)")
        && viewModelSource.contains("private func finishManualOverride("))
check("the view model sends the effective rules and restores the original list",
      viewModelSource.contains("private func effectiveRulesForExtension()")
        && viewModelSource.contains("ManualOverride.effectiveRules(original: saved, active: manualOverrideTracker.active)")
        && viewModelSource.contains("RuleManager.applyRulesReporting(session: session, rules: rules, from: \"manual override\"")
        && viewModelSource.contains("ManualOverrideLog.restored(")
        && viewModelSource.contains("ManualOverrideLog.channelUnavailable("))
check("the view model does not write the override into the preferences",
      !viewModelSource.contains("manualOverride") // the string alone is not enough to prove it
        || !(viewModelSource.components(separatedBy: "manualOverride").dropFirst().contains {
            $0.prefix(400).contains("UserDefaults.standard.set(")
        }))
check("the window shows the active override, the remaining time and the cancel button",
      contentSource.contains("viewModel.manualOverride")
        && contentSource.contains("viewModel.manualOverrideRemaining")
        && contentSource.contains("viewModel.cancelManualOverride()")
        && contentSource.contains("viewModel.startManualOverride("))
check("the window asks the view model for the choices of the override",
      contentSource.contains("viewModel.manualOverrideChoices()"))
let problemKeys = [
    ManualOverrideProblem.ttlOutOfRange,
    .missingSelector, .invalidAction, .proxyNotFound, .chainNotFound, .chainHasNoProxy,
    .chainCannotCarryUDP, .invalidCharacters, .invalidProcessPattern, .invalidHostPattern,
    .invalidPortPattern, .labelTooLong
].map { $0.messageKey }
check("every validation text is in the table of translations",
      problemKeys.allSatisfy { l10nSource.contains("\"\($0)\":") })

print(fails == 0 ? "manual override tests: ALL PASS" : "manual override tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
