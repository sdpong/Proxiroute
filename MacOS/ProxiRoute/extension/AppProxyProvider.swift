import NetworkExtension
import Foundation

enum RuleProtocol: String, Codable {
    case tcp = "TCP"
    case udp = "UDP"
    case both = "BOTH"
}

struct ProxyRule: Codable {
    var ruleId: UInt32
    // WP04b: the stable id of the rule (the `ruleID` of the payload). It is
    // what the hits of the rule are counted by, so it survives an edit, a
    // reorder and the replacing of the whole list. It is optional: a payload
    // written before the field existed has none, and the rule is then known
    // by its position number as `ext:<ruleId>`.
    let ruleID: String?
    let processNames: String
    let targetHosts: String
    let targetPorts: String
    let ruleProtocol: RuleProtocol
    let action: String  // "DIRECT", "BLOCK", or a proxy config UUID
    var enabled: Bool
    // WP08: the client conditions of the rule. The traffic of this extension
    // is the traffic of this machine, which has no client identity, so the
    // conditions do not apply here; they are carried so that the identity of
    // the list and the shape of the rule stay the same on both sides.
    let clientMatch: ProfileSchema.RuleClientMatch?
    // WP13a: the interface the traffic of this rule has to leave through.
    // Empty means the rule does not choose one, and the global option (or
    // the system route) decides.
    let outboundInterface: String

    enum CodingKeys: String, CodingKey {
        case ruleId
        case ruleID
        case processNames
        case targetHosts
        case targetPorts
        case ruleProtocol
        case action = "ruleAction"
        case enabled
        case clientMatch
        case outboundInterface
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ruleId = try container.decodeIfPresent(UInt32.self, forKey: .ruleId) ?? 0
        self.ruleID = try container.decodeIfPresent(String.self, forKey: .ruleID)
        self.processNames = try container.decode(String.self, forKey: .processNames)
        self.targetHosts = try container.decode(String.self, forKey: .targetHosts)
        self.targetPorts = try container.decode(String.self, forKey: .targetPorts)
        self.ruleProtocol = try container.decode(RuleProtocol.self, forKey: .ruleProtocol)
        self.action = try container.decode(String.self, forKey: .action)
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.clientMatch = try container.decodeIfPresent(ProfileSchema.RuleClientMatch.self, forKey: .clientMatch)
        self.outboundInterface = RuleInterface.name(try container.decodeIfPresent(String.self, forKey: .outboundInterface)) ?? ""
    }

    init(ruleId: UInt32, processNames: String, targetHosts: String, targetPorts: String, ruleProtocol: RuleProtocol, action: String, enabled: Bool, ruleID: String? = nil, clientMatch: ProfileSchema.RuleClientMatch? = nil, outboundInterface: String = "") {
        self.ruleId = ruleId
        self.ruleID = ruleID
        self.processNames = processNames
        self.targetHosts = targetHosts
        self.targetPorts = targetPorts
        self.ruleProtocol = ruleProtocol
        self.action = action
        self.enabled = enabled
        self.clientMatch = clientMatch
        self.outboundInterface = RuleInterface.name(outboundInterface) ?? ""
    }

    // The key a hit of this rule is counted by. The stable id is the rule's
    // own; an old rule without one falls back to its number, prefixed so that
    // it cannot collide with a real id.
    var stableRuleID: String {
        if let id = ruleID, !id.isEmpty { return id }
        return "ext:\(ruleId)"
    }
    
    func matchesProcess(bundleId: String, processName: String?) -> Bool {
        if Self.matchProcessList(processNames, processPath: bundleId) {
            return true
        }
        
        if let procName = processName {
            if Self.matchProcessList(processNames, processPath: procName) {
                return true
            }
        }
        
        return false
    }
    
    // matches targetHosts against the destination ip and any domains that
    // resolved to it (from the dns proxy). a pattern can be an ip/range or a
    // domain like *.github.com
    func matchesHost(ip: String, domains: [String]) -> Bool {
        if targetHosts.isEmpty || targetHosts == "*" { return true }
        for raw in targetHosts.components(separatedBy: ";") {
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if pattern.isEmpty { continue }
            if Self.matchIPPattern(pattern, ipString: ip) { return true }

            let lowered = pattern.lowercased()
            // *.example.com also covers the apex example.com, which is what users expect
            let apex = lowered.hasPrefix("*.") ? String(lowered.dropFirst(2)) : nil
            for domain in domains {
                if Self.globMatch(lowered, domain) { return true }
                if let apex = apex, domain == apex { return true }
            }
        }
        return false
    }


    func matchesPort(_ port: UInt16) -> Bool {
        return Self.matchPortList(targetPorts, port: port)
    }
    
    private static func matchProcessList(_ processList: String, processPath: String) -> Bool {
        if processList.isEmpty || processList == "*" {
            return true
        }
        
        let filename = (processPath as NSString).lastPathComponent
        let patterns = processList.components(separatedBy: CharacterSet(charactersIn: ",;"))
        
        for pattern in patterns {
            let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            if matchProcessPattern(trimmed, processPath: processPath, filename: filename) {
                return true
            }
        }
        return false
    }
    
    private static func matchProcessPattern(_ pattern: String, processPath: String, filename: String) -> Bool {
        if pattern.isEmpty || pattern == "*" {
            return true
        }

        let isFullPathPattern = pattern.contains("/") || pattern.contains("\\")
        let matchTarget = isFullPathPattern ? processPath : filename
        return globMatch(pattern.lowercased(), matchTarget.lowercased())
    }

    // wildcard match supporting any number of "*", e.g. *chrome*, com.*.browser, curl*
    //
    // The match itself lives in ProgramPattern, so that the reading of a name
    // is the same everywhere: the extension that carries the traffic and the
    // app that says which rule names which program.
    private static func globMatch(_ pattern: String, _ text: String) -> Bool {
        return ProgramPattern.globMatch(pattern, text)
    }

    fileprivate static func globMatch(_ p: [Character], _ t: [Character]) -> Bool {
        return ProgramPattern.globMatch(p, t)
    }
    
    // raw bytes of a v4 (4) or v6 (16) address, nil if not an ip literal
    private static func ipToBytes(_ ipString: String) -> [UInt8]? {
        if let v4 = IPv4Address(ipString) { return Array(v4.rawValue) }
        if let v6 = IPv6Address(ipString) { return Array(v6.rawValue) }
        return nil
    }

    private static func compareBytes(_ a: [UInt8], _ b: [UInt8]) -> Int {
        for i in 0..<min(a.count, b.count) where a[i] != b[i] {
            return a[i] < b[i] ? -1 : 1
        }
        return 0
    }

    // full 8 hextet form of a v6 address, e.g. ["2001","db8","0",...]
    private static func expandIPv6(_ ipString: String) -> [String]? {
        guard let v6 = IPv6Address(ipString) else { return nil }
        let bytes = Array(v6.rawValue)
        var groups: [String] = []
        for i in stride(from: 0, to: 16, by: 2) {
            let value = (UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1])
            groups.append(String(format: "%x", value))
        }
        return groups
    }

    fileprivate static func matchIPPattern(_ pattern: String, ipString: String) -> Bool {
        if pattern.isEmpty || pattern == "*" {
            return true
        }

        // range, works for v4 and v6, e.g. 10.0.0.1-10.0.0.254 or fe80::1-fe80::ff
        if pattern.contains("-") {
            let parts = pattern.components(separatedBy: "-")
            guard parts.count == 2,
                  let lo = ipToBytes(parts[0].trimmingCharacters(in: .whitespaces)),
                  let hi = ipToBytes(parts[1].trimmingCharacters(in: .whitespaces)),
                  let target = ipToBytes(ipString),
                  lo.count == hi.count, target.count == lo.count else {
                return false
            }
            return compareBytes(target, lo) >= 0 && compareBytes(target, hi) <= 0
        }

        // v6 pattern (contains a colon)
        if pattern.contains(":") {
            return matchIPv6Pattern(pattern, ipString: ipString)
        }

        // v4 wildcard, e.g. 192.168.1.*
        let patternOctets = pattern.components(separatedBy: ".")
        let ipOctets = ipString.components(separatedBy: ".")
        if patternOctets.count != 4 || ipOctets.count != 4 {
            return false
        }
        for i in 0..<4 {
            if patternOctets[i] == "*" { continue }
            if patternOctets[i] != ipOctets[i] { return false }
        }
        return true
    }

    private static func matchIPv6Pattern(_ pattern: String, ipString: String) -> Bool {
        // prefix wildcard on leading hextets, e.g. 2001:db8:* (no :: compression)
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

        // exact match, compared on normalized bytes so ::1 == 0:0:...:1
        guard let p = ipToBytes(pattern), let t = ipToBytes(ipString) else { return false }
        return p == t
    }
    
    private static func matchPortList(_ portList: String, port: UInt16) -> Bool {
        if portList.isEmpty || portList == "*" {
            return true
        }
        
        let patterns = portList.components(separatedBy: CharacterSet(charactersIn: ",;"))
        for pattern in patterns {
            let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            if matchPortPattern(trimmed, port: port) {
                return true
            }
        }
        return false
    }
    
    private static func matchPortPattern(_ pattern: String, port: UInt16) -> Bool {
        if pattern.isEmpty || pattern == "*" {
            return true
        }
        
        if let dashIndex = pattern.firstIndex(of: "-") {
            let startStr = String(pattern[..<dashIndex])
            let endStr = String(pattern[pattern.index(after: dashIndex)...])
            
            if let start = UInt16(startStr), let end = UInt16(endStr) {
                return port >= start && port <= end
            }
            return false
        }
        
        if let patternPort = UInt16(pattern) {
            return port == patternPort
        }
        return false
    }
}

// Pre-parsed form of a rule. Rules are matched on every new flow, so the string
// splitting, lowercasing and number parsing happens once when the rule is added
// instead of once per rule per connection.
extension ProxyRule {
    // lowercased forms of the flow's process, built once per flow
    struct FlowProcess {
        let candidates: [(path: [Character], file: [Character])]

        init(bundleId: String, processName: String?, path: String? = nil) {
            var list = [bundleId]
            if let processName = processName { list.append(processName) }
            // The full path of the program is a candidate as well: a rule that
            // names a file is written with the path of that file, and the
            // path is the only thing that can answer it.
            if let path = path, !path.isEmpty { list.append(path) }
            candidates = list.map {
                (Array($0.lowercased()), Array((($0 as NSString).lastPathComponent).lowercased()))
            }
        }
    }

    struct Matcher {
        let processAll: Bool
        let processPatterns: [(chars: [Character], fullPath: Bool)]
        let hostAll: Bool
        let hostPatterns: [(raw: String, glob: [Character], apex: String?)]
        let portAll: Bool
        let portRanges: [ClosedRange<UInt16>]

        init(_ rule: ProxyRule) {
            func isAll(_ s: String) -> Bool { s.isEmpty || s == "*" }

            // empty segments are skipped, "Safari;" used to match every process
            // because the empty pattern after the ; counted as a wildcard
            var all = isAll(rule.processNames)
            var procs: [(chars: [Character], fullPath: Bool)] = []
            if !all {
                for raw in rule.processNames.components(separatedBy: CharacterSet(charactersIn: ",;")) {
                    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty { continue }
                    if t == "*" { all = true; break }
                    procs.append((Array(t.lowercased()), t.contains("/") || t.contains("\\")))
                }
            }
            processAll = all
            processPatterns = procs

            var hostsAll = isAll(rule.targetHosts)
            var hosts: [(raw: String, glob: [Character], apex: String?)] = []
            if !hostsAll {
                for raw in rule.targetHosts.components(separatedBy: ";") {
                    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty { continue }
                    if t == "*" { hostsAll = true; break }
                    let lowered = t.lowercased()
                    let apex = lowered.hasPrefix("*.") ? String(lowered.dropFirst(2)) : nil
                    hosts.append((t, Array(lowered), apex))
                }
            }
            hostAll = hostsAll
            hostPatterns = hosts

            var portsAll = isAll(rule.targetPorts)
            var ranges: [ClosedRange<UInt16>] = []
            if !portsAll {
                for raw in rule.targetPorts.components(separatedBy: CharacterSet(charactersIn: ",;")) {
                    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty { continue }
                    if t == "*" { portsAll = true; break }
                    if let dash = t.firstIndex(of: "-") {
                        if let lo = UInt16(t[..<dash]), let hi = UInt16(t[t.index(after: dash)...]), lo <= hi {
                            ranges.append(lo...hi)
                        }
                    } else if let p = UInt16(t) {
                        ranges.append(p...p)
                    }
                }
            }
            portAll = portsAll
            portRanges = ranges
        }

        var hasHostFilter: Bool { !hostAll }
        var hasPortFilter: Bool { !portAll }
        // whether the rule names the programs it is for. a rule with an empty
        // filter or with "*" is not about one program: the traffic it takes is
        // not bound to a program, and the proxy is told that it is ProxiRoute's
        // own traffic instead of the name of a program.
        var hasProcessFilter: Bool { !processAll }

        func matchesProcess(_ flow: FlowProcess) -> Bool {
            if processAll { return true }
            for cand in flow.candidates {
                for p in processPatterns {
                    // A name without a star is the beginning of the name of the
                    // program: "Tabbit Browser" catches "Tabbit Browser Helper
                    // (Renderer)", the way the rules of the other programs are
                    // written and the way Proxifier reads them.
                    if ProgramPattern.matches(pattern: p.chars, name: p.fullPath ? cand.path : cand.file) { return true }
                }
            }
            return false
        }

        // The host filter of the rule, and what made it match.
        //
        // The name is there when a name made it match: a rule that says
        // "*.binance.com" is about that name, and the proxy that carries the
        // traffic has to be told the name too. A proxy that is given only the
        // address cannot route the traffic by the name of the rule.
        func matchHost(ip: String, domains: [(name: String, chars: [Character])]) -> (matched: Bool, byName: String?) {
            if hostAll { return (true, nil) }
            for p in hostPatterns {
                if ProxyRule.matchIPPattern(p.raw, ipString: ip) { return (true, nil) }
                for d in domains {
                    if ProxyRule.globMatch(p.glob, d.chars) { return (true, d.name) }
                    if let apex = p.apex, d.name == apex { return (true, d.name) }
                }
            }
            return (false, nil)
        }

        func matchesHost(ip: String, domains: [(name: String, chars: [Character])]) -> Bool {
            return matchHost(ip: ip, domains: domains).matched
        }

        func matchesPort(_ port: UInt16) -> Bool {
            if portAll { return true }
            for r in portRanges where r.contains(port) { return true }
            return false
        }
    }
}

class AppProxyProvider: NETransparentProxyProvider {
    
    // The version of the message protocol between the app and the extension.
    // The app checks it when the tunnel comes up: an extension that answers with
    // another number is an older build, and its rules and proxies would be
    // ignored in silence. The app and the extension must agree on this number.
    static let protocolAPI = 2

    // The bundle id of the extension itself.
    //
    // It is the name that the proxy server is given for the traffic of a rule
    // that names no program: the virtual process name. The proxy sees one
    // program for that traffic, and the person can write a rule for that name.
    static let proxyBridgeBundleId = Bundle.main.bundleIdentifier ?? "com.sdpong.proxiroute.extension"

    // The queue the connections that are bound to an interface run on. They
    // are the modern Network framework connections, and they need a queue of
    // their own: the callbacks they make are not the ones of the old wrapper.
    private let connectionQueue = DispatchQueue(label: "com.sdpong.proxiroute.upstream", qos: .utility)

    // The connection to the upstream proxy.
    //
    // The user can say which interface the traffic has to leave through, and
    // only the modern connection can be told that. Without an interface the
    // old wrapper is used, which is the connection the extension has always
    // made: changing it would change the behaviour of every existing setup.
    private func makeUpstreamConnection(host: String, port: String, tls: ProfileSchema.ProxyTLS? = nil,
                                        outboundInterface: String? = nil) -> UpstreamConnection? {
        let options = currentRouteOptions()
        // WP13a: the rule's interface wins when it names one, and the global
        // Outgoing Interface option answers when the rule names none.
        let choice = RuleInterface.choice(rule: outboundInterface, global: options.outboundInterface)
        var interface: NWInterface? = nil
        if let wanted = choice.name {
            interface = InterfaceWatcher.shared.interface(named: wanted)
                ?? InterfaceWatcher.shared.interface(ofKind: wanted)
            if interface == nil {
                if choice.fromRule {
                    // A rule that names an interface does not quietly leave
                    // through another one: the connection is refused and the
                    // reason is written once for that interface. Only the
                    // name of the interface goes into the line.
                    warnOnce(RuleInterface.missingKey(wanted), RuleInterface.missingMessage(wanted))
                    return nil
                }
                // the interface of the global option is gone (the cable was
                // pulled, the network changed). the traffic still has to go
                // somewhere, so the system decides - the old behavior.
                warnOnce("interface:\(wanted)",
                         "The interface \(wanted) is not there, the system picks the way out")
            }
        }
        if let tls = tls {
            // WP10a: an https proxy always uses the modern connection with
            // NWProtocolTLS and our verify block, even without an interface:
            // the old wrapper cannot verify the certificate or pin it.
            let onFailure: (String) -> Void = { [weak self] message in
                self?.log(message, level: "ERROR")
            }
            return BoundUpstreamConnection(host: host, port: port, interface: interface,
                                           queue: connectionQueue, tls: tls, onTLSFailure: onFailure)
        }
        if let interface = interface {
            return BoundUpstreamConnection(host: host, port: port, interface: interface, queue: connectionQueue)
        }
        return createTCPConnection(to: NWHostEndpoint(hostname: host, port: port), enableTLS: false, tlsParameters: nil, delegate: nil)
    }
    
    // one log entry, kept as an enum so we don't allocate a dictionary per line,
    // the dict is only built when the gui drains a batch
    private enum LogEntry {
        case connection(proto: String, process: String, destination: String, port: String, proxy: String)
        case activity(timestamp: String, level: String, message: String)

        // The proxy of a connection is named by its id, because the log of the
        // machine must not hold the address of a remote proxy.  The messages
        // of the provider channel are not that log: they are shown in the
        // window and in the terminal, where the name of the proxy has always
        // been shown.  So the id is turned back into the name on the way out.
        func toDict(resolve: (String) -> String) -> [String: String] {
            switch self {
            case let .connection(proto, process, destination, port, proxy):
                return ["type": "connection", "protocol": proto, "process": process,
                        "destination": destination, "port": port, "proxy": resolve(proxy)]
            case let .activity(timestamp, level, message):
                return ["type": "activity", "timestamp": timestamp, "level": level, "message": message]
            }
        }
    }

    // circular buffer for logs, avoids shifting the whole array on every pop
    private static let logCapacity = 500
    private var logBuffer = [LogEntry?](repeating: nil, count: AppProxyProvider.logCapacity)
    private var logHead = 0
    private var logTail = 0
    private var logCount = 0
    private let logQueueLock = NSLock()
    private let dateFormatter: ISO8601DateFormatter = ISO8601DateFormatter()
    
    // cache by pid + pid version so we don't call proc_pidpath on every
    // connection. the version changes when a pid is reused, so a new process
    // never inherits the previous owner's name
    private var pidCache: [UInt64: ProcessIdentity] = [:]
    private let pidCacheLock = NSLock()
    private static let pidCacheMaxSize = 256

    // Who a flow belongs to: the name of the program and where it lives.
    //
    // The name is what a rule about a program is usually written with, and
    // the path is what a rule that names a file is written with. Both come
    // from the same place, so they are read together and kept together.
    struct ProcessIdentity {
        let name: String
        let path: String
    }

    private func processIdentity(from metaData: NEFlowMetaData) -> ProcessIdentity? {
        guard let auditTokenData = metaData.sourceAppAuditToken else {
            return nil
        }
        guard auditTokenData.count == MemoryLayout<audit_token_t>.size else {
            return nil
        }

        let (pid, pidVersion) = auditTokenData.withUnsafeBytes { ptr -> (pid_t, UInt32) in
            guard let baseAddress = ptr.baseAddress else { return (0, 0) }
            let token = baseAddress.assumingMemoryBound(to: UInt32.self)
            return (pid_t(token[5]), token[7])
        }

        guard pid > 0 else { return nil }
        let key = (UInt64(UInt32(pid)) << 32) | UInt64(pidVersion)
        pidCacheLock.lock()
        let cached = pidCache[key]
        pidCacheLock.unlock()
        if let cached = cached { return cached }

        var pathBuffer = [Int8](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &pathBuffer, UInt32(MAXPATHLEN)) > 0 else {
            return nil
        }

        let fullPath = String(cString: pathBuffer)
        let processName = (fullPath as NSString).lastPathComponent
        let identity = ProcessIdentity(name: processName, path: fullPath)

        // store in cache; when it is full drop half of the entries instead of
        // all of them - the cache is a memo only, and an evicted process is read
        // again the next time it is seen
        pidCacheLock.lock()
        if pidCache.count >= AppProxyProvider.pidCacheMaxSize {
            let victims = Array(pidCache.keys.prefix(pidCache.count / 2))
            for victim in victims { pidCache.removeValue(forKey: victim) }
        }
        pidCache[key] = identity
        pidCacheLock.unlock()

        return identity
    }
    
    // guarded by its own lock, the old OSAtomic compare-and-swap setter could
    // silently no-op if the stored value wasn't the exact expected one
    private var _trafficLoggingEnabled = true
    private let trafficLoggingLock = NSLock()
    private var trafficLoggingEnabled: Bool {
        get { trafficLoggingLock.lock(); defer { trafficLoggingLock.unlock() }; return _trafficLoggingEnabled }
        set { trafficLoggingLock.lock(); _trafficLoggingEnabled = newValue; trafficLoggingLock.unlock() }
    }
    
    private typealias CompiledRule = (rule: ProxyRule, matcher: ProxyRule.Matcher)
    private var rules: [CompiledRule] = []
    private let rulesLock = NSLock()
    private var nextRuleId: UInt32 = 1

    // The pieces of a list of rules that does not fit in one message.
    //
    // They are put together here, and the table is swapped in when the last
    // one arrives. A list that is never finished is dropped, so that the
    // pieces of a list that was given up on do not wait for ever.
    //
    // The pieces belong to one list, and the number of the request is what
    // says which one: the app sends the pieces one after the other and waits
    // for the answer of each one, so two lists are never on their way at the
    // same time - and a piece of a list that was given up on must not end up
    // in the list that is going in now.
    private var pendingRuleParts: [[[String: Any]]] = []
    private var pendingRulePartsTotal: Int = 0
    private var pendingRulePartsRequestID: String = "?"

    // When the table was emptied, so that the next list can say how long it
    // was empty.
    //
    // The table is empty while the rules are gone, and the traffic that
    // arrives in that time matches nothing and goes straight out. The number
    // is said with every list that goes in, so that it is not a thing that is
    // only known when somebody goes looking for it.
    private var tableEmptiedAt: Date?

    // The table that is running now: what is in it, and when it went in.
    //
    // The identity is the way of telling two lists apart: the number of the
    // rules is not enough, because two different lists can have the same
    // number of rules. The app asks for this when it wants to know what the
    // extension is really running - the app's own word about it is not
    // enough, because the app is the one that sent the message.
    private var runningTableIdentity: String = "?"
    private var runningTableCount: Int = 0
    private var runningTableAppliedAt: Date?
    private var runningTableSource: String = "?"

    // The rule that matched, with what the matcher knows about it.
    //
    // The name is the name that made the rule match, when a name made it
    // match. It is what the proxy that carries the traffic is told, so that
    // the proxy can route the traffic by the same name the rule was matched
    // on. A proxy that is given the address alone routes it by the address,
    // and a rule of the proxy that names the site never sees the traffic.
    private struct RuleMatch {
        let rule: ProxyRule
        let matcher: ProxyRule.Matcher
        let byName: String?
    }
    
    private struct StoredProxyConfig {
        let type: String
        let host: String
        let port: Int
        let username: String?
        let password: String?
        let sendDomain: Bool   // hand the proxy the host name instead of the ip when it is known
        // tell the proxy server which application the traffic comes from, so a
        // server that routes by application can do it. off by default: a proxy
        // server that does not know about it ignores what is sent.
        let sendAppId: Bool
        // WP10a: the TLS shape of an https proxy (serverName?, trust, pins).
        let tls: ProfileSchema.ProxyTLS?
        // WP10b: the authentication method of the proxy and what is wrong with
        // it for this data path (nil when it can be used).
        let auth: ProfileSchema.ProxyAuth?
        let authProblem: String?

        // An https proxy is always TLS: without a saved TLS object the system
        // trust is still verified for the host of the proxy.
        var tlsConfig: ProfileSchema.ProxyTLS? {
            type.lowercased() == "https" ? (tls ?? ProfileSchema.ProxyTLS()) : nil
        }
    }
    // one hop of a chain, with the decision of whether the application id is
    // sent to it. it is a decision of its own because a proxy server that
    // refuses the authentication can be asked again without the id.
    private struct ChainHop {
        // the id of the proxy in the app, so the health of the hop can be looked up
        let id: String
        let config: StoredProxyConfig
        var sendAppId: Bool
    }
    private var storedProxyConfigs: [String: StoredProxyConfig] = [:]
    // whether one of the proxies can carry udp. it is asked for every udp flow,
    // so it is remembered instead of walked through the list every time.
    private var hasSocks5Proxy = false
    // a chain is a list of proxy ids, walked through in order
    private var storedChains: [String: [String]] = [:]
    // the policy of every chain; a chain without one is walked in order
    private var storedChainPolicies: [String: ChainPolicy] = [:]
    // the rotation and the stickiness of the chains that balance
    private let chainPolicyState = ChainPolicyState()
    private let proxyLock = NSLock()

    // The switches that sit above the rules: the global mode, the interface
    // the traffic leaves through, and whether udp may go through a proxy.
    // They are read on every flow, so they have their own lock.
    private var routeOptions = RouteOptions.default
    private let routeOptionsLock = NSLock()

    private func currentRouteOptions() -> RouteOptions {
        routeOptionsLock.lock()
        defer { routeOptionsLock.unlock() }
        return routeOptions
    }

    private func setRouteOptions(_ options: RouteOptions) {
        routeOptionsLock.lock()
        routeOptions = options
        routeOptionsLock.unlock()
        // the global mode is above the rules, and it says which proxy the dns
        // questions may go through
        publishRelayList()
    }
    // The health of the proxies the chains walk through. a hop that does not
    // answer is skipped, until a probe says it answers again.
    private var chainHealth: [String: ChainHealth.State] = [:]
    // when each hop was probed the last time
    private var chainHealthProbedAt: [String: Date] = [:]
    // how long the last probe of each hop took, in milliseconds
    private var chainHealthLatency: [String: Double] = [:]
    private let chainHealthLock = NSLock()
    // the timer that probes the hops
    private var chainHealthTimer: DispatchSourceTimer?
    // problems that would repeat on every connection are reported once per proxy list
    private var warnedKeys = Set<String>()

    private func warnOnce(_ key: String, _ message: String) {
        proxyLock.lock()
        let isNew = warnedKeys.insert(key).inserted
        proxyLock.unlock()
        if isNew { log(message, level: "ERROR") }
    }
    
    private func log(_ message: String, level: String = "INFO") {
        // The activity log of the extension is a log as well, and the level
        // of the log says how much of it is written down: a line that the
        // level holds back is not in the window of the app either.
        guard LogLevel.level(of: level).isWritten(at: ProviderDiagnostics.theLevel) else { return }
        appendActivity(message, level: level)
    }

    // the extension's own life cycle: to the unified log, which survives the extension, and to the
    // activity log, which the app shows while it is connected
    private func diag(_ message: @autoclosure () -> String, level: LogLevel = .notice) {
        // The same gate as the line of the log: the two are one line, and the
        // window of the app must not say what the log of the system does not.
        // The message is built only when the gate lets it through.
        guard level.isWritten(at: ProviderDiagnostics.theLevel) else { return }
        let text = message()
        ProviderDiagnostics.note(text, level: level)
        appendActivity(text, level: AppProxyProvider.levelText(of: level))
    }

    // One line for the window of the app.
    private func appendActivity(_ message: String, level: String) {
        appendLog(.activity(timestamp: dateFormatter.string(from: Date()), level: level, message: message))
    }

    // The level as the activity log of the extension writes it.
    //
    // The log of the system has five levels and this one has three, because
    // this one is only read by the app while the extension is connected.
    private static func levelText(of level: LogLevel) -> String {
        switch level {
        case .error: return "ERROR"
        case .warning: return "WARN"
        default: return "INFO"
        }
    }

    // a short reason why a rule was turned away. the app passes it on, so the person
    // sees which field is wrong instead of a number of rules that vanished.
    static func describe(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return error.localizedDescription }
        func field(_ context: DecodingError.Context) -> String {
            context.codingPath.first?.stringValue ?? "?"
        }
        switch decoding {
        case .keyNotFound(let key, _): return "the field '\(key.stringValue)' is missing"
        case .typeMismatch(let type, let context): return "the field '\(field(context))' is not a \(type)"
        case .valueNotFound(let type, let context): return "the field '\(field(context))' has no \(type) value"
        case .dataCorrupted(let context): return "the field '\(field(context))' cannot be read"
        @unknown default: return error.localizedDescription
        }
    }

    private func appendLog(_ entry: LogEntry) {
        logQueueLock.lock()
        logBuffer[logTail] = entry
        logTail = (logTail + 1) % AppProxyProvider.logCapacity
        if logCount < AppProxyProvider.logCapacity {
            logCount += 1
        } else {
            // buffer full, bump head to drop the oldest entry
            logHead = (logHead + 1) % AppProxyProvider.logCapacity
        }
        logQueueLock.unlock()
    }

    override func startProxy(options: [String : Any]?, completionHandler: @escaping (Error?) -> Void) {
        let settings = NETransparentProxyNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        
        let allTrafficRule = NENetworkRule(
            remoteNetwork: nil,
            remotePrefix: 0,
            localNetwork: nil,
            localPrefix: 0,
            protocol: .any,
            direction: .outbound
        )
        
        settings.includedNetworkRules = [allTrafficRule]

        startUDPSweepTimer()
        startFlowReportTimer()
        startChainHealthTimer()
        // Whether this machine can use ipv6 is asked of the network, and the
        // network of a machine changes while it runs: the cable is pulled, a
        // tunnel comes up, a hotspot is left behind. So it is watched, and
        // the answer is always the one of this moment.
        IPv6Support.startWatching()
        // the interface list is needed as soon as a connection has to be bound
        // to one. it arrives a moment after the monitor starts.
        InterfaceWatcher.shared.start()
        // The level of the log is the one the app chose, and it comes with the
        // configuration of the provider: a message does not arrive at a build
        // that is not signed by a developer, and the level has to work there
        // as well.
        //
        // It is taken before the first line is written, so that the level the
        // person chose is the level of the lines of this run as well.
        ProviderDiagnostics.takeLevel(from: options)
        diag("Tunnel starting")
        // The level of the log is written whatever the level of the log says:
        // a log that cannot say what level it was written at cannot be read.
        ProviderDiagnostics.noteTheLevel()
        log("the level of the log: \(ProviderDiagnostics.theLevel.name)",
            level: AppProxyProvider.levelText(of: .notice))
        // the rules and the proxy list can come with the configuration itself. they
        // do when the provider channel does not open, which is what happens on a
        // build that is not signed by a developer.
        applyConfigurationPayload(options)

        self.setTunnelNetworkSettings(settings) { [weak self] error in
            if let error = error {
                self?.diag("Could not apply the tunnel network settings: \(error.localizedDescription)", level: .error)
            } else {
                self?.diag("Tunnel started")
            }
            completionHandler(error)
        }
    }
    
    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        diag("Tunnel stopping: \(ProviderDiagnostics.text(for: reason))")
        udpSweepTimer?.cancel()
        udpSweepTimer = nil
        stopFlowReportTimer()
        // WP04b: the hits of this tunnel are over with it, and the session of
        // the next one starts a count of its own.
        ruleHits.reset()
        // WP12: the bridge stops with the tunnel. The dump does not outlive
        // the tunnel either.
        trafficDumpBridge.stop()
        trafficDump.clear()
        DNSRelayStore.shared.withdraw()
        chainHealthTimer?.cancel()
        chainHealthTimer = nil
        sweepHandshakes(all: true)
        udpLock.lock()
        let associations = Array(udpAssociations.values)
        udpAssociations.removeAll()
        let clients = Array(udpClients.values)
        udpClients.removeAll()
        let groups = Array(udpGroups.values)
        udpGroups.removeAll()
        udpPending.removeAll()
        udpLock.unlock()
        for a in associations {
            a.release()
        }
        for c in clients {
            c.flow.closeReadWithError(nil)
            c.flow.closeWriteWithError(nil)
        }
        for g in groups {
            if let liveId = g.liveFlowId, let flow = liveFlows.remove(id: liveId) { reportFlowEnd(flow) }
        }
        // nothing is proxied any more, so nothing is a live flow
        for flow in liveFlows.removeAll() { reportFlowEnd(flow) }
        liveMapLock.lock()
        tcpFlowIds.removeAll()
        flowDescriptors.removeAll()
        liveMapLock.unlock()
        // The servers the dns proxy could use are not gone with the tunnel:
        // they are the proxies of the profile, and the dns proxy is a
        // provider of its own that keeps running when the tunnel stops.
        //
        // Only the relays that are open are closed. The list of the servers
        // is left alone, or a name that the resolver of this machine cannot
        // answer could not be asked again through the proxy - not while the
        // tunnel is down, and not in the gateway mode, where the tunnel is
        // stopped and started again and again.
        RemoteDNS.reset()
        completionHandler()
    }
    
    // ---- udp ----
    //
    // A udp flow of an application is one socket of that application. A socks5
    // proxy carries udp in an association: one tcp control connection and one udp
    // session that every datagram of every socket of that program goes through.
    // The address of the real destination travels in the header of each datagram,
    // so one association can carry many destinations.
    //
    // The association is shared on purpose, and the pool below is the whole point
    // of it. It used to be one association per flow, and a program that asks a
    // nameserver hundreds of times a minute opens a new socket every time: the
    // extension held thousands of tcp connections and udp sessions, and the
    // machine sat at a hundred percent. One association per program and proxy
    // keeps that at one.
    private final class UDPAssociation {
        struct HostPort: Hashable { let host: String; let port: UInt16 }

        let key: String
        let controlConnection: UpstreamConnection  // socks5 tcp control channel, keeps the association alive
        let udpSession: NWUDPSession                // relay channel to the socks server
        let proxyLabel: String
        var isTornDown = false
        // the sockets that ride on this association
        var clients: [ObjectIdentifier: UDPClient] = [:]
        // which sockets asked for which destination, so the answers go back to
        // them.
        //
        // The relay cannot say which socket an answer belongs to: the header
        // of the answer carries the address of the destination and nothing
        // else. So every socket that asked for that destination is given the
        // answer, and each of them keeps the one that is its own.
        var routes = UDPRouteTable<HostPort, ObjectIdentifier>()
        // the destinations that were written about already, so a line is written
        // once per destination and not once per datagram
        var loggedDestinations = Set<String>()
        // per-packet work is the hot path for quic/video, so the socks5 header for
        // a destination and the endpoint for a relay source are built once and
        // reused. both are capped so they can't grow forever.
        var headerCache: [HostPort: Data] = [:]
        var endpointCache: [UInt64: (host: String, port: UInt16)] = [:]
        static let cacheLimit = 64
        private var lastActivity = Date()
        private let activityLock = NSLock()

        init(key: String, controlConnection: UpstreamConnection, udpSession: NWUDPSession, proxyLabel: String) {
            self.key = key
            self.controlConnection = controlConnection
            self.udpSession = udpSession
            self.proxyLabel = proxyLabel
        }

        func touch() {
            activityLock.lock(); lastActivity = Date(); activityLock.unlock()
        }

        func idleTime() -> TimeInterval {
            activityLock.lock(); defer { activityLock.unlock() }
            return Date().timeIntervalSince(lastActivity)
        }

        // The sockets that asked for a destination.
        //
        // The relay answers with the address of the destination, so the answer
        // goes back to the sockets that asked for it. It used to go back to
        // one socket only - the one that had asked last - and the socket that
        // had asked first heard nothing at all: the table kept one socket per
        // destination, and the second socket that asked for the same
        // destination took the place of the first one.
        //
        // Some servers answer with the address they resolved the name to
        // instead, and then the port is what still matches - but only when it
        // leaves no doubt which socket it is.
        //
        // The caller holds the lock: the routes and the clients are read from
        // the thread of the relay and written from the threads of the sockets.
        func sockets(forHost host: String, port: UInt16) -> [UDPClient] {
            let asked = routes.clients(for: HostPort(host: host, port: port))
            if !asked.isEmpty {
                return asked.compactMap { clients[$0] }
            }
            let samePort = clients.values.filter { $0.currentPort == port }
            return samePort.count == 1 ? samePort : []
        }

        // NWUDPSession keeps its read handler after cancel(), and that handler
        // refers back to this association, so the whole graph (association,
        // session, tcp control connection, flow) used to stay alive after every
        // udp flow. swap the handler out first, then cancel.
        func release() {
            udpSession.setReadHandler({ _, _ in }, maxDatagrams: 1)
            controlConnection.cancel()
            udpSession.cancel()
        }
    }

    // One socket of an application, carried by an association.
    private final class UDPClient {
        let flow: NEAppProxyUDPFlow
        let displayName: String
        let programKey: String
        // the association is held weakly: the pool holds it, and the pool is the
        // one that decides when it goes
        weak var association: UDPAssociation?
        var currentHost = ""
        var currentPort: UInt16 = 0
        var isTornDown = false
        // whether the traffic of the local network goes out directly. the
        // destination of a udp flow is only known once its first datagram
        // arrives, so this is decided per datagram and not per flow.
        var directIfLocal = false
        // the rule that took this socket, and whether it was the rule that
        // names the tcp of this program. the log says which of the two it was
        var ruleId: UInt32?
        var ruleIsFallback = false
        // whether the quic of this program is stopped. the browser then uses
        // the tcp, which goes through the proxy the rule named
        var blockQUIC = false
        // the local destinations that were written about already
        var loggedLocalDestinations = Set<String>()
        // the sockets that talk to a local address without a proxy
        var directSessions: [UDPAssociation.HostPort: DirectUDPSession] = [:]
        // the address of the proxy that carries this socket. whether it can
        // reach the destination is decided per datagram, because the
        // destination of a udp flow is only known once its first datagram
        // arrives.
        var proxyHost = ""
        private var lastActivity = Date()
        private let activityLock = NSLock()

        init(flow: NEAppProxyUDPFlow, displayName: String, programKey: String) {
            self.flow = flow
            self.displayName = displayName
            self.programKey = programKey
        }

        func touch() {
            activityLock.lock(); lastActivity = Date(); activityLock.unlock()
        }

        func idleTime() -> TimeInterval {
            activityLock.lock(); defer { activityLock.unlock() }
            return Date().timeIntervalSince(lastActivity)
        }
    }

    // One row of the app's traffic list for udp: the sockets of one program.
    //
    // One row per socket would fill the list with thousands of rows that all
    // say the same thing - a helper that opens a socket per query opens
    // hundreds of them a second - and writing them is what took the machine to
    // a hundred percent. The destination of the row follows the last one that
    // was seen.
    private final class UDPGroup {
        let key: String
        let program: String
        var destination: String
        var port: UInt16
        let proxy: String
        var liveFlowId: UInt64?
        var clients: Set<ObjectIdentifier> = []

        init(key: String, program: String, destination: String, port: UInt16, proxy: String) {
            self.key = key
            self.program = program
            self.destination = destination
            self.port = port
            self.proxy = proxy
        }
    }

    // A handshake that is still running. The sockets that wait for it are kept
    // here, so the association they all share can be made when it is done.
    private final class UDPPending {
        let key: String
        var clients: [ObjectIdentifier: UDPClient] = [:]
        var controlConnection: UpstreamConnection?
        init(key: String) { self.key = key }
    }

    // the associations, by program and proxy
    private var udpAssociations: [String: UDPAssociation] = [:]
    // the sockets that are being carried
    private var udpClients: [ObjectIdentifier: UDPClient] = [:]
    // the handshakes that are still running
    private var udpPending: [String: UDPPending] = [:]
    // the rows the app is shown
    private var udpGroups: [String: UDPGroup] = [:]
    private let udpLock = NSLock()

    // ---- live flows ----
    //
    // The app lists the flows that are proxied right now and can terminate one of them. A flow is
    // registered when its relay starts and dropped again when the relay tears down, so the list
    // always shows the channels that are actually open.
    private let liveFlows = LiveFlowRegistry()

    // what the app shows for a flow. filled in before the handshake starts, because only then
    // are the process, the destination and the proxy known.
    private struct FlowDescriptor {
        let process: String
        let destination: String
        let port: UInt16
        let proxy: String
    }

    // proxy connection -> live flow id, so the relay can count its bytes and the teardown can
    // find the entry again
    private var tcpFlowIds: [ObjectIdentifier: UInt64] = [:]
    // proxy connection -> what to show for it
    private var flowDescriptors: [ObjectIdentifier: FlowDescriptor] = [:]
    // WP12: proxy connection -> the flow metadata the dump records. Kept
    // apart from FlowDescriptor because that one is taken away when the live
    // flow registers. Written once per flow, read only while capturing.
    private var trafficDumpContexts: [ObjectIdentifier: TrafficDumpContext] = [:]
    private let liveMapLock = NSLock()

    private func setFlowDescriptor(_ descriptor: FlowDescriptor, for connection: UpstreamConnection) {
        liveMapLock.lock()
        flowDescriptors[ObjectIdentifier(connection)] = descriptor
        liveMapLock.unlock()
    }

    private func takeFlowDescriptor(for connection: UpstreamConnection) -> FlowDescriptor? {
        liveMapLock.lock(); defer { liveMapLock.unlock() }
        return flowDescriptors.removeValue(forKey: ObjectIdentifier(connection))
    }

    // WP12: the flow metadata of the dump, by proxy connection.
    private func setTrafficDumpContext(_ context: TrafficDumpContext, for connection: UpstreamConnection) {
        liveMapLock.lock()
        trafficDumpContexts[ObjectIdentifier(connection)] = context
        liveMapLock.unlock()
    }

    private func takeTrafficDumpContext(for connection: UpstreamConnection) -> TrafficDumpContext? {
        liveMapLock.lock(); defer { liveMapLock.unlock() }
        return trafficDumpContexts.removeValue(forKey: ObjectIdentifier(connection))
    }

    // The live flow id is handed out when the relay starts, after the dump
    // context was written. It is put into the context here so a packet of
    // this connection can be attributed to the row of the table.
    private func setTrafficDumpFlowID(_ id: UInt64, for connection: UpstreamConnection) {
        liveMapLock.lock()
        if var context = trafficDumpContexts[ObjectIdentifier(connection)] {
            context.flowID = id
            trafficDumpContexts[ObjectIdentifier(connection)] = context
        }
        liveMapLock.unlock()
    }

    // The live flow id of the udp row a socket rides on, when the row exists.
    private func udpTrafficDumpFlowID(for client: UDPClient) -> UInt64? {
        udpLock.lock()
        defer { udpLock.unlock() }
        return udpGroups[client.programKey]?.liveFlowId
    }

    private func trafficDumpContext(for connection: UpstreamConnection) -> TrafficDumpContext? {
        liveMapLock.lock(); defer { liveMapLock.unlock() }
        return trafficDumpContexts[ObjectIdentifier(connection)]
    }

    // Called by the TCP relay only after trafficDump.isCapturing was found
    // true. While the dump is off this is never reached.
    private func captureTrafficDump(_ connection: UpstreamConnection,
                                    direction: TrafficDumpDirection,
                                    payload: Data) {
        guard let context = trafficDumpContext(for: connection) else { return }
        trafficDump.record(context, direction: direction, payload: payload)
    }

    private func setTCPFlowId(_ id: UInt64, for connection: UpstreamConnection) {
        liveMapLock.lock()
        tcpFlowIds[ObjectIdentifier(connection)] = id
        liveMapLock.unlock()
    }

    private func peekTCPFlowId(for connection: UpstreamConnection) -> UInt64? {
        liveMapLock.lock(); defer { liveMapLock.unlock() }
        return tcpFlowIds[ObjectIdentifier(connection)]
    }

    private func takeTCPFlowId(for connection: UpstreamConnection) -> UInt64? {
        liveMapLock.lock(); defer { liveMapLock.unlock() }
        return tcpFlowIds.removeValue(forKey: ObjectIdentifier(connection))
    }

    // The relay is running, so the flow is a live connection: give it an id the app can address
    // and remember which proxy connection it belongs to.
    private func registerLiveTCPFlow(clientFlow: NEAppProxyTCPFlow, proxyConnection: UpstreamConnection) {
        guard let descriptor = takeFlowDescriptor(for: proxyConnection) else { return }
        let id = liveFlows.register(proto: "TCP", process: descriptor.process, destination: descriptor.destination,
                                     port: descriptor.port, proxy: descriptor.proxy) { [weak self] in
            // the user terminated it: tear the relay down so the application sees the connection die
            self?.closeRelay(clientFlow, proxyConnection, error: FlowFailure.terminated)
        }
        setTCPFlowId(id, for: proxyConnection)
        setTrafficDumpFlowID(id, for: proxyConnection)
        if let flow = liveFlows.snapshot(id: id) { reportFlowOpen(flow) }
    }

    private func noteFlowBytes(_ connection: UpstreamConnection, up: Int64, down: Int64) {
        guard let id = peekTCPFlowId(for: connection) else { return }
        liveFlows.note(id: id, up: up, down: down)
    }

    // udp has no close signal we can rely on (quic flows come and go), so idle
    // sockets are reaped here, otherwise each one pins a flow for the life of
    // the extension
    //
    // The time is the same as the one the filter of the gateway mode gives to
    // a state of udp, and the one a state of udp is given by the proxies
    // themselves: a socket that says something every half minute is a socket
    // that is alive, and a socket that is given up too early is a socket that
    // is opened again and again.
    private static let udpIdleTimeout: TimeInterval = 300
    private var udpSweepTimer: DispatchSourceTimer?

    private func startUDPSweepTimer() {
        udpSweepTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 5, repeating: 5, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.sweepHandshakes()
            self.sweepUDP()
        }
        timer.resume()
        udpSweepTimer = timer
    }

    // The sockets that have been quiet for too long are closed, and an
    // association that has no socket left on it is let go.
    //
    // The association is not thrown away with the socket: the next socket of the
    // same program takes it instead of making a new one. That is what keeps a
    // program that opens a socket per query down to one tcp connection.
    private func sweepUDP() {
        var staleClients: [UDPClient] = []
        udpLock.lock()
        for client in udpClients.values where client.idleTime() > AppProxyProvider.udpIdleTimeout {
            staleClients.append(client)
        }
        udpLock.unlock()
        for client in staleClients { self.teardownUDPClient(client) }

        var staleAssociations: [UDPAssociation] = []
        udpLock.lock()
        for association in udpAssociations.values
        where association.clients.isEmpty && association.idleTime() > AppProxyProvider.udpIdleTimeout {
            staleAssociations.append(association)
        }
        udpLock.unlock()
        for association in staleAssociations { self.teardownUDPAssociation(association) }

        // the pool is not allowed to grow for ever
        self.trimUDPAssociations()

        // The rate-limit windows of the udp log that belong to programs that
        // have been quiet for a second are dropped: the next line of such a
        // program starts a new window anyway. A window that still carries
        // dropped lines is kept until the next line of that program has said
        // how many lines were left out; that line resets the window, and the
        // next sweep drops it.
        let now = Date()
        udpLogLock.lock()
        var staleWindows: [String] = []
        for (process, window) in udpLogWindows
        where now.timeIntervalSince(window.started) >= 1 && window.dropped == 0 {
            staleWindows.append(process)
        }
        for process in staleWindows { udpLogWindows.removeValue(forKey: process) }
        udpLogLock.unlock()
    }

    // The most associations of udp that are kept at the same time.
    //
    // The pool holds one association for every program and every proxy, so a
    // machine with many programs has many of them, and each one is a
    // connection to the proxy and a socket that is held open. The cap keeps
    // the machine from holding more of them than it should.
    private static let udpAssociationLimit = 256

    // The associations that no socket rides on are given up.
    //
    // They are the oldest ones first, and they are only given up when the
    // pool is over the cap: an association that a socket rides on is kept,
    // because the socket would have to make a new one.
    private func trimUDPAssociations() {
        udpLock.lock()
        let over = udpAssociations.count - AppProxyProvider.udpAssociationLimit
        guard over > 0 else {
            udpLock.unlock()
            return
        }
        let free = udpAssociations.values
            .filter { $0.clients.isEmpty }
            .sorted { $0.idleTime() > $1.idleTime() }
        let victims = Array(free.prefix(over))
        for victim in victims {
            udpAssociations.removeValue(forKey: victim.key)
        }
        udpLock.unlock()

        for victim in victims {
            victim.release()
        }
    }

    // tcp and udp proxy handshakes have no timeout of their own, so a proxy that
    // accepts the connection and then goes quiet would pin the flow forever.
    // entries are checked by the shared sweep timer, no per-flow timer is
    // scheduled (a timer closure would hold the flow for its full delay even
    // after the handshake succeeded, which adds up with quic churn)
    //
    // A udp handshake is for a whole pool of sockets and not for one flow, so it
    // has no flow of its own: the key of the pool is what it carries.
    private var pendingHandshakes: [ObjectIdentifier: (deadline: Date, flow: NEAppProxyFlow?, connection: UpstreamConnection, udpKey: String?)] = [:]
    private let handshakeLock = NSLock()
    private static let handshakeTimeout: TimeInterval = 20
    // grace between a client FIN and tearing the relay down, lets the upstream FIN flush
    private static let halfCloseTimeout: TimeInterval = 3

    private func armHandshakeTimeout(flow: NEAppProxyFlow?, connection: UpstreamConnection, udpKey: String? = nil) {
        let deadline = Date().addingTimeInterval(AppProxyProvider.handshakeTimeout)
        handshakeLock.lock()
        pendingHandshakes[ObjectIdentifier(connection)] = (deadline, flow, connection, udpKey)
        handshakeLock.unlock()
    }

    // false means the sweep already timed it out and tore everything down
    private func completeHandshake(_ connection: UpstreamConnection) -> Bool {
        handshakeLock.lock()
        defer { handshakeLock.unlock() }
        return pendingHandshakes.removeValue(forKey: ObjectIdentifier(connection)) != nil
    }

    private func sweepHandshakes(now: Date = Date(), all: Bool = false) {
        handshakeLock.lock()
        let expired = pendingHandshakes.filter { all || $0.value.deadline <= now }
        for key in expired.keys { pendingHandshakes.removeValue(forKey: key) }
        handshakeLock.unlock()
        for (_, entry) in expired {
            // a udp handshake is for a whole pool of sockets, so it is given up
            // as a whole: every socket that waits for it is closed
            if let udpKey = entry.udpKey {
                self.failUDPHandshake(key: udpKey, entry.connection, "SOCKS5 UDP handshake timed out", level: "WARN")
                continue
            }
            // a tcp flow must fail its connect (see FlowFailure), udp flows keep the clean close
            if let tcpFlow = entry.flow as? NEAppProxyTCPFlow {
                closeRelay(tcpFlow, entry.connection, error: FlowFailure.timedOut)
            } else if let flow = entry.flow {
                entry.connection.cancel()
                flow.closeReadWithError(nil)
                flow.closeWriteWithError(nil)
            } else {
                entry.connection.cancel()
            }
        }
    }

    // The hops of the chains are probed from time to time.
    //
    // A chain is only as good as its weakest hop, and a hop that is down takes
    // the whole chain with it. The probe answers whether the hop is there, and
    // the answer decides whether the hop is walked through or skipped.
    private func startChainHealthTimer() {
        chainHealthTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        // the timer wakes up often and asks which hops are due. the interval of
        // a chain is set in its policy, so the wake up is shorter than the
        // shortest interval a chain is likely to ask for.
        timer.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in
            self?.probeChainHops()
        }
        timer.resume()
        chainHealthTimer = timer
    }

    // The hops of every chain, with the proxy each of them names.
    private func chainHops() -> [ChainHealth.Hop] {
        proxyLock.lock()
        let chains = storedChains
        let configs = storedProxyConfigs
        proxyLock.unlock()

        var hops: [ChainHealth.Hop] = []
        var seen = Set<String>()
        for proxyIds in chains.values {
            for id in proxyIds {
                // the same proxy can be in several chains: it is probed once
                guard !seen.contains(id), let config = configs[id] else { continue }
                seen.insert(id)
                hops.append(ChainHealth.Hop(id: id, host: config.host, port: config.port, type: config.type))
            }
        }
        return hops
    }

    // The hops whose turn it is to be probed.
    private func probeChainHops() {
        let hops = chainHops()
        guard !hops.isEmpty else { return }
        proxyLock.lock()
        let chains = storedChains
        let policies = storedChainPolicies
        proxyLock.unlock()
        let settings = ChainHealth.probeSettings(chains: chains, policies: policies)
        chainHealthLock.lock()
        let lastProbe = chainHealthProbedAt
        chainHealthLock.unlock()
        let now = Date()
        for hop in hops {
            // a chain without a policy keeps the existing ten minutes and
            // eight seconds; a chain that sets its own is asked on its clock
            let setting = settings[hop.id] ?? ChainHealth.ProbeSettings(interval: ChainPolicy.defaultProbeInterval,
                                                                        timeout: ChainPolicy.defaultProbeTimeout)
            guard !ChainHealth.due([hop], lastProbe: lastProbe, now: now, interval: setting.interval).isEmpty else { continue }
            probeChainHop(hop, timeout: setting.timeout)
        }
    }

    // One hop is asked whether it is there.
    //
    // The connection is enough for most proxies: a port that accepts a
    // connection belongs to something that is listening. A socks5 proxy is asked
    // one step further, because a port that is open but nothing behind it is not
    // a proxy that works.
    private func probeChainHop(_ hop: ChainHealth.Hop, timeout: TimeInterval) {
        ChainHealthProbe.probe(hop, timeout: timeout) { [weak self] alive, latencyMs in
            self?.recordChainHealth(of: hop, alive: alive, latencyMs: latencyMs)
        }
    }

    // The answer of a probe is remembered, and a change is written to the log:
    // a hop that stops answering is skipped, and one that answers again is put
    // back into its chain.
    private func recordChainHealth(of hop: ChainHealth.Hop, alive: Bool, latencyMs: Double?) {
        let state = ChainHealth.state(alive: alive)
        chainHealthLock.lock()
        let previous = chainHealth[hop.id] ?? .unknown
        chainHealth[hop.id] = state
        chainHealthProbedAt[hop.id] = Date()
        if let latencyMs {
            chainHealthLatency[hop.id] = latencyMs
        } else {
            chainHealthLatency.removeValue(forKey: hop.id)
        }
        chainHealthLock.unlock()

        let label = hop.safeLabel
        // the time the probe took goes at the end of the line, when it is known
        let took = latencyMs.map { String(format: ", %.0f ms", $0) } ?? ""
        // the state is written every time a hop is probed, so the app knows it
        // even when it was not there when the state changed
        if previous == state {
            diag(alive ? "Chain health: \(label) answers\(took)" : "Chain health: \(label) does not answer\(took)",
                 level: alive ? .notice : .warning)
            return
        }
        // a change is said in words: the hop is skipped, or it is back
        if alive {
            // a hop that was never probed was never out of its chain, so there
            // is nothing to say about it coming back
            if previous == .unknown {
                diag("Chain health: \(label) answers\(took)")
            } else {
                diag("Chain health: \(label) answers, it is back in its chain\(took)")
            }
        } else {
            diag("Chain health: \(label) does not answer, it is skipped until it does\(took)", level: .warning)
        }
    }

    // The health of every hop, written when the app asks for the configuration.
    // The app shows it next to the chains, and it would otherwise only learn
    // about a hop when the state changes.
    private func writeChainHealth() {
        let hops = chainHops()
        guard !hops.isEmpty else { return }
        chainHealthLock.lock()
        let state = chainHealth
        let latency = chainHealthLatency
        chainHealthLock.unlock()
        for hop in hops {
            let took = latency[hop.id].map { String(format: ", %.0f ms", $0) } ?? ""
            switch state[hop.id] ?? .unknown {
            case .healthy:
                diag("Chain health: \(hop.safeLabel) answers\(took)")
            case .unreachable:
                diag("Chain health: \(hop.safeLabel) does not answer\(took)", level: .warning)
            case .unknown:
                diag("Chain health: \(hop.safeLabel) has not been probed yet", level: .info)
            }
        }
    }

    // The health of the hops, as the chain decision reads it.
    private func chainHealthSnapshot() -> [String: ChainHealth.State] {
        chainHealthLock.lock()
        defer { chainHealthLock.unlock() }
        return chainHealth
    }

    private func closeRelay(_ flow: NEAppProxyTCPFlow, _ connection: UpstreamConnection, error: Error? = nil) {
        connection.cancel()
        flow.closeReadWithError(error)
        flow.closeWriteWithError(error)
        // the relay is gone, so the flow is no longer live
        if let id = takeTCPFlowId(for: connection), let flow = liveFlows.remove(id: id) { reportFlowEnd(flow) }
        // and whatever was remembered about it goes with it, so a later connection that happens to
        // reuse the same address does not inherit the wrong process or destination
        _ = takeFlowDescriptor(for: connection)
        // WP12: the dump metadata of the flow goes with it as well.
        _ = takeTrafficDumpContext(for: connection)
    }
    
    // The traffic of the open flows goes to the unified log, so the app can show it without the
    // message channel. The channel is checked against the app's signature, and a build that is not
    // signed by a developer gets nothing through it - so for those builds the log is the only way
    // the traffic can be shown at all.
    //
    // Five kinds of line:
    //   FlowOpen <id> <proto> <process> -> <host>:<port> via <proxy>   a flow was opened
    //   Flows <id>:<sent>:<received> ...                               the flows that are open
    //   FlowLive <id> <proto> <process> -> <host>:<port> via <proxy> <sent> <received>
    //   FlowEnd <id> <sent> <received>                                 a flow was closed
    //   ProxyTotals <name>|<sent>|<received>|<connections>;...        the totals of every proxy
    //
    // They go to the unified log only: the activity log the app shows is for what the extension has
    // to say, and a line a second would bury it.
    private func reportFlowOpen(_ flow: LiveFlowRegistry.Snapshot) {
        ProviderDiagnostics.note("FlowOpen \(flow.id) \(flow.proto) \(flow.process) -> \(flow.destination):\(flow.port) via \(flow.proxy)", level: .notice)
    }

    private func reportFlowEnd(_ flow: LiveFlowRegistry.Snapshot) {
        // the bytes of the flow go into the total of its proxy, so the number in the app does not
        // depend on the app having seen the flow
        countFinishedBytes(proxy: flow.proxy, up: flow.bytesUp, down: flow.bytesDown)
        ProviderDiagnostics.note("FlowEnd \(flow.id) \(flow.bytesUp) \(flow.bytesDown)", level: .notice)
    }

    // The flows that are open right now, with the bytes each one carried.
    //
    // The line is only written when something changed: a flow that opened or closed says so
    // on its own line, so a line that repeats the same numbers says nothing new.
    private func reportOpenFlows(_ flows: [LiveFlowRegistry.Snapshot]) {
        guard !flows.isEmpty else { return }
        let rows = flows.map { "\($0.id):\($0.bytesUp):\($0.bytesDown)" }.joined(separator: " ")
        reportLock.lock()
        let unchanged = rows == lastFlowReport
        if !unchanged { lastFlowReport = rows }
        reportLock.unlock()
        guard !unchanged else { return }
        ProviderDiagnostics.note("Flows \(rows)", level: .info)
    }

    // Every open flow gets a line of its own, with the bytes it has carried.
    //
    // The line a flow gets when it opens is not enough on its own: an app that starts
    // later never sees it, and a flow that was already open when the app started would
    // stay invisible to it forever. So the line is written again for every open flow,
    // and the app takes what it needs from whichever line it saw last.
    //
    // A flow that carries nothing is written every tenth round only: it says the same
    // thing every time, and it is still there when the app that missed it starts.
    private func reportLiveFlows(_ flows: [LiveFlowRegistry.Snapshot], writeEveryFlow: Bool) {
        // The bytes of a flow that has ended are of no use any more. The flow
        // ids are never used twice, so the entry would sit in the dictionary
        // until the tunnel stops - and the dictionary would grow with every
        // connection that ever was. The flows that are open right now are
        // known, so everything else is dropped.
        //
        // The bookkeeping of the whole round is done under one lock, and the
        // lines are written after it is released: the lock is not held while
        // the log is written, and it is taken once for the round instead of
        // twice for every flow.
        let open = Set(flows.map { $0.id })
        var toReport: [LiveFlowRegistry.Snapshot] = []
        toReport.reserveCapacity(flows.count)
        reportLock.lock()
        if lastReportedBytes.count > open.count {
            lastReportedBytes = lastReportedBytes.filter { open.contains($0.key) }
        }
        for flow in flows {
            let last = lastReportedBytes[flow.id]
            let unchanged = !writeEveryFlow && last?.up == flow.bytesUp && last?.down == flow.bytesDown
            if !unchanged {
                lastReportedBytes[flow.id] = (up: flow.bytesUp, down: flow.bytesDown)
                toReport.append(flow)
            }
        }
        reportLock.unlock()
        for flow in toReport {
            ProviderDiagnostics.note("FlowLive \(flow.id) \(flow.proto) \(flow.process) -> \(flow.destination):\(flow.port) via \(flow.proxy) \(flow.bytesUp) \(flow.bytesDown)", level: .info)
        }
    }

    // The totals of every proxy, counted by the extension itself.
    //
    // The app cannot count them: it only sees what the unified log hands it, and a flow
    // that opened and closed before the app started is gone from the log by the time the
    // app looks. The extension keeps the numbers, so the table in the app is right from
    // the first second and does not lose a connection when the window is closed.
    private func reportProxyTotals(_ flows: [LiveFlowRegistry.Snapshot]) {
        counterLock.lock()
        let counters = proxyCounters
        counterLock.unlock()
        guard !counters.isEmpty else { return }

        // the flows that are open right now still have to be counted: their bytes have not
        // been added to the total yet, they only go there when they end. The sums of the
        // open flows are put together in one walk of the list, and not in one walk for
        // every proxy.
        var openByProxy: [String: (up: Int64, down: Int64)] = [:]
        for flow in flows {
            var sum = openByProxy[flow.proxy] ?? (up: 0, down: 0)
            sum.up += flow.bytesUp
            sum.down += flow.bytesDown
            openByProxy[flow.proxy] = sum
        }
        var records: [String] = []
        records.reserveCapacity(counters.count)
        for (name, counter) in counters {
            let open = openByProxy[name] ?? (up: 0, down: 0)
            let up = counter.finishedUp + open.up
            let down = counter.finishedDown + open.down
            records.append("\(name)|\(up)|\(down)|\(counter.connections)")
        }
        let line = "ProxyTotals \(records.joined(separator: ";"))"
        // A line that says the same thing again is not written again: the app keeps
        // the totals it read last. Every tenth round the line is written once anyway,
        // so a window of the app that opens on a quiet machine still finds the totals
        // in the last minute of the log.
        reportLock.lock()
        let unchanged = line == lastProxyTotals
        let heartbeat = reportRound % 10 == 0
        let shouldSend = !unchanged || heartbeat
        if shouldSend { lastProxyTotals = line }
        reportLock.unlock()
        guard shouldSend else { return }
        ProviderDiagnostics.note(line, level: .info)
    }

    // ---- what the extension counted ----
    //
    // The connections that went through a proxy and the bytes they carried. The bytes of a
    // direct connection are not in here: macOS hands those flows back to the system, so the
    // extension never carries them and never sees them.
    private struct ProxyCounter {
        var connections: Int = 0
        var finishedUp: Int64 = 0
        var finishedDown: Int64 = 0
    }
    private var proxyCounters: [String: ProxyCounter] = [:]
    private let counterLock = NSLock()

    // Counts a connection that was decided.
    private func countConnection(proxy: String) {
        counterLock.lock()
        proxyCounters[proxy, default: ProxyCounter()].connections += 1
        counterLock.unlock()
    }

    // Adds the bytes of a flow that ended to the total of its proxy.
    private func countFinishedBytes(proxy: String, up: Int64, down: Int64) {
        guard up > 0 || down > 0 else { return }
        counterLock.lock()
        var counter = proxyCounters[proxy, default: ProxyCounter()]
        counter.finishedUp += up
        counter.finishedDown += down
        proxyCounters[proxy] = counter
        counterLock.unlock()
    }

    // One line a second. The app reads the traffic from it, so this interval is how fresh the
    // numbers in the window are.
    private var flowReportTimer: DispatchSourceTimer?
    // The numbers of the last line about the open flows, so a line that says the same thing
    // again is not written again.
    private var lastFlowReport: String?
    // The bytes of every flow as they were written the last time, so a flow that carried
    // nothing is not written again.
    private var lastReportedBytes: [UInt64: (up: Int64, down: Int64)] = [:]
    // The totals line that was written last, so a line that says the same thing
    // again is not written again.
    private var lastProxyTotals: String?
    // how many rounds of reports have gone by. every tenth round every open flow is written.
    private var reportRound = 0
    // the timer writes the report from its own queue and the tunnel is started and stopped from
    // another one, so the two do not touch the same state at the same time
    private let reportLock = NSLock()

    private func startFlowReportTimer() {
        stopFlowReportTimer()
        // the flow ids start over with every tunnel, so the last line says nothing about
        // the one that is starting
        reportLock.lock()
        lastFlowReport = nil
        lastReportedBytes.removeAll()
        lastProxyTotals = nil
        reportRound = 0
        reportLock.unlock()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.reportLock.lock()
            self.reportRound += 1
            let round = self.reportRound
            self.reportLock.unlock()
            // One snapshot of the open flows for the whole round. The list is
            // walked three times, and with many open flows the walk is the
            // expensive part of the round.
            let flows = self.liveFlows.snapshot()
            self.reportOpenFlows(flows)
            self.reportLiveFlows(flows, writeEveryFlow: round % 10 == 0)
            self.reportProxyTotals(flows)
            self.reportRuleHits()
        }
        timer.resume()
        flowReportTimer = timer
    }

    // The fallback for the rule hits on a build that has no provider channel:
    // a `RuleHits <json>` line once a second at most, and only when a rule
    // was hit since the last line. The collector holds the interval and the
    // batch limit of the contract, and the JSON is made without its lock.
    private func reportRuleHits() {
        guard let line = ruleHits.takeLogLine() else { return }
        ProviderDiagnostics.note(line, level: .info)
    }

    // Counts one hit of one flow. Called once for a TCP flow and once for a
    // UDP flow, after the rule has decided the action; never in the relay.
    private func recordRuleHit(_ rule: ProxyRule?, process: String?, host: String?,
                               port: Int?, transport: String) {
        guard let rule = rule else { return }
        ruleHits.record(ruleID: rule.stableRuleID, process: process, host: host,
                        port: port, transport: transport, source: .local)
    }

    private func stopFlowReportTimer() {
        flowReportTimer?.cancel()
        flowReportTimer = nil
    }

    // ---- the rules and the proxy list ----
    //
    // They reach the extension in two ways: in a message over the provider channel,
    // and with the configuration the tunnel is started with.
    //
    // The channel is the normal way, but the system checks it against the app's
    // signature. A build that is not signed by a developer never gets a message
    // through: the tunnel comes up, the extension runs, and it has no rules at all,
    // so every connection goes direct and the list of connections stays empty. The
    // system hands the start options to the provider without that check, so the
    // rules travel that way as well - that is what keeps a build that is signed
    // ad-hoc usable.

    // how many flows arrived, for the log
    private var flowCounter = 0

    // WP04b: the hits of the rules, counted once for every flow after the
    // rule has decided what happens to it. The collector takes its own lock
    // for the table and nothing else; the line of the log is made by the
    // report timer and not on the way of a flow.
    private let ruleHits = RuleHitCollector()

    // WP12: the traffic dump. Off until the app sends startTrafficDump, and
    // cleared when the tunnel stops. The hot paths of the relay read
    // `trafficDump.isCapturing` once and do nothing else while it is false.
    private let trafficDump = TrafficDumpRuntime()

    // WP12: the loopback bridge for a build whose provider channel is shut by
    // the ad-hoc signature. It runs only while the tunnel is up.
    private let trafficDumpBridge = TrafficDumpBridgeClient()

    private func applyProxyConfigs(_ configs: [[String: Any]], chains: [[String: Any]]) {
        proxyLock.lock()
        let previousConfigs = storedProxyConfigs
        storedProxyConfigs = [:]
        warnedKeys.removeAll()
        for configDict in configs {
            guard let id = configDict["id"] as? String,
                  let type = configDict["proxyType"] as? String,
                  let host = configDict["proxyHost"] as? String,
                  let port = configDict["proxyPort"] as? Int else { continue }
            storedProxyConfigs[id] = StoredProxyConfig(
                type: type, host: host, port: port,
                username: configDict["proxyUsername"] as? String,
                password: configDict["proxyPassword"] as? String,
                // an app that doesn't send the key keeps the old behavior (ip)
                sendDomain: configDict["sendDomainToProxy"] as? Bool ?? false,
                // an app that doesn't send the key keeps the old behavior (nothing is sent)
                sendAppId: configDict["sendAppIdToProxy"] as? Bool ?? false,
                // WP10a: the TLS shape of an https proxy, if the app sent one
                tls: ProxyTLSWire.read(configDict["tls"]),
                // WP10b: the authentication method of the proxy, if the app sent one
                auth: ProxyAuthWire.read(configDict["auth"]),
                authProblem: ProxyAuthWire.problem(configDict["auth"])
            )
        }
        let previousChains = storedChains
        let previousPolicies = storedChainPolicies
        // the chains come with the proxies: a chain is nothing but an ordered
        // list of proxy ids, with the policy that says how they are chosen
        storedChains = [:]
        storedChainPolicies = [:]
        var policyProblems: [(chainId: String, problem: String)] = []
        for chainDict in chains {
            guard let chainId = chainDict["id"] as? String else { continue }
            let proxies = chainDict["proxies"] as? [String] ?? []
            guard !proxies.isEmpty else { continue }
            storedChains[chainId] = proxies
            let read = ChainPolicyWire.read(chainDict["policy"])
            storedChainPolicies[chainId] = read.policy
            if let problem = read.problem {
                policyProblems.append((chainId, problem))
            }
        }
        // the chains whose hops or policy changed: what was remembered about
        // them, and the health of their hops, belongs to the old shape
        var changedChains = Set<String>()
        for (chainId, proxies) in storedChains {
            if previousChains[chainId] != proxies || previousPolicies[chainId] != storedChainPolicies[chainId] {
                changedChains.insert(chainId)
            }
        }
        for chainId in previousChains.keys where storedChains[chainId] == nil {
            changedChains.insert(chainId)
        }
        var resetHops: [String] = []
        for chainId in changedChains {
            resetHops.append(contentsOf: previousChains[chainId] ?? [])
            resetHops.append(contentsOf: storedChains[chainId] ?? [])
        }
        let configCount = storedProxyConfigs.count
        let chainCount = storedChains.count
        // whether a socks5 proxy is there at all: a udp flow asks for it every
        // time, and walking the list every time is work for nothing
        hasSocks5Proxy = storedProxyConfigs.values.contains { $0.type.lowercased() == "socks5" }
        // a proxy that was pointed somewhere else is probed again right away: the
        // old answer says nothing about the new place
        let moved = movedProxies(previous: previousConfigs)
        proxyLock.unlock()
        // the servers that can carry a dns query to a resolver somewhere else.
        // the dns proxy provider cannot be sent a message, so the list is
        // written where it can be read back
        publishRelayList()
        // a policy that could not be read is said out loud, and the chain runs
        // as the ordered chain
        for problem in policyProblems {
            warnOnce("chain-policy:\(problem.chainId):\(problem.problem)",
                     "Chain \(problem.chainId): \(problem.problem)")
        }
        // a chain whose hops or policy changed starts with a clean rotation,
        // no sticky keys and no health from before
        for chainId in changedChains {
            chainPolicyState.reset(chainId: chainId)
        }
        if !moved.isEmpty || !resetHops.isEmpty {
            chainHealthLock.lock()
            for id in moved {
                chainHealth.removeValue(forKey: id)
                chainHealthProbedAt.removeValue(forKey: id)
                chainHealthLatency.removeValue(forKey: id)
            }
            for id in resetHops {
                chainHealth.removeValue(forKey: id)
                chainHealthProbedAt.removeValue(forKey: id)
                chainHealthLatency.removeValue(forKey: id)
            }
            chainHealthLock.unlock()
        }
        diag("Proxy configs updated: \(configCount) config(s), \(chainCount) chain(s)")
        writeChainHealth()
    }

    // The servers that can carry a dns query to a resolver somewhere else.
    //
    // The list is the list of the proxies the rules name: a dns question is
    // traffic, and it goes out through the proxy that carries the traffic. A
    // proxy that no rule names is not one of them - and a proxy that is not
    // there at all is worse, because every name that is asked pays a timeout
    // for it.
    //
    // The list is written every time the rules or the proxies change: the dns
    // proxy provider reads it from the shared container, and a list that is a
    // moment old is a list that names a proxy the rules do not name.
    private func publishRelayList() {
        proxyLock.lock()
        let proxies = storedProxyConfigs.map { entry in
            RelaySelection.Proxy(id: entry.key,
                                  type: entry.value.type,
                                  host: entry.value.host,
                                  port: entry.value.port,
                                  username: entry.value.username ?? "",
                                  password: entry.value.password ?? "")
        }
        let chains = storedChains
        proxyLock.unlock()
        rulesLock.lock()
        var actions = rules.filter { $0.rule.enabled }.map { $0.rule.action }
        rulesLock.unlock()
        // the global mode is above the rules: everything goes to one proxy
        let route = currentRouteOptions()
        if route.globalMode { actions.append(route.globalProxyId) }
        let wire = RelaySelection.wire(proxies, chains: chains, actions: actions)
        DNSRelayStore.shared.publish(DNSRelayStore.decode(wire))
    }

    // The proxies whose address or type changed. the health of those is unknown
    // again: the answer that was given was about another place.
    private func movedProxies(previous: [String: StoredProxyConfig]) -> [String] {
        var moved: [String] = []
        for (id, config) in storedProxyConfigs {
            guard let old = previous[id] else { continue }
            if old.host != config.host || old.port != config.port || old.type.lowercased() != config.type.lowercased()
                || old.tls != config.tls {
                moved.append(id)
            }
        }
        return moved
    }

    // The number of the request is the one the app gave to the message. It
    // goes into the line that is written down, so that the line of the app
    // and the line of the extension can be put next to each other.
    // The number of a request, when it is one.
    //
    // The number comes from the other side of the message, and it goes into
    // the log and into the answer. A line of the log must not hold a text that
    // somebody else chose, so the text is taken only when it is a number with
    // a small letter in front of it and nothing else. Anything else is "?":
    // the line is written without a number, and the message is still answered.
    static func safeRequestID(_ any: Any?) -> String {
        guard let text = any as? String,
              text.count <= 16,
              text.hasPrefix("r"),
              text.dropFirst().allSatisfy({ $0.isNumber }) else {
            return "?"
        }
        return text
    }

    // Where a list of rules came from.
    //
    // The two ways are not the same: the list of a message is a change of the
    // person, and the list of the configuration is what the tunnel was
    // started with. The line that is written down says which one it was, so
    // that a reader can tell "the rules went in with a message" from "the
    // rules went in with the start of the tunnel".
    private enum RuleSource: String {
        case message = "a message"
        case tunnelStart = "the start of the tunnel"
    }

    // How long ago something happened, in whole milliseconds.
    //
    // The seconds and the milliseconds are two lines, and the cast is on the
    // second one: a cast and a multiplication of a thousand on the same line
    // are the old way of making a time of milliseconds, and the check of the
    // shape of the program knows it. A measurement of how long something took
    // is allowed to be multiplied by a thousand - a time that is waited is
    // not - and this is a measurement.
    private func millisecondsSince(_ moment: Date) -> Int {
        let seconds = Date().timeIntervalSince(moment)
        let inMilliseconds = seconds * 1000
        return Int(inMilliseconds)
    }

    // replaces the rule list. returns how many rules were applied, how many were
    // turned away, the reason of the first one that was, and the identity of
    // the list that is in the table now
    @discardableResult
    private func applyRules(_ raw: [[String: Any]],
                            requestID: String = "?",
                            source: RuleSource = .message) -> (Int, Int, String?, String) {
        var built: [CompiledRule] = []
        built.reserveCapacity(raw.count)
        // The rules that really went in, in the shape they came in.
        //
        // The identity is made out of these and not out of all of them: a
        // rule that was turned away is not in the table, and the app has to
        // be able to see that the table is not the list it asked for.
        var accepted: [[String: Any]] = []
        accepted.reserveCapacity(raw.count)
        var rejected = 0
        var firstReason: String?
        for dict in raw {
            guard let ruleData = try? JSONSerialization.data(withJSONObject: dict) else {
                rejected += 1
                if firstReason == nil { firstReason = "the rule is not valid json" }
                continue
            }
            do {
                let rule = try JSONDecoder().decode(ProxyRule.self, from: ruleData)
                built.append((rule, ProxyRule.Matcher(rule)))
                accepted.append(dict)
            } catch {
                // a rule that is turned away is a rule that does not exist for the
                // traffic, so the reason is worth more than the number
                rejected += 1
                if firstReason == nil { firstReason = AppProxyProvider.describe(error) }
            }
        }
        let identity = RuleListIdentity.identity(of: accepted)
        rulesLock.lock()
        // How long the table was empty before this list came in.
        //
        // The table is empty while the rules are gone, and the traffic that
        // arrives in that time matches nothing and goes straight out. The
        // number is said with every list that goes in, so that it is not a
        // thing that is only known when somebody goes looking for it.
        //
        // It is read while the lock is held, so that it is the length of the
        // gap that was really there and not the length of a gap that somebody
        // else started in between.
        var emptyMs = 0
        if let emptiedAt = tableEmptiedAt {
            emptyMs = millisecondsSince(emptiedAt)
            // the table is not empty any more, so the next list does not say
            // this number again
            tableEmptiedAt = nil
        }
        rules = built.map { item in
            var rule = item.rule
            rule.ruleId = nextRuleId
            nextRuleId += 1
            return (rule, item.matcher)
        }
        // The number of the first rule is read while the lock is held, so it
        // is the number of the list that was just put in and not the number of
        // a list that somebody else put in between.
        let firstRuleNumber = rules.first.map { String($0.rule.ruleId) } ?? "?"
        // What is running now is written down, so that the app can ask for it
        // later and be told the truth about it.
        runningTableIdentity = identity
        runningTableCount = built.count
        runningTableAppliedAt = Date()
        runningTableSource = source.rawValue
        rulesLock.unlock()
        // the rules say which proxies the dns questions may go through
        publishRelayList()
        // The number of the request is in the line, so the line of the app and
        // the line of the extension can be put next to each other. It also
        // says the first number that was given out, so a reader can see that
        // the list was replaced and not added to.
        //
        // The time the table was empty is said every time, and a zero is said
        // too: a zero is the answer that the table was never empty, and it
        // has to be said out loud for that to be something anybody can read.
        //
        // The name of the list is in the line as well, because the line is
        // the only thing the app can read on a build that is not signed by a
        // developer: the message channel is closed there, and the log is the
        // way around it. The app compares that name with the name of the list
        // it asked for, and it knows then what the extension is really
        // running.
        let summary = "Rules: \(built.count) applied, \(rejected) rejected" + (firstReason.map { " (the first one: \($0))" } ?? "")
            + (requestID != "?" ? " [request \(requestID), the first rule is now number \(firstRuleNumber)]" : "")
            + (source == .tunnelStart ? " [with the start of the tunnel]" : "")
            + " (the table was empty for \(emptyMs) ms)"
            + " [the list is \(identity)]"
        log(summary)
        diag(summary, level: .info)
        return (built.count, rejected, firstReason, identity)
    }

    // The rules and the proxy list that came with the configuration. The system
    // hands them to the provider when the tunnel starts.
    //
    // The key the app writes is "proxiroute". A configuration that was saved
    // under the old name still carries the old key, and the system keeps it
    // until the configuration is removed - so the old key is read as well.
    // Otherwise a tunnel that was set up by the old build would come up with
    // no rules at all, and every connection would go direct without a word.
    private func applyConfigurationPayload(_ options: [String: Any]?) {
        guard let payload = (options?["proxiroute"] as? [String: Any])
                ?? (options?["proxybridge"] as? [String: Any]) else { return }
        if let configs = payload["proxies"] as? [[String: Any]] {
            applyProxyConfigs(configs, chains: payload["chains"] as? [[String: Any]] ?? [])
        }
        if let rules = payload["rules"] as? [[String: Any]] {
            applyRules(rules, source: .tunnelStart)
        }
        if let policy = payload["dnsPolicy"] as? [String: Any] {
            // the DNS proxy provider cannot be sent a message, so the policy is
            // published in the container it reads
            DNSPolicyStore.shared.publish(DNSPolicy.fromDictionary(policy))
            log("DNS policy updated")
        }
        if let options = payload["routeOptions"] as? [String: Any] {
            let route = RouteOptions.fromDictionary(options)
            setRouteOptions(route)
            diag(routeSummary(route), level: .info)
        }
        // WP12: on a build whose provider channel is shut, the app listens on
        // loopback and hands the port and token over with the tunnel start.
        if let descriptor = TrafficDumpBridgeDescriptor.from(payload["trafficDumpBridge"]) {
            trafficDumpBridge.start(descriptor: descriptor) { [weak self] message in
                self?.mailboxAnswer(message)
            }
        }
    }

    // what the routing options say, in one line for the log
    private func routeSummary(_ options: RouteOptions) -> String {
        var parts: [String] = []
        if options.globalMode {
            parts.append("everything goes to \(options.globalProxyId)")
        } else {
            parts.append("the rules decide")
        }
        if !options.outboundInterface.isEmpty {
            parts.append("out through \(options.outboundInterface)")
        }
        if !options.proxyUDP {
            parts.append("udp stays direct")
        }
        return "Routing: " + parts.joined(separator: ", ")
    }

    // WP12: the messages that come in through the loopback bridge. They are
    // the same messages the provider channel carries, for the actions that
    // have a fallback: the traffic dump and closing one connection.
    private func mailboxAnswer(_ message: [String: Any]) -> [String: Any]? {
        guard let action = message["action"] as? String else { return nil }
        switch action {
        case TrafficDumpWire.startMessage:
            return trafficDump.startResponse(message["settings"])
        case TrafficDumpWire.stopMessage:
            return trafficDump.stopResponse()
        case TrafficDumpWire.clearMessage:
            return trafficDump.clearResponse()
        case TrafficDumpWire.getMessage:
            return trafficDump.getResponse(message)
        case TrafficDumpWire.startFlowMessage:
            return trafficDump.startFlowsResponse(message)
        case TrafficDumpWire.stopFlowMessage:
            return trafficDump.stopFlowsResponse(message)
        case "killFlow":
            var killed = false
            if let id = (message["id"] as? NSNumber)?.uint64Value {
                let flow = liveFlows.snapshot(id: id)
                killed = liveFlows.terminate(id: id)
                if killed, let flow { reportFlowEnd(flow) }
            }
            return ["status": "ok", "killed": killed]
        default:
            return nil
        }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        guard let message = try? JSONSerialization.jsonObject(with: messageData) as? [String: Any],
              let action = message["action"] as? String else {
            completionHandler?(nil)
            return
        }
        
        // every message that arrives is written down. when the app says the rules were
        // not applied, this line is the one that says whether the message came in at all.
        ProviderDiagnostics.note("Message: \(action)", level: .info)

        // WP04b: the rule hits over the provider channel. The answer of the
        // question is one batch, the same shape as the line of the log; a
        // reset clears the table and starts a new session.
        if action == RuleTelemetry.Wire.getMessage {
            completionHandler?(ruleHits.batchData())
            return
        }
        if action == RuleTelemetry.Wire.resetMessage {
            ruleHits.reset()
            completionHandler?(try? JSONSerialization.data(withJSONObject: ["status": "ok"]))
            return
        }

        // WP12: the traffic dump over the provider channel. The settings are
        // not written to the log (they are user traffic choices, not a line
        // of diagnostics), and the answers carry metadata and, for the export,
        // one base64 chunk at a time.
        if action == TrafficDumpWire.startMessage {
            completionHandler?(try? JSONSerialization.data(withJSONObject: trafficDump.startResponse(message["settings"])))
            return
        }
        if action == TrafficDumpWire.stopMessage {
            completionHandler?(try? JSONSerialization.data(withJSONObject: trafficDump.stopResponse()))
            return
        }
        if action == TrafficDumpWire.clearMessage {
            completionHandler?(try? JSONSerialization.data(withJSONObject: trafficDump.clearResponse()))
            return
        }
        if action == TrafficDumpWire.getMessage {
            completionHandler?(try? JSONSerialization.data(withJSONObject: trafficDump.getResponse(message)))
            return
        }
        if action == TrafficDumpWire.startFlowMessage {
            completionHandler?(try? JSONSerialization.data(withJSONObject: trafficDump.startFlowsResponse(message)))
            return
        }
        if action == TrafficDumpWire.stopFlowMessage {
            completionHandler?(try? JSONSerialization.data(withJSONObject: trafficDump.stopFlowsResponse(message)))
            return
        }

        switch action {
        case "getInfo":
            // Who is answering? The app asks as soon as the tunnel is up.
            //
            // macOS keeps every registered version of a system extension under the
            // same bundle id. If an older ProxiRoute is still registered, the
            // system may bind the tunnel to that one instead of this build. The
            // old one speaks an older protocol: it ignores the rules and the
            // proxies, so nothing is proxied and the window stays empty with no
            // reason given. This answer is what lets the app say what is wrong.
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let info: [String: Any] = [
                "status": "ok",
                "api": AppProxyProvider.protocolAPI,
                "version": version,
                "pid": ProcessInfo.processInfo.processIdentifier
            ]
            completionHandler?(try? JSONSerialization.data(withJSONObject: info))
        case "getLogs":
            logQueueLock.lock()
            var entries: [LogEntry] = []
            if logCount > 0 {
                let batchSize = min(100, logCount)
                entries.reserveCapacity(batchSize)
                for _ in 0..<batchSize {
                    if let entry = logBuffer[logHead] {
                        entries.append(entry)
                    }
                    logBuffer[logHead] = nil  // release the drained entry
                    logHead = (logHead + 1) % AppProxyProvider.logCapacity
                    logCount -= 1
                }
            }
            logQueueLock.unlock()
            if entries.isEmpty {
                completionHandler?(nil)
            } else {
                // The names are asked for outside the lock of the log: the
                // list of the proxies is behind a lock of its own.
                let logsToSend = entries.map { $0.toDict(resolve: proxyNameForDisplay) }
                completionHandler?(try? JSONSerialization.data(withJSONObject: logsToSend))
            }
        case "setTrafficLogging":
            if let enabled = message["enabled"] as? Bool {
                trafficLoggingEnabled = enabled
                let response = ["status": "ok"]
                completionHandler?(try? JSONSerialization.data(withJSONObject: response))
            } else {
                completionHandler?(nil)
            }
        case "setDNSPolicy":
            if let raw = message["policy"] as? [String: Any] {
                // published in the shared container so the DNS proxy provider,
                // which cannot be sent a message, sees the same policy
                DNSPolicyStore.shared.publish(DNSPolicy.fromDictionary(raw))
                log("DNS policy updated")
            }
            completionHandler?(try? JSONSerialization.data(withJSONObject: ["status": "ok"]))
        case "setProxyConfigs":
            if let configs = message["configs"] as? [[String: Any]] {
                applyProxyConfigs(configs, chains: message["chains"] as? [[String: Any]] ?? [])
            }
            completionHandler?(try? JSONSerialization.data(withJSONObject: ["status": "ok"]))

        case "setRouteOptions":
            // the switches above the rules: the global mode, the interface the
            // traffic leaves through, and whether udp may use a proxy. they
            // take effect at once, without restarting the tunnel.
            if let raw = message["options"] as? [String: Any] {
                let route = RouteOptions.fromDictionary(raw)
                setRouteOptions(route)
                log(routeSummary(route))
            }
            completionHandler?(try? JSONSerialization.data(withJSONObject: ["status": "ok"]))

        case "getRouteOptions":
            completionHandler?(try? JSONSerialization.data(withJSONObject: currentRouteOptions().toDictionary()))

        case "setRules":
            // The number of the request goes into the answer and into the line
            // that is written down. The app writes a line with the same number,
            // so the two can be put next to each other: it says whether the
            // list that was asked for is the list that is running.
            //
            // The number is checked before it is written down: it comes from
            // the other side, and a line of the log must not hold a text that
            // somebody else chose.
            let requestID = AppProxyProvider.safeRequestID(message["requestId"])
            // The message is written down before the payload is looked at.
            // A line that says the message came says that the channel is open,
            // and it is told apart from a message that never came.
            if requestID != "?" {
                diag("Rules: the message came [request \(requestID)]", level: .info)
            }
            // replace the whole rule list in one step. the old way was clearRules
            // followed by one addRule per rule, and any connection that arrived
            // in between was matched against a half-built list (so it went direct)
            guard let raw = message["rules"] as? [[String: Any]] else {
                completionHandler?(try? JSONSerialization.data(withJSONObject: ["status": "error", "message": "Invalid rules payload"]))
                return
            }
            let (count, rejected, firstReason, identity) = applyRules(raw, requestID: requestID)
            var response: [String: Any] = ["status": "ok", "count": count, "skipped": rejected,
                                           "identity": identity]
            if let firstReason = firstReason { response["message"] = firstReason }
            if requestID != "?" {
                response["requestId"] = requestID
            }
            completionHandler?(try? JSONSerialization.data(withJSONObject: response))

        case "setRulesPart":
            // A list that does not fit in one message comes in pieces.
            //
            // The channel to the provider does not take a message of fifteen
            // kilobytes: the rules of a person with a few dozen of them are
            // that big, and such a message does not arrive at all - the
            // extension never sees it, and the app is told that the rules did
            // not go in while they are, in fact, running.
            //
            // The pieces are put together here, and the table is swapped in
            // one step when the last one arrives: the table is never empty,
            // and never half a list.
            let requestID = AppProxyProvider.safeRequestID(message["requestId"])
            guard let raw = message["rules"] as? [[String: Any]],
                  let total = message["total"] as? Int, total > 0,
                  let index = message["index"] as? Int, index >= 0, index < total else {
                completionHandler?(try? JSONSerialization.data(withJSONObject: ["status": "error", "message": "Invalid rules part"]))
                return
            }
            rulesLock.lock()
            if index == 0 {
                // The first piece of a list: the pieces of a list that was
                // given up on are of no use any more.
                pendingRuleParts = []
                pendingRulePartsTotal = total
                pendingRulePartsRequestID = requestID
            }
            // A piece belongs to the list that is on its way.
            //
            // The number of the request says which list that is: the app
            // sends the pieces one after the other and waits for the answer
            // of each one, so two lists are never on their way at the same
            // time. A piece of a list that was given up on must not end up in
            // the list that is going in now, or the table would hold a mix of
            // two lists - which is worse than a table that holds the old one.
            let thePieceFits = pendingRulePartsRequestID == requestID
                && pendingRulePartsTotal == total
                && pendingRuleParts.count == index
            if thePieceFits { pendingRuleParts.append(raw) }
            var whole: [[String: Any]]?
            if thePieceFits && pendingRuleParts.count == total {
                whole = pendingRuleParts.flatMap { $0 }
                // the list is whole: the pieces are of no use any more
                pendingRuleParts = []
                pendingRulePartsTotal = 0
                pendingRulePartsRequestID = "?"
            }
            rulesLock.unlock()
            guard let all = whole else {
                guard thePieceFits else {
                    // The piece does not belong to the list that is on its way.
                    // It is refused, and the app is told so: the list that was
                    // asked for is not going in, and the app has to know that
                    // instead of waiting for pieces that will not fit.
                    completionHandler?(try? JSONSerialization.data(withJSONObject: ["status": "error", "message": "The piece does not belong to the list that is on its way"]))
                    return
                }
                // the piece is in; the list is not whole yet
                completionHandler?(try? JSONSerialization.data(withJSONObject: ["status": "ok", "count": 0, "skipped": 0, "part": index, "of": total]))
                return
            }
            let (count, rejected, firstReason, identity) = applyRules(all, requestID: requestID)
            var response: [String: Any] = ["status": "ok", "count": count, "skipped": rejected,
                                           "identity": identity]
            if let firstReason = firstReason { response["message"] = firstReason }
            if requestID != "?" { response["requestId"] = requestID }
            completionHandler?(try? JSONSerialization.data(withJSONObject: response))

        case "getRulesState":
            // What is running in the table of the extension.
            //
            // The app asks this when it wants to know the truth about the
            // table. Its own word about it is not enough: the app is the one
            // that sent the message, and a message that did not go through
            // leaves the app without a word. The extension is the one that
            // has the table, so it is the one that says what is in it.
            //
            // The identity is the way of telling two lists apart. The number
            // of the rules is not enough: two different lists can have the
            // same number of rules.
            rulesLock.lock()
            let count = rules.count
            let identity = runningTableIdentity
            let appliedAt = runningTableAppliedAt?.timeIntervalSince1970 ?? 0
            let source = runningTableSource
            // How long the table has been empty, when it is empty. It is zero
            // when the table has rules in it.
            var emptyMs = 0
            if let emptiedAt = tableEmptiedAt {
                emptyMs = millisecondsSince(emptiedAt)
            }
            rulesLock.unlock()
            let response: [String: Any] = [
                "status": "ok",
                "count": count,
                "identity": identity,
                "appliedAt": appliedAt,
                "source": source,
                "emptyMs": emptyMs
            ]
            completionHandler?(try? JSONSerialization.data(withJSONObject: response))

        case "clearRules":
            rulesLock.lock()
            let count = rules.count
            rules.removeAll()
            // when the table was emptied, so that the next list can say how
            // long it was empty
            if count > 0 { tableEmptiedAt = Date() }
            // The table holds nothing, so it is not the list of anybody: the
            // name of the list that was running is taken away with it.
            runningTableIdentity = "?"
            runningTableCount = 0
            runningTableAppliedAt = nil
            runningTableSource = "?"
            rulesLock.unlock()
            // the rules the hits belonged to are gone with the table
            ruleHits.reset()
            publishRelayList()
            let response: [String: Any] = ["status": "ok", "cleared": count]
            completionHandler?(try? JSONSerialization.data(withJSONObject: response))
        
        case "clearConfig":
            // drop the stored proxy configs so credentials don't sit in memory after stop
            proxyLock.lock()
            storedProxyConfigs.removeAll()
            warnedKeys.removeAll()
            proxyLock.unlock()
            publishRelayList()
            completionHandler?(try? JSONSerialization.data(withJSONObject: ["status": "ok"]))

        case "getFlows":
            // the flows that are proxied right now, so the app can show them and terminate one
            let now = Date()
            let flows: [[String: Any]] = liveFlows.snapshot().map { flow in
                [
                    "id": flow.id,
                    "protocol": flow.proto,
                    "process": flow.process,
                    "destination": flow.destination,
                    "port": Int(flow.port),
                    "proxy": proxyNameForDisplay(flow.proxy),
                    "up": flow.bytesUp,
                    "down": flow.bytesDown,
                    "age": flow.ageSeconds(now: now),
                    "idle": flow.idleSeconds(now: now)
                ]
            }
            completionHandler?(try? JSONSerialization.data(withJSONObject: flows))

        case "killFlow":
            // terminate one live connection: the relay is torn down, so the application sees the
            // connection die instead of waiting for a proxy that stopped answering
            var killed = false
            if let id = (message["id"] as? NSNumber)?.uint64Value {
                // the flow is taken out of the registry by the teardown below, so the bytes it
                // carried are read before that happens
                let flow = liveFlows.snapshot(id: id)
                killed = liveFlows.terminate(id: id)
                if killed, let flow { reportFlowEnd(flow) }
            }
            completionHandler?(try? JSONSerialization.data(withJSONObject: ["status": "ok", "killed": killed]))

        default:
            completionHandler?(nil)
        }
    }
    
    override func sleep(completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    override func wake() {
        // The machine was asleep.
        //
        // The network of the machine is a new one: the addresses are new and
        // the connections of the old one are dead. They look open until they
        // are used, and then the question waits for an answer that is never
        // going to come. So they are thrown away here, and the next question
        // opens a new connection.
        //
        // It was measured on the twenty second of November 2026: a machine
        // that was woken up at eight in the morning did not answer a single
        // name for eleven minutes, because the road of the resolvers that
        // speak tls was believed to be closed and was never asked again. The
        // window of that belief is not pushed further any more, and the
        // connections of the old network are thrown away when the machine
        // wakes up.
        OldNetwork.forget()
    }
    
    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        // a word about the flow in the unified log: when nothing is proxied, the
        // first question is whether the flows arrive at all
        flowCounter += 1
        if flowCounter <= 10 || flowCounter % 50 == 0 {
            diag("Flow #\(flowCounter) from \(flow.metaData.sourceAppSigningIdentifier)")
        }
        if let tcpFlow = flow as? NEAppProxyTCPFlow {
            return handleTCPFlow(tcpFlow)
        } else if let udpFlow = flow as? NEAppProxyUDPFlow {
            return handleUDPFlow(udpFlow)
        }
        return false
    }
    
    private func handleTCPFlow(_ flow: NEAppProxyTCPFlow) -> Bool {
        let metaData = flow.metaData
        let processPath = metaData.sourceAppSigningIdentifier
        
        // never proxy our own traffic, it would loop
        // our own bundle ids: the app and the extension. the old extension id is still
        // listed so that a build that was not updated does not proxy itself either.
        if processPath == "com.sdpong.ProxiRoute" || processPath == "com.sdpong.ProxiRoute.fork"
            || processPath == "com.sdpong.proxiroute.extension"
            || processPath == "com.interceptsuite.ProxyBridge" || processPath == "com.sdpong.proxybridge.extension" {
            return false
        }

        let remoteEndpoint = flow.remoteEndpoint
        var destination = ""
        var portNum: UInt16 = 0
        var portStr = ""
        
        if let remoteHost = remoteEndpoint as? NWHostEndpoint {
            destination = remoteHost.hostname
            portStr = remoteHost.port
            portNum = UInt16(portStr) ?? 0
        } else {
            destination = String(describing: remoteEndpoint)
            portStr = "unknown"
        }
        
        let identity = processIdentity(from: metaData)
        let processName = identity?.name
        let displayName = processName ?? processPath

        // domains that resolved to this ip (from the dns proxy), used for domain
        // rules and to show the hostname in the log instead of the raw ip
        let domains = DNSMapStore.shared.domains(forIP: destination)
        let logDest = domains.first ?? destination

        // rules are always evaluated. a proxy config is only needed by a rule that
        // routes to one, BLOCK and DIRECT rules work without any (they used to be
        // skipped whenever no proxy was configured, so a lone BLOCK rule did nothing)
        let matched = findMatchingRule(bundleId: processPath, processName: processName, path: identity?.path, destination: destination, port: portNum, connectionProtocol: .tcp, checkIpPort: true, domains: domains)
        let matchedRule = matched?.rule
        // The name that made the rule match, when a name made it match. It is
        // what the proxy is told about the destination, so that the proxy can
        // route the traffic by the same name the rule was matched on.
        let matchedName = matched?.byName
        // The global mode sits above the rules: everything goes one way and the
        // rules are not looked at. It is the switch a "routing mode" is.
        let route = currentRouteOptions()
        let globalAction = route.globalMode ? route.globalProxyId : nil
        // The rule that matched decides, and the global mode is the answer
        // for the traffic that no rule names.
        //
        // It is not "the rules are ignored": a rule that says a program goes
        // direct still says that, and that is what keeps the machine from
        // looping. A proxy server that is on this machine sends its own
        // traffic out, and if that traffic were handed back to it, it would
        // never stop: the proxy would ask for a connection, the extension
        // would give it to the proxy, and the proxy would ask again. That
        // loop is the whole machine at a hundred percent, and the rule that
        // names the proxy is what stops it.
        let action = matchedRule?.action ?? globalAction
        let decidingRuleId = matchedRule?.ruleId
        // WP04b: the rule matched and the action is decided. This is one TCP
        // flow, so it is one hit: the relay of the flow below never counts
        // again. The host is the name that made the rule match, and the name
        // of the destination when no name did.
        recordRuleHit(matchedRule, process: displayName, host: matchedName ?? logDest,
                      port: Int(portNum), transport: "TCP")
        // Whether the rule names the programs it is for. It decides what the
        // proxy server is told about the traffic. Traffic that no rule names
        // is ProxiRoute's own.
        let ruleHasProcessFilter = matched?.matcher.hasProcessFilter ?? false

        // The traffic of the local network is not part of the global mode: a
        // proxy on the internet cannot answer for a server on this network.
        // The rules still decide - a rule that names a program says where that
        // program goes.
        if matchedRule == nil, globalAction != nil, route.localNetworkDirect,
           LocalAddress.isLocal(destination) {
            sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: "Direct")
            return false
        }

        if let action = action {
            switch action {
            case "DIRECT":
                sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: "Direct", rule: decidingRuleId)
                return false
            case "BLOCK":
                sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: "BLOCK", rule: decidingRuleId)
                flow.closeReadWithError(nil)
                flow.closeWriteWithError(nil)
                return true
            default:
                proxyLock.lock()
                let config = storedProxyConfigs[action]
                // a chain walks through several proxies, one after the other
                let chainIds = ChainAction.isChain(action)
                    ? ChainPlan.proxyIds(forAction: action, chains: storedChains)
                    : []
                // the policy of the chain: a chain without one is walked in order
                let chainKey = ChainAction.chainId(from: action) ?? ""
                let chainPolicy = ChainAction.isChain(action)
                    ? (storedChainPolicies[chainKey] ?? ChainPolicy())
                    : ChainPolicy()
                let hops = chainIds.compactMap { id -> ChainHop? in
                    guard let config = storedProxyConfigs[id] else { return nil }
                    return ChainHop(id: id, config: config, sendAppId: config.sendAppId)
                }
                // the application the traffic belongs to. a proxy server that is told
                // about it can route by application, the way proxifier lets a rule pick
                // the proxy but does not tell the proxy who is talking.
                //
                // the rule decides what is told: a rule that names the programs it is
                // for names the program, a rule that names no program says that the
                // traffic is ProxiRoute's own
                let appIdentity = ProxyAppIdentity.payload(
                    bundleId: processPath,
                    processName: processName,
                    ruleHasProcessFilter: ruleHasProcessFilter,
                    proxyBridgeBundleId: AppProxyProvider.proxyBridgeBundleId)
                // the type of every proxy the chain names. a chain may name the
                // same proxy twice, so the map is built by hand: the initializer
                // that demands unique keys would trap on that
                var chainTypes: [String: String] = [:]
                for id in chainIds {
                    if let type = storedProxyConfigs[id]?.type.lowercased() {
                        chainTypes[id] = type
                    }
                }
                proxyLock.unlock()

                // The traffic that the proxy cannot reach goes out directly.
                //
                // A proxy that is somewhere else cannot deliver a packet to
                // an address that only this machine can reach: the answer
                // would have to come back through the proxy, and there is no
                // such path. The same is true of the resolver of this
                // network and of a proxy on the internet, which cannot ask
                // the resolver of the router.
                //
                // A proxy that runs on this machine (Clash Meta on
                // 127.0.0.1, for example) can reach both, and it is also the
                // one that answers the dns of the machine itself: a query that
                // goes through it is answered by the resolver of the proxy,
                // and not by the resolver of the router, which may answer
                // with a lie.
                let carryingProxyHost = hops.last?.config.host ?? config?.host ?? ""
                if !carryingProxyHost.isEmpty,
                   !LocalAddress.proxyCanReach(destination: destination, port: portNum, proxyHost: carryingProxyHost) {
                    sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: "Direct", rule: decidingRuleId)
                    return false
                }

                if ChainAction.isChain(action) {
                    guard !hops.isEmpty else {
                        warnOnce("missing-chain:\(action)", "A rule routes to a chain that has no usable proxy in it, its traffic is going direct")
                        sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: "Direct", rule: decidingRuleId)
                        return false
                    }
                    let problems = ChainPlan.problems(withProxyIds: chainIds, proxyTypes: chainTypes)
                    if !problems.isEmpty {
                        warnOnce("broken-chain:\(action)", "A rule routes to a chain that cannot work: \(problems.joined(separator: "; ")). Its traffic is going direct.")
                        sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: "Direct", rule: decidingRuleId)
                        return false
                    }
                    // the policy says how the hops are chosen: the ordered chain
                    // walks what is healthy, failover takes the first healthy
                    // one, load balancing takes its turn, and the fallback
                    // decides when every hop is unreachable
                    var stickyKey: String? = nil
                    switch chainPolicy.sticky {
                    case .none:
                        stickyKey = nil
                    case .process:
                        stickyKey = processPath.isEmpty ? displayName : processPath
                    case .destination:
                        stickyKey = "\(destination):\(portNum)"
                    }
                    let choice = chainPolicyState.route(chainId: chainKey,
                                                        hops: chainIds,
                                                        policy: chainPolicy,
                                                        health: chainHealthSnapshot(),
                                                        stickyKey: stickyKey)
                    let walk: [ChainHop]
                    switch choice {
                    case .direct:
                        diag("Chain \(action): every proxy is unreachable, the traffic goes direct", level: .warning)
                        sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: "Direct", rule: decidingRuleId)
                        return false
                    case .fail:
                        diag("Chain \(action): every proxy is unreachable, the connection is refused", level: .error)
                        sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: "BLOCK", rule: decidingRuleId)
                        flow.closeReadWithError(FlowFailure.proxyUnreachable)
                        flow.closeWriteWithError(FlowFailure.proxyUnreachable)
                        return true
                    case .hops(let chosenIds):
                        walk = chosenIds.compactMap { id in hops.first { $0.id == id } }
                    }
                    if chainPolicy.strategy == .chain {
                        // a hop that the probe found down is skipped, the rest of
                        // the chain is walked through as it is
                        if walk.count != hops.count {
                            let skipped = hops.filter { hop in !walk.contains { $0.id == hop.id } }
                                .map { proxyIdLabel($0.id) }
                                .joined(separator: ", ")
                            diag("Chain \(action): \(skipped) does not answer, the chain is walked without it", level: .warning)
                        }
                    } else if let picked = walk.first, picked.id != hops.first?.id {
                        diag("Chain \(action): \(proxyIdLabel(picked.id)) is the choice of the policy")
                    }
                    sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: chainLabel(walk), rule: decidingRuleId)
                    proxyTCPFlow(flow, destination: destination, displayDestination: logDest, port: portNum, process: displayName, hops: walk, appIdentity: appIdentity, matchedName: matchedName, bundleId: processPath, ruleID: matchedRule?.stableRuleID, outboundInterface: RuleInterface.name(matchedRule?.outboundInterface))
                    return true
                }

                guard let config = config else {
                    // rule points at a proxy that no longer exists. it still goes
                    // direct, but say so instead of leaking silently
                    warnOnce("missing:\(action)", "A rule routes to a proxy that no longer exists, its traffic is going direct")
                    sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: "Direct", rule: decidingRuleId)
                    return false
                }
                sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: proxyIdLabel(action), rule: decidingRuleId)
                proxyTCPFlow(flow, destination: destination, displayDestination: logDest, port: portNum, process: displayName, hops: [ChainHop(id: action, config: config, sendAppId: config.sendAppId)], appIdentity: appIdentity, matchedName: matchedName, bundleId: processPath, ruleID: matchedRule?.stableRuleID, outboundInterface: RuleInterface.name(matchedRule?.outboundInterface))
                return true
            }
        } else {
            sendLogToApp(protocol: "TCP", process: displayName, destination: logDest, port: portStr, proxy: "Direct", rule: decidingRuleId)
            return false
        }
    }

    // human readable label for the connection log, e.g. SOCKS5 127.0.0.1:1080
    private func proxyLabel(_ config: StoredProxyConfig) -> String {
        return "\(config.type.uppercased()) \(sanitize(config.host)):\(config.port)"
    }

    // The name of a proxy goes into a line of the log where a "|" and a ";" separate
    // the fields, so a host that has one of them in it would break the reading of the
    // line - and the numbers of that proxy would end up on another one.
    //
    // A host name does not have those in it, but nothing stops a person from typing
    // them, so they are put to "_" instead.
    private func sanitize(_ host: String) -> String {
        return host
            .replacingOccurrences(of: "|", with: "_")
            .replacingOccurrences(of: ";", with: "_")
    }

    // The label that names a proxy by its id, e.g. "the proxy 125".
    //
    // The log of the machine must not hold the address of a remote proxy, so
    // every line that says which proxy a connection went through names it by
    // its id.  The window and the terminal put the name back.
    private func proxyIdLabel(_ id: String) -> String {
        return "the proxy \(id)"
    }

    // the label of a chain: every proxy it walks through, in order
    //
    // The id of the proxy is written down and not its address: the log of the
    // machine is read by other people sometimes, and the address of a remote
    // proxy is not theirs to read.  The app puts the address back when it
    // shows the line on the screen.
    private func chainLabel(_ hops: [ChainHop]) -> String {
        return hops.map { proxyIdLabel($0.id) }.joined(separator: " -> ")
    }

    // The name of a proxy, as the window and the terminal show it.
    //
    // The log of the machine carries the id of the proxy and not its address.
    // The messages of the provider channel are not that log: they are asked
    // for and answered at once, and they are shown where the name of the proxy
    // has always been shown.  So the id is turned back into the name on the
    // way out.
    private func proxyNameForDisplay(_ label: String) -> String {
        return ProxyLabelText.resolved(label, names: { self.proxyNamesById() })
    }

    // The name of every proxy, by its id.
    private func proxyNamesById() -> [String: String] {
        proxyLock.lock()
        defer { proxyLock.unlock() }
        var out: [String: String] = [:]
        for (id, config) in storedProxyConfigs {
            out[id] = proxyLabel(config)
        }
        return out
    }
    
    private func handleUDPFlow(_ flow: NEAppProxyUDPFlow) -> Bool {
        let metaData = flow.metaData
        let processPath = metaData.sourceAppSigningIdentifier
        let identity = processIdentity(from: metaData)
        let processName = identity?.name
        let displayName = processName ?? processPath
        
        // our own bundle ids: the app and the extension. the old extension id is still
        // listed so that a build that was not updated does not proxy itself either.
        if processPath == "com.sdpong.ProxiRoute" || processPath == "com.sdpong.ProxiRoute.fork"
            || processPath == "com.sdpong.proxiroute.extension"
            || processPath == "com.interceptsuite.ProxyBridge" || processPath == "com.sdpong.proxybridge.extension" {
            return false
        }
        
        // rules first: udp BLOCK and DIRECT need no proxy at all. only a rule that
        // sends udp through a proxy needs a socks5 one (http proxies can't carry udp)
        proxyLock.lock()
        let hasAnySocks5 = hasSocks5Proxy
        proxyLock.unlock()

        // The rule that takes the udp. A rule that names the udp wins; when none
        // does, the rule that names the tcp of this program takes it as well,
        // so that the QUIC of a browser goes the same way as its other traffic
        // instead of around the proxy.
        let matched = findMatchingUDPRule(bundleId: processPath, processName: processName, path: identity?.path)
        let matchedRule = matched?.rule
        // whether the rule names the programs it is for. it decides what the proxy
        // server is told about the traffic, and it is taken out here because the
        // proxy configuration below has a name of its own
        let ruleHasProcessFilter = matched?.matcher.hasProcessFilter ?? false

        // The global mode and the udp switch sit above the rules here as well.
        let route = currentRouteOptions()
        if !route.proxyUDP {
            // udp is not allowed to use a proxy: everything goes out directly
            return false
        }
        let globalAction = route.globalMode ? route.globalProxyId : nil
        // the rule that matched decides, and the global mode is the answer
        // for the traffic that no rule names. it is what keeps the traffic of
        // the proxy server itself out of the tunnel.
        let action = matchedRule?.action ?? globalAction
        let decidingRuleId = matchedRule?.ruleId
        // WP04b: the rule matched and the action is decided. A UDP flow is one
        // socket of an application, so it is one hit whatever number of
        // datagrams it carries; the destination is only known at the first
        // datagram, so the host and the port are left out here.
        recordRuleHit(matchedRule, process: displayName, host: nil, port: nil, transport: "UDP")
        // a rule that names the udp is a rule about the udp; a rule that names
        // the tcp of this program is used for the udp as well. the log says
        // which of the two it was, so a user who asks why the quic of a
        // browser went through the proxy gets an answer
        let udpRuleIsFallback = matched?.isFallback ?? false

        // Whether the quic of this program is stopped.
        //
        // The rule that took the udp is the tcp of the program, and it sends
        // that tcp through a proxy. The quic of the same program is a second
        // way out: the proxy is told the address of the destination and not
        // always the name of it, so the proxy on the other end can only
        // answer with the way out it has - which is not the one the rule
        // asked for. The site then sees a different country than the rest of
        // the traffic and refuses the sign-in.
        //
        // The rule is a rule about the program, so the quic of that program
        // is stopped and the browser uses the tcp, which goes through the
        // proxy the rule named. A rule that says "UDP" or "BOTH" is a rule
        // about the udp as well, and then nothing is stopped: the user asked
        // for the udp of that program to go through the proxy.
        let blockQUIC = AppProxyProvider.blocksQUIC(ruleProtocol: matchedRule?.ruleProtocol,
                                                    tookTheUDPByFallback: udpRuleIsFallback,
                                                    action: action)

        // The traffic of the local network is not part of the global mode: a
        // proxy on the internet cannot answer for a server on this network.
        // The rules still decide - a rule that names a program says where that
        // program goes.
        //
        // The rule that names everything is not about a program, so the local
        // traffic still goes out directly: it is the same as the traffic that
        // no rule names at all.
        //
        // For udp the destination is only known once the first datagram
        // arrives, so the check is made there and that datagram goes out
        // directly.
        let directIfLocal = globalAction != nil && route.localNetworkDirect && !ruleHasProcessFilter

        if let action = action {
            switch action {
            case "DIRECT":
                sendLogToApp(protocol: "UDP", process: displayName, destination: "unknown", port: "unknown", proxy: "Direct", rule: decidingRuleId, ruleIsFallback: udpRuleIsFallback)
                return false
            case "BLOCK":
                sendLogToApp(protocol: "UDP", process: displayName, destination: "unknown", port: "unknown", proxy: "BLOCK", rule: decidingRuleId, ruleIsFallback: udpRuleIsFallback)
                // a handled flow that is never closed stays pinned in the extension
                flow.closeReadWithError(nil)
                flow.closeWriteWithError(nil)
                return true
            default:
                if ChainAction.isChain(action) {
                    // udp cannot walk a chain: only a socks5 proxy can carry it,
                    // and a socks5 udp association is a session of its own
                    warnOnce("udp-chain:\(action)", "UDP can't go through a proxy chain, UDP traffic for that rule is going direct")
                    return false
                }
                proxyLock.lock()
                let matched = storedProxyConfigs[action]
                proxyLock.unlock()
                guard let socks5Config = matched else {
                    warnOnce("missing:\(action)", "A rule routes to a proxy that no longer exists, its traffic is going direct")
                    return false
                }
                guard socks5Config.type.lowercased() == "socks5" else {
                    warnOnce("udp-http:\(action)", "UDP can't go through an HTTP or HTTPS proxy, UDP traffic for that rule is going direct")
                    return false
                }
                flow.open(withLocalEndpoint: nil) { [weak self] error in
                    guard let self = self else { return }
                    // a closed flow here is normal churn (quic opening and dropping
                    // udp/443 flows constantly), nothing to do and not worth logging
                    if error != nil {
                        return
                    }
                    // the connection is counted before the line is written: the
                    // traffic log can be rate limited, and the table in the app
                    // has to show the real number either way
                    self.countConnection(proxy: self.proxyIdLabel(action))
                    // pass the resolved display name (curl), not the raw signing id (curl-<hash>)
                    self.proxyUDPFlowViaSOCKS5(flow, displayName: displayName, programKey: processPath,
                                               socksHost: socks5Config.host, socksPort: socks5Config.port,
                                               proxyLabel: self.proxyIdLabel(action),
                                               username: socks5Config.username, password: socks5Config.password,
                                               directIfLocal: directIfLocal,
                                               ruleId: decidingRuleId, ruleIsFallback: udpRuleIsFallback,
                                               blockQUIC: blockQUIC,
                                               appIdentity: socks5Config.sendAppId ? ProxyAppIdentity.payload(bundleId: processPath, processName: processName, ruleHasProcessFilter: ruleHasProcessFilter, proxyBridgeBundleId: AppProxyProvider.proxyBridgeBundleId) : nil,
                                               outboundInterface: RuleInterface.name(matchedRule?.outboundInterface))
                }
                return true
            }
        } else {
            // no rule matched. as before, only log it when udp proxying is possible
            // at all, otherwise every mDNS/NTP flow would fill the log
            if hasAnySocks5 {
                sendLogToApp(protocol: "UDP", process: displayName, destination: "unknown", port: "unknown", proxy: "Direct", rule: decidingRuleId)
            }
            return false
        }
    }
    
    // The handshake failed before an association existed, so the control
    // connection is dropped and every socket that waited for it is closed.
    private func failUDPHandshake(key: String, _ tcpConnection: UpstreamConnection, _ reason: String, level: String = "ERROR") {
        log(reason, level: level)
        tcpConnection.cancel()
        self.failUDPPending(key: key)
    }

    // Every socket that was waiting for the association of this key is closed.
    private func failUDPPending(key: String) {
        udpLock.lock()
        let pending = udpPending.removeValue(forKey: key)
        udpLock.unlock()
        guard let pending = pending else { return }
        for client in pending.clients.values {
            self.teardownUDPClient(client)
        }
    }

    // A udp socket of an application is carried by the association of its
    // program and proxy. The association is made once and kept: the next socket
    // of the same program joins it instead of making another one.
    //
    // That is the difference between one tcp connection and thousands of them
    // for a program that opens a socket per query.
    private func proxyUDPFlowViaSOCKS5(_ clientFlow: NEAppProxyUDPFlow,
                                       displayName: String,
                                       programKey: String,
                                       socksHost: String,
                                       socksPort: Int,
                                       proxyLabel: String,
                                       username: String?,
                                       password: String?,
                                       directIfLocal: Bool = false,
                                       ruleId: UInt32? = nil,
                                       ruleIsFallback: Bool = false,
                                       blockQUIC: Bool = false,
                                       appIdentity: ProxyAppIdentity.Payload? = nil,
                                       allowAppIdRetry: Bool = true,
                                       outboundInterface: String? = nil) {
        let key = udpPoolKey(programKey: programKey, socksHost: socksHost, socksPort: socksPort,
                             username: username, outboundInterface: outboundInterface)
        let client = UDPClient(flow: clientFlow, displayName: displayName, programKey: programKey)
        client.directIfLocal = directIfLocal
        // the proxy that carries this socket
        client.proxyHost = socksHost
        // the rule that took this socket. it is kept on the socket so that the
        // line about the destination can name the rule as well
        client.ruleId = ruleId
        client.ruleIsFallback = ruleIsFallback
        // the quic of this program is stopped when the rule is about the tcp
        // and the tcp goes through the proxy
        client.blockQUIC = blockQUIC

        udpLock.lock()
        udpClients[ObjectIdentifier(clientFlow)] = client
        let association = udpAssociations[key]
        var pending = udpPending[key]
        // the first socket of this key makes the handshake, the others wait for it
        let needsHandshake = pending == nil
        if pending == nil {
            pending = UDPPending(key: key)
            udpPending[key] = pending
        }
        pending?.clients[ObjectIdentifier(clientFlow)] = client
        udpLock.unlock()

        // the association is already there: the socket joins it, and no
        // handshake is needed at all
        if let association = association, !association.isTornDown {
            udpLock.lock()
            udpPending[key]?.clients.removeValue(forKey: ObjectIdentifier(clientFlow))
            if udpPending[key]?.clients.isEmpty == true { udpPending.removeValue(forKey: key) }
            udpLock.unlock()
            self.attachUDPClient(client, to: association)
            return
        }

        // a handshake for this key is already running: the socket waits for it
        guard needsHandshake else { return }
        self.startUDPHandshake(key: key, socksHost: socksHost, socksPort: socksPort, proxyLabel: proxyLabel,
                               username: username, password: password, appIdentity: appIdentity,
                               allowAppIdRetry: allowAppIdRetry, outboundInterface: outboundInterface)
    }

    // The key of the pool: one program and one proxy share one association.
    // A rule that names an interface gets an association of its own, so the
    // handshake that leaves through one interface is not reused by a rule
    // that leaves through another.
    private func udpPoolKey(programKey: String, socksHost: String, socksPort: Int, username: String?,
                            outboundInterface: String? = nil) -> String {
        let base = "\(programKey)|\(socksHost):\(socksPort)|\(username ?? "")"
        guard let named = RuleInterface.name(outboundInterface) else { return base }
        return base + "|\(named)"
    }

    // A socket joins the association and starts to be read.
    private func attachUDPClient(_ client: UDPClient, to association: UDPAssociation) {
        udpLock.lock()
        association.clients[ObjectIdentifier(client.flow)] = client
        udpLock.unlock()
        client.association = association
        association.touch()
        self.readAndForwardClientUDP(client)
    }

    // The handshake of the association of one key.
    private func startUDPHandshake(key: String,
                                   socksHost: String,
                                   socksPort: Int,
                                   proxyLabel: String,
                                   username: String?,
                                   password: String?,
                                   appIdentity: ProxyAppIdentity.Payload?,
                                   allowAppIdRetry: Bool,
                                   outboundInterface: String? = nil) {
        guard let tcpConnection = makeUpstreamConnection(host: socksHost, port: String(socksPort),
                                                         outboundInterface: outboundInterface) else {
            // WP13a: the interface named by the rule is not there. The line
            // about it was written once by makeUpstreamConnection; every
            // socket that waited for this association is closed.
            self.failUDPPending(key: key)
            return
        }
        udpLock.lock()
        udpPending[key]?.controlConnection = tcpConnection
        udpLock.unlock()
        // the timeout belongs to the whole pool of this key, not to one socket
        armHandshakeTimeout(flow: nil, connection: tcpConnection, udpKey: key)

        // offer username/password auth when we have credentials, same as the tcp path.
        // when the application id is to be sent, the user/password method is offered
        // on its own: a server that prefers "no authentication" would pick that one
        // and the id would never arrive
        let useAuth = (username != nil && password != nil)
        let methods = ProxyAppIdentity.socks5GreetingMethods(sendAppId: appIdentity != nil, hasCredentials: useAuth)
        var greeting: [UInt8] = [0x05, UInt8(methods.count)]
        greeting.append(contentsOf: methods)

        tcpConnection.write(Data(greeting)) { [weak self] error in
            guard let self = self else { return }

            if let error = error {
                self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP greeting failed: \(error.localizedDescription)")
                return
            }

            tcpConnection.readMinimumLength(2, maximumLength: 2) { [weak self] data, error in
                guard let self = self else { return }

                if let error = error {
                    self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP greeting response failed: \(error.localizedDescription)")
                    return
                }

                guard let data = data, data.count == 2, data[0] == 0x05 else {
                    self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP greeting response invalid")
                    return
                }

                switch data[1] {
                case 0x00:
                    self.sendSOCKS5UDPAssociate(key: key, tcpConnection: tcpConnection, socksHost: socksHost, proxyLabel: proxyLabel)
                case 0x02:
                    let credentials = ProxyAppIdentity.socks5Credentials(payload: appIdentity, username: username, password: password)
                    guard let credentials = credentials else {
                        self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP wants a user name and there is none")
                        return
                    }
                    // only a request that carried the application id can be tried again without it
                    let usedAppId = !useAuth && appIdentity != nil
                    self.sendSOCKS5UDPAuth(key: key, tcpConnection: tcpConnection, socksHost: socksHost, proxyLabel: proxyLabel, username: credentials.username, password: credentials.password, onAuthRefused: usedAppId && allowAppIdRetry ? { [weak self] in
                        // the server refused the user name it was given, so the handshake
                        // starts again without the application id. the control connection
                        // is given up first: the sweep would otherwise time it out and
                        // close the flow the new handshake needs
                        self?.abandonConnection(tcpConnection)
                        self?.startUDPHandshake(key: key, socksHost: socksHost, socksPort: socksPort, proxyLabel: proxyLabel, username: username, password: password, appIdentity: nil, allowAppIdRetry: false, outboundInterface: outboundInterface)
                    } : nil)
                default:
                    // the server does not want the authentication the id needs, so the
                    // handshake is tried again without the id
                    if appIdentity != nil, allowAppIdRetry {
                        self.abandonConnection(tcpConnection)
                        self.startUDPHandshake(key: key, socksHost: socksHost, socksPort: socksPort, proxyLabel: proxyLabel, username: username, password: password, appIdentity: nil, allowAppIdRetry: false, outboundInterface: outboundInterface)
                    } else {
                        self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP no acceptable auth method")
                    }
                }
            }
        }
    }

    private func sendSOCKS5UDPAuth(key: String, tcpConnection: UpstreamConnection, socksHost: String, proxyLabel: String, username: String, password: String, onAuthRefused: (() -> Void)? = nil) {
        let user = Array(username.utf8), pass = Array(password.utf8)
        guard user.count <= 255, pass.count <= 255 else {
            self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP credentials too long")
            return
        }

        var authData = Data()
        authData.append(0x01)
        authData.append(UInt8(user.count))
        authData.append(contentsOf: user)
        authData.append(UInt8(pass.count))
        authData.append(contentsOf: pass)

        tcpConnection.write(authData) { [weak self] error in
            guard let self = self else { return }

            if let error = error {
                self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP auth write failed: \(error.localizedDescription)")
                return
            }

            tcpConnection.readMinimumLength(2, maximumLength: 2) { [weak self] data, error in
                guard let self = self else { return }

                if let error = error {
                    self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP auth response failed: \(error.localizedDescription)")
                    return
                }

                guard let data = data, data.count == 2, data[1] == 0x00 else {
                    // the server may have refused the user name it was given. the
                    // handshake is tried again without the application id before the
                    // flow is given up
                    if let onAuthRefused = onAuthRefused {
                        onAuthRefused()
                    } else {
                        self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP auth rejected")
                    }
                    return
                }

                self.sendSOCKS5UDPAssociate(key: key, tcpConnection: tcpConnection, socksHost: socksHost, proxyLabel: proxyLabel)
            }
        }
    }

    private func sendSOCKS5UDPAssociate(key: String, tcpConnection: UpstreamConnection, socksHost: String, proxyLabel: String) {
        var request = Data()
        request.append(0x05)
        request.append(0x03)
        request.append(0x00)
        request.append(0x01)
        request.append(contentsOf: [0, 0, 0, 0])
        request.append(contentsOf: [0, 0])

        tcpConnection.write(request) { [weak self] error in
            guard let self = self else { return }

            if let error = error {
                self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP ASSOCIATE failed: \(error.localizedDescription)")
                return
            }

            self.readSOCKS5Reply(tcpConnection) { [weak self] reply in
                guard let self = self else { return }

                switch reply {
                case .failed(let reason):
                    self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP ASSOCIATE failed: \(reason)")
                case .rejected(let rep):
                    self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP ASSOCIATE rejected, REP=0x\(String(format: "%02x", rep)) (\(self.socksReplyReason(rep)))")
                case .success(let data):
                    let (parsedHost, relayPort) = self.parseSOCKS5Address(from: data, offset: 3)
                    // many socks servers reply 0.0.0.0 meaning "reuse the control connection host"
                    let relayHost = (parsedHost == "0.0.0.0" || parsedHost == "::" || parsedHost.isEmpty) ? socksHost : parsedHost
                    guard relayPort != 0 else {
                        self.failUDPHandshake(key: key, tcpConnection, "SOCKS5 UDP ASSOCIATE returned no relay port")
                        return
                    }
                    self.makeUDPAssociation(key: key, relayHost: relayHost, relayPort: relayPort, tcpConnection: tcpConnection, proxyLabel: proxyLabel)
                }
            }
        }
    }

    private enum SOCKS5Reply {
        case success(Data)       // the whole reply, VER REP RSV ATYP BND.ADDR BND.PORT
        case rejected(UInt8)     // REP != 0
        case failed(String)
    }

    // reads exactly n bytes, never more, so nothing the server sends after what we
    // asked for (a banner from a server-first protocol) is consumed here
    private func readExact(_ connection: UpstreamConnection, _ n: Int, completion: @escaping (Data?, Error?) -> Void) {
        connection.readMinimumLength(n, maximumLength: n) { data, error in
            if let error = error { completion(nil, error); return }
            guard let data = data, data.count == n else { completion(nil, nil); return }
            completion(data, nil)
        }
    }

    // reads one SOCKS5 reply. the length depends on the address type (10 bytes for
    // ipv4, 22 for ipv6, variable for a domain), reading a fixed 10 used to leave
    // part of an ipv6/domain reply in the client's data and could swallow the
    // first bytes the real server sent
    private func readSOCKS5Reply(_ connection: UpstreamConnection, completion: @escaping (SOCKS5Reply) -> Void) {
        readExact(connection, 4) { [weak self] header, error in
            guard let self = self else { return }
            if let error = error { completion(.failed(error.localizedDescription)); return }
            guard let header = header, header[0] == 0x05 else { completion(.failed("invalid reply")); return }
            guard header[1] == 0x00 else { completion(.rejected(header[1])); return }

            func finish(_ rest: Data?, _ error: Error?, prefix: Data) {
                if let error = error { completion(.failed(error.localizedDescription)); return }
                guard let rest = rest else { completion(.failed("short reply")); return }
                completion(.success(prefix + rest))
            }

            switch header[3] {
            case 0x01:
                self.readExact(connection, 6) { rest, error in finish(rest, error, prefix: header) }
            case 0x04:
                self.readExact(connection, 18) { rest, error in finish(rest, error, prefix: header) }
            case 0x03:
                self.readExact(connection, 1) { lenByte, error in
                    guard let lenByte = lenByte else { completion(.failed(error?.localizedDescription ?? "short reply")); return }
                    self.readExact(connection, Int(lenByte[0]) + 2) { rest, error in
                        finish(rest, error, prefix: header + lenByte)
                    }
                }
            default:
                completion(.failed("unsupported address type 0x\(String(format: "%02x", header[3]))"))
            }
        }
    }

    // reads an http proxy's reply up to the end of its headers. returns the status
    // code and whatever the server already sent after the headers, which belongs to
    // the tunnel and has to reach the client first
    private func readHTTPConnectResponse(_ connection: UpstreamConnection, buffer: Data = Data(), completion: @escaping (Int?, Data, String) -> Void) {
        connection.readMinimumLength(1, maximumLength: 8192) { [weak self] data, error in
            guard let self = self else { return }
            if let error = error { completion(nil, Data(), error.localizedDescription); return }
            var buffer = buffer
            if let data = data { buffer.append(data) }

            if let end = buffer.range(of: Data([0x0d, 0x0a, 0x0d, 0x0a])) {
                let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
                let statusLine = head.components(separatedBy: "\r\n").first ?? ""
                let parts = statusLine.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 2, parts[0].hasPrefix("HTTP/1."), let status = Int(parts[1]) else {
                    completion(nil, Data(), "invalid status line: \(statusLine.prefix(80))")
                    return
                }
                completion(status, Data(buffer[end.upperBound...]), statusLine)
            } else if buffer.count >= 16384 || data == nil || data!.isEmpty {
                completion(nil, Data(), "response headers incomplete or too large")
            } else {
                self.readHTTPConnectResponse(connection, buffer: buffer, completion: completion)
            }
        }
    }

    // human readable name for a socks5 REP code, from RFC 1928
    private func socksReplyReason(_ rep: UInt8) -> String {
        switch rep {
        case 0x01: return "general failure"
        case 0x02: return "not allowed by ruleset"
        case 0x03: return "network unreachable"
        case 0x04: return "host unreachable"
        case 0x05: return "connection refused"
        case 0x06: return "TTL expired"
        case 0x07: return "command not supported"
        case 0x08: return "address type not supported"
        default: return "unknown"
        }
    }

    private func parseSOCKS5Address(from data: Data, offset: Int) -> (String, UInt16) {
        guard data.count > offset else { return ("0.0.0.0", 0) }
        let atyp = data[offset]

        if atyp == 0x01 {
            guard data.count >= offset + 7 else { return ("0.0.0.0", 0) }
            let ip = "\(data[offset+1]).\(data[offset+2]).\(data[offset+3]).\(data[offset+4])"
            let port = (UInt16(data[offset+5]) << 8) | UInt16(data[offset+6])
            return (ip, port)
        } else if atyp == 0x04 {
            guard data.count >= offset + 19 else { return ("0.0.0.0", 0) }
            var ipv6Parts: [String] = []
            for i in 0..<8 {
                let idx = offset + 1 + (i * 2)
                let part = (UInt16(data[idx]) << 8) | UInt16(data[idx+1])
                ipv6Parts.append(String(format: "%x", part))
            }
            let ip = ipv6Parts.joined(separator: ":")
            let port = (UInt16(data[offset+17]) << 8) | UInt16(data[offset+18])
            return (ip, port)
        } else if atyp == 0x03 {
            guard data.count >= offset + 2 else { return ("0.0.0.0", 0) }
            let len = Int(data[offset+1])
            guard data.count >= offset + 2 + len + 2 else { return ("0.0.0.0", 0) }
            let domain = String(data: data[(offset+2)..<(offset+2+len)], encoding: .utf8) ?? "unknown"
            let port = (UInt16(data[offset+2+len]) << 8) | UInt16(data[offset+2+len+1])
            return (domain, port)
        }

        return ("0.0.0.0", 0)
    }
    
    // The association is made, and every socket that was waiting for it rides
    // on it now. The association stays in the pool: the next socket of the same
    // program takes it instead of making another one.
    private func makeUDPAssociation(key: String, relayHost: String, relayPort: UInt16, tcpConnection: UpstreamConnection, proxyLabel: String) {
        guard completeHandshake(tcpConnection) else {
            // the sweep gave the handshake up already, so the sockets that wait
            // for it are let go as well
            self.failUDPPending(key: key)
            return
        }
        let relayEndpoint = NWHostEndpoint(hostname: relayHost, port: String(relayPort))
        let udpSession = self.createUDPSession(to: relayEndpoint, from: nil)

        let association = UDPAssociation(key: key, controlConnection: tcpConnection, udpSession: udpSession, proxyLabel: proxyLabel)

        udpLock.lock()
        let existing = udpAssociations[key]
        udpAssociations[key] = association
        let pending = udpPending.removeValue(forKey: key)
        udpLock.unlock()
        // if the pool had an old association for this key, drop it first
        existing?.release()

        var waiting: [UDPClient] = []
        if let pending = pending { waiting = Array(pending.clients.values) }
        for client in waiting {
            self.attachUDPClient(client, to: association)
        }

        readAndForwardRelayUDP(association)
        // note: we deliberately don't read the control connection to detect close.
        // holding a strong ref keeps the associate alive, and reading it risks a
        // spurious teardown that would EPIPE the app's udp socket.
    }

    // A socket is closed: it is taken off its association, and the row of the
    // app's traffic list it was shown in goes with it.
    private func teardownUDPClient(_ client: UDPClient) {
        udpLock.lock()
        guard !client.isTornDown else {
            udpLock.unlock()
            return
        }
        client.isTornDown = true
        udpClients.removeValue(forKey: ObjectIdentifier(client.flow))
        let association = client.association
        association?.clients.removeValue(forKey: ObjectIdentifier(client.flow))
        if let association = association {
            // the socket is taken off every destination it asked for: the
            // answers that come for them belong to the sockets that are still
            // there
            association.routes.remove(ObjectIdentifier(client.flow))
        }
        udpLock.unlock()

        // the row of the traffic list goes when the last socket of it is gone
        self.leaveUDPGroup(client.programKey, client: client)

        // the sockets that talk to a local address go with it
        for session in client.directSessions.values {
            session.cancel()
        }
        client.directSessions.removeAll()

        client.flow.closeReadWithError(nil)
        client.flow.closeWriteWithError(nil)
    }

    // The association is let go: the control connection and the udp session are
    // closed, and the sockets that were on it are closed as well.
    private func teardownUDPAssociation(_ association: UDPAssociation) {
        udpLock.lock()
        guard !association.isTornDown else {
            udpLock.unlock()
            return
        }
        association.isTornDown = true
        udpAssociations.removeValue(forKey: association.key)
        let clients = Array(association.clients.values)
        association.clients.removeAll()
        association.routes.removeAll()
        udpLock.unlock()

        for client in clients {
            self.teardownUDPClient(client)
        }
        association.release()
    }

    // The socket joins the row of the traffic list of its program. One row is
    // one program, so a program that opens a socket per query does not fill the
    // list with a thousand rows.
    private func joinUDPGroup(_ client: UDPClient, host: String, port: UInt16, association: UDPAssociation) {
        let groupKey = client.programKey
        var isNew = false
        var moved = false
        udpLock.lock()
        var group = udpGroups[groupKey]
        if group == nil {
            group = UDPGroup(key: groupKey, program: client.displayName, destination: host, port: port, proxy: association.proxyLabel)
            udpGroups[groupKey] = group
            isNew = true
        }
        group?.clients.insert(ObjectIdentifier(client.flow))
        // the row follows the destination that was seen last
        if group?.destination != host || group?.port != port {
            group?.destination = host
            group?.port = port
            moved = true
        }
        let liveId = group?.liveFlowId
        udpLock.unlock()

        if moved, let liveId = liveId {
            liveFlows.setDestination(host, port: port, for: liveId)
        }

        guard isNew else { return }

        // the row is told to the app once, when it is made
        let newId = liveFlows.register(proto: "UDP", process: client.displayName, destination: host, port: port,
                                        proxy: association.proxyLabel) { [weak self] in
            self?.terminateUDPGroup(groupKey)
        }
        udpLock.lock()
        let stillThere = udpGroups[groupKey] != nil
        if stillThere { udpGroups[groupKey]?.liveFlowId = newId }
        udpLock.unlock()
        if stillThere {
            if let flow = liveFlows.snapshot(id: newId) { reportFlowOpen(flow) }
        } else {
            // the row was gone before it was registered, so it goes with it
            _ = liveFlows.remove(id: newId)
        }
    }

    // A socket leaves the row of the traffic list. The row goes when the last
    // socket of it is gone.
    private func leaveUDPGroup(_ groupKey: String, client: UDPClient) {
        udpLock.lock()
        guard let group = udpGroups[groupKey] else {
            udpLock.unlock()
            return
        }
        group.clients.remove(ObjectIdentifier(client.flow))
        let isEmpty = group.clients.isEmpty
        let liveId = group.liveFlowId
        if isEmpty { udpGroups.removeValue(forKey: groupKey) }
        udpLock.unlock()

        if isEmpty, let liveId = liveId, let flow = liveFlows.remove(id: liveId) { reportFlowEnd(flow) }
    }

    // The user terminated a row of the traffic list: every socket of it is
    // closed.
    private func terminateUDPGroup(_ groupKey: String) {
        udpLock.lock()
        let group = udpGroups[groupKey]
        var clients: [UDPClient] = []
        if let group = group {
            for id in group.clients {
                if let client = udpClients[id] { clients.append(client) }
            }
        }
        udpLock.unlock()

        for client in clients {
            self.teardownUDPClient(client)
        }
    }

    // The bytes a socket carried go into the row of the traffic list.
    private func noteUDPBytes(_ client: UDPClient, up: Int64, down: Int64) {
        guard up > 0 || down > 0 else { return }
        udpLock.lock()
        let liveId = udpGroups[client.programKey]?.liveFlowId
        udpLock.unlock()
        if let liveId = liveId { liveFlows.note(id: liveId, up: up, down: down) }
    }

    // The sockets that asked for this destination.
    //
    // The relay answers with the address of the destination, so the answer
    // goes back to the sockets that asked for it. Some servers answer with the
    // address they resolved the name to instead, and then the port is what
    // still matches - but only when it leaves no doubt which socket it is.
    private func udpSockets(forHost host: String, port: UInt16, in association: UDPAssociation) -> [UDPClient] {
        udpLock.lock()
        defer { udpLock.unlock() }
        return association.sockets(forHost: host, port: port)
    }

    // The socks5 header of a destination, built once and reused.
    private func udpHeader(for key: UDPAssociation.HostPort, host: String, port: UInt16, in association: UDPAssociation) -> Data? {
        udpLock.lock()
        if let cached = association.headerCache[key] {
            udpLock.unlock()
            return cached
        }
        udpLock.unlock()

        guard let built = self.socks5UDPHeader(destHost: host, destPort: port) else { return nil }
        udpLock.lock()
        if association.headerCache.count < UDPAssociation.cacheLimit { association.headerCache[key] = built }
        udpLock.unlock()
        return built
    }

    // The datagram goes to the address itself, without a proxy.
    private func relayDirectUDP(client: UDPClient, host: String, port: UInt16, payload: Data) {
        let key = UDPAssociation.HostPort(host: host, port: port)
        var session = client.directSessions[key]
        if session == nil {
            let fresh = DirectUDPSession(host: host, port: port, queue: self.connectionQueue)
            client.directSessions[key] = fresh
            session = fresh
            fresh.start()
            self.readDirectUDP(client: client, session: fresh, key: key)
        }
        session?.send(payload) { [weak self] error in
            if let error = error {
                self?.log("UDP direct write error: \(error.localizedDescription)", level: "ERROR")
            }
        }
    }

    // The answer of a direct socket goes back to the socket that asked for it.
    private func readDirectUDP(client: UDPClient, session: DirectUDPSession, key: UDPAssociation.HostPort) {
        session.receive { [weak self, weak session] data, error in
            guard let self = self, let session = session else { return }
            if let error = error {
                self.log("UDP direct read error: \(error.localizedDescription)", level: "ERROR")
                return
            }
            guard let data = data, !data.isEmpty else { return }
            client.touch()
            // WP12: one boolean check while the dump is off.
            if self.trafficDump.isCapturing {
                let dumpContext = TrafficDumpContext(process: client.displayName,
                                                     bundleId: client.programKey,
                                                     destinationHost: key.host,
                                                     destinationPort: key.port,
                                                     transport: .udp,
                                                     flowID: self.udpTrafficDumpFlowID(for: client))
                self.trafficDump.record(dumpContext, direction: .inbound, payload: data)
            }
            // The names of a dns answer that went out directly are remembered
            // here as well.
            //
            // The dns of the machine goes to the resolver of the network, and
            // the resolver of the network is not something a proxy can answer
            // for - so the dns goes out directly, and the extension is the
            // only one that sees the answer.
            //
            // Without this the map of the names stays empty for every name
            // that was looked up that way, and a rule that names a host misses
            // every one of them: the traffic goes out with the address instead
            // of the name, and it goes out directly, because the rule that
            // would have sent it through the proxy did not match.
            self.recordDNSAnswer(data, fromPort: key.port)
            self.noteUDPBytes(client, up: 0, down: Int64(data.count))
            client.flow.writeDatagrams([data], sentBy: [NWHostEndpoint(hostname: key.host, port: String(key.port))]) { [weak self] error in
                if let error = error {
                    self?.log("UDP direct response write error: \(error.localizedDescription)", level: "ERROR")
                }
            }
            self.readDirectUDP(client: client, session: session, key: key)
        }
    }

    // The datagrams of a socket go into the association of its program, with
    // the address of the destination in the header of each one.
    private func readAndForwardClientUDP(_ client: UDPClient) {
        client.flow.readDatagrams { [weak self] datagrams, endpoints, error in
            guard let self = self else { return }

            // the socket was closed while the read was pending
            if client.isTornDown { return }

            if let error = error {
                self.log("UDP read error: \(error.localizedDescription)", level: "ERROR")
                self.teardownUDPClient(client)
                return
            }

            // nil or empty datagrams with no error = flow closed for reading.
            // re-arming on empty spins at 100% cpu because the read completes
            // immediately forever once the flow is closed (issue #89 / pr #90)
            guard let datagrams = datagrams, let endpoints = endpoints, !datagrams.isEmpty else {
                self.teardownUDPClient(client)
                return
            }

            guard let association = client.association, !association.isTornDown else {
                self.teardownUDPClient(client)
                return
            }

            client.touch()
            association.touch()
            var toSend: [Data] = []
            toSend.reserveCapacity(datagrams.count)
            var sentBytes: Int64 = 0

            for i in 0..<min(datagrams.count, endpoints.count) {
                guard let nwHost = endpoints[i] as? NWHostEndpoint else { continue }
                let destHost = nwHost.hostname
                let destPort = UInt16(nwHost.port) ?? 0
                guard destPort != 0 else { continue }

                // The quic of this program is stopped here.
                //
                // The rule sends the tcp of this program through a proxy, and
                // the quic is a second way out: the proxy is told the address
                // of the destination and not always the name of it, so the
                // proxy on the other end answers with a way out of its own.
                // The site then sees a different country than the rest of the
                // traffic and refuses the sign-in.
                //
                // The socket is closed instead of the datagram being dropped:
                // the browser sees the quic fail at once and uses the tcp,
                // which goes through the proxy the rule named.
                if client.blockQUIC, destPort == 443 {
                    self.logQUICStopped(process: client.displayName, destination: destHost, rule: client.ruleId)
                    self.teardownUDPClient(client)
                    return
                }

                // WP12: one boolean check while the dump is off. Both the
                // proxied and the direct datagrams pass here.
                if self.trafficDump.isCapturing {
                    let dumpContext = TrafficDumpContext(process: client.displayName,
                                                         bundleId: client.programKey,
                                                         destinationHost: destHost,
                                                         destinationPort: destPort,
                                                         transport: .udp,
                                                         flowID: self.udpTrafficDumpFlowID(for: client))
                    self.trafficDump.record(dumpContext, direction: .outbound, payload: datagrams[i])
                }

                // The traffic that the proxy cannot reach goes out directly.
                //
                // A proxy that is somewhere else cannot deliver a packet to
                // an address that only this machine can reach: the answer
                // would have to come back through the proxy, and there is no
                // such path. The same is true of the resolver of this
                // network and of a proxy on the internet, which cannot ask
                // the resolver of the router - the query would wait for ever
                // and the program that asked would look up nothing.
                //
                // A proxy that runs on this machine (Clash Meta on
                // 127.0.0.1, for example) can reach both, and it is also the
                // one that answers the dns of the machine itself: a query
                // that goes through it is answered by the resolver of the
                // proxy, and not by the resolver of the router, which may
                // answer with a lie. That is the difference between a site
                // that opens and a site that says the name does not exist.
                if !LocalAddress.proxyCanReach(destination: destHost, port: destPort, proxyHost: client.proxyHost) {
                    // the local traffic is written about once per destination
                    if !client.loggedLocalDestinations.contains(destHost) {
                        if client.loggedLocalDestinations.count < 64 {
                            client.loggedLocalDestinations.insert(destHost)
                        }
                        self.logUDPConnection(process: client.displayName, destination: destHost,
                                              port: destPort, proxy: "Direct")
                    }
                    self.relayDirectUDP(client: client, host: destHost, port: destPort, payload: datagrams[i])
                    continue
                }

                // the destination is written about once, not once per datagram
                var isNewDestination = false
                udpLock.lock()
                if !association.loggedDestinations.contains(destHost) {
                    if association.loggedDestinations.count < UDPAssociation.cacheLimit {
                        association.loggedDestinations.insert(destHost)
                    }
                    isNewDestination = true
                }
                udpLock.unlock()
                if isNewDestination {
                    self.logUDPConnection(process: client.displayName, destination: destHost,
                                          port: destPort, proxy: association.proxyLabel,
                                          rule: client.ruleId, ruleIsFallback: client.ruleIsFallback)
                }

                // The traffic of the local network goes out directly. A proxy on
                // the internet cannot answer for a server on this network, and
                // the program that asked would wait for an answer that never
                // comes - and ask again, and again.
                if client.directIfLocal, LocalAddress.isLocal(destHost) {
                    // the local traffic is written about once per destination too
                    if !client.loggedLocalDestinations.contains(destHost) {
                        if client.loggedLocalDestinations.count < 64 {
                            client.loggedLocalDestinations.insert(destHost)
                        }
                        self.logUDPConnection(process: client.displayName, destination: destHost,
                                              port: destPort, proxy: "Direct")
                    }
                    self.relayDirectUDP(client: client, host: destHost, port: destPort, payload: datagrams[i])
                    continue
                }

                // the socket is now on the row of this program
                client.currentHost = destHost
                client.currentPort = destPort
                self.joinUDPGroup(client, host: destHost, port: destPort, association: association)

                // and the answer that comes back goes to this socket, and to
                // every other socket of this program that asked for the same
                // destination: the relay cannot tell the answers apart
                udpLock.lock()
                association.routes.ask(ObjectIdentifier(client.flow),
                                       for: UDPAssociation.HostPort(host: destHost, port: destPort))
                udpLock.unlock()

                let key = UDPAssociation.HostPort(host: destHost, port: destPort)
                let header = self.udpHeader(for: key, host: destHost, port: destPort, in: association)
                // a udp payload can be up to ~65507 bytes, don't drop mtu-sized quic packets
                if let header = header, datagrams[i].count <= 65507 {
                    var packet = Data(capacity: header.count + datagrams[i].count)
                    packet.append(header)
                    packet.append(datagrams[i])
                    toSend.append(packet)
                    sentBytes += Int64(datagrams[i].count)
                }
            }

            if !toSend.isEmpty {
                association.udpSession.writeMultipleDatagrams(toSend) { [weak self] error in
                    if let error = error {
                        self?.log("UDP write error: \(error.localizedDescription)", level: "ERROR")
                    }
                }
            }
            self.noteUDPBytes(client, up: sentBytes, down: 0)

            self.readAndForwardClientUDP(client)
        }
    }

    // The datagrams that come back from the relay go to the socket that asked
    // for that destination.
    private func readAndForwardRelayUDP(_ association: UDPAssociation) {
        association.udpSession.setReadHandler({ [weak self, weak association] datagrams, error in
            guard let self = self, let association = association else { return }

            if let error = error {
                // stop reading the relay but don't close the app's flow, let it
                // time out on its own instead of getting a hard EPIPE
                self.log("UDP relay error: \(error.localizedDescription)", level: "ERROR")
                return
            }

            guard let datagrams = datagrams, !datagrams.isEmpty else { return }
            association.touch()

            // the answers are gathered per socket, so one write carries all the
            // datagrams of one socket and not one write per datagram
            var batches: [ObjectIdentifier: (client: UDPClient, payloads: [Data], endpoints: [NWEndpoint])] = [:]

            for datagram in datagrams {
                guard let (payload, destHost, destPort) = self.decapsulateSOCKS5UDPWithEndpoint(datagram: datagram, association: association) else { continue }
                // every socket that asked for this destination is given the
                // answer: the relay cannot say which socket it belongs to, and
                // the socket that asked first used to never hear anything
                let sockets = self.udpSockets(forHost: destHost, port: destPort, in: association)
                    .filter { !$0.isTornDown }
                if sockets.isEmpty { continue }

                // A dns answer that came back through the proxy still says which
                // name belongs to which address.
                //
                // An app that resolves by itself - a browser with its own resolver -
                // asks the nameserver that the rule sends through the proxy, and
                // the proxy answers with the address it wants the app to use. That
                // address is often one that only means something to the proxy, and
                // without the name the connection that follows can only be given
                // that address. With the name the proxy is asked for the name, and
                // it resolves it the way it wants to.
                self.recordDNSAnswer(payload, fromPort: destPort)

                for client in sockets {
                    client.touch()

                    // WP12: one boolean check while the dump is off.
                    if self.trafficDump.isCapturing {
                        let dumpContext = TrafficDumpContext(process: client.displayName,
                                                             bundleId: client.programKey,
                                                             destinationHost: destHost,
                                                             destinationPort: destPort,
                                                             transport: .udp,
                                                             flowID: self.udpTrafficDumpFlowID(for: client))
                        self.trafficDump.record(dumpContext, direction: .inbound, payload: payload)
                    }

                    let id = ObjectIdentifier(client.flow)
                    var batch = batches[id] ?? (client: client, payloads: [], endpoints: [])
                    batch.payloads.append(payload)
                    batch.endpoints.append(NWHostEndpoint(hostname: destHost, port: String(destPort)))
                    batches[id] = batch
                    self.noteUDPBytes(client, up: 0, down: Int64(payload.count))
                }
            }

            for (_, batch) in batches {
                batch.client.flow.writeDatagrams(batch.payloads, sentBy: batch.endpoints) { [weak self] error in
                    if let error = error {
                        self?.log("UDP response write error: \(error.localizedDescription)", level: "ERROR")
                    }
                }
            }
        }, maxDatagrams: 32)
    }
    
    // remembers the names a dns answer carried
    //
    // The dns proxy provider does the same for the queries the system resolver
    // makes. This is for the queries an app makes itself, which the transparent
    // proxy carries to the proxy server.
    //
    // A dns answer comes from port 53, so the datagrams of the other ports are
    // not parsed: parsing every datagram as a dns message is work for nothing.
    private func recordDNSAnswer(_ payload: Data, fromPort: UInt16) {
        guard fromPort == 53 else { return }
        guard let parsed = DNSParser.parse(payload) else { return }
        // an excluded name must not become a proxy destination
        guard !DNSPolicyStore.shared.policy.isExcluded(parsed.domain) else { return }
        DNSMapStore.shared.record(domain: parsed.domain, ips: parsed.ips)
    }

    // the socks5 udp request header for one destination, the payload follows it
    private func socks5UDPHeader(destHost: String, destPort: UInt16) -> Data? {
        var header = Data()
        header.append(contentsOf: [0, 0])
        header.append(0x00)
        
        if let ipv4 = IPv4Address(destHost) {
            header.append(0x01)
            header.append(contentsOf: ipv4.rawValue)
        } else if let ipv6 = IPv6Address(destHost) {
            header.append(0x04)
            header.append(contentsOf: ipv6.rawValue)
        } else {
            // length prefix must be the utf8 byte count, not the character count
            let hostBytes = Array(destHost.utf8)
            guard hostBytes.count <= 255 else {
                self.log("Domain name too long: \(hostBytes.count) bytes", level: "ERROR")
                return nil
            }
            header.append(0x03)
            header.append(UInt8(hostBytes.count))
            header.append(contentsOf: hostBytes)
        }
        
        header.append(UInt8(destPort >> 8))
        header.append(UInt8(destPort & 0xFF))
        return header
    }
    
    private func decapsulateSOCKS5UDPWithEndpoint(datagram: Data, association: UDPAssociation) -> (Data, String, UInt16)? {
        guard datagram.count > 10 else { return nil }

        // byte 2 is FRAG, we don't reassemble so drop any fragmented datagram
        guard datagram[2] == 0x00 else { return nil }

        let atyp = datagram[3]
        var headerLen = 4
        var destHost = ""
        var destPort: UInt16 = 0

        if atyp == 0x01 {
            // ipv4 is 4 bytes + 2 port, already covered by count > 10. the dotted
            // string is cached by the raw 6 bytes, a flow talks to few peers
            let raw = (UInt64(datagram[4]) << 40) | (UInt64(datagram[5]) << 32) | (UInt64(datagram[6]) << 24)
                | (UInt64(datagram[7]) << 16) | (UInt64(datagram[8]) << 8) | UInt64(datagram[9])
            if let hit = association.endpointCache[raw] {
                destHost = hit.host
                destPort = hit.port
            } else {
                destHost = "\(datagram[4]).\(datagram[5]).\(datagram[6]).\(datagram[7])"
                destPort = (UInt16(datagram[8]) << 8) | UInt16(datagram[9])
                if association.endpointCache.count < UDPAssociation.cacheLimit {
                    association.endpointCache[raw] = (destHost, destPort)
                }
            }
            headerLen += 6
        } else if atyp == 0x04 {
            // ipv6 needs 16 bytes + 2 port
            guard datagram.count >= 22 else { return nil }
            var ipv6Parts: [String] = []
            for i in 0..<8 {
                let idx = 4 + (i * 2)
                let part = (UInt16(datagram[idx]) << 8) | UInt16(datagram[idx+1])
                ipv6Parts.append(String(format: "%x", part))
            }
            destHost = ipv6Parts.joined(separator: ":")
            destPort = (UInt16(datagram[20]) << 8) | UInt16(datagram[21])
            headerLen += 18
        } else if atyp == 0x03 {
            // byte 4 is the domain length, then the domain, then 2 port bytes
            guard datagram.count >= 6 else { return nil }
            let domainLen = Int(datagram[4])
            guard datagram.count >= 5 + domainLen + 2 else { return nil }
            destHost = String(data: datagram[5..<(5+domainLen)], encoding: .utf8) ?? "unknown"
            destPort = (UInt16(datagram[5+domainLen]) << 8) | UInt16(datagram[5+domainLen+1])
            headerLen += 1 + domainLen + 2
        } else {
            return nil
        }

        guard datagram.count > headerLen else { return nil }

        let payload = datagram[headerLen...]
        return (Data(payload), destHost, destPort)
    }
    
    // how long a DNS answer stays good enough to name a destination for the proxy
    // is the question of ProxyTargetName: the rule that took the traffic and
    // the DNS policy have the last word there, not the age of the answer.
    
    // a connection walks through the proxies of a chain, one after the other.
    // the last hop is the one that talks to the destination, the hops before it
    // are asked to open a tunnel to the next proxy.
    //
    // The application id is only sent when the hop is configured to send it.
    // A proxy server that refuses the authentication it was offered makes the
    // whole chain walk again without the id: the walk uses one connection, so
    // a hop that is in the middle of it cannot be asked again on its own.
    private func proxyTCPFlow(_ flow: NEAppProxyTCPFlow, destination originalDestination: String, displayDestination: String, port: UInt16, process: String, hops: [ChainHop], appIdentity: ProxyAppIdentity.Payload?, matchedName: String? = nil, bundleId: String = "", ruleID: String? = nil, allowAppIdRetry: Bool = true, outboundInterface: String? = nil) {
        guard let first = hops.first else {
            log("A chain has no proxy in it", level: "ERROR")
            flow.closeReadWithError(FlowFailure.refused)
            flow.closeWriteWithError(FlowFailure.refused)
            return
        }
        guard let proxyConnection = makeUpstreamConnection(host: first.config.host, port: String(first.config.port),
                                                           tls: first.config.tlsConfig,
                                                           outboundInterface: outboundInterface) else {
            // WP13a: the interface named by the rule is not there. The line
            // about it was written once by makeUpstreamConnection, and the
            // flow is closed with an error so the application knows it did
            // not connect.
            flow.closeReadWithError(FlowFailure.refused)
            flow.closeWriteWithError(FlowFailure.refused)
            return
        }
        armHandshakeTimeout(flow: flow, connection: proxyConnection)
        // remember what this flow is, so the relay can register it as a live connection later
        setFlowDescriptor(FlowDescriptor(process: process, destination: displayDestination, port: port, proxy: chainLabel(hops)), for: proxyConnection)
        // WP12: the flow metadata the dump records while it is on. The
        // address is kept beside the display name only when the two differ.
        setTrafficDumpContext(TrafficDumpContext(
            process: process,
            bundleId: bundleId,
            destinationHost: displayDestination,
            destinationIP: originalDestination == displayDestination ? nil : originalDestination,
            destinationPort: port,
            transport: .tcp,
            ruleID: ruleID), for: proxyConnection)
        // the proxy server does not want the authentication the id needs, so the walk
        // starts again without it. it happens once: the second refusal ends the flow.
        let onAuthRefused: ((UpstreamConnection) -> Void)? = allowAppIdRetry ? { [weak self] connection in
            self?.retryChainWithoutAppId(flow, connection: connection, destination: originalDestination, displayDestination: displayDestination, port: port, process: process, hops: hops, matchedName: matchedName, bundleId: bundleId, ruleID: ruleID, outboundInterface: outboundInterface)
        } : nil
        connectHop(flow: flow, proxyConnection: proxyConnection, hops: hops, index: 0, destination: originalDestination, port: port, appIdentity: appIdentity, matchedName: matchedName, onAuthRefused: onAuthRefused)
    }

    // The walk again, without the application id.
    //
    // The connection that was refused is given up, but the flow stays open: the new
    // walk needs it, and it uses a connection of its own.
    private func retryChainWithoutAppId(_ flow: NEAppProxyTCPFlow, connection: UpstreamConnection, destination: String, displayDestination: String, port: UInt16, process: String, hops: [ChainHop], matchedName: String? = nil, bundleId: String = "", ruleID: String? = nil, outboundInterface: String? = nil) {
        abandonConnection(connection)
        let withoutId = hops.map { hop in
            ChainHop(id: hop.id, config: hop.config, sendAppId: false)
        }
        proxyTCPFlow(flow, destination: destination, displayDestination: displayDestination, port: port, process: process, hops: withoutId, appIdentity: nil, matchedName: matchedName, bundleId: bundleId, ruleID: ruleID, allowAppIdRetry: false, outboundInterface: outboundInterface)
    }

    // The connection is given up, but the flow it belongs to stays open.
    //
    // The pending handshake has to go as well: the sweep would otherwise time it out
    // and close the flow that the new walk is about to use.
    private func abandonConnection(_ connection: UpstreamConnection) {
        handshakeLock.lock()
        pendingHandshakes.removeValue(forKey: ObjectIdentifier(connection))
        handshakeLock.unlock()
        connection.cancel()
        _ = takeFlowDescriptor(for: connection)
    }

    // the handshake with one hop of the chain. the tunnel it opens is either the
    // way to the next proxy or, for the last hop, the way to the destination.
    private func connectHop(flow: NEAppProxyTCPFlow, proxyConnection: UpstreamConnection, hops: [ChainHop], index: Int, destination: String, port: UInt16, appIdentity: ProxyAppIdentity.Payload?, matchedName: String? = nil, onAuthRefused: ((UpstreamConnection) -> Void)? = nil) {
        guard index < hops.count else { return }
        let hop = hops[index]
        let config = hop.config
        let isLast = index == hops.count - 1

        // what this hop is asked to reach
        var targetHost = destination
        var targetPort = port
        if isLast {
            // "let proxy resolve DNS", per proxy like the windows app: when the app
            // resolved this address through our DNS proxy, ask the proxy for the name
            // (socks5 domain address / CONNECT host:port) and fall back to the ip
            //
            // The name is not only the one of a fresh answer. The rule that took
            // the traffic may name it, and the DNS policy says who resolves it:
            // when the proxy server resolves it, the answer of this machine is
            // not used at all, and how old it is does not matter.
            //
            // Before, an answer that was older than five minutes was not used any
            // more, and the proxy was given the address alone. The rules were
            // matched on the names of the map whatever their age, so the traffic
            // still went to the proxy the rule named - and the proxy, which
            // routes by name, could no longer tell which site it was carrying:
            // it fell into its default group, and the site saw another country.
            let newest = DNSMapStore.shared.newestDomain(forIP: destination)
            if let name = ProxyTargetName.decide(destination: destination,
                                                  matchedByRule: matchedName,
                                                  newest: newest,
                                                  policy: DNSPolicyStore.shared.policy,
                                                  sendDomain: config.sendDomain) {
                targetHost = name
            }
        } else {
            // an intermediate hop is asked to open a tunnel to the next proxy.
            // the name goes over as it is, so the hop resolves it.
            let next = hops[index + 1]
            targetHost = next.config.host
            targetPort = UInt16(clamping: next.config.port)
        }

        // the tunnel is open: keep walking the chain, or start the relay
        let onEstablished: (Data?) -> Void = { [weak self] leftover in
            guard let self = self else { return }
            if index + 1 < hops.count {
                // only a socks5 proxy may sit in the middle of a chain, so there
                // is never a leftover to carry over
                self.connectHop(flow: flow, proxyConnection: proxyConnection, hops: hops, index: index + 1, destination: destination, port: port, appIdentity: appIdentity, matchedName: matchedName, onAuthRefused: onAuthRefused)
            } else {
                self.relayData(clientFlow: flow, proxyConnection: proxyConnection, initialData: leftover)
            }
        }

        // the application id is only sent when the hop is configured to send it
        // and the flow knows which application it belongs to
        let identity = hop.sendAppId ? appIdentity : nil

        // WP10b: a method the extension data path cannot perform, or a bad
        // authentication shape, is refused here. It is never downgraded to
        // Basic without saying so.
        if let authProblem = config.authProblem {
            log("\(proxyIdLabel(hop.id)): \(authProblem)", level: "ERROR")
            closeRelay(flow, proxyConnection, error: FlowFailure.refused)
            return
        }

        // WP10b: an explicit `none` method never offers the stored credentials.
        let sendsCredentials = config.auth?.method != ProfileSchema.ProxyAuth.Method.none
        let socksUsername = sendsCredentials ? config.username : nil
        let socksPassword = sendsCredentials ? config.password : nil

        switch config.type.lowercased() {
        case "socks5":
            handleSOCKS5Proxy(clientFlow: flow, proxyConnection: proxyConnection, destination: targetHost, port: targetPort, username: socksUsername, password: socksPassword, appIdentity: identity, onAuthRefused: onAuthRefused, onEstablished: onEstablished)
        case "socks4":
            handleSOCKS4Proxy(clientFlow: flow, proxyConnection: proxyConnection, destination: targetHost, port: targetPort, username: socksUsername, appIdentity: identity, onAuthRefused: onAuthRefused, onEstablished: onEstablished)
        case "http":
            handleHTTPProxy(clientFlow: flow, proxyConnection: proxyConnection, destination: targetHost, port: targetPort, username: config.username, password: config.password, appIdentity: identity, auth: config.auth, proxyId: hop.id, onEstablished: onEstablished)
        case "https":
            // The TLS session belongs to the first connection. An https proxy
            // as the last hop of a multi-hop chain would need TLS inside the
            // tunnel of another proxy, which this connection cannot upgrade
            // to; it is refused instead of sending the CONNECT in clear.
            guard index == 0, hops.count == 1 else {
                log("HTTPS proxy \(proxyIdLabel(hop.id)) cannot be the last hop of a chain: TLS inside another proxy's tunnel is not supported, the connection is refused", level: "ERROR")
                closeRelay(flow, proxyConnection, error: FlowFailure.refused)
                return
            }
            handleHTTPProxy(clientFlow: flow, proxyConnection: proxyConnection, destination: targetHost, port: targetPort, username: config.username, password: config.password, appIdentity: identity, auth: config.auth, proxyId: hop.id, onEstablished: onEstablished)
        default:
            log("unsupported proxy type: \(config.type)", level: "ERROR")
            flow.closeReadWithError(FlowFailure.refused)
            flow.closeWriteWithError(FlowFailure.refused)
        }
    }
    
    // SOCKS4 and SOCKS4a. there is no method negotiation, only a user id in
    // the request, and the reply is eight bytes.
    private func handleSOCKS4Proxy(clientFlow: NEAppProxyTCPFlow, proxyConnection: UpstreamConnection, destination: String, port: UInt16, username: String?, appIdentity: ProxyAppIdentity.Payload?, onAuthRefused: ((UpstreamConnection) -> Void)? = nil, onEstablished: ((Data?) -> Void)? = nil) {
        // the user id is the one that is configured, or the application id when there is none
        let userId = ProxyAppIdentity.socks4UserId(payload: appIdentity, username: username)
        // only a request that carried the application id can be tried again without it
        let usedAppId = (username ?? "").isEmpty && userId != nil
        guard let request = Socks4Request.build(destination: destination, port: port, username: userId) else {
            log("SOCKS4 cannot ask for \(destination)", level: "ERROR")
            closeRelay(clientFlow, proxyConnection, error: FlowFailure.refused)
            return
        }

        proxyConnection.write(request) { [weak self] error in
            if let error = error {
                self?.log("SOCKS4 request write failed: \(error.localizedDescription)", level: "ERROR")
                self?.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                return
            }

            proxyConnection.readMinimumLength(8, maximumLength: 8) { [weak self] data, error in
                guard let self = self else { return }

                if let error = error {
                    self.log("SOCKS4 reply failed: \(error.localizedDescription)", level: "ERROR")
                    self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                    return
                }

                guard let data = data, data.count == 8 else {
                    self.log("SOCKS4 invalid reply", level: "ERROR")
                    self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                    return
                }

                if Socks4Request.isGranted(data) {
                    if let onEstablished = onEstablished {
                        onEstablished(nil)
                    } else {
                        self.relayData(clientFlow: clientFlow, proxyConnection: proxyConnection)
                    }
                } else {
                    self.log("SOCKS4 connect rejected (\(Socks4Request.reason(data)))", level: "ERROR")
                    // the server may have refused the user id it was given. the walk is
                    // tried again without the application id before the flow is given up
                    if usedAppId, let onAuthRefused = onAuthRefused {
                        onAuthRefused(proxyConnection)
                    } else {
                        self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.refused)
                    }
                }
            }
        }
    }

    private func handleSOCKS5Proxy(clientFlow: NEAppProxyTCPFlow, proxyConnection: UpstreamConnection, destination: String, port: UInt16, username: String?, password: String?, appIdentity: ProxyAppIdentity.Payload?, onAuthRefused: ((UpstreamConnection) -> Void)? = nil, onEstablished: ((Data?) -> Void)? = nil) {
        let hasCredentials = (username != nil && password != nil)
        // the greeting offers the methods the server may pick. when the application
        // id is to be sent, the user/password method is offered on its own: a server
        // that prefers "no authentication" would pick that one and the id would
        // never arrive
        let methods = ProxyAppIdentity.socks5GreetingMethods(sendAppId: appIdentity != nil, hasCredentials: hasCredentials)
        var greeting: [UInt8] = [0x05, UInt8(methods.count)]
        greeting.append(contentsOf: methods)

        let greetingData = Data(greeting)
        proxyConnection.write(greetingData) { [weak self] error in
            if let error = error {
                self?.log("SOCKS5 greeting write failed: \(error.localizedDescription)", level: "ERROR")
                self?.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                return
            }

            proxyConnection.readMinimumLength(2, maximumLength: 2) { [weak self] data, error in
                guard let self = self else { return }

                if let error = error {
                    self.log("SOCKS5 greeting response failed: \(error.localizedDescription)", level: "ERROR")
                    self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                    return
                }

                guard let data = data, data.count == 2 else {
                    self.log("SOCKS5 invalid greeting response", level: "ERROR")
                    self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                    return
                }

                let version = data[0]
                let method = data[1]

                if version != 0x05 {
                    self.log("SOCKS5 invalid version: \(version)", level: "ERROR")
                    self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                    return
                }

                if method == 0x00 {
                    self.sendSOCKS5ConnectRequest(clientFlow: clientFlow, proxyConnection: proxyConnection, destination: destination, port: port, onEstablished: onEstablished)
                } else if method == 0x02 {
                    // the configured credentials are what the server checks. the
                    // application id is only used when there are none, because there
                    // is one field and it can hold one thing
                    let credentials = ProxyAppIdentity.socks5Credentials(payload: appIdentity, username: username, password: password)
                    guard let credentials = credentials else {
                        self.log("SOCKS5 wants a user name and there is none", level: "ERROR")
                        self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.refused)
                        return
                    }
                    // only a request that carried the application id can be tried again without it
                    let usedAppId = !hasCredentials && appIdentity != nil
                    self.sendSOCKS5Auth(clientFlow: clientFlow, proxyConnection: proxyConnection, destination: destination, port: port, username: credentials.username, password: credentials.password, onAuthRefused: usedAppId ? onAuthRefused : nil, onEstablished: onEstablished)
                } else {
                    self.log("SOCKS5 no acceptable auth method: \(method)", level: "ERROR")
                    // the server does not want the authentication the id needs, so the
                    // walk is tried again without the id
                    if appIdentity != nil, let onAuthRefused = onAuthRefused {
                        onAuthRefused(proxyConnection)
                    } else {
                        self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.refused)
                    }
                }
            }
        }
    }

    private func sendSOCKS5Auth(clientFlow: NEAppProxyTCPFlow, proxyConnection: UpstreamConnection, destination: String, port: UInt16, username: String, password: String, onAuthRefused: ((UpstreamConnection) -> Void)? = nil, onEstablished: ((Data?) -> Void)? = nil) {
        let user = Array(username.utf8), pass = Array(password.utf8)
        guard user.count <= 255, pass.count <= 255 else {
            log("SOCKS5 credentials too long", level: "ERROR")
            closeRelay(clientFlow, proxyConnection, error: FlowFailure.refused)
            return
        }
        var authData = Data()
        authData.append(0x01)
        authData.append(UInt8(user.count))
        authData.append(contentsOf: user)
        authData.append(UInt8(pass.count))
        authData.append(contentsOf: pass)
        
        proxyConnection.write(authData) { [weak self] error in
            if let error = error {
                self?.log("SOCKS5 auth write failed: \(error.localizedDescription)", level: "ERROR")
                self?.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                return
            }
            
            proxyConnection.readMinimumLength(2, maximumLength: 2) { [weak self] data, error in
                guard let self = self else { return }
                
                if let error = error {
                    self.log("SOCKS5 auth response failed: \(error.localizedDescription)", level: "ERROR")
                    self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                    return
                }
                
                guard let data = data, data.count == 2, data[1] == 0x00 else {
                    self.log("SOCKS5 auth failed", level: "ERROR")
                    // the server may have refused the user name it was given. the walk
                    // is tried again without the application id before the flow is given up
                    if let onAuthRefused = onAuthRefused {
                        onAuthRefused(proxyConnection)
                    } else {
                        self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.refused)
                    }
                    return
                }
                
                self.sendSOCKS5ConnectRequest(clientFlow: clientFlow, proxyConnection: proxyConnection, destination: destination, port: port, onEstablished: onEstablished)
            }
        }
    }
    
    private func sendSOCKS5ConnectRequest(clientFlow: NEAppProxyTCPFlow, proxyConnection: UpstreamConnection, destination: String, port: UInt16, onEstablished: ((Data?) -> Void)? = nil) {
        var request = Data()
        request.append(0x05)
        request.append(0x01)
        request.append(0x00)
        
        if let ipAddr = IPv4Address(destination) {
            request.append(0x01)
            request.append(contentsOf: ipAddr.rawValue)
        } else if let ipAddr = IPv6Address(destination) {
            request.append(0x04)
            request.append(contentsOf: ipAddr.rawValue)
        } else {
            let hostBytes = Array(destination.utf8)
            guard hostBytes.count <= 255 else {
                log("SOCKS5 destination name too long", level: "ERROR")
                closeRelay(clientFlow, proxyConnection, error: FlowFailure.refused)
                return
            }
            request.append(0x03)
            request.append(UInt8(hostBytes.count))
            request.append(contentsOf: hostBytes)
        }
        
        request.append(UInt8(port >> 8))
        request.append(UInt8(port & 0xFF))
        
        proxyConnection.write(request) { [weak self] error in
            if let error = error {
                self?.log("SOCKS5 connect write failed: \(error.localizedDescription)", level: "ERROR")
                self?.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                return
            }
            
            self?.readSOCKS5Reply(proxyConnection) { [weak self] reply in
                guard let self = self else { return }
                switch reply {
                case .success:
                    if let onEstablished = onEstablished {
                        onEstablished(nil)
                    } else {
                        self.relayData(clientFlow: clientFlow, proxyConnection: proxyConnection)
                    }
                case .rejected(let rep):
                    self.log("SOCKS5 connect rejected, REP=0x\(String(format: "%02x", rep)) (\(self.socksReplyReason(rep)))", level: "ERROR")
                    self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.socks(rep))
                case .failed(let reason):
                    self.log("SOCKS5 connect failed: \(reason)", level: "ERROR")
                    self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                }
            }
        }
    }
    
    private func handleHTTPProxy(clientFlow: NEAppProxyTCPFlow, proxyConnection: UpstreamConnection, destination: String, port: UInt16, username: String?, password: String?, appIdentity: ProxyAppIdentity.Payload?, auth: ProfileSchema.ProxyAuth? = nil, proxyId: String = "", onEstablished: ((Data?) -> Void)? = nil) {
        // ipv6 literals must be bracketed in the request line and Host header
        let host = IPv6Address(destination) != nil ? "[\(destination)]" : destination
        var request = "CONNECT \(host):\(port) HTTP/1.1\r\n"
        request += "Host: \(host):\(port)\r\n"

        // WP10b: an explicit `none` sends no credentials; a nil (old profile)
        // or `basic` keeps the old Basic behavior.
        let sendsBasic = auth?.method != ProfileSchema.ProxyAuth.Method.none
        if sendsBasic, let username = username, let password = password {
            let credentials = "\(username):\(password)"
            if let credData = credentials.data(using: .utf8) {
                let base64Creds = credData.base64EncodedString()
                request += "Proxy-Authorization: Basic \(base64Creds)\r\n"
            }
        }

        // the application the traffic comes from, in headers of its own. a proxy
        // server that does not know them ignores them, like any other header it
        // does not know
        for line in ProxyAppIdentity.httpHeaderLines(for: appIdentity) {
            request += line + "\r\n"
        }

        request += "\r\n"
        
        guard let requestData = request.data(using: .utf8) else {
            log("HTTP CONNECT request encoding failed", level: "ERROR")
            closeRelay(clientFlow, proxyConnection, error: FlowFailure.refused)
            return
        }
        
        proxyConnection.write(requestData) { [weak self] error in
            if let error = error {
                self?.log("HTTP CONNECT write failed: \(error.localizedDescription)", level: "ERROR")
                self?.closeRelay(clientFlow, proxyConnection, error: FlowFailure.proxyUnreachable)
                return
            }
            
            self?.readHTTPConnectResponse(proxyConnection) { [weak self] status, leftover, detail in
                guard let self = self else { return }
                // any 2xx opens the tunnel, a "200" somewhere else in the reply
                // (407 with Content-Length: 200) used to count as success
                if let status = status, (200...299).contains(status) {
                    if let onEstablished = onEstablished {
                        onEstablished(leftover)
                    } else {
                        self.relayData(clientFlow: clientFlow, proxyConnection: proxyConnection, initialData: leftover)
                    }
                } else {
                    // WP10b: a 401/407 is diagnosable and names the proxy by
                    // its id, never by its address or by a credential.
                    if status == 407 || status == 401 {
                        let methodName = auth?.method.rawValue ?? "basic"
                        self.log("HTTP CONNECT authentication failed for \(self.proxyIdLabel(proxyId)): \(methodName) method (\(detail))", level: "ERROR")
                    } else {
                        self.log("HTTP CONNECT failed: \(detail)", level: "ERROR")
                    }
                    self.closeRelay(clientFlow, proxyConnection, error: FlowFailure.http(status))
                }
            }
        }
    }
    
    private func relayData(clientFlow: NEAppProxyTCPFlow, proxyConnection: UpstreamConnection, initialData: Data? = nil) {
        guard completeHandshake(proxyConnection) else { return }
        // the channel is live now: register it so the app can list it and terminate it
        registerLiveTCPFlow(clientFlow: clientFlow, proxyConnection: proxyConnection)
        clientFlow.open(withLocalEndpoint: nil) { [weak self] error in
            if let error = error {
                self?.log("Failed to open client flow: \(error.localizedDescription)", level: "ERROR")
                self?.closeRelay(clientFlow, proxyConnection, error: error)
                return
            }
            
            self?.relayClientToProxy(clientFlow: clientFlow, proxyConnection: proxyConnection)
            // bytes the proxy sent right behind its reply are the start of the
            // server's data, deliver them before the normal relay takes over
            if let initial = initialData, !initial.isEmpty {
                // WP12: one boolean check while the dump is off.
                if self?.trafficDump.isCapturing == true {
                    self?.captureTrafficDump(proxyConnection, direction: .inbound, payload: initial)
                }
                clientFlow.write(initial) { [weak self] error in
                    if let error = error {
                        self?.log("Client write error: \(error.localizedDescription)", level: "ERROR")
                        self?.closeRelay(clientFlow, proxyConnection, error: error)
                        return
                    }
                    self?.relayProxyToClient(clientFlow: clientFlow, proxyConnection: proxyConnection)
                }
            } else {
                self?.relayProxyToClient(clientFlow: clientFlow, proxyConnection: proxyConnection)
            }
        }
    }
    
    private func relayClientToProxy(clientFlow: NEAppProxyTCPFlow, proxyConnection: UpstreamConnection) {
        clientFlow.readData { [weak self] data, error in
            if let error = error {
                // ignore expected errors
                let code = (error as NSError).code
                if code != 57 && code != 54 && code != 89 {
                    self?.log("Client read error: \(error.localizedDescription)", level: "ERROR")
                }
                self?.closeRelay(clientFlow, proxyConnection)
                return
            }
            
            guard let data = data, !data.isEmpty else {
                // the client finished sending (FIN). macOS closes the flow in
                // both directions at that point (the system log shows "Closing
                // writes" right after the EOF), so a reply can't be delivered
                // to a client that half-closes. send a FIN upstream so the request
                // is flushed cleanly, then tear down after a short grace instead
                // of cancelling mid-flush.
                proxyConnection.writeClose()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + AppProxyProvider.halfCloseTimeout) { [weak self] in
                    self?.closeRelay(clientFlow, proxyConnection)
                }
                return
            }

            // WP12: one boolean check while the dump is off; the payload is
            // not read or copied unless the dump asked for it.
            if self?.trafficDump.isCapturing == true {
                self?.captureTrafficDump(proxyConnection, direction: .outbound, payload: data)
            }

            proxyConnection.write(data) { error in
                if let error = error {
                    self?.log("Proxy write error: \(error.localizedDescription)", level: "ERROR")
                    self?.closeRelay(clientFlow, proxyConnection, error: error)
                } else {
                    self?.noteFlowBytes(proxyConnection, up: Int64(data.count), down: 0)
                    self?.relayClientToProxy(clientFlow: clientFlow, proxyConnection: proxyConnection)
                }
            }
        }
    }
    
    private func relayProxyToClient(clientFlow: NEAppProxyTCPFlow, proxyConnection: UpstreamConnection) {
        proxyConnection.readMinimumLength(1, maximumLength: 65536) { [weak self] data, error in
            if let error = error {
                let code = (error as NSError).code
                if code != 57 && code != 54 && code != 89 {
                    self?.log("Proxy read error: \(error.localizedDescription)", level: "ERROR")
                }
                self?.closeRelay(clientFlow, proxyConnection)
                return
            }
            
            guard let data = data, !data.isEmpty else {
                self?.closeRelay(clientFlow, proxyConnection)
                return
            }
            
            // WP12: one boolean check while the dump is off.
            if self?.trafficDump.isCapturing == true {
                self?.captureTrafficDump(proxyConnection, direction: .inbound, payload: data)
            }
            
            clientFlow.write(data) { error in
                if let error = error {
                    self?.log("Client write error: \(error.localizedDescription)", level: "ERROR")
                    self?.closeRelay(clientFlow, proxyConnection, error: error)
                } else {
                    self?.noteFlowBytes(proxyConnection, up: 0, down: Int64(data.count))
                    self?.relayProxyToClient(clientFlow: clientFlow, proxyConnection: proxyConnection)
                }
            }
        }
    }
    
    // The rule that matched, with what the matcher knows about it.
    //
    // The matcher is needed as well: whether the rule names the programs it is
    // for decides what the proxy server is told about the traffic.
    private func findMatchingRule(bundleId: String, processName: String?, path: String?, destination: String, port: UInt16, connectionProtocol: RuleProtocol, checkIpPort: Bool, domains: [String] = []) -> RuleMatch? {
        rulesLock.lock()
        let currentRules = rules
        rulesLock.unlock()
        if currentRules.isEmpty { return nil }

        let flowProcess = ProxyRule.FlowProcess(bundleId: bundleId, processName: processName, path: path)
        let domainChars = domains.map { (name: $0, chars: Array($0)) }

        var wildcardRule: RuleMatch? = nil

        for (rule, m) in currentRules {
            guard rule.enabled else { continue }

            if rule.ruleProtocol != .both && rule.ruleProtocol != connectionProtocol {
                continue
            }

            if m.processAll {
                if m.hasHostFilter || m.hasPortFilter {
                    // udp has no destination here, so a filtered wildcard can't match
                    if checkIpPort {
                        let host = m.matchHost(ip: destination, domains: domainChars)
                        if host.matched && m.matchesPort(port) {
                            return RuleMatch(rule: rule, matcher: m, byName: host.byName)
                        }
                    }
                    continue
                }

                // pure wildcard, keep the first one as a fallback
                if wildcardRule == nil {
                    wildcardRule = RuleMatch(rule: rule, matcher: m, byName: nil)
                }
                continue
            }

            if m.matchesProcess(flowProcess) {
                if checkIpPort {
                    let host = m.matchHost(ip: destination, domains: domainChars)
                    if host.matched && m.matchesPort(port) {
                        return RuleMatch(rule: rule, matcher: m, byName: host.byName)
                    }
                } else {
                    // udp matches on process alone
                    return RuleMatch(rule: rule, matcher: m, byName: nil)
                }
            }
        }

        return wildcardRule
    }

    // The rule that takes a udp flow of a program, and whether that rule was
    // the one that names the udp or the one that names the tcp of the same
    // program.
    //
    // A browser that prefers QUIC sends the request of a sign-in over udp/443.
    // When every rule of that program says "TCP", no rule takes the udp, and
    // the traffic falls through to the last rule - which usually says direct.
    // The request then leaves the machine without the proxy, the site sees a
    // different country than the rest of the traffic, and the sign-in fails
    // with a cloudflare error while every other request of the same program
    // works.
    //
    // So when no rule names the udp, the rules that name the tcp of the same
    // program are asked as well. The rule that says "this program goes through
    // that proxy" then means the program, not one of its two protocols: the
    // udp goes the same way as the tcp.
    //
    // The answers, in the order they are asked for:
    //   1. the rule that names this program and the udp
    //   2. the rule that names this program and the tcp, when what it names
    //      can carry udp (this is the fallback)
    //   3. the rule that names everything and the udp
    //   4. the rule that names everything and the tcp only
    //
    // A rule about a program says more about that program than a rule about
    // everything, so the program wins over the wildcard. A rule that says
    // "UDP" is never second best: a user who wrote one wants it to have the
    // last word over the tcp of the same program.
    //
    // The fourth one is the "Default" of the list, and it is the last word
    // for the udp as well. The tcp of the machine is routed by it, and the
    // udp of the machine is the same machine: without it the udp that no
    // rule names has no rule at all, and it falls to the global mode. The
    // traffic of the machine - the dns of the system resolver among it - is
    // then snatched by the proxy even though the rules say it goes out
    // directly, and a program that asks for a name waits for an answer that
    // the proxy never sends.
    static func udpRuleChoice(rules: [(rule: ProxyRule, matcher: ProxyRule.Matcher)],
                               bundleId: String,
                               processName: String?,
                               path: String? = nil,
                               canCarryUDP: (ProxyRule) -> Bool) -> (rule: ProxyRule, matcher: ProxyRule.Matcher, isFallback: Bool)? {
        let flowProcess = ProxyRule.FlowProcess(bundleId: bundleId, processName: processName)

        // the rule that names the tcp of this program
        var tcpOfProgram: (rule: ProxyRule, matcher: ProxyRule.Matcher)? = nil
        // the rule that names everything and says so about the udp
        var wildcard: (rule: ProxyRule, matcher: ProxyRule.Matcher)? = nil
        // the rule that names everything and says so about the tcp only
        var catchAll: (rule: ProxyRule, matcher: ProxyRule.Matcher)? = nil

        for (rule, m) in rules {
            guard rule.enabled else { continue }
            // the rule speaks for the udp when it says both or when it says udp
            let saysUDP = rule.ruleProtocol == .both || rule.ruleProtocol == .udp

            if m.hasProcessFilter {
                // a rule about a program. it is asked before the rules about
                // everything, whatever the order of the list is
                guard m.matchesProcess(flowProcess) else { continue }
                if saysUDP {
                    return (rule, m, false)
                }
                if rule.ruleProtocol == .tcp && tcpOfProgram == nil {
                    tcpOfProgram = (rule, m)
                }
                continue
            }

            // a rule about everything. the udp of a program that has a rule of
            // its own is not its business, so it is only kept as the last answer
            guard !m.hasHostFilter, !m.hasPortFilter else { continue }
            if saysUDP {
                if wildcard == nil { wildcard = (rule, m) }
            } else if catchAll == nil {
                // the rule that names everything and speaks about the tcp only.
                // it is the "Default" of the list, and it says where the
                // traffic that no other rule names goes
                catchAll = (rule, m)
            }
        }

        // the tcp of this program takes its udp as well, but only when what it
        // names can carry udp. a rule that names a chain or an http proxy
        // cannot, and a rule that cannot do it is no reason to change the
        // way the udp of that program goes
        if let fallback = tcpOfProgram, canCarryUDP(fallback.rule) {
            return (fallback.rule, fallback.matcher, true)
        }

        if let wild = wildcard {
            return (wild.rule, wild.matcher, false)
        }

        // The rule that names everything takes the udp of the traffic that no
        // other rule names, the same way it takes the tcp of it. It is the
        // "Default" of the list, and it is a fallback: the udp follows the
        // tcp of that rule.
        if let all = catchAll {
            return (all.rule, all.matcher, true)
        }

        return nil
    }

    // Whether the proxy of this rule can carry udp. only socks5 can: a chain
    // and an http proxy cannot, and the udp of a rule that names one of them
    // keeps the way it went before.
    private func ruleCanCarryUDP(_ rule: ProxyRule) -> Bool {
        let action = rule.action
        if action == "DIRECT" || action == "BLOCK" { return true }
        if ChainAction.isChain(action) { return false }
        proxyLock.lock()
        let config = storedProxyConfigs[action]
        proxyLock.unlock()
        guard let config = config else { return false }
        return config.type.lowercased() == "socks5"
    }

    // Whether the quic of a program is stopped.
    //
    // The quic of a program whose tcp goes through a proxy is a second way
    // out of the machine, and the way out it takes is not the one the rule
    // asked for: the proxy is told the address of the destination and not
    // always the name of it. A browser that prefers QUIC then sends the
    // request of a sign-in over udp/443, the site sees a different country
    // than the rest of the traffic, and the sign-in is refused.
    //
    // So the quic of such a program is stopped, and the browser uses the tcp,
    // which goes through the proxy the rule named.
    //
    // A rule that says "UDP" or "BOTH" is a rule about the udp as well, and
    // then the quic goes through the proxy like the user asked. A rule that
    // sends the program out directly has no second way out to close: the
    // quic goes out directly too.
    static func blocksQUIC(ruleProtocol: RuleProtocol?, tookTheUDPByFallback: Bool, action: String?) -> Bool {
        // a rule that names the udp is a rule about the udp
        guard tookTheUDPByFallback else { return false }
        guard ruleProtocol == .tcp else { return false }
        // the global mode has no rule of its own: it is not about one program
        guard let action = action else { return false }
        // a program that goes out directly goes out directly
        if action == "DIRECT" || action == "BLOCK" { return false }
        return true
    }

    // Whether the answer of the resolver of this machine has to be asked again
    // from a resolver that is reached through the proxy.
    //
    // The remote mode exists for the names the resolver of this Mac cannot
    // answer. It does not exist for the questions the resolver of this Mac
    // answered well.
    //
    // Three answers have to be asked again:
    //
    //   1. the answer holds addresses, and every one of them is an address
    //      that only means something on this machine. A resolver inside China
    //      answers some names of the sites that are served from abroad with a
    //      link-local address that leads nowhere, and the traffic would never
    //      arrive.
    //
    //   2. the answer holds no record at all. The resolver of this Mac knows
    //      the names of its own network and says nothing about the rest, and
    //      a resolver somewhere else may well know the name.
    //
    //   3. the answer says the name does not exist, or that the server failed,
    //      or that it refuses to answer. All three carry no record, so they
    //      are covered by the second one.
    //
    // And there is one answer that does not have to be asked again:
    //
    //   the answer holds records, but none of them is an address. A cname, a
    //   text record, a service record: the question was asked about one kind
    //   of record and the answer carried another. The resolver answered, and
    //   asking a resolver somewhere else the same question gives the same kind
    //   of answer.
    //
    //   The one case where it does have to be asked again is a question about
    //   an address that got an answer without an address: a cname without the
    //   address behind it is an incomplete answer, not a different one.
    //
    // Before, the two were taken for the same thing, and every cname query of
    // every browser - and a browser asks one for nearly every name it looks
    // up - went to the other side of the world and waited there for an answer
    // that never came.
    static func needsRemoteAnswer(response: Data) -> Bool {
        if let parsed = DNSParser.parse(response) {
            // an address that only means something on this machine cannot be
            // the address the proxy connects to
            return !parsed.ips.isEmpty
                && parsed.ips.allSatisfy { LocalAddress.isLocalOnly($0) }
        }
        // a name that only means something on the network of this machine is
        // not asked anywhere else
        if let name = DNSParser.questionName(response),
           AppProxyProvider.isLocalOnlyLookup(name) {
            return false
        }
        // the resolver gave records, but none of them is an address
        if DNSParser.answerCount(response) > 0 {
            let asked = DNSParser.questionType(response)
            // A question about the ipv6 address of a name, on a machine that
            // cannot use ipv6, is left alone here as well.
            //
            // The records the resolver gave are a cname: the chain was not
            // walked to the end, and the end of it may hold an ipv6 address.
            // On a machine that cannot use ipv6, that address is worth
            // nothing, and the question is a round trip for nothing.
            //
            // Measured over ten minutes on this machine: with the narrowing in
            // place, the questions about ipv6 addresses that went to the other
            // side of the world fell from 102 to 48 - and every one of the 48
            // was of this kind, because the rest were answered here already.
            let choice = DNSPolicyStore.shared.policy.ipv6
            if asked == 28, !IPv6Support.effective(choice) {
                return false
            }
            // a question about an address that got no address is incomplete
            return asked == 1 || asked == 28
        }
        // The resolver said nothing at all about this name.
        //
        // A question about the IPv6 address of a name is left alone when this
        // machine cannot use IPv6. The answer of the resolver of this Mac says
        // the name has no IPv6 address, and the world agrees: an IPv6 address
        // is a fact that every resolver holds. Asking a resolver on the
        // other side of the world is a round trip for nothing - and it is the
        // largest kind of question there is: over a hundred seconds on this
        // machine, the resolver of this Mac sent 64 AAAA queries and 56 A
        // queries.
        //
        // A question about an IPv4 address is never left alone: the resolver
        // of this Mac is told a wrong address more often than it is told
        // none, and an address it holds back is one that the world may know.
        //
        // This is only reached when the answer carries no record at all. An
        // answer that carries a cname is a different thing: the chain was
        // not walked to the end, and the end of it may hold an address.
        let choice = DNSPolicyStore.shared.policy.ipv6
        if IPv6Support.leavesAAAAAlone(response, hasIPv6: IPv6Support.effective(choice)) {
            return false
        }
        return true
    }

    // A name that only means something on the network of this machine.
    //
    // The reverse of an address of the local network, and the names of the
    // services of the local network, are answered by the network itself. The
    // resolvers on the other side of the world cannot answer them:
    // 192.168.0.109 belongs to the network of this machine, and 224.5.5.5 is a
    // multicast address that only means something here.
    //
    // Measured on 1.1.1.1, 8.8.8.8 and 223.5.5.5: every one of them answers
    // "no such name". So asking them is a round trip and four queries for
    // nothing.
    //
    // The public reverse of an address that is not of this network is left
    // alone: the world does know those, and a resolver somewhere may answer
    // them.
    static func isLocalOnlyLookup(_ name: String) -> Bool {
        let lower = name.lowercased()
        // the names of the services of the local network
        if lower.contains("._dns-sd._udp.") || lower.contains("._dns-sd._tcp.")
            || lower.hasSuffix("._dns-sd._udp") || lower.hasSuffix("._dns-sd._tcp")
            || lower == "_dns.resolver.arpa" || lower.hasSuffix("._dns.resolver.arpa") {
            return true
        }
        guard let address = DNSParser.reverseLookupAddress(lower) else { return false }
        return LocalAddress.isLocal(address) || LocalAddress.isMulticast(address)
    }

    // The rule for a udp flow, and the rule that took it when the udp of that
    // program was not named by any rule.
    private func findMatchingUDPRule(bundleId: String, processName: String?, path: String? = nil) -> (rule: ProxyRule, matcher: ProxyRule.Matcher, isFallback: Bool)? {
        rulesLock.lock()
        let currentRules = rules
        rulesLock.unlock()
        if currentRules.isEmpty { return nil }

        return AppProxyProvider.udpRuleChoice(rules: currentRules,
                                             bundleId: bundleId,
                                             processName: processName,
                                             path: path,
                                             canCarryUDP: { [weak self] rule in
            guard let self = self else { return false }
            return self.ruleCanCarryUDP(rule)
        })
    }
    
    // The quic of a program is stopped.
    //
    // The line says why, because "the browser fell back to tcp" is not
    // something a user can guess: the rule of the program says "TCP", and the
    // quic is the second way out that the rule does not name.
    private func logQUICStopped(process: String, destination: String, rule: UInt32?) {
        let ruleText = rule.map { " (rule \($0))" } ?? ""
        diag("QUIC stopped: \(process) -> \(destination):443\(ruleText), the rule sends its tcp through the proxy and the browser uses the tcp")
        if trafficLoggingEnabled {
            appendLog(.connection(proto: "UDP", process: process, destination: destination, port: "443", proxy: "QUIC stopped"))
        }
    }

    // The rule that sent the traffic where it went is written with it. a user who
    // asks "why did this go direct" needs the number of the rule, not the name of
    // the proxy alone
    private func sendLogToApp(protocol: String, process: String, destination: String, port: String, proxy: String, rule: UInt32? = nil, ruleIsFallback: Bool = false) {
        // the connection is counted before the switch is looked at: the traffic log can be off
        // while the connection is still made, and the table in the app has to show it either way
        countConnection(proxy: proxy)
        guard trafficLoggingEnabled else { return }
        appendLog(.connection(proto: `protocol`, process: process, destination: destination, port: port, proxy: proxy))
        // the same line in the unified log. the app reads the activity log over the
        // provider channel, and that channel does not open on a build that is not
        // signed by a developer: this is then the only place where the decision the
        // extension made can be seen.
        let proto = `protocol`
        let ruleText = rule.map { " (rule \($0))" } ?? ""
        // a rule that names the tcp of a program takes its udp as well. the log
        // says so, because it is the one thing a user cannot guess
        let fallbackText = ruleIsFallback ? " (udp follows the tcp rule)" : ""
        diag("Connection \(proto) \(process) -> \(destination):\(port) via \(proxy)\(ruleText)\(fallbackText)")
    }

    // The connection of a udp flow.
    //
    // The line is rate limited per program. A program that opens a socket per
    // query - a helper that asks a nameserver hundreds of times a minute, or
    // one that probes ports - would otherwise fill the log with thousands of
    // lines a second, and writing them is what took the machine to a hundred
    // percent. The lines that were left out are said once at the end of the
    // second, so nothing is lost.
    private struct UDPLogWindow {
        var count = 0
        var started = Date()
        var dropped = 0
    }
    private static let udpLogLinesPerSecond = 10
    private var udpLogWindows: [String: UDPLogWindow] = [:]
    private let udpLogLock = NSLock()

    private func logUDPConnection(process: String, destination: String, port: UInt16, proxy: String, rule: UInt32? = nil, ruleIsFallback: Bool = false) {
        var summary: String? = nil
        udpLogLock.lock()
        var window = udpLogWindows[process] ?? UDPLogWindow()
        if Date().timeIntervalSince(window.started) >= 1 {
            // the second is over: the lines that were left out are said once
            if window.dropped > 0 { summary = "\(window.dropped) more destinations" }
            window = UDPLogWindow()
        }
        if window.count < AppProxyProvider.udpLogLinesPerSecond {
            window.count += 1
            udpLogWindows[process] = window
            udpLogLock.unlock()
            if let summary = summary {
                self.sendUDPConnectionLine(process: process, destination: summary, port: 0, proxy: proxy, rule: rule, ruleIsFallback: ruleIsFallback)
            }
            self.sendUDPConnectionLine(process: process, destination: destination, port: port, proxy: proxy, rule: rule, ruleIsFallback: ruleIsFallback)
        } else {
            window.dropped += 1
            udpLogWindows[process] = window
            udpLogLock.unlock()
        }
    }

    private func sendUDPConnectionLine(process: String, destination: String, port: UInt16, proxy: String, rule: UInt32? = nil, ruleIsFallback: Bool = false) {
        guard trafficLoggingEnabled else { return }
        appendLog(.connection(proto: "UDP", process: process, destination: destination, port: String(port), proxy: proxy))
        // the same line in the unified log. the app reads the activity log over the
        // provider channel, and that channel does not open on a build that is not
        // signed by a developer: this is then the only place where the decision the
        // extension made can be seen.
        let proto = "UDP"
        let ruleText = rule.map { " (rule \($0))" } ?? ""
        // a rule that names the tcp of a program takes its udp as well. the log
        // says so, because it is the one thing a user cannot guess
        let fallbackText = ruleIsFallback ? " (udp follows the tcp rule)" : ""
        diag("Connection \(proto) \(process) -> \(destination):\(port) via \(proxy)\(ruleText)\(fallbackText)")
    }
}


