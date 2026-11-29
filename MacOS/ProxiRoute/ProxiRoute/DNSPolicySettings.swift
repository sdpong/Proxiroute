import Foundation

// The words of the three ways of answering the question "can this machine
// use ipv6".
//
// They live here because the app is the only side that has a window to put
// them in; the shared file holds the answer itself.
extension IPv6Support.Choice {
    var title: String {
        switch self {
        case .automatic: return L10n.t("Automatic")
        case .enabled: return L10n.t("Can use")
        case .disabled: return L10n.t("Cannot use")
        }
    }

    var detail: String {
        switch self {
        case .automatic:
            return L10n.t("Follow the network. A question about an IPv6 address is left alone when the network cannot use IPv6.")
        case .enabled:
            return L10n.t("This machine can use IPv6. A question about an IPv6 address is always asked again where it was asked before.")
        case .disabled:
            return L10n.t("This machine cannot use IPv6. A question about an IPv6 address is answered here and not asked again.")
        }
    }
}

// The DNS policy as the user configures it.
//
// The extension has the same model (extension/DNSPolicy.swift). This is the
// app's copy: it turns into the dictionary that goes over the wire, and the
// extension turns it back into its own model. The wire form is deliberately
// plain so an older extension can still read a newer app's policy.
struct DNSPolicySettings: Equatable {
    enum Mode: String, CaseIterable, Identifiable {
        // the system's resolver answers
        case system
        // a resolver on this machine answers, the proxy server gets the address
        case local
        // the proxy server resolves the name itself
        case remote

        var id: String { rawValue }

        var title: String {
            switch self {
            case .system: return L10n.t("System")
            case .local: return L10n.t("Local")
            case .remote: return L10n.t("Remote")
            }
        }

        var detail: String {
            switch self {
            case .system:
                return L10n.t("macOS answers the name with the resolver it was given. The proxy server is given the name only when the proxy's own setting says so, otherwise it gets the address.")
            case .local:
                return L10n.t("A resolver on this Mac answers, and the proxy server is always given the address. The proxy server never resolves a name.")
            case .remote:
                return L10n.t("The proxy server resolves the name itself. The answer from this Mac is only used to start the connection, so the site is reached even when the local answer is wrong or is an address that only means something here.")
            }
        }

        // what the proxy server is given for a name in this mode
        var serverGets: String {
            switch self {
            case .system: return L10n.t("the address, unless the proxy's own setting asks for the name")
            case .local: return L10n.t("the address")
            case .remote: return L10n.t("the name")
            }
        }
    }

    var mode: Mode = .system
    // how the answer of the question "can this machine use ipv6" is found
    var ipv6: IPv6Support.Choice = .automatic
    // names that must never become a proxy destination
    var excludedDomains: [String] = []
    // resolvers to ask, in order
    var upstreamResolvers: [String] = []
    // when there is no configured resolver, use the one the system hands out
    var autoDetectUpstream: Bool = true
    // the proxy server always gets the name, whatever its own setting says
    var leakProtection: Bool = false
    // the resolvers that are asked when a name has to be resolved from
    // somewhere else. they are reached through the proxy
    var remoteResolvers: [String] = DNSPolicySettings.defaultRemoteResolvers
    // when the road of the other side of the world is dark, the answer of this
    // machine may be used. it is off by default: the name leaves the machine in
    // plain text when it is on, and only the user may decide that it is worth it
    var askTheNetworkWhenTheRoadIsDark: Bool = false
    // the resolvers the answer of this machine comes from. an empty list means
    // that there is none: the extension does not guess which resolver this
    // machine has, and without a list there is no fallback at all
    var machineResolvers: [String] = []

    // The resolvers that are asked when a name has to be resolved from
    // somewhere else.
    //
    // More than one on purpose: a resolver that is reached through a proxy
    // does not answer every question, and a name that was asked of one
    // resolver that stayed quiet has no answer at all. The name is asked of
    // all of them at the same time and the first answer is used, so one
    // resolver that is quiet costs nothing as long as another one answers.
    static let defaultRemoteResolvers = ["223.5.5.5", "8.8.8.8", "1.1.1.1", "9.9.9.9"]

    func toDictionary() -> [String: Any] {
        return [
            "mode": mode.rawValue,
            "ipv6": ipv6.rawValue,
            "excludedDomains": excludedDomains,
            "upstreamResolvers": upstreamResolvers,
            "autoDetectUpstream": autoDetectUpstream,
            "leakProtection": leakProtection,
            "remoteResolvers": remoteResolvers,
            "askTheNetworkWhenTheRoadIsDark": askTheNetworkWhenTheRoadIsDark,
            "machineResolvers": machineResolvers
        ]
    }

    static func fromDictionary(_ dict: [String: Any]) -> DNSPolicySettings {
        var settings = DNSPolicySettings()
        if let raw = dict["mode"] as? String, let parsed = Mode(rawValue: raw) {
            settings.mode = parsed
        }
        if let raw = dict["ipv6"] as? String, let parsed = IPv6Support.Choice(rawValue: raw) {
            settings.ipv6 = parsed
        }
        if let list = dict["excludedDomains"] as? [String] {
            settings.excludedDomains = list
        }
        if let list = dict["upstreamResolvers"] as? [String] {
            settings.upstreamResolvers = list
        }
        if let flag = dict["autoDetectUpstream"] as? Bool {
            settings.autoDetectUpstream = flag
        }
        if let flag = dict["leakProtection"] as? Bool {
            settings.leakProtection = flag
        }
        if let list = dict["remoteResolvers"] as? [String] {
            settings.remoteResolvers = list
        }
        if let flag = dict["askTheNetworkWhenTheRoadIsDark"] as? Bool {
            settings.askTheNetworkWhenTheRoadIsDark = flag
        }
        if let list = dict["machineResolvers"] as? [String] {
            settings.machineResolvers = list
        }
        return settings
    }

    // Whether this name is on the exclusion list.
    //
    // The list is about names, and a name that is on it must never become a
    // proxy destination: it is answered by the resolver of the network, and it
    // is not remembered as the name of an address.
    //
    // The extension has the same list and the same rules for it. The two
    // copies are kept apart on purpose: the policy of the extension is
    // carried over the wire, and this one is the one the window edits.
    func isExcluded(_ domain: String) -> Bool {
        let name = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !name.isEmpty else { return false }
        return excludedDomains.contains { DNSPolicySettings.matches(pattern: $0, name: name) }
    }

    // matches one exclusion pattern against a name. both are lower case.
    static func matches(pattern: String, name: String) -> Bool {
        let pattern = pattern.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !pattern.isEmpty else { return false }
        if pattern == "*" { return true }
        if pattern.hasPrefix("*.") {
            // "*.example.com" matches every name below example.com, not example.com itself
            let suffix = String(pattern.dropFirst(2))
            guard !suffix.isEmpty else { return false }
            return name.hasSuffix("." + suffix)
        }
        return pattern == name
    }

    // the lines the user typed, one per line, cleaned up
    static func parseList(_ text: String) -> [String] {
        return text
            .split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func formatList(_ list: [String]) -> String {
        return list.joined(separator: "\n")
    }

    // one line that says what the policy is, for the log and for the window
    var summary: String {
        var parts = [L10n.f("resolution %@", mode.title)]
        if leakProtection { parts.append(L10n.t("leak protection on")) }
        if !upstreamResolvers.isEmpty {
            parts.append(L10n.f("resolvers %@", upstreamResolvers.joined(separator: ", ")))
        } else {
            parts.append(L10n.t("the resolver of the system"))
        }
        if mode == .remote && !remoteResolvers.isEmpty {
            parts.append(L10n.f("remote resolvers %@", remoteResolvers.joined(separator: ", ")))
        }
        if !excludedDomains.isEmpty {
            parts.append(L10n.f("%@ excluded name(s)", "\(excludedDomains.count)"))
        }
        return parts.joined(separator: ", ")
    }
}
