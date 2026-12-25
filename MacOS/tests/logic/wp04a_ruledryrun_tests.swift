import Foundation

// WP04a: the dry run of the rules, and the two readers it has to agree with.
//
// The dry run answers what the window shows: which rule decides a flow, what
// the final action is, and why. The tests pin three things:
//
//   - the syntax of a rule (program names, hosts and addresses, ports, the
//     protocol, the order, disabled rules, the actions and the defaults);
//   - the traffic that has no program behind it, which is decided by
//     ProxyRuleEngine and skips the rules that name a program;
//   - the agreement with the extension: the parsed matcher against
//     ProxyRule.Matcher, the UDP choice against AppProxyProvider.udpRuleChoice,
//     and the no-program decision against ProxyRuleEngine.decide.
//
// Compiled as main.swift by run.sh.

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

func checkEqual<T: Equatable>(_ name: String, _ got: T, _ expected: T) {
    check(name, got == expected)
}

// MARK: - what the test plays with

func proxy(_ id: String, _ type: String = "socks5", host: String = "127.0.0.1", port: Int = 1080) -> ProxyEndpoint {
    return ProxyEndpoint(id: id, name: "", type: type, host: host, port: port,
                         username: nil, password: nil)
}

let socks1 = proxy("p1")
let socks2 = proxy("p2", port: 1081)
let httpProxy = proxy("h1", "http", host: "10.0.0.1", port: 8080)
let allProxies = [socks1, socks2, httpProxy]
let allChains: [String: [String]] = [
    "c1": ["p1", "p2"],
    "httpLast": ["p1", "h1"],
    "httpMiddle": ["p1", "h1", "p2"],
    "missingHop": ["p1", "nope"],
    "empty": []
]

func ruleDict(id: String? = nil,
              localId: String? = nil,
              name: String = "",
              processes: String = "",
              hosts: String = "",
              ports: String = "",
              proto: String = "BOTH",
              action: String = "DIRECT",
              enabled: Bool = true) -> [String: Any] {
    var d: [String: Any] = [
        "name": name,
        "processNames": processes,
        "targetHosts": hosts,
        "targetPorts": ports,
        "protocol": proto,
        "action": action,
        "enabled": enabled
    ]
    if let id = id { d["id"] = id }
    if let localId = localId { d["localId"] = localId }
    return d
}

func dryRule(_ d: [String: Any]) -> RuleDryRunRule {
    return RuleDryRunRule(dict: d)
}

func flow(process: String = "",
          processName: String? = nil,
          path: String? = nil,
          host: String,
          aliases: [String] = [],
          address: String? = nil,
          port: Int = 443,
          proto: FlowProtocol = .tcp,
          identity: Bool = true) -> RuleDryRunInput {
    return RuleDryRunInput(bundleId: process, processName: processName, processPath: path,
                           host: host, aliases: aliases, address: address,
                           port: port, transport: proto, hasProgramIdentity: identity)
}

func evaluate(_ rules: [RuleDryRunRule],
              _ input: RuleDryRunInput,
              settings: RouteSettings = RouteSettings(),
              proxies: [ProxyEndpoint] = allProxies,
              chains: [String: [String]] = allChains) -> RuleDryRunResult {
    return RuleDryRun.evaluate(input: input, rules: rules, settings: settings,
                               proxies: proxies, chains: chains)
}

// MARK: - reading a rule and its stable id

let parsed = dryRule(ruleDict(localId: "lid-1", name: "Local",
                              processes: "Safari;Chrome", hosts: "a.com;b.com",
                              ports: "80,443", proto: "tcp", action: "p1", enabled: false))
checkEqual("the localId is kept as the stable id", parsed.stableId, "lid-1")
checkEqual("the name is kept", parsed.name, "Local")
checkEqual("the program list is kept", parsed.processNames, "Safari;Chrome")
checkEqual("the host list is kept", parsed.targetHosts, "a.com;b.com")
checkEqual("the port list is kept", parsed.targetPorts, "80,443")
checkEqual("the protocol is read in upper case", parsed.protocolMode, "TCP")
checkEqual("the action is kept", parsed.action, "p1")
check("the disabled flag is kept", parsed.enabled == false)
check("a rule is not a walk over every program when it names one", parsed.processAll == false)
check("the parsed host filter is not empty", parsed.hostAll == false)
check("the parsed port filter is not empty", parsed.portAll == false)
checkEqual("the parsed port ranges are the two ports", parsed.portRanges, [80...80, 443...443])

let withNewId = dryRule(ruleDict(id: "new-1", localId: "old-1"))
checkEqual("the new id wins over the localId", withNewId.stableId, "new-1")

let withLegacyId = dryRule(["Id": "legacy-1", "action": "DIRECT"])
checkEqual("the legacy Id alias is read", withLegacyId.stableId, "legacy-1")
checkEqual("an empty protocol is read as both", withLegacyId.protocolMode, "BOTH")

let noId = dryRule(["action": "DIRECT"])
check("a rule without an id has no stable id", noId.stableId.isEmpty)

let blankList = dryRule(ruleDict(processes: ";"))
check("a program list of separators names no program at all", blankList.processAll == false)
check("and it matches no process", !blankList.processMatches(bundleId: "Safari", processName: "Safari", path: nil))
let starInList = dryRule(ruleDict(processes: "Safari, *"))
check("a star among the program names is every program", starInList.processAll)

// MARK: - program names, matched the way the extension matches them

let processPatterns = ["", "*", "curl", "curl*", "*chrome*", "com.google.*",
                       "Safari;Chrome", "Safari,Chrome", "safari;", "*Safari*",
                       "/Applications/Tabbit Browser.app/*",
                       "/Applications/Tabbit Browser.app/Contents/MacOS/Tabbit*",
                       "X", "Tabbit Browser", "Tabbit Browser*"]
let processes: [(bundle: String, name: String?, path: String?)] = [
    ("com.google.Chrome", "Google Chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
    ("com.apple.Safari", "Safari", "/Applications/Safari.app/Contents/MacOS/Safari"),
    ("com.tab-browser.Tabbit.helper", "Tabbit Browser Helper (Renderer)",
     "/Applications/Tabbit Browser.app/Contents/MacOS/Tabbit Browser Helper"),
    ("curl", "curl", "/usr/bin/curl"),
    ("com.apple.dt.Xcode", "Xcode Helper", "/Applications/Xcode.app/Contents/MacOS/Xcode Helper")
]

for pattern in processPatterns {
    let dry = dryRule(ruleDict(processes: pattern))
    let ext = ProxyRule(ruleId: 1, processNames: pattern, targetHosts: "", targetPorts: "",
                        ruleProtocol: .both, action: "DIRECT", enabled: true)
    let matcher = ProxyRule.Matcher(ext)
    check("dry run and extension parse the program list '\(pattern)' the same way",
          dry.processAll == matcher.processAll)
    for p in processes {
        let a = dry.processMatches(bundleId: p.bundle, processName: p.name, path: p.path)
        let b = matcher.matchesProcess(ProxyRule.FlowProcess(bundleId: p.bundle, processName: p.name, path: p.path))
        check("dry run and extension agree about '\(pattern)' and \(p.bundle)", a == b)
    }
}

let bundleRule = dryRule(ruleDict(processes: "com.google.*", action: "p1"))
var r = evaluate([bundleRule], flow(process: "com.google.Chrome", processName: "Google Chrome", host: "example.com"))
checkEqual("a bundle id wildcard matches the bundle", r.finalAction, "p1")
checkEqual("the reason is that the process matched", r.reason, .matchedProcess)
checkEqual("the matched rule is named by its index", r.matchedIndex, 0)

let nameRule = dryRule(ruleDict(processes: "Google Chrome", action: "BLOCK"))
r = evaluate([nameRule], flow(process: "com.google.Chrome", processName: "Google Chrome Helper", host: "example.com"))
checkEqual("a program name catches its helper", r.finalAction, "BLOCK")

let pathRule = dryRule(ruleDict(processes: "/Applications/Tabbit Browser.app/*", action: "BLOCK"))
r = evaluate([pathRule], flow(process: "com.tab-browser.Tabbit", processName: "Tabbit Browser",
                              path: "/Applications/Tabbit Browser.app/Contents/MacOS/Tabbit Browser",
                              host: "example.com"))
checkEqual("a path pattern matches the path", r.finalAction, "BLOCK")

let otherPathRule = dryRule(ruleDict(processes: "/Applications/Other.app/*", action: "BLOCK"))
r = evaluate([otherPathRule], flow(process: "com.tab-browser.Tabbit", processName: "Tabbit Browser",
                                   path: "/Applications/Tabbit Browser.app/Contents/MacOS/Tabbit Browser",
                                   host: "example.com"))
checkEqual("a path pattern of another program matches nothing", r.finalAction, "DIRECT")
check("the reason of the unmatched path is noMatch", r.reason == .noMatch && r.defaultReason == .defaultDirect)

let multiRule = dryRule(ruleDict(processes: "Safari;Google Chrome", action: "BLOCK"))
r = evaluate([multiRule], flow(process: "com.google.Chrome", processName: "Google Chrome", host: "example.com"))
checkEqual("the second name of a semicolon list matches", r.finalAction, "BLOCK")
let commaRule = dryRule(ruleDict(processes: "Safari,Google Chrome", action: "BLOCK"))
r = evaluate([commaRule], flow(process: "com.google.Chrome", processName: "Google Chrome", host: "example.com"))
checkEqual("the second name of a comma list matches", r.finalAction, "BLOCK")

// MARK: - hosts and addresses, matched the way the extension matches them

let hostPatterns = ["", "*", "*.example.com", "example.com", "api.*.com", "*.github.com",
                    "my-site.com", "192.168.1.*", "10.0.0.1-10.0.0.9", "10.0.0.5",
                    "::1", "2001:db8:*", "fe80::1-fe80::ff", "10.0.0.0/24",
                    "a.com;*.b.com", ";", " ", "a.com,b.com", "1.2.3.4;*.github.com"]
let hostCases: [(ip: String, domains: [String])] = [
    ("93.184.216.34", ["example.com"]),
    ("93.184.216.34", ["www.example.com"]),
    ("93.184.216.34", ["deep.sub.example.com"]),
    ("93.184.216.34", ["notexample.com"]),
    ("93.184.216.34", []),
    ("203.0.113.9", ["api.github.com"]),
    ("203.0.113.9", ["github.com"]),
    ("203.0.113.9", ["my-site.com"]),
    ("1.2.3.4", []),
    ("10.0.0.5", []),
    ("10.0.0.10", []),
    ("192.168.1.9", []),
    ("::1", []),
    ("2001:db8::5", []),
    ("fe80::ff", []),
    ("", ["a.com"]),
    ("", ["b.com"])
]

for pattern in hostPatterns {
    let dry = dryRule(ruleDict(hosts: pattern))
    let ext = ProxyRule(ruleId: 1, processNames: "", targetHosts: pattern, targetPorts: "",
                        ruleProtocol: .both, action: "DIRECT", enabled: true)
    let matcher = ProxyRule.Matcher(ext)
    check("dry run and extension parse the host list '\(pattern)' the same way",
          dry.hostAll == matcher.hostAll)
    for c in hostCases {
        let domains = c.domains.map { (name: $0, chars: Array($0)) }
        let a = dry.hostMatch(ip: c.ip, domains: c.domains).matched
        let b = matcher.matchesHost(ip: c.ip, domains: domains)
        check("dry run and extension agree about '\(pattern)' and \(c.ip)/\(c.domains.joined(separator: ","))", a == b)
    }
}

check("a cidr block is not a pattern the matcher knows",
      !dryRule(ruleDict(hosts: "10.0.0.0/24")).hostMatch(ip: "10.0.0.5", domains: []).matched)
let rangePattern = dryRule(ruleDict(hosts: "10.0.0.1-10.0.0.9"))
check("an address inside the range matches", rangePattern.hostMatch(ip: "10.0.0.5", domains: []).matched)
check("an address outside the range does not match", !rangePattern.hostMatch(ip: "10.0.0.10", domains: []).matched)
check("a v4 wildcard matches the octet", dryRule(ruleDict(hosts: "192.168.1.*")).hostMatch(ip: "192.168.1.9", domains: []).matched)
check("an ipv6 prefix wildcard matches", dryRule(ruleDict(hosts: "2001:db8:*")).hostMatch(ip: "2001:db8::5", domains: []).matched)
check("an ipv6 address matches itself", dryRule(ruleDict(hosts: "::1")).hostMatch(ip: "0:0:0:0:0:0:0:1", domains: []).matched)
check("an ipv6 range matches", dryRule(ruleDict(hosts: "fe80::1-fe80::ff")).hostMatch(ip: "fe80::ff", domains: []).matched)
check("a host pattern matches the name", dryRule(ruleDict(hosts: "*.example.com")).hostMatch(ip: "93.184.216.34", domains: ["www.example.com"]).matched)
check("the top domain of the tree matches as well", dryRule(ruleDict(hosts: "*.example.com")).hostMatch(ip: "93.184.216.34", domains: ["example.com"]).matched)
check("a name that only looks like the tree does not match", !dryRule(ruleDict(hosts: "*.example.com")).hostMatch(ip: "93.184.216.34", domains: ["notexample.com"]).matched)
check("a comma in the host list is part of the name", !dryRule(ruleDict(hosts: "a.com,b.com")).hostMatch(ip: "1.2.3.4", domains: ["a.com"]).matched)

let hostNameRule = dryRule(ruleDict(hosts: "*.example.com", action: "BLOCK"))
r = evaluate([hostNameRule], flow(host: "api.example.com"))
checkEqual("a hostname rule matches a hostname input", r.finalAction, "BLOCK")
checkEqual("the reason is that the host matched", r.reason, .matchedHost)
r = evaluate([hostNameRule], flow(host: "Example.COM"))
checkEqual("the top domain is matched in another case too", r.finalAction, "BLOCK")

let addressRule = dryRule(ruleDict(hosts: "93.184.216.34", action: "BLOCK"))
r = evaluate([addressRule], flow(host: "93.184.216.34"))
checkEqual("an address rule matches an address input", r.finalAction, "BLOCK")
checkEqual("the reason is that the address matched", r.reason, .matchedIP)

r = evaluate([addressRule], flow(host: "www.example.com", address: "93.184.216.34"))
checkEqual("an address rule matches the known address of a name", r.finalAction, "BLOCK")
checkEqual("the address that matched is the reason", r.reason, .matchedIP)

let aliasRule = dryRule(ruleDict(hosts: "alias.example.com", action: "BLOCK"))
r = evaluate([aliasRule], flow(host: "www.example.com", aliases: ["alias.example.com"]))
checkEqual("a rule matches another name of the same address", r.finalAction, "BLOCK")

r = evaluate([hostNameRule], flow(host: "93.184.216.34"))
check("a name rule does not match a bare address",
      r.finalAction == "DIRECT" && r.reason == .noMatch)

// MARK: - ports, matched the way the extension matches them

let portPatterns = ["", "*", "80", "80,443", "80;443", "80, 443", "8000-9000",
                    "9000-8000", "garbage", "80,garbage", "80,", ",", " ", "443"]
let portCases = [1, 80, 443, 8080, 8000, 8500, 9000, 9001]

for pattern in portPatterns {
    let dry = dryRule(ruleDict(ports: pattern))
    let ext = ProxyRule(ruleId: 1, processNames: "", targetHosts: "", targetPorts: pattern,
                        ruleProtocol: .both, action: "DIRECT", enabled: true)
    let matcher = ProxyRule.Matcher(ext)
    check("dry run and extension parse the port list '\(pattern)' the same way",
          dry.portAll == matcher.portAll)
    for port in portCases {
        check("dry run and extension agree about the port list '\(pattern)' and \(port)",
              dry.portMatches(port) == matcher.matchesPort(UInt16(port)))
    }
}

let portRule = dryRule(ruleDict(ports: "80,443", action: "BLOCK"))
r = evaluate([portRule], flow(host: "example.com", port: 443))
checkEqual("a port from a comma list matches", r.finalAction, "BLOCK")
checkEqual("the reason is that the port matched", r.reason, .matchedPort)
r = evaluate([portRule], flow(host: "example.com", port: 8443))
checkEqual("another port does not match the list", r.finalAction, "DIRECT")

let rangePortRule = dryRule(ruleDict(ports: "8000-9000", action: "p1"))
r = evaluate([rangePortRule], flow(host: "example.com", port: 8500))
checkEqual("a port inside the range matches", r.finalAction, "p1")

// MARK: - the protocol, the order, disabled rules and the fallback

let tcpOnly = dryRule(ruleDict(hosts: "*.example.com", proto: "TCP", action: "BLOCK"))
r = evaluate([tcpOnly], flow(host: "www.example.com", port: 443, proto: .tcp))
checkEqual("a TCP rule matches a TCP flow", r.finalAction, "BLOCK")
r = evaluate([tcpOnly], flow(host: "www.example.com", port: 443, proto: .udp))
check("a TCP rule with a host filter does not match a UDP flow",
      r.matchedIndex == nil && r.finalAction == "DIRECT")

let udpOnly = dryRule(ruleDict(processes: "Dia", hosts: "*.example.com", proto: "UDP", action: "BLOCK"))
r = evaluate([udpOnly], flow(process: "company.thebrowser.dia", processName: "Dia",
                             host: "www.example.com", port: 443, proto: .udp))
checkEqual("a UDP rule takes a UDP flow of its program", r.matchedIndex, 0)
checkEqual("and its action decides", r.finalAction, "BLOCK")
r = evaluate([udpOnly], flow(process: "company.thebrowser.dia", processName: "Dia",
                             host: "www.example.com", port: 443, proto: .tcp))
check("a UDP rule does not match a TCP flow", r.matchedIndex == nil)

let bothRule = dryRule(ruleDict(processes: "Dia", hosts: "*.example.com", proto: "BOTH", action: "BLOCK"))
r = evaluate([bothRule], flow(process: "company.thebrowser.dia", processName: "Dia",
                              host: "www.example.com", port: 443, proto: .tcp))
checkEqual("a BOTH rule matches TCP", r.finalAction, "BLOCK")
r = evaluate([bothRule], flow(process: "company.thebrowser.dia", processName: "Dia",
                              host: "www.example.com", port: 443, proto: .udp))
checkEqual("a BOTH rule matches UDP", r.finalAction, "BLOCK")

let firstWins = [
    dryRule(ruleDict(id: "first", hosts: "www.example.com", action: "BLOCK")),
    dryRule(ruleDict(id: "second", hosts: "*.example.com", action: "DIRECT"))
]
r = evaluate(firstWins, flow(host: "www.example.com"))
checkEqual("the first rule that matches decides", r.matchedRuleID, "first")
checkEqual("and its action is the final action", r.finalAction, "BLOCK")

let disabledThenEnabled = [
    dryRule(ruleDict(id: "off", hosts: "*.example.com", action: "BLOCK", enabled: false)),
    dryRule(ruleDict(id: "on", hosts: "*.example.com", action: "DIRECT"))
]
r = evaluate(disabledThenEnabled, flow(host: "www.example.com"))
checkEqual("a disabled rule is skipped", r.matchedRuleID, "on")
checkEqual("the skipped disabled rule is listed", r.skippedDisabled, [0])

let onlyDisabled = [dryRule(ruleDict(id: "off", hosts: "*.example.com", action: "BLOCK", enabled: false))]
r = evaluate(onlyDisabled, flow(host: "www.example.com"))
check("a disabled rule does not match and the default is used", r.matchedIndex == nil && r.isDefault)
checkEqual("the reason says the disabled rule was skipped", r.reason, .disabled)
checkEqual("the default is direct", r.finalAction, "DIRECT")
checkEqual("the default comes from the rules being absent", r.defaultReason, .defaultDirect)

// The rule that leaves the program, the host and the port open is only a
// fallback on this machine: a later rule that names something wins.
let wildcardFirst = [
    dryRule(ruleDict(id: "all", action: "DIRECT")),
    dryRule(ruleDict(id: "named", hosts: "www.example.com", action: "BLOCK"))
]
r = evaluate(wildcardFirst, flow(host: "www.example.com"))
checkEqual("an all-open rule first is only a fallback on this machine", r.matchedRuleID, "named")
checkEqual("the named rule decides over the wildcard", r.finalAction, "BLOCK")

// The traffic with no program is decided by the gateway engine, which reads
// the list in order: the all-open rule first is the first rule there.
r = evaluate(wildcardFirst, flow(host: "www.example.com", identity: false))
checkEqual("the gateway engine takes the first rule in order", r.matchedRuleID, "all")
checkEqual("and its action is the final action there", r.finalAction, "DIRECT")

// A rule that matches more than one condition says all of them.
let multi = dryRule(ruleDict(processes: "com.google.*", hosts: "*.example.com", ports: "443", action: "p1"))
r = evaluate([multi], flow(process: "com.google.Chrome", processName: "Google Chrome",
                           host: "www.example.com", port: 443))
checkEqual("all the conditions of the match are named", r.matchedOn, [.matchedProcess, .matchedHost, .matchedPort])
checkEqual("the first condition is the primary reason", r.reason, .matchedProcess)

// MARK: - the actions

let directRule = dryRule(ruleDict(hosts: "example.com", action: "DIRECT"))
r = evaluate([directRule], flow(host: "example.com"))
check("DIRECT sends the traffic straight out", r.finalAction == "DIRECT" && !r.isDefault)

let blockRule = dryRule(ruleDict(hosts: "example.com", action: "BLOCK"))
r = evaluate([blockRule], flow(host: "example.com"))
checkEqual("BLOCK stops the traffic", r.finalAction, "BLOCK")

let proxyRule = dryRule(ruleDict(id: "to-proxy", hosts: "example.com", action: "p1"))
r = evaluate([proxyRule], flow(host: "example.com"))
checkEqual("a proxy id is the final action", r.finalAction, "p1")
checkEqual("the matched action keeps the id", r.matchedAction, "p1")
check("no note is written when the proxy is there", r.note == nil)

let missingProxy = dryRule(ruleDict(hosts: "example.com", action: "p9"))
r = evaluate([missingProxy], flow(host: "example.com"))
checkEqual("a proxy that is gone sends the traffic direct", r.finalAction, "DIRECT")
checkEqual("the matched action still says what the rule named", r.matchedAction, "p9")
check("the missing proxy is explained", r.note != nil)

let chainRule = dryRule(ruleDict(id: "to-chain", hosts: "example.com", action: "chain:c1"))
r = evaluate([chainRule], flow(host: "example.com"))
checkEqual("a chain that can work is the final action", r.finalAction, "chain:c1")
checkEqual("the chain id is kept", r.chainId, "c1")
checkEqual("the hops of the chain are kept in order", r.chainHops, ["p1", "p2"])
check("a working chain leaves no note", r.note == nil)

let httpLast = dryRule(ruleDict(hosts: "example.com", action: "chain:httpLast"))
r = evaluate([httpLast], flow(host: "example.com"))
checkEqual("a chain may end in an http proxy", r.finalAction, "chain:httpLast")

let httpMiddle = dryRule(ruleDict(hosts: "example.com", action: "chain:httpMiddle"))
r = evaluate([httpMiddle], flow(host: "example.com"))
check("a chain with an http proxy in the middle goes direct with a note",
      r.finalAction == "DIRECT" && r.note != nil)

let missingHop = dryRule(ruleDict(hosts: "example.com", action: "chain:missingHop"))
r = evaluate([missingHop], flow(host: "example.com"))
check("a chain with a proxy that is not in the list goes direct with a note",
      r.finalAction == "DIRECT" && r.note != nil)

let emptyChain = dryRule(ruleDict(hosts: "example.com", action: "chain:empty"))
r = evaluate([emptyChain], flow(host: "example.com"))
check("an empty chain goes direct with a note", r.finalAction == "DIRECT" && r.note != nil)

let unknownChain = dryRule(ruleDict(hosts: "example.com", action: "chain:nope"))
r = evaluate([unknownChain], flow(host: "example.com"))
check("a chain that is not there goes direct with a note", r.finalAction == "DIRECT" && r.note != nil)

let udpChain = dryRule(ruleDict(processes: "Dia", proto: "BOTH", action: "chain:c1"))
r = evaluate([udpChain], flow(process: "company.thebrowser.dia", processName: "Dia",
                               host: "example.com", proto: .udp))
check("udp does not walk a chain", r.matchedIndex == 0 && r.finalAction == "DIRECT" && r.note != nil)

let udpHttp = dryRule(ruleDict(processes: "Dia", proto: "BOTH", action: "h1"))
r = evaluate([udpHttp], flow(process: "company.thebrowser.dia", processName: "Dia", host: "example.com", proto: .udp))
check("udp does not go through an http proxy", r.finalAction == "DIRECT" && r.note != nil)

let udpSocks = dryRule(ruleDict(processes: "Dia", proto: "BOTH", action: "p1"))
r = evaluate([udpSocks], flow(process: "company.thebrowser.dia", processName: "Dia", host: "example.com", proto: .udp))
checkEqual("udp goes through a socks5 proxy", r.finalAction, "p1")

let loopProxy = dryRule(ruleDict(processes: "Dia", proto: "TCP", action: "p1"))
r = evaluate([loopProxy], flow(process: "company.thebrowser.dia", processName: "Dia",
                               host: "127.0.0.1", port: 443, proto: .tcp))
check("a proxy cannot reach a loopback destination, the traffic goes direct",
      r.finalAction == "DIRECT" && r.note != nil)

// UDP proxy switch: when UDP is not allowed through a proxy the extension
// returns before it looks at the action, so the datagram goes out directly.
var noUDP = RouteSettings()
noUDP.proxyUDP = false
r = evaluate([udpSocks], flow(process: "company.thebrowser.dia", processName: "Dia",
                              host: "example.com", proto: .udp), settings: noUDP)
check("with udp proxying off the datagram goes direct", r.finalAction == "DIRECT" && r.note != nil)

// MARK: - UDP rules: the choice of the extension

// The UDP choice is asked of AppProxyProvider.udpRuleChoice itself, with the
// same rules, and the two answers have to be the same rule and the same
// fallback flag.
func extPair(_ d: [String: Any], ruleId: UInt32) -> (rule: ProxyRule, matcher: ProxyRule.Matcher) {
    let rule = ProxyRule(ruleId: ruleId,
                         processNames: d["processNames"] as? String ?? "",
                         targetHosts: d["targetHosts"] as? String ?? "",
                         targetPorts: d["targetPorts"] as? String ?? "",
                         ruleProtocol: RuleProtocol(rawValue: d["protocol"] as? String ?? "BOTH") ?? .both,
                         action: d["action"] as? String ?? "DIRECT",
                         enabled: d["enabled"] as? Bool ?? true)
    return (rule, ProxyRule.Matcher(rule))
}

func extCanCarryUDP(_ rule: ProxyRule) -> Bool {
    let action = rule.action
    if action == "DIRECT" || action == "BLOCK" { return true }
    if action.hasPrefix(ChainAction.prefix) { return false }
    guard let endpoint = allProxies.first(where: { $0.id == action }) else { return false }
    return endpoint.type.lowercased() == "socks5"
}

func extUDPChoice(_ dicts: [[String: Any]], bundleId: String, processName: String?) -> (index: Int?, fallback: Bool) {
    let pairs = dicts.enumerated().map { extPair($0.element, ruleId: UInt32($0.offset + 1)) }
    let chosen = AppProxyProvider.udpRuleChoice(rules: pairs, bundleId: bundleId,
                                                processName: processName, path: nil,
                                                canCarryUDP: extCanCarryUDP)
    guard let chosen = chosen else { return (nil, false) }
    return (Int(chosen.rule.ruleId) - 1, chosen.isFallback)
}

let udpRuleSets: [[[String: Any]]] = [
    [ruleDict(processes: "Dia", proto: "TCP", action: "p1")],
    [ruleDict(processes: "Dia", proto: "UDP", action: "p2")],
    [ruleDict(processes: "Dia", proto: "BOTH", action: "p1"),
     ruleDict(processes: "Dia", proto: "TCP", action: "BLOCK")],
    [ruleDict(processes: "Dia", proto: "TCP", action: "p1"),
     ruleDict(processes: "Dia", proto: "UDP", action: "p2")],
    [ruleDict(processes: "Dia", proto: "TCP", action: "p1"),
     ruleDict(processes: "Dia", proto: "TCP", action: "p2")],
    [ruleDict(processes: "", proto: "BOTH", action: "p1"),
     ruleDict(processes: "Dia", proto: "TCP", action: "p2")],
    [ruleDict(processes: "", proto: "BOTH", action: "p1")],
    [ruleDict(processes: "", proto: "TCP", action: "DIRECT")],
    [ruleDict(processes: "", hosts: "*.example.com", proto: "BOTH", action: "p1")],
    [ruleDict(processes: "", hosts: "*.example.com", proto: "BOTH", action: "p1"),
     ruleDict(processes: "Dia", hosts: "*.example.com", proto: "BOTH", action: "p2")],
    [ruleDict(processes: "Dia", proto: "TCP", action: "chain:c1")],
    [ruleDict(processes: "Dia", proto: "TCP", action: "h1")],
    [ruleDict(processes: "Dia", proto: "BOTH", action: "p1", enabled: false)],
    [ruleDict(processes: "Safari", proto: "BOTH", action: "p1")],
    []
]

let udpFlows: [(bundle: String, name: String?)] = [
    ("company.thebrowser.dia", "Dia"),
    ("com.apple.Safari", "Safari"),
    ("curl", "curl"),
    ("unknown", nil)
]

for (setIndex, dicts) in udpRuleSets.enumerated() {
    let dryRules = RuleDryRunRule.rules(from: dicts)
    for f in udpFlows {
        let ext = extUDPChoice(dicts, bundleId: f.bundle, processName: f.name)
        let dry = evaluate(dryRules, flow(process: f.bundle, processName: f.name,
                                          host: "www.example.com", port: 443, proto: .udp))
        check("dry run and extension choose the same UDP rule (set \(setIndex), \(f.bundle))",
              dry.matchedIndex == ext.index)
        if ext.index != nil {
            check("dry run and extension agree about the UDP fallback (set \(setIndex), \(f.bundle))",
                  dry.udpFallback == ext.fallback)
        }
    }
}

// The path of a UDP flow is not passed by the extension's udpRuleChoice: a
// rule that only names the path does not take the datagram either way.
let pathUDP = [ruleDict(processes: "/usr/bin/Dia", proto: "BOTH", action: "p1")]
let extPathUDP = extUDPChoice(pathUDP, bundleId: "company.thebrowser.dia", processName: "Dia")
let dryPathUDP = evaluate(RuleDryRunRule.rules(from: pathUDP),
                          flow(process: "company.thebrowser.dia", processName: "Dia",
                               path: "/usr/bin/Dia", host: "example.com", proto: .udp))
check("a path-only rule does not take UDP on either side",
      extPathUDP.index == nil && dryPathUDP.matchedIndex == nil)

// A host-filtered wildcard rule is not a catch-all for UDP.
let hostWildcardUDP = dryRule(ruleDict(hosts: "*.example.com", proto: "BOTH", action: "p1"))
r = evaluate([hostWildcardUDP], flow(host: "www.example.com", proto: .udp))
check("a host-only rule does not take UDP", r.matchedIndex == nil)

// MARK: - the traffic without a program

let programRule = dryRule(ruleDict(id: "prog", processes: "Safari", hosts: "*.example.com", action: "BLOCK"))
r = evaluate([programRule], flow(host: "www.example.com", identity: false))
check("a rule that names a program does not match traffic without a program", r.matchedIndex == nil)
checkEqual("the reason names the skipped program rule", r.reason, .noProgramRuleSkipped)
checkEqual("the skipped program rule is listed", r.skippedNoProgram, [0])
checkEqual("the traffic falls to direct", r.finalAction, "DIRECT")
checkEqual("the default is direct", r.defaultReason, .defaultDirect)

let starProcess = dryRule(ruleDict(processes: "*", hosts: "*.example.com", action: "BLOCK"))
r = evaluate([starProcess], flow(host: "www.example.com", identity: false))
checkEqual("a star in the program list is not a program rule", r.finalAction, "BLOCK")
checkEqual("and it matches by the host", r.reason, .matchedHost)

let programThenOpen = [
    dryRule(ruleDict(processes: "Safari", action: "BLOCK")),
    dryRule(ruleDict(hosts: "*.example.com", action: "p1"))
]
r = evaluate(programThenOpen, flow(host: "www.example.com", identity: false))
checkEqual("the rule after a skipped program rule still decides", r.matchedIndex, 1)
checkEqual("its action is the final action", r.finalAction, "p1")
checkEqual("the skipped program rule is still listed", r.skippedNoProgram, [0])
checkEqual("the reason is that the host matched", r.reason, .matchedHost)

let semicolonProgram = dryRule(ruleDict(processes: ";", hosts: "example.com", action: "BLOCK"))
r = evaluate([semicolonProgram], flow(host: "example.com", identity: false))
check("a list of separators still names a program and is skipped",
      r.matchedIndex == nil && r.reason == .noProgramRuleSkipped)

// A program rule and a disabled rule: the first that would have matched wins
// the explanation, and the action is still the default.
let disabledProgram = [
    dryRule(ruleDict(processes: "Safari", hosts: "example.com", action: "BLOCK", enabled: false))
]
r = evaluate(disabledProgram, flow(host: "example.com", identity: false))
check("a disabled program rule is skipped and explained",
      r.matchedIndex == nil && r.reason == .noProgramRuleSkipped && r.skippedDisabled == [0])

// MARK: - the defaults above the rules

let emptyRules: [RuleDryRunRule] = []
r = evaluate(emptyRules, flow(host: "example.com"))
check("with no rules the traffic goes direct", r.finalAction == "DIRECT" && r.matchedIndex == nil)
checkEqual("the reason is that no rule matched", r.reason, .noMatch)
checkEqual("the default is direct", r.defaultReason, .defaultDirect)
check("the result says it is a default", r.isDefault)

var globalMode = RouteSettings()
globalMode.globalMode = true
globalMode.globalProxyId = "p1"
r = evaluate(emptyRules, flow(host: "example.com"), settings: globalMode)
checkEqual("with global mode the proxy of the mode decides", r.finalAction, "p1")
checkEqual("the default is the global mode", r.defaultReason, .defaultGlobal)
checkEqual("the reason still says no rule matched", r.reason, .noMatch)
check("the result is still a default", r.isDefault)

globalMode.globalProxyId = "DIRECT"
r = evaluate(emptyRules, flow(host: "example.com"), settings: globalMode)
checkEqual("global mode may say direct", r.finalAction, "DIRECT")
checkEqual("and it is still the global mode default", r.defaultReason, .defaultGlobal)

globalMode.globalProxyId = "p9"
r = evaluate(emptyRules, flow(host: "example.com"), settings: globalMode)
check("a global proxy that is gone goes direct with a note",
      r.finalAction == "DIRECT" && r.note != nil && r.defaultReason == .defaultGlobal)

globalMode.globalProxyId = "p1"
r = evaluate(emptyRules, flow(host: "example.com"))
check("without global mode the proxy id of the mode is not looked at", r.finalAction == "DIRECT")

r = evaluate(emptyRules, flow(host: "example.com"), settings: globalMode)
checkEqual("the global proxy answers for an unmatched flow", r.finalAction, "p1")

r = evaluate(emptyRules, flow(host: "192.168.1.5"), settings: globalMode)
check("the local network stays local under global mode", r.finalAction == "DIRECT" && r.note != nil)

var noLocal = globalMode
noLocal.localNetworkDirect = false
r = evaluate(emptyRules, flow(host: "192.168.1.5"), settings: noLocal)
checkEqual("the local network switch can be turned off", r.finalAction, "p1")

r = evaluate(emptyRules, flow(host: "8.8.8.8"), settings: globalMode)
checkEqual("a public destination under global mode goes to the proxy", r.finalAction, "p1")

var noUDPDefault = RouteSettings()
noUDPDefault.proxyUDP = false
noUDPDefault.globalMode = true
noUDPDefault.globalProxyId = "p1"
r = evaluate(emptyRules, flow(host: "example.com", proto: .udp), settings: noUDPDefault)
check("with udp proxying off the default is direct, not the global proxy",
      r.finalAction == "DIRECT" && r.note != nil)

// MARK: - the engine of the gateway agrees about the traffic without a program

let conversionDicts: [[String: Any]] = [
    ruleDict(id: "r0", processes: "", hosts: "*.example.com", ports: "80,443", proto: "TCP", action: "BLOCK"),
    ruleDict(id: "r1", processes: "Safari;Chrome", hosts: "93.184.*", ports: "", proto: "BOTH", action: "p1"),
    ruleDict(id: "r2", processes: "", hosts: ";", ports: "8000-9000", proto: "UDP", action: "p2"),
    ruleDict(id: "r3", processes: " ", hosts: "a.com", ports: ",", proto: "TCP", action: "DIRECT", enabled: false),
    ruleDict(id: "r4", processes: "*", hosts: "", ports: "*", proto: "BOTH", action: "DIRECT")
]
let convertedDry = RuleDryRunRule.rules(from: conversionDicts).map { $0.engineRule }
let convertedEngine = EngineRulesFromPreferences.rules(of: conversionDicts)
check("the dry run converts the rules to engine rules the same way the gateway does",
      convertedDry == convertedEngine)

let engineMatrixRules: [[String: Any]] = [
    ruleDict(id: "e0", processes: "", hosts: "*.example.com", ports: "80,443", proto: "TCP", action: "BLOCK"),
    ruleDict(id: "e1", processes: "", hosts: "93.184.*", ports: "", proto: "BOTH", action: "p1"),
    ruleDict(id: "e2", processes: "Safari", hosts: "", ports: "53", proto: "UDP", action: "p2"),
    ruleDict(id: "e3", processes: "", hosts: "", ports: "8000-9000", proto: "UDP", action: "chain:c1"),
    ruleDict(id: "e4", processes: "", hosts: "10.0.0.1-10.0.0.9", ports: "", proto: "BOTH", action: "chain:httpMiddle"),
    ruleDict(id: "e6", processes: "", hosts: "::1", ports: "*", proto: "BOTH", action: "BLOCK"),
    ruleDict(id: "e5", processes: "", hosts: "", ports: "", proto: "BOTH", action: "DIRECT")
]

let engineCases: [(host: String, aliases: [String], address: String?, port: Int, transport: FlowProtocol)] = [
    ("www.example.com", [], nil, 443, .tcp),
    ("example.com", [], nil, 80, .tcp),
    ("notexample.com", [], nil, 443, .tcp),
    ("www.example.com", [], nil, 53, .udp),
    ("93.184.216.34", [], nil, 443, .tcp),
    ("www.example.com", [], "93.184.216.34", 443, .tcp),
    ("10.0.0.5", [], nil, 443, .tcp),
    ("example.com", [], nil, 8500, .udp),
    ("example.com", [], nil, 22, .tcp),
    ("::1", [], nil, 443, .udp),
    ("www.example.com", ["api.example.com"], nil, 443, .tcp)
]

let engineRules = EngineRulesFromPreferences.rules(of: engineMatrixRules)
let dryEngineRules = RuleDryRunRule.rules(from: engineMatrixRules)

for c in engineCases {
    let input = flow(host: c.host, aliases: c.aliases, address: c.address,
                     port: c.port, proto: c.transport, identity: false)
    let target = RuleDryRun.target(of: input)
    let engineFlow = FlowTarget(name: target.names.first,
                                address: target.ip.isEmpty ? nil : target.ip,
                                aliases: Array(target.names.dropFirst()),
                                port: target.port, transport: target.transport)
    let decision = ProxyRuleEngine.decide(rules: engineRules, target: engineFlow,
                                          proxies: allProxies, chains: allChains)
    let expectedAction: String
    switch decision.upstream {
    case .direct: expectedAction = "DIRECT"
    case .blocked: expectedAction = "BLOCK"
    case .proxy(let endpoint): expectedAction = endpoint.id
    case .chain: expectedAction = decision.action ?? "DIRECT"
    }
    let firstMatch = engineRules.enumerated().first { index, r in
        guard r.enabled, !r.hasProgram else { return false }
        return r.speaksAbout(engineFlow)
    }?.offset
    let dry = evaluate(dryEngineRules, input)
    check("the dry run and ProxyRuleEngine agree about the action (\(c.host):\(c.port)/\(c.transport.rawValue))",
          dry.finalAction == expectedAction)
    check("the dry run and ProxyRuleEngine agree about the rule that matched (\(c.host):\(c.port)/\(c.transport.rawValue))",
          dry.matchedIndex == firstMatch)
    check("the dry run and ProxyRuleEngine agree about the note (\(c.host):\(c.port)/\(c.transport.rawValue))",
          dry.note == decision.note)
}

// A rule of the engine that names a program never decides this traffic.
let programEngine = dryRule(ruleDict(processes: "Safari", hosts: "", ports: "", proto: "BOTH", action: "BLOCK"))
r = evaluate([programEngine], flow(host: "www.example.com", identity: false))
check("a program rule on the engine side leaves no trace", r.matchedIndex == nil && r.reason == .noProgramRuleSkipped)

// MARK: - the order of the extension on TCP, matched against ProxyRule.Matcher

func extTCPChoice(_ dicts: [[String: Any]],
                  bundleId: String, processName: String?, path: String?,
                  ip: String, port: UInt16, domains: [String]) -> Int? {
    let pairs = dicts.enumerated().map { extPair($0.element, ruleId: UInt32($0.offset + 1)) }
    let flowProcess = ProxyRule.FlowProcess(bundleId: bundleId, processName: processName, path: path)
    let domainChars = domains.map { (name: $0, chars: Array($0)) }
    var wildcard: Int?
    for (index, pair) in pairs.enumerated() {
        let rule = pair.rule
        let m = pair.matcher
        guard rule.enabled else { continue }
        if rule.ruleProtocol != .both && rule.ruleProtocol != .tcp { continue }
        if m.processAll {
            if m.hasHostFilter || m.hasPortFilter {
                let host = m.matchHost(ip: ip, domains: domainChars)
                if host.matched && m.matchesPort(port) { return index }
                continue
            }
            if wildcard == nil { wildcard = index }
            continue
        }
        if m.matchesProcess(flowProcess) {
            let host = m.matchHost(ip: ip, domains: domainChars)
            if host.matched && m.matchesPort(port) { return index }
        }
    }
    return wildcard
}

let tcpRuleSets: [[[String: Any]]] = [
    [ruleDict(hosts: "*.example.com", action: "BLOCK"),
     ruleDict(hosts: "", action: "DIRECT")],
    [ruleDict(hosts: "", action: "DIRECT"),
     ruleDict(hosts: "*.example.com", action: "BLOCK")],
    [ruleDict(processes: "com.google.*", hosts: "*.example.com", ports: "443", action: "p1"),
     ruleDict(processes: "", hosts: "*.example.com", action: "BLOCK")],
    [ruleDict(processes: "com.google.*", hosts: "*.example.com", action: "BLOCK", enabled: false),
     ruleDict(hosts: "*.example.com", action: "p1")],
    [ruleDict(hosts: "192.168.1.*", action: "BLOCK"),
     ruleDict(hosts: "10.0.0.1-10.0.0.9", action: "p1"),
     ruleDict(hosts: "", action: "DIRECT")],
    [ruleDict(processes: "Safari,Chrome", proto: "TCP", action: "BLOCK"),
     ruleDict(hosts: "*.example.com", proto: "UDP", action: "p1"),
     ruleDict(proto: "BOTH", action: "DIRECT")],
    [ruleDict(processes: "", hosts: "*.example.com", ports: "8000-9000", action: "p2"),
     ruleDict(hosts: "*.example.com", action: "p1", enabled: false)]
]

let tcpFlows: [(bundle: String, name: String?, path: String?, host: String, address: String?, port: Int)] = [
    ("com.google.Chrome", "Google Chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
     "www.example.com", nil, 443),
    ("com.google.Chrome", "Google Chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
     "www.example.com", nil, 8500),
    ("com.apple.Safari", "Safari", "/Applications/Safari.app/Contents/MacOS/Safari",
     "example.com", nil, 443),
    ("curl", "curl", "/usr/bin/curl", "192.168.1.9", nil, 443),
    ("curl", "curl", "/usr/bin/curl", "10.0.0.5", nil, 443),
    ("curl", "curl", "/usr/bin/curl", "www.example.com", "93.184.216.34", 443),
    ("curl", "curl", "/usr/bin/curl", "8.8.8.8", nil, 443)
]

for (setIndex, dicts) in tcpRuleSets.enumerated() {
    let dryRules = RuleDryRunRule.rules(from: dicts)
    for f in tcpFlows {
        let input = flow(process: f.bundle, processName: f.name, path: f.path,
                         host: f.host, address: f.address, port: f.port, proto: .tcp)
        let target = RuleDryRun.target(of: input)
        let ext = extTCPChoice(dicts, bundleId: f.bundle, processName: f.name, path: f.path,
                               ip: target.ip, port: UInt16(f.port), domains: target.names)
        let dry = evaluate(dryRules, input)
        check("dry run and the extension matcher agree about the TCP rule (set \(setIndex), \(f.host):\(f.port))",
              dry.matchedIndex == ext)
    }
}

// A rule of the other protocol never takes a TCP flow on either side.
let udpOnTCP = [ruleDict(proto: "UDP", action: "BLOCK")]
let extUdpOnTCP = extTCPChoice(udpOnTCP, bundleId: "curl", processName: "curl", path: nil,
                               ip: "8.8.8.8", port: 443, domains: [])
let dryUdpOnTCP = evaluate(RuleDryRunRule.rules(from: udpOnTCP),
                           flow(process: "curl", processName: "curl", host: "8.8.8.8", port: 443, proto: .tcp))
check("a UDP rule is skipped on TCP on both sides",
      extUdpOnTCP == nil && dryUdpOnTCP.matchedIndex == nil)

// MARK: - reading the preferences

let suiteName = "wp04a-ruledryrun-\(UUID().uuidString)"
if let defaults = UserDefaults(suiteName: suiteName) {
    defaults.set([
        ruleDict(id: "s-id", processes: "Safari", hosts: "*.example.com", action: "p1"),
        ruleDict(localId: "s-local", processes: "Chrome", ports: "443", action: "BLOCK")
    ], forKey: "proxyRules")
    let loadedRules = RuleDryRunStore.rules(in: defaults)
    checkEqual("the rules are read from the preferences", loadedRules.count, 2)
    checkEqual("the first stable id is read", loadedRules.first?.stableId, "s-id")
    checkEqual("the localId of the second is read", loadedRules.last?.stableId, "s-local")

    let proxiesJSON: [[String: Any]] = [
        ["id": "p1", "name": "One", "type": "socks5", "host": "127.0.0.1", "port": 1080],
        ["id": "h1", "name": "H", "type": "http", "host": "10.0.0.1", "port": 8080]
    ]
    if let data = try? JSONSerialization.data(withJSONObject: proxiesJSON) {
        defaults.set(data, forKey: "proxyConfigs")
    }
    let loadedProxies = RuleDryRunStore.proxies(in: defaults)
    checkEqual("the proxies are read from the stored json", loadedProxies.count, 2)
    checkEqual("the proxy id is read", loadedProxies.first?.id, "p1")
    checkEqual("the proxy type is read", loadedProxies.last?.type, "http")
    checkEqual("the proxy port is read", loadedProxies.last?.port, 8080)

    let chainsJSON: [[String: Any]] = [
        ["id": "c1", "name": "Chain", "proxies": ["p1", "p2"]],
        ["id": "c2", "proxyIds": ["h1"]]
    ]
    if let data = try? JSONSerialization.data(withJSONObject: chainsJSON) {
        defaults.set(data, forKey: "chains")
    }
    let loadedChains = RuleDryRunStore.chains(in: defaults)
    checkEqual("the chain hops are read from proxies", loadedChains["c1"], ["p1", "p2"])
    checkEqual("the chain hops are read from proxyIds as well", loadedChains["c2"], ["h1"])
    defaults.removePersistentDomain(forName: suiteName)

    let emptyDefaults = UserDefaults(suiteName: "wp04a-empty-\(UUID().uuidString)")!
    check("missing preferences give no rules, no proxies and no chains",
          RuleDryRunStore.rules(in: emptyDefaults).isEmpty
          && RuleDryRunStore.proxies(in: emptyDefaults).isEmpty
          && RuleDryRunStore.chains(in: emptyDefaults).isEmpty)
} else {
    check("the test could open its preferences", false)
}

// MARK: - the end

if fails == 0 {
    print("wp04a rule dry run tests: ALL PASS")
} else {
    print("wp04a rule dry run tests: \(fails) FAILED")
    exit(1)
}
