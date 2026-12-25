import Foundation

// WP13b: the temporary manual override.
//
// A manual override forces the traffic of a chosen process and target (host,
// port, transport) through one proxy or chain for a limited time. It is only
// ever a rule list in memory: the profile rules are never written to, and the
// persisted preferences never see the override rule. When the time is up, or
// when the person cancels it, the original rule list is the list again,
// exactly as it was.
//
// Everything here is pure: the clock is handed in as `now`, there is no
// timer, no sleep, no preference store and no network. The view model owns
// the timer and the provider channel; this file only decides whether a
// request is valid, what rule it becomes, when it expires and what is safe to
// write down in the log.
//
// The log lines name a proxy by its id and a chain by its id. They never
// carry the address of a proxy, a credential, or the text the person typed
// into the label: the log of the machine is read by other people sometimes.

// MARK: - the request

// The transport an override rule is about: the same values a rule uses
// ("TCP", "UDP", "BOTH").
enum ManualOverrideTransport: String, Equatable, CaseIterable {
    case tcp = "TCP"
    case udp = "UDP"
    case both = "BOTH"
}

// What the person asks to override. The fields hold the same syntax as the
// rule editor: process names separated by a comma or a semicolon, target
// hosts separated by a semicolon, target ports separated by a comma or a
// semicolon (single ports and "low-high" ranges). The action is the id of a
// proxy or "chain:<id>".
struct ManualOverrideRequest: Equatable {
    let processNames: String
    let targetHosts: String
    let targetPorts: String
    let transport: ManualOverrideTransport
    let action: String
    let ttlSeconds: Int
    let label: String

    init(processNames: String = "",
         targetHosts: String = "",
         targetPorts: String = "",
         transport: ManualOverrideTransport = .both,
         action: String,
         ttlSeconds: Int,
         label: String = "") {
        self.processNames = processNames.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetHosts = targetHosts.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetPorts = targetPorts.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport
        self.action = action.trimmingCharacters(in: .whitespacesAndNewlines)
        self.ttlSeconds = ttlSeconds
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// The proxies and chains an override may point at. Only the ids are needed:
// the override never looks at an address and never writes one down.
struct ManualOverrideCatalog: Equatable {
    let proxyIds: Set<String>
    // the id of a chain and the ids of its hops, in order
    let chains: [String: [String]]

    init(proxyIds: Set<String> = [], chains: [String: [String]] = [:]) {
        self.proxyIds = proxyIds
        self.chains = chains
    }
}

// One entry of the picker of the window: the action of the rule and the name
// it is shown under. The name is for the window only and never goes to a log.
struct ManualOverrideChoice: Equatable {
    let action: String
    let title: String
}

// MARK: - what can be wrong with a request

enum ManualOverrideProblem: Equatable, Error {
    case ttlOutOfRange
    case missingSelector
    case invalidAction
    case proxyNotFound
    case chainNotFound
    case chainHasNoProxy
    case chainCannotCarryUDP
    case invalidCharacters
    case invalidProcessPattern
    case invalidHostPattern
    case invalidPortPattern
    case labelTooLong

    // A short stable name for the structured log line. No user text in it.
    var code: String {
        switch self {
        case .ttlOutOfRange: return "ttlOutOfRange"
        case .missingSelector: return "missingSelector"
        case .invalidAction: return "invalidAction"
        case .proxyNotFound: return "proxyNotFound"
        case .chainNotFound: return "chainNotFound"
        case .chainHasNoProxy: return "chainHasNoProxy"
        case .chainCannotCarryUDP: return "chainCannotCarryUDP"
        case .invalidCharacters: return "invalidCharacters"
        case .invalidProcessPattern: return "invalidProcessPattern"
        case .invalidHostPattern: return "invalidHostPattern"
        case .invalidPortPattern: return "invalidPortPattern"
        case .labelTooLong: return "labelTooLong"
        }
    }

    // The text the window shows, looked up in the table of translations.
    var messageKey: String {
        switch self {
        case .ttlOutOfRange: return "The lifetime must be between 1 and 86400 seconds"
        case .missingSelector: return "Choose at least one process, host or port to override"
        case .invalidAction: return "The override must point at a proxy or a chain"
        case .proxyNotFound: return "The proxy no longer exists"
        case .chainNotFound: return "The chain no longer exists"
        case .chainHasNoProxy: return "The chain has no proxy in it"
        case .chainCannotCarryUDP: return "A chain cannot carry UDP traffic"
        case .invalidCharacters: return "The fields must not contain control characters"
        case .invalidProcessPattern: return "The process name is not valid"
        case .invalidHostPattern: return "The host list is not valid"
        case .invalidPortPattern: return "The port list is not valid"
        case .labelTooLong: return "The label is too long"
        }
    }
}

// MARK: - the active override

// One override that is running. The expiry is an absolute moment so that the
// state does not change with the clock: every question about it takes `now`.
struct ManualOverrideState: Equatable {
    let id: String
    let request: ManualOverrideRequest
    let label: String
    let startedAt: Date
    let expiresAt: Date

    // The stable id of the rule that is put in front of the original list.
    // The same override always makes the same rule, so a test and the log can
    // both name it.
    var ruleID: String { ManualOverride.ruleID }

    // The action as the log names it: a proxy by its id, a chain by its id.
    var actionLabel: String { ManualOverride.actionLabel(for: request.action) }

    // How much of the lifetime is left. Never negative.
    func remainingTTL(at now: Date) -> TimeInterval {
        return max(0, expiresAt.timeIntervalSince(now))
    }

    // The remaining time in whole seconds, rounded up so that a fresh
    // override of 120 seconds says 120 and not 119.
    func remainingSeconds(at now: Date) -> Int {
        let remaining = remainingTTL(at: now)
        return remaining <= 0 ? 0 : Int(ceil(remaining))
    }

    // Whether the override is over at this moment. The moment of expiry
    // itself counts as expired: an override of ten seconds is over at ten.
    func isExpired(at now: Date) -> Bool {
        return now >= expiresAt
    }
}

// What one look at the tracker found.
enum ManualOverrideTick: Equatable {
    case idle
    case active(remainingSeconds: Int)
    case expired(ManualOverrideState)
}

// What starting an override came to.
enum ManualOverrideStartOutcome: Equatable {
    case started(ManualOverrideState)
    case refused(ManualOverrideProblem)
}

// The active override and the two transitions that end it. A value type:
// the view model keeps it in memory only.
struct ManualOverrideTracker: Equatable {
    private(set) var active: ManualOverrideState?

    // Starts an override when the request is valid. An override that was
    // already active is replaced: the caller restores the old list first.
    mutating func start(_ request: ManualOverrideRequest,
                        at now: Date,
                        id: String,
                        catalog: ManualOverrideCatalog) -> ManualOverrideStartOutcome {
        if let problem = ManualOverride.validate(request, catalog: catalog) {
            return .refused(problem)
        }
        let state = ManualOverrideState(id: id,
                                        request: request,
                                        label: ManualOverride.label(for: request),
                                        startedAt: now,
                                        expiresAt: now.addingTimeInterval(TimeInterval(request.ttlSeconds)))
        active = state
        return .started(state)
    }

    // The question the timer asks once a second. The expired state is handed
    // back once and the tracker is empty afterwards: the caller restores the
    // original rules exactly once.
    mutating func tick(at now: Date) -> ManualOverrideTick {
        guard let state = active else { return .idle }
        if state.isExpired(at: now) {
            active = nil
            return .expired(state)
        }
        return .active(remainingSeconds: state.remainingSeconds(at: now))
    }

    // Ends the override before its time. Returns the state that was ended so
    // that the caller can log it, or nil when nothing was active.
    mutating func cancel() -> ManualOverrideState? {
        guard let state = active else { return nil }
        active = nil
        return state
    }
}

// MARK: - the logic

enum ManualOverride {

    static let minimumTTLSeconds = 1
    static let maximumTTLSeconds = 86400
    static let maximumLabelLength = 80
    static let maximumPatternLength = 255
    static let ruleID = "manual-override"

    // Whether a request can become an override.
    static func validate(_ request: ManualOverrideRequest,
                         catalog: ManualOverrideCatalog) -> ManualOverrideProblem? {
        guard (minimumTTLSeconds...maximumTTLSeconds).contains(request.ttlSeconds) else {
            return .ttlOutOfRange
        }
        guard request.label.count <= maximumLabelLength else {
            return .labelTooLong
        }
        let fields = [request.processNames, request.targetHosts, request.targetPorts,
                      request.action, request.label]
        if fields.contains(where: { text in
            text.unicodeScalars.contains { scalar in scalar.value < 0x20 || scalar.value == 0x7F }
        }) {
            return .invalidCharacters
        }

        let action = request.action
        if action.isEmpty || action == "DIRECT" || action == "BLOCK"
            || action.contains(where: { $0 == " " || $0 == "\t" }) {
            return .invalidAction
        }
        if action.hasPrefix(RelaySelection.chainPrefix) {
            let chainId = String(action.dropFirst(RelaySelection.chainPrefix.count))
            if chainId.isEmpty || chainId.contains(":") {
                return .invalidAction
            }
            guard let hops = catalog.chains[chainId] else {
                return .chainNotFound
            }
            guard !hops.isEmpty else {
                return .chainHasNoProxy
            }
            guard request.transport != .udp else {
                return .chainCannotCarryUDP
            }
            for hop in hops where !catalog.proxyIds.contains(hop) {
                return .proxyNotFound
            }
        } else {
            // A proxy id is a plain id. Anything that looks like an address
            // or a url is refused before the catalog is asked.
            if action.contains(":") || action.contains("/") {
                return .invalidAction
            }
            guard catalog.proxyIds.contains(action) else {
                return .proxyNotFound
            }
        }

        let hasProcess = !request.processNames.isEmpty
        let hasHost = !request.targetHosts.isEmpty
        let hasPort = !request.targetPorts.isEmpty
        guard hasProcess || hasHost || hasPort else {
            return .missingSelector
        }

        if hasProcess {
            let pieces = request.processNames.components(separatedBy: CharacterSet(charactersIn: ",;"))
            for piece in pieces {
                let name = piece.trimmingCharacters(in: .whitespaces)
                if name.isEmpty || name.count > maximumPatternLength {
                    return .invalidProcessPattern
                }
            }
        }
        if hasHost {
            let pieces = request.targetHosts.components(separatedBy: ";")
            for piece in pieces {
                let host = piece.trimmingCharacters(in: .whitespaces)
                if host.isEmpty || host.count > maximumPatternLength
                    || host.rangeOfCharacter(from: .whitespaces) != nil
                    || host.contains("/") {
                    return .invalidHostPattern
                }
            }
        }
        if hasPort {
            let pieces = request.targetPorts.components(separatedBy: CharacterSet(charactersIn: ",;"))
            for piece in pieces {
                let port = piece.trimmingCharacters(in: .whitespaces)
                if !isValidPortPattern(port) {
                    return .invalidPortPattern
                }
            }
        }
        return nil
    }

    // The rule the override becomes, in the shape the rules of the profiles
    // have. It is put in front of the original list, so the first rule that
    // speaks about a flow is the override.
    static func ruleDictionary(for request: ManualOverrideRequest) -> [String: Any] {
        return [
            "id": ruleID,
            "name": "Manual Override",
            "processNames": request.processNames,
            "targetHosts": request.targetHosts,
            "targetPorts": request.targetPorts,
            "protocol": request.transport.rawValue,
            "action": request.action,
            "enabled": true
        ]
    }

    // The list of rules that is in force right now: the override rule in
    // front when one is active, and the original list untouched otherwise.
    // The original list is never edited in place, so cancelling or expiring
    // restores it exactly.
    static func effectiveRules(original: [[String: Any]],
                               active: ManualOverrideState?) -> [[String: Any]] {
        guard let active else { return original }
        return [ruleDictionary(for: active.request)] + original
    }

    // The name the log uses for the way out: the id of the proxy, or the
    // action of the chain. No address and no credential is ever part of it.
    static func actionLabel(for action: String) -> String {
        if action.hasPrefix(RelaySelection.chainPrefix) {
            return action
        }
        return "proxy:" + action
    }

    // The label the window shows when the person did not write one.
    static func label(for request: ManualOverrideRequest) -> String {
        if !request.label.isEmpty {
            return request.label
        }
        var selectors: [String] = []
        if !request.processNames.isEmpty { selectors.append(request.processNames) }
        if !request.targetHosts.isEmpty { selectors.append(request.targetHosts) }
        if !request.targetPorts.isEmpty { selectors.append(request.targetPorts) }
        let target = selectors.joined(separator: " / ")
        let destination = actionLabel(for: request.action)
        return target.isEmpty ? destination : "\(target) -> \(destination)"
    }

    // The port syntax the extension matches: "*", one port 1...65535, or a
    // range "low-high" with low <= high.
    private static func isValidPortPattern(_ pattern: String) -> Bool {
        if pattern == "*" { return true }
        if pattern.isEmpty { return false }
        if let dash = pattern.firstIndex(of: "-") {
            let lowText = String(pattern[pattern.startIndex..<dash])
            let highText = String(pattern[pattern.index(after: dash)...])
            guard let low = Int(lowText), let high = Int(highText),
                  (1...65535).contains(low), (1...65535).contains(high),
                  low <= high else { return false }
            return true
        }
        guard let port = Int(pattern), (1...65535).contains(port) else { return false }
        return true
    }
}

// MARK: - the lines of the log

// The structured lines of the override. They hold ids, counts and moments
// only: no proxy address, no credential, no selector and no user label.
enum ManualOverrideLog {

    static func started(_ state: ManualOverrideState) -> String {
        let moment = Int(state.expiresAt.timeIntervalSince1970)
        return "manual override started: id=\(state.id) action=\(state.actionLabel)"
            + " transport=\(state.request.transport.rawValue) ttl=\(state.request.ttlSeconds)s"
            + " expiresAt=\(moment) rule=\(state.ruleID)"
    }

    static func refused(_ problem: ManualOverrideProblem) -> String {
        return "manual override refused: reason=\(problem.code)"
    }

    static func expired(_ state: ManualOverrideState, at now: Date) -> String {
        return "manual override expired: id=\(state.id) action=\(state.actionLabel)"
            + " at=\(Int(now.timeIntervalSince1970))"
    }

    static func cancelled(_ state: ManualOverrideState, at now: Date) -> String {
        return "manual override cancelled: id=\(state.id) action=\(state.actionLabel)"
            + " at=\(Int(now.timeIntervalSince1970))"
    }

    static func restored(id: String, ruleCount: Int, extensionUpdated: Bool) -> String {
        return "manual override restored: id=\(id) rules=\(ruleCount)"
            + " extension=\(extensionUpdated ? "updated" : "not updated")"
    }

    static func sent(id: String, ruleCount: Int) -> String {
        return "manual override rules sent: id=\(id) rules=\(ruleCount)"
    }

    static func channelUnavailable(id: String, ruleCount: Int) -> String {
        return "manual override: provider channel unavailable: id=\(id)"
            + " rules=\(ruleCount) not sent to the extension"
    }

    static func deliveryFailed(id: String) -> String {
        return "manual override: the extension did not confirm the rules: id=\(id)"
    }
}
