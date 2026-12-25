import Foundation

// WP04a: the dry run of the rules.
//
// The window that tests a rule asks the same question the traffic asks the
// extension: given a program, a destination, a port and a protocol, which
// rule decides, what is the final action, and why.
//
// The answer is read the one way the extension reads the rules:
//
//   - a rule is read in the order of the list, and a rule that is switched
//     off is skipped;
//   - a rule is about TCP, about UDP, or about both;
//   - the program names, the hosts and the ports are matched the way
//     ProxyRule.Matcher of the extension matches them (the program pattern of
//     ProgramPattern is the same one);
//   - for TCP, a rule that leaves the program, the host and the port open is
//     only a fallback: a later rule that names something still wins;
//   - for UDP, a rule that names a program is asked before a rule that names
//     everything, and the destination of a datagram is not looked at (the
//     extension only knows it once a datagram arrives);
//   - a rule that names a program is not about traffic that has no program
//     behind it (the traffic of a client of the gateway). That traffic is
//     decided by ProxyRuleEngine and its rules come from
//     EngineRulesFromPreferences, so the two readers agree;
//   - the global mode answers for the traffic that no rule names, and without
//     it the traffic goes straight out.
//
// What the extension does with the chosen action is done here as well: the
// proxy and the chain are looked up, a chain that is broken or empty goes
// straight out with a reason, and a datagram never walks a chain and never
// goes through a proxy that is not socks5.
//
// One difference between the two doors is kept as it is: the extension has
// no syntax for a CIDR block (RulePatternValidator reports it and tells the
// person to write a range instead), so a pattern like "10.0.0.0/24" matches
// no host here either. The dry run does not invent a meaning the extension
// does not have.

// MARK: - why a rule matched, or why no rule did

enum RuleDryRunReason: String, Equatable {
    case matchedProcess
    case matchedHost
    case matchedIP
    case matchedPort
    case matchedAll
    case disabled
    case noMatch
    case defaultGlobal
    case defaultDirect
    case noProgramRuleSkipped
}

// MARK: - the flow that is tested

struct RuleDryRunInput: Equatable {
    // the identity of the program of this machine
    var bundleId: String
    var processName: String?
    var processPath: String?
    // the destination as the person writes it: a name or an address
    var host: String
    // the other names that belong to the same address
    var aliases: [String]
    // the address when the host is a name and the address is known
    var address: String?
    var port: Int
    var transport: FlowProtocol
    // false when the flow has no program behind it, as the traffic of a
    // client of the gateway has none
    var hasProgramIdentity: Bool
    // WP08: the client of the gateway or of the proxy server, when the flow
    // is the traffic of one. The traffic of this machine has none, and the
    // client conditions of a rule do not apply to it.
    var clientAddress: String?
    var clientMAC: String?

    init(bundleId: String = "",
         processName: String? = nil,
         processPath: String? = nil,
         host: String,
         aliases: [String] = [],
         address: String? = nil,
         port: Int,
         transport: FlowProtocol = .tcp,
         hasProgramIdentity: Bool = true,
         clientAddress: String? = nil,
         clientMAC: String? = nil) {
        self.bundleId = bundleId
        self.processName = processName
        self.processPath = processPath
        self.host = host
        self.aliases = aliases
        self.address = address
        self.port = port
        self.transport = transport
        self.hasProgramIdentity = hasProgramIdentity
        self.clientAddress = clientAddress
        self.clientMAC = clientMAC
    }
}

// The destination of a flow, put apart the same way the extension puts it:
// the names (the name the person asked for and its aliases) and the address.
struct RuleDryRunTarget {
    let names: [String]
    let ip: String
    let destination: String
    let port: Int
    let transport: FlowProtocol
}

// MARK: - one rule of the preferences

struct RuleDryRunRule {
    let stableId: String
    let name: String
    let processNames: String
    let targetHosts: String
    let targetPorts: String
    let protocolMode: String
    let action: String
    let enabled: Bool
    // the rule in the shape of the engine of the gateway. The conversion is
    // done by EngineRulesFromPreferences, the one the gateway uses.
    let engineRule: EngineRule
    // the parsed form of the lists, the same way ProxyRule.Matcher parses
    // them in the extension
    let processAll: Bool
    let processPatterns: [(chars: [Character], fullPath: Bool)]
    let hostAll: Bool
    let hostPatterns: [(raw: String, glob: [Character], apex: String?)]
    let portAll: Bool
    let portRanges: [ClosedRange<UInt16>]

    init(dict: [String: Any]) {
        let rawId = (dict["id"] as? String)
            ?? (dict["localId"] as? String)
            ?? (dict["Id"] as? String)
            ?? (dict["LocalId"] as? String)
            ?? ""
        let name = dict["name"] as? String ?? ""
        let processNames = dict["processNames"] as? String ?? ""
        let targetHosts = dict["targetHosts"] as? String ?? ""
        let targetPorts = dict["targetPorts"] as? String ?? ""
        let rawProtocol = dict["protocol"] as? String ?? "BOTH"
        let upper = rawProtocol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let protocolMode = (upper == "TCP" || upper == "UDP" || upper == "BOTH") ? upper : "BOTH"
        let action = dict["action"] as? String ?? "DIRECT"
        let enabled = dict["enabled"] as? Bool ?? true

        self.stableId = rawId
        self.name = name
        self.processNames = processNames
        self.targetHosts = targetHosts
        self.targetPorts = targetPorts
        self.protocolMode = protocolMode
        self.action = action
        self.enabled = enabled

        var normalized = dict
        normalized["protocol"] = protocolMode
        self.engineRule = EngineRulesFromPreferences.rules(of: [normalized]).first
            ?? EngineRule(action: action, enabled: enabled, protocolMode: protocolMode)

        // the program list: empty or "*" is every program; the pieces are
        // separated by "," or ";", and an empty piece is skipped. A piece
        // with a slash names a path and is compared with the whole path.
        var allProcesses = processNames.isEmpty || processNames == "*"
        var processes: [(chars: [Character], fullPath: Bool)] = []
        if !allProcesses {
            for raw in processNames.components(separatedBy: CharacterSet(charactersIn: ",;")) {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { continue }
                if t == "*" { allProcesses = true; break }
                processes.append((Array(t.lowercased()), t.contains("/") || t.contains("\\")))
            }
        }
        self.processAll = allProcesses
        self.processPatterns = processes

        // the host list: empty or "*" is every host; the pieces are separated
        // by ";" only (a comma may be part of a name)
        var allHosts = targetHosts.isEmpty || targetHosts == "*"
        var hosts: [(raw: String, glob: [Character], apex: String?)] = []
        if !allHosts {
            for raw in targetHosts.components(separatedBy: ";") {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { continue }
                if t == "*" { allHosts = true; break }
                let lowered = t.lowercased()
                let apex = lowered.hasPrefix("*.") ? String(lowered.dropFirst(2)) : nil
                hosts.append((t, Array(lowered), apex))
            }
        }
        self.hostAll = allHosts
        self.hostPatterns = hosts

        // the port list: empty or "*" is every port; the pieces are separated
        // by "," or ";", a range is "low-high", and a piece that is not a
        // port is skipped
        var allPorts = targetPorts.isEmpty || targetPorts == "*"
        var ranges: [ClosedRange<UInt16>] = []
        if !allPorts {
            for raw in targetPorts.components(separatedBy: CharacterSet(charactersIn: ",;")) {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { continue }
                if t == "*" { allPorts = true; break }
                if let dash = t.firstIndex(of: "-") {
                    if let lo = UInt16(t[..<dash]), let hi = UInt16(t[t.index(after: dash)...]), lo <= hi {
                        ranges.append(lo...hi)
                    }
                } else if let p = UInt16(t) {
                    ranges.append(p...p)
                }
            }
        }
        self.portAll = allPorts
        self.portRanges = ranges
    }

    init(stableId: String = "",
         name: String = "",
         processNames: String = "",
         targetHosts: String = "",
         targetPorts: String = "",
         protocolMode: String = "BOTH",
         action: String = "DIRECT",
         enabled: Bool = true) {
        var dict: [String: Any] = [
            "name": name,
            "processNames": processNames,
            "targetHosts": targetHosts,
            "targetPorts": targetPorts,
            "protocol": protocolMode,
            "action": action,
            "enabled": enabled
        ]
        if !stableId.isEmpty { dict["id"] = stableId }
        self.init(dict: dict)
    }

    static func rules(from dicts: [[String: Any]]) -> [RuleDryRunRule] {
        return dicts.map { RuleDryRunRule(dict: $0) }
    }

    // does the rule speak about this protocol
    func speaksAbout(_ transport: FlowProtocol) -> Bool {
        if protocolMode == "TCP" { return transport == .tcp }
        if protocolMode == "UDP" { return transport == .udp }
        return true
    }

    // Does the rule name this program, the way ProxyRule.Matcher does.
    //
    // The candidates are the bundle id, the name of the program and its path.
    // A pattern without a slash is compared with the name of the file of each
    // candidate, and a pattern with a slash with the whole candidate. The
    // match itself is ProgramPattern, which is the one the extension uses.
    func processMatches(bundleId: String, processName: String?, path: String?) -> Bool {
        if processAll { return true }
        var list = [bundleId]
        if let processName = processName { list.append(processName) }
        if let path = path, !path.isEmpty { list.append(path) }
        for raw in list {
            let pathChars = Array(raw.lowercased())
            let fileChars = Array(((raw as NSString).lastPathComponent).lowercased())
            for p in processPatterns {
                if ProgramPattern.matches(pattern: p.chars, name: p.fullPath ? pathChars : fileChars) {
                    return true
                }
            }
        }
        return false
    }

    // Does the host filter of the rule name this destination. The address is
    // compared with the address patterns, and the names with the name
    // patterns. `byIP` says which of the two made it match.
    func hostMatch(ip: String, domains: [String]) -> (matched: Bool, byIP: Bool) {
        if hostAll { return (true, false) }
        for p in hostPatterns {
            if RuleDryRunIP.match(pattern: p.raw, ipString: ip) { return (true, true) }
            for domain in domains {
                if ProgramPattern.globMatch(p.glob, Array(domain)) { return (true, false) }
                if let apex = p.apex, domain == apex { return (true, false) }
            }
        }
        return (false, false)
    }

    // Does the port filter of the rule cover this port
    func portMatches(_ port: Int) -> Bool {
        if portAll { return true }
        guard let value = UInt16(exactly: port) else { return false }
        for range in portRanges where range.contains(value) { return true }
        return false
    }
}

// MARK: - the addresses a host pattern may name

// The address patterns of the extension: an address, a v4 wildcard octet
// ("192.168.1.*"), a range ("10.0.0.1-10.0.0.254", "fe80::1-fe80::ff"), an
// ipv6 address, or an ipv6 prefix wildcard ("2001:db8:*"). A CIDR block is
// not one of them and matches no address, the same as in the extension.
enum RuleDryRunIP {

    static func bytes(_ text: String) -> [UInt8]? {
        if text.isEmpty { return nil }
        var buffer = [UInt8](repeating: 0, count: 16)
        let ok4 = buffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return 0 }
            return inet_pton(AF_INET, text, base)
        }
        if ok4 == 1 { return Array(buffer[0..<4]) }
        for i in buffer.indices { buffer[i] = 0 }
        let ok6 = buffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return 0 }
            return inet_pton(AF_INET6, text, base)
        }
        if ok6 == 1 { return buffer }
        return nil
    }

    static func compareBytes(_ a: [UInt8], _ b: [UInt8]) -> Int {
        for i in 0..<min(a.count, b.count) where a[i] != b[i] {
            return a[i] < b[i] ? -1 : 1
        }
        return 0
    }

    static func expandIPv6(_ text: String) -> [String]? {
        guard let raw = bytes(text), raw.count == 16 else { return nil }
        var groups: [String] = []
        for i in stride(from: 0, to: 16, by: 2) {
            let value = (UInt16(raw[i]) << 8) | UInt16(raw[i + 1])
            groups.append(String(format: "%x", value))
        }
        return groups
    }

    static func match(pattern: String, ipString: String) -> Bool {
        if pattern.isEmpty || pattern == "*" { return true }

        if pattern.contains("-") {
            let parts = pattern.components(separatedBy: "-")
            guard parts.count == 2,
                  let lo = bytes(parts[0].trimmingCharacters(in: .whitespaces)),
                  let hi = bytes(parts[1].trimmingCharacters(in: .whitespaces)),
                  let target = bytes(ipString),
                  lo.count == hi.count, target.count == lo.count else {
                return false
            }
            return compareBytes(target, lo) >= 0 && compareBytes(target, hi) <= 0
        }

        if pattern.contains(":") {
            return matchIPv6(pattern: pattern, ipString: ipString)
        }

        let patternOctets = pattern.components(separatedBy: ".")
        let ipOctets = ipString.components(separatedBy: ".")
        guard patternOctets.count == 4, ipOctets.count == 4 else { return false }
        for i in 0..<4 {
            if patternOctets[i] == "*" { continue }
            if patternOctets[i] != ipOctets[i] { return false }
        }
        return true
    }

    static func matchIPv6(pattern: String, ipString: String) -> Bool {
        if pattern.hasSuffix("*") {
            guard let target = expandIPv6(ipString) else { return false }
            var groups = pattern.lowercased().dropLast()
                .split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if groups.last == "" { groups.removeLast() }
            for (i, g) in groups.enumerated() {
                guard i < 8, !g.isEmpty, let value = UInt16(g, radix: 16) else { return false }
                if String(format: "%x", value) != target[i] { return false }
            }
            return true
        }
        guard let p = bytes(pattern), let t = bytes(ipString) else { return false }
        return p == t
    }
}

// MARK: - what the dry run answers

struct RuleDryRunResult: Equatable {
    let matchedIndex: Int?
    let matchedRuleID: String?
    let matchedRuleName: String?
    let matchedAction: String?
    // the action that really decides: "DIRECT", "BLOCK", a proxy id, or
    // "chain:<id>"
    let finalAction: String
    // why the rule matched, or why no rule did
    let reason: RuleDryRunReason
    // every condition that made the rule match
    let matchedOn: [RuleDryRunReason]
    let isDefault: Bool
    // why the default action is the one it is, when no rule matched
    let defaultReason: RuleDryRunReason?
    let chainId: String?
    let chainHops: [String]
    let skippedDisabled: [Int]
    let skippedNoProgram: [Int]
    let note: String?
    // the UDP followed the TCP rule of the same program
    let udpFallback: Bool
    // WP13a: the interface that is asked for, the rule's when it names one
    // and the global setting otherwise. Nothing means the system route.
    var outboundInterface: String? = nil
}

// MARK: - the dry run

enum RuleDryRun {

    static func evaluate(input: RuleDryRunInput,
                         rules: [RuleDryRunRule],
                         settings: RouteSettings = RouteSettings(),
                         proxies: [ProxyEndpoint] = [],
                         chains: [String: [String]] = [:]) -> RuleDryRunResult {
        let target = target(of: input)
        if !input.hasProgramIdentity {
            return evaluateNoProgram(input: input, target: target, rules: rules,
                                     settings: settings, proxies: proxies, chains: chains)
        }
        if target.transport == .udp {
            return evaluateLocalUDP(input: input, target: target, rules: rules,
                                    settings: settings, proxies: proxies, chains: chains)
        }
        return evaluateLocalTCP(input: input, target: target, rules: rules,
                                settings: settings, proxies: proxies, chains: chains)
    }

    // The destination of the input, in the pieces the rules are compared with.
    static func target(of input: RuleDryRunInput) -> RuleDryRunTarget {
        let trimmedHost = input.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAddress = (input.address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var names: [String] = []
        var address: String? = trimmedAddress.isEmpty ? nil : trimmedAddress
        if !trimmedHost.isEmpty {
            if ProxyRuleEngine.looksLikeAddress(trimmedHost) {
                if address == nil { address = trimmedHost }
            } else {
                names.append(trimmedHost.lowercased())
            }
        }
        for alias in input.aliases {
            let t = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            let lowered = t.lowercased()
            if !names.contains(lowered) { names.append(lowered) }
        }
        let ip = address ?? ""
        return RuleDryRunTarget(names: names,
                                ip: ip,
                                destination: ip.isEmpty ? (names.first ?? "") : ip,
                                port: input.port,
                                transport: input.transport)
    }

    // MARK: the traffic of this machine, over TCP

    private static func evaluateLocalTCP(input: RuleDryRunInput,
                                         target: RuleDryRunTarget,
                                         rules: [RuleDryRunRule],
                                         settings: RouteSettings,
                                         proxies: [ProxyEndpoint],
                                         chains: [String: [String]]) -> RuleDryRunResult {
        var skippedDisabled: [Int] = []
        var skippedNoProgram: [Int] = []
        var firstSkipped: RuleDryRunReason?
        var wildcard: (index: Int, rule: RuleDryRunRule)?

        for (index, rule) in rules.enumerated() {
            if !rule.enabled {
                skippedDisabled.append(index)
                if firstSkipped == nil && ruleWouldMatchTCP(rule: rule, input: input, target: target) {
                    firstSkipped = .disabled
                }
                continue
            }
            guard rule.speaksAbout(.tcp) else { continue }

            if rule.processAll {
                if !rule.hostAll || !rule.portAll {
                    let host = rule.hostMatch(ip: target.ip, domains: target.names)
                    if host.matched && rule.portMatches(target.port) {
                        let reasons = tcpMatchReasons(rule: rule, processMatched: false, hostByIP: host.byIP)
                        return matchedResult(index: index, rule: rule, target: target, settings: settings,
                                             proxies: proxies, chains: chains, matchedOn: reasons,
                                             udpFallback: false, skippedDisabled: skippedDisabled,
                                             skippedNoProgram: skippedNoProgram)
                    }
                    continue
                }
                // the rule that leaves the program, the host and the port
                // open is only a fallback on this machine
                if wildcard == nil { wildcard = (index, rule) }
                continue
            }

            if rule.processMatches(bundleId: input.bundleId, processName: input.processName, path: input.processPath) {
                let host = rule.hostMatch(ip: target.ip, domains: target.names)
                if host.matched && rule.portMatches(target.port) {
                    let reasons = tcpMatchReasons(rule: rule, processMatched: true, hostByIP: host.byIP)
                    return matchedResult(index: index, rule: rule, target: target, settings: settings,
                                         proxies: proxies, chains: chains, matchedOn: reasons,
                                         udpFallback: false, skippedDisabled: skippedDisabled,
                                         skippedNoProgram: skippedNoProgram)
                }
            }
        }

        if let wild = wildcard {
            return matchedResult(index: wild.index, rule: wild.rule, target: target, settings: settings,
                                 proxies: proxies, chains: chains, matchedOn: [.matchedAll],
                                 udpFallback: false, skippedDisabled: skippedDisabled,
                                 skippedNoProgram: skippedNoProgram)
        }
        return defaultResult(target: target, settings: settings, proxies: proxies, chains: chains,
                             firstSkipped: firstSkipped, skippedDisabled: skippedDisabled,
                             skippedNoProgram: skippedNoProgram)
    }

    private static func ruleWouldMatchTCP(rule: RuleDryRunRule,
                                          input: RuleDryRunInput,
                                          target: RuleDryRunTarget) -> Bool {
        guard rule.speaksAbout(.tcp) else { return false }
        if rule.processAll {
            if !rule.hostAll || !rule.portAll {
                return rule.hostMatch(ip: target.ip, domains: target.names).matched
                    && rule.portMatches(target.port)
            }
            return true
        }
        guard rule.processMatches(bundleId: input.bundleId, processName: input.processName, path: input.processPath) else {
            return false
        }
        return rule.hostMatch(ip: target.ip, domains: target.names).matched && rule.portMatches(target.port)
    }

    private static func tcpMatchReasons(rule: RuleDryRunRule,
                                        processMatched: Bool,
                                        hostByIP: Bool) -> [RuleDryRunReason] {
        var out: [RuleDryRunReason] = []
        if processMatched && !rule.processAll { out.append(.matchedProcess) }
        if !rule.hostAll { out.append(hostByIP ? .matchedIP : .matchedHost) }
        if !rule.portAll { out.append(.matchedPort) }
        return out
    }

    // MARK: the traffic of this machine, over UDP

    // The UDP rules are chosen the way AppProxyProvider.udpRuleChoice chooses
    // them: a rule that names the program and the UDP first, then the TCP rule
    // of the same program if its way out can carry a datagram, then the rule
    // that names everything and the UDP, then the catch-all of the list. The
    // destination is not looked at, for the extension does not know it before
    // the first datagram arrives.
    private static func evaluateLocalUDP(input: RuleDryRunInput,
                                         target: RuleDryRunTarget,
                                         rules: [RuleDryRunRule],
                                         settings: RouteSettings,
                                         proxies: [ProxyEndpoint],
                                         chains: [String: [String]]) -> RuleDryRunResult {
        var skippedDisabled: [Int] = []
        var skippedNoProgram: [Int] = []
        var firstSkipped: RuleDryRunReason?
        var tcpOfProgram: (index: Int, rule: RuleDryRunRule)?
        var wildcard: (index: Int, rule: RuleDryRunRule)?
        var catchAll: (index: Int, rule: RuleDryRunRule)?
        var found: (index: Int, rule: RuleDryRunRule, fallback: Bool)?

        for (index, rule) in rules.enumerated() {
            if !rule.enabled {
                skippedDisabled.append(index)
                if firstSkipped == nil && ruleWouldMatchUDP(rule: rule, input: input, proxies: proxies) {
                    firstSkipped = .disabled
                }
                continue
            }
            let saysUDP = rule.protocolMode == "BOTH" || rule.protocolMode == "UDP"

            if !rule.processAll {
                // the extension builds the process of the UDP flow without its
                // path (AppProxyProvider.udpRuleChoice), so the path is not
                // passed here either
                guard rule.processMatches(bundleId: input.bundleId, processName: input.processName, path: nil) else {
                    continue
                }
                if saysUDP {
                    found = (index, rule, false)
                    break
                }
                if rule.protocolMode == "TCP" && tcpOfProgram == nil {
                    tcpOfProgram = (index, rule)
                }
                continue
            }

            guard rule.hostAll && rule.portAll else { continue }
            if saysUDP {
                if wildcard == nil { wildcard = (index, rule) }
            } else if catchAll == nil {
                catchAll = (index, rule)
            }
        }

        if found == nil {
            if let fallback = tcpOfProgram, ruleCanCarryUDP(rule: fallback.rule, proxies: proxies) {
                found = (fallback.index, fallback.rule, true)
            } else if let wild = wildcard {
                found = (wild.index, wild.rule, false)
            } else if let all = catchAll {
                found = (all.index, all.rule, true)
            }
        }

        if let hit = found {
            let reasons: [RuleDryRunReason] = hit.rule.processAll ? [.matchedAll] : [.matchedProcess]
            return matchedResult(index: hit.index, rule: hit.rule, target: target, settings: settings,
                                 proxies: proxies, chains: chains, matchedOn: reasons,
                                 udpFallback: hit.fallback, skippedDisabled: skippedDisabled,
                                 skippedNoProgram: skippedNoProgram)
        }
        return defaultResult(target: target, settings: settings, proxies: proxies, chains: chains,
                             firstSkipped: firstSkipped, skippedDisabled: skippedDisabled,
                             skippedNoProgram: skippedNoProgram)
    }

    private static func ruleWouldMatchUDP(rule: RuleDryRunRule,
                                          input: RuleDryRunInput,
                                          proxies: [ProxyEndpoint]) -> Bool {
        if rule.processAll {
            return rule.hostAll && rule.portAll
        }
        guard rule.processMatches(bundleId: input.bundleId, processName: input.processName, path: nil) else {
            return false
        }
        if rule.protocolMode == "BOTH" || rule.protocolMode == "UDP" { return true }
        if rule.protocolMode == "TCP" { return ruleCanCarryUDP(rule: rule, proxies: proxies) }
        return false
    }

    private static func ruleCanCarryUDP(rule: RuleDryRunRule, proxies: [ProxyEndpoint]) -> Bool {
        let action = rule.action
        if action == "DIRECT" || action == "BLOCK" { return true }
        if action.hasPrefix(RelaySelection.chainPrefix) { return false }
        guard let endpoint = proxies.first(where: { $0.id == action }) else { return false }
        return endpoint.type.lowercased() == "socks5"
    }

    // MARK: the traffic that has no program

    // The traffic of a client of the gateway has no program behind it. The
    // rules are read by ProxyRuleEngine, which skips a rule that names one,
    // and the first rule that speaks about the flow decides. The global mode
    // answers for the traffic that no rule names.
    private static func evaluateNoProgram(input: RuleDryRunInput,
                                          target: RuleDryRunTarget,
                                          rules: [RuleDryRunRule],
                                          settings: RouteSettings,
                                          proxies: [ProxyEndpoint],
                                          chains: [String: [String]]) -> RuleDryRunResult {
        let flow = FlowTarget(name: target.names.first,
                              address: target.ip.isEmpty ? nil : target.ip,
                              aliases: Array(target.names.dropFirst()),
                              port: target.port,
                              transport: target.transport)
        var skippedDisabled: [Int] = []
        var skippedNoProgram: [Int] = []
        var firstSkipped: RuleDryRunReason?

        let clientAddress = input.clientAddress.flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        let clientMAC = input.clientMAC.flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        for (index, rule) in rules.enumerated() {
            let engine = rule.engineRule
            if !engine.enabled {
                skippedDisabled.append(index)
                if firstSkipped == nil {
                    let enabled = EngineRule(action: engine.action, hosts: engine.hosts, ports: engine.ports,
                                             hasProgram: engine.hasProgram, enabled: true,
                                             protocolMode: engine.protocolMode,
                                             clientMatch: engine.clientMatch)
                    if enabled.speaksAbout(clientAddress: clientAddress, mac: clientMAC)
                        && enabled.speaksAbout(flow) {
                        firstSkipped = engine.hasProgram ? .noProgramRuleSkipped : .disabled
                    }
                }
                continue
            }
            if engine.hasProgram {
                skippedNoProgram.append(index)
                if firstSkipped == nil,
                   engine.speaksAbout(clientAddress: clientAddress, mac: clientMAC),
                   engine.speaksAbout(flow) {
                    firstSkipped = .noProgramRuleSkipped
                }
                continue
            }
            guard engine.speaksAbout(clientAddress: clientAddress, mac: clientMAC),
                  engine.speaksAbout(flow) else { continue }

            // The decision of the one rule is asked of the engine itself, so
            // that a missing proxy, a broken chain and a chain on UDP fall the
            // same way here as in the gateway.
            let decision = ProxyRuleEngine.decide(rules: [engine], target: flow,
                                                  proxies: proxies, chains: chains,
                                                  clientAddress: clientAddress, clientMAC: clientMAC)
            let finalAction: String
            switch decision.upstream {
            case .direct: finalAction = "DIRECT"
            case .blocked: finalAction = "BLOCK"
            case .proxy(let endpoint): finalAction = endpoint.id
            case .chain: finalAction = rule.action
            }
            let chainId = ProxyRuleEngine.chainId(from: rule.action)
            let chainHops = chainId.map { chains[$0] ?? [] } ?? []
            let reasons = noProgramMatchReasons(rule: rule, target: target)
            return RuleDryRunResult(matchedIndex: index,
                                    matchedRuleID: rule.stableId.isEmpty ? nil : rule.stableId,
                                    matchedRuleName: rule.name,
                                    matchedAction: rule.action,
                                    finalAction: finalAction,
                                    reason: reasons.first ?? .matchedAll,
                                    matchedOn: reasons,
                                    isDefault: false,
                                    defaultReason: nil,
                                    chainId: chainId,
                                    chainHops: chainHops,
                                    skippedDisabled: skippedDisabled,
                                    skippedNoProgram: skippedNoProgram,
                                    note: decision.note,
                                    udpFallback: false,
                                    outboundInterface: RuleInterface.choice(rule: rule.engineRule.outboundInterface,
                                                                            global: settings.outboundInterface).name)
        }
        return defaultResult(target: target, settings: settings, proxies: proxies, chains: chains,
                             firstSkipped: firstSkipped, skippedDisabled: skippedDisabled,
                             skippedNoProgram: skippedNoProgram)
    }

    private static func noProgramMatchReasons(rule: RuleDryRunRule, target: RuleDryRunTarget) -> [RuleDryRunReason] {
        let engine = rule.engineRule
        var out: [RuleDryRunReason] = []
        if !engine.hosts.isEmpty {
            let byName = target.names.contains { name in
                engine.hosts.contains { EngineRule.host($0, matches: name) }
            }
            if byName {
                out.append(.matchedHost)
            } else {
                out.append(.matchedIP)
            }
        }
        if !engine.ports.isEmpty { out.append(.matchedPort) }
        return out
    }

    // MARK: the result of a rule that matched

    private static func matchedResult(index: Int,
                                      rule: RuleDryRunRule,
                                      target: RuleDryRunTarget,
                                      settings: RouteSettings,
                                      proxies: [ProxyEndpoint],
                                      chains: [String: [String]],
                                      matchedOn: [RuleDryRunReason],
                                      udpFallback: Bool,
                                      skippedDisabled: [Int],
                                      skippedNoProgram: [Int]) -> RuleDryRunResult {
        let resolved = resolve(action: rule.action, transport: target.transport,
                               proxies: proxies, chains: chains,
                               destination: target.destination, port: target.port)
        var finalAction = resolved.finalAction
        var note = resolved.note
        // The extension returns before it looks at the action when UDP is not
        // allowed through a proxy: the datagram goes out directly.
        if target.transport == .udp && !settings.proxyUDP {
            finalAction = "DIRECT"
            note = "UDP proxying is turned off, UDP traffic goes out directly"
        }
        let reasons = matchedOn.isEmpty ? [.matchedAll] : matchedOn
        return RuleDryRunResult(matchedIndex: index,
                                matchedRuleID: rule.stableId.isEmpty ? nil : rule.stableId,
                                matchedRuleName: rule.name,
                                matchedAction: rule.action,
                                finalAction: finalAction,
                                reason: reasons[0],
                                matchedOn: reasons,
                                isDefault: false,
                                defaultReason: nil,
                                chainId: resolved.chainId,
                                chainHops: resolved.chainHops,
                                skippedDisabled: skippedDisabled,
                                skippedNoProgram: skippedNoProgram,
                                note: note,
                                udpFallback: udpFallback,
                                outboundInterface: RuleInterface.choice(rule: rule.engineRule.outboundInterface,
                                                                        global: settings.outboundInterface).name)
    }

    // MARK: the default action

    private static func defaultResult(target: RuleDryRunTarget,
                                      settings: RouteSettings,
                                      proxies: [ProxyEndpoint],
                                      chains: [String: [String]],
                                      firstSkipped: RuleDryRunReason?,
                                      skippedDisabled: [Int],
                                      skippedNoProgram: [Int]) -> RuleDryRunResult {
        let reason = firstSkipped ?? .noMatch
        if target.transport == .udp && !settings.proxyUDP {
            return RuleDryRunResult(matchedIndex: nil, matchedRuleID: nil, matchedRuleName: nil,
                                    matchedAction: nil, finalAction: "DIRECT", reason: reason,
                                    matchedOn: [], isDefault: true, defaultReason: .defaultDirect,
                                    chainId: nil, chainHops: [],
                                    skippedDisabled: skippedDisabled, skippedNoProgram: skippedNoProgram,
                                    note: "UDP proxying is turned off, UDP traffic goes out directly",
                                    udpFallback: false,
                                    outboundInterface: RuleInterface.name(settings.outboundInterface))
        }
        guard settings.globalMode else {
            return RuleDryRunResult(matchedIndex: nil, matchedRuleID: nil, matchedRuleName: nil,
                                    matchedAction: nil, finalAction: "DIRECT", reason: reason,
                                    matchedOn: [], isDefault: true, defaultReason: .defaultDirect,
                                    chainId: nil, chainHops: [],
                                    skippedDisabled: skippedDisabled, skippedNoProgram: skippedNoProgram,
                                    note: nil, udpFallback: false,
                                    outboundInterface: RuleInterface.name(settings.outboundInterface))
        }
        var finalAction = "DIRECT"
        var chainId: String?
        var chainHops: [String] = []
        var note: String?
        if settings.localNetworkDirect && !target.destination.isEmpty && LocalAddress.isLocal(target.destination) {
            note = "The destination \(target.destination) is in the local network, the traffic goes out directly"
        } else {
            let resolved = resolve(action: settings.globalProxyId, transport: target.transport,
                                   proxies: proxies, chains: chains,
                                   destination: target.destination, port: target.port)
            finalAction = resolved.finalAction
            chainId = resolved.chainId
            chainHops = resolved.chainHops
            note = resolved.note
        }
        return RuleDryRunResult(matchedIndex: nil, matchedRuleID: nil, matchedRuleName: nil,
                                matchedAction: nil, finalAction: finalAction, reason: reason,
                                matchedOn: [], isDefault: true, defaultReason: .defaultGlobal,
                                chainId: chainId, chainHops: chainHops,
                                skippedDisabled: skippedDisabled, skippedNoProgram: skippedNoProgram,
                                note: note, udpFallback: false,
                                outboundInterface: RuleInterface.name(settings.outboundInterface))
    }

    // MARK: what an action does

    // Where an action sends the traffic. The action itself is kept apart: a
    // rule that names a proxy that is gone still matched, and the final action
    // is "DIRECT" with the reason written down.
    private static func resolve(action: String,
                                transport: FlowProtocol,
                                proxies: [ProxyEndpoint],
                                chains: [String: [String]],
                                destination: String,
                                port: Int) -> (finalAction: String, chainId: String?, chainHops: [String], note: String?) {
        if action == "DIRECT" { return ("DIRECT", nil, [], nil) }
        if action == "BLOCK" { return ("BLOCK", nil, [], nil) }

        if action.hasPrefix(RelaySelection.chainPrefix) {
            let id = String(action.dropFirst(RelaySelection.chainPrefix.count))
            let hopsIds = chains[id] ?? []
            if id.isEmpty || hopsIds.isEmpty {
                return ("DIRECT", id.isEmpty ? nil : id, hopsIds,
                        "The chain \(action) has no proxy in it, the traffic goes straight out")
            }
            if transport == .udp {
                return ("DIRECT", id, hopsIds, "UDP cannot walk a chain, the traffic goes straight out")
            }
            var hops: [ProxyEndpoint] = []
            for proxyId in hopsIds {
                guard let endpoint = proxies.first(where: { $0.id == proxyId }) else {
                    return ("DIRECT", id, hopsIds,
                            "A proxy of the chain \(action) is not in the list, the traffic goes straight out")
                }
                hops.append(endpoint)
            }
            if let lastHost = hops.last?.host, !lastHost.isEmpty, !destination.isEmpty,
               !LocalAddress.proxyCanReach(destination: destination, port: UInt16(clamping: port), proxyHost: lastHost) {
                return ("DIRECT", id, hopsIds,
                        "The chain \(action) cannot reach \(destination), the traffic goes straight out")
            }
            let problems = ProxyRuleEngine.chainProblems(hops)
            if !problems.isEmpty {
                return ("DIRECT", id, hopsIds,
                        "The chain \(action) cannot work: \(problems.joined(separator: "; ")). The traffic goes straight out.")
            }
            return (action, id, hopsIds, nil)
        }

        guard let endpoint = proxies.first(where: { $0.id == action }) else {
            return ("DIRECT", nil, [],
                    "The proxy \(action) is not in the list, the traffic goes straight out")
        }
        if transport == .udp && endpoint.type.lowercased() != "socks5" {
            return ("DIRECT", nil, [],
                    "UDP cannot go through the proxy \(action) of type \(endpoint.type), the traffic goes straight out")
        }
        if !endpoint.host.isEmpty, !destination.isEmpty,
           !LocalAddress.proxyCanReach(destination: destination, port: UInt16(clamping: port), proxyHost: endpoint.host) {
            return ("DIRECT", nil, [],
                    "The proxy \(action) cannot reach \(destination), the traffic goes straight out")
        }
        return (action, nil, [], nil)
    }
}

// MARK: - the rules and the proxies of the preferences

// The dry run reads the preferences and never writes them. The proxies are
// read out of the stored json as plain objects: their passwords are not
// looked at (the Keychain keeps them, and the dry run does not need them).
enum RuleDryRunStore {

    static func rules(in defaults: UserDefaults = .standard, key: String = "proxyRules") -> [RuleDryRunRule] {
        let dicts = defaults.array(forKey: key) as? [[String: Any]] ?? []
        return RuleDryRunRule.rules(from: dicts)
    }

    static func proxies(in defaults: UserDefaults = .standard, key: String = "proxyConfigs") -> [ProxyEndpoint] {
        guard let data = defaults.data(forKey: key),
              let object = try? JSONSerialization.jsonObject(with: data),
              let array = object as? [[String: Any]] else { return [] }
        var out: [ProxyEndpoint] = []
        for dict in array {
            guard let id = dict["id"] as? String,
                  let type = dict["type"] as? String,
                  let host = dict["host"] as? String,
                  let port = (dict["port"] as? NSNumber)?.intValue else { continue }
            let name = dict["name"] as? String ?? ""
            let username = dict["username"] as? String
            var tls: ProfileSchema.ProxyTLS?
            if let raw = dict["tls"], JSONSerialization.isValidJSONObject(raw),
               let tlsData = try? JSONSerialization.data(withJSONObject: raw) {
                tls = try? JSONDecoder().decode(ProfileSchema.ProxyTLS.self, from: tlsData)
            }
            out.append(ProxyEndpoint(id: id, name: name, type: type, host: host,
                                     port: port, username: username, password: nil, tls: tls))
        }
        return out
    }

    static func chains(in defaults: UserDefaults = .standard, key: String = "chains") -> [String: [String]] {
        guard let data = defaults.data(forKey: key),
              let object = try? JSONSerialization.jsonObject(with: data),
              let array = object as? [[String: Any]] else { return [:] }
        var out: [String: [String]] = [:]
        for dict in array {
            guard let id = dict["id"] as? String, !id.isEmpty else { continue }
            let hops = (dict["proxies"] as? [String]) ?? (dict["proxyIds"] as? [String]) ?? []
            out[id] = hops
        }
        return out
    }
}
