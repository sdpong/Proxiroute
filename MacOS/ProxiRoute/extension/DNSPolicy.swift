import Foundation

// The DNS policy is the layer that decides what happens to a name before it is
// allowed to reach a proxy server.
//
// Without it the DNS proxy forwards every query to the resolver macOS handed it
// and remembers what came back. That is enough to put a name on a destination,
// but it leaves the user with no say over which names may become proxy
// destinations, where the answer comes from, or whether the local resolver is
// allowed to see the query at all.
//
// The policy deliberately carries no NetworkExtension types, so it can be
// compiled and tested on its own, the same way LiveFlowRegistry is.

// how a name is resolved
enum DNSResolutionMode: String, CaseIterable {
    // the operating system's resolver answers
    case system
    // a resolver on this machine answers and the proxy server is given the address
    case local
    // the proxy server resolves the name itself, the local answer is only a bootstrap
    case remote
}

// what the transparent proxy puts in the request it sends to the proxy server
enum DNSAddressing {
    // send the address, the proxy server must not resolve names
    case address
    // send the name, the proxy server resolves it
    case hostname
}

// what the DNS proxy does with one query
enum DNSDecision {
    // the name is excluded: the resolver the system handed us answers it, and
    // the name never becomes a proxy destination
    case excluded
    // answer it with this resolver, nil means the one the system handed us
    case forward(resolver: String?)
}

struct DNSPolicy {
    var mode: DNSResolutionMode = .system
    // how the answer of the question "can this machine use ipv6" is found.
    // a question about an ipv6 address of a name that has none is left alone
    // when this machine cannot use ipv6: the world agrees the name has no
    // ipv6 address, and asking there is a round trip for nothing
    var ipv6: IPv6Support.Choice = .automatic
    // names that must never become a proxy destination. "example.com" matches that
    // name only, "*.example.com" matches every name below it, "*" matches everything
    var excludedDomains: [String] = []
    // resolvers to ask, in order. empty means "use the system resolver"
    var upstreamResolvers: [String] = []
    // when there is no configured resolver, use the one the system handed us
    var autoDetectUpstream: Bool = true
    // the proxy server is always given the name, whatever its own setting says.
    // the local resolver still sees the query, so this is not a way to hide the
    // names that are looked up from the network - it is a way to make sure the
    // proxy server is the one that resolves them
    var leakProtection: Bool = false
    // the resolvers that are asked when a name has to be resolved from
    // somewhere else. they are reached through the proxy, so the network of
    // this machine never sees the query
    var remoteResolvers: [String] = DNSPolicy.defaultRemoteResolvers
    // when the road of the other side of the world is dark, the answer of the
    // machine itself may be used. it is off by default: the name leaves the
    // machine in plain text when it is on, and only the user may decide that
    // it is worth it
    var askTheNetworkWhenTheRoadIsDark: Bool = false
    // the resolvers the answer of the machine comes from. an empty list means
    // that there is none, and the fallback does not happen at all: the
    // extension does not guess which resolver the machine has
    var machineResolvers: [String] = []

    // The resolvers that are asked when a name has to be resolved from
    // somewhere else.
    //
    // More than one on purpose. A resolver that is reached through a proxy
    // does not answer every question: measured over thirty questions each,
    // one of them was quiet for a fifth of the time, another for a seventh.
    // The name is asked of all of them at the same time and the first answer
    // is used, so a resolver that stays quiet costs nothing - but only when
    // there is another one that answers.
    static let defaultRemoteResolvers = ["223.5.5.5", "8.8.8.8", "1.1.1.1", "9.9.9.9"]

    // The resolvers to ask, as a host and a port.
    //
    // A list that was emptied by hand is not a list of no resolvers: that
    // would mean that no name can be resolved from somewhere else at all, and
    // the names of the outside world would simply never be answered. The
    // ones of the app are used instead.
    var remoteResolverAddresses: [(host: String, port: UInt16)] {
        let list = remoteResolvers.isEmpty ? DNSPolicy.defaultRemoteResolvers : remoteResolvers
        return list.compactMap { DNSPolicy.normalizeResolver($0) }
    }

    // the resolver to ask, nil means the one the system handed us. a resolver
    // that cannot be read is skipped, the next one in the list is used
    var preferredResolver: String? {
        upstreamResolvers.first { DNSPolicy.normalizeResolver($0) != nil }
    }

    // Does a name have to be asked from somewhere else?
    //
    // The remote mode says that the proxy server is the one that resolves the
    // name. The resolver of this Mac often cannot: it knows the names of its
    // own network and answers "no such name" for everything else. Those names
    // are asked again from a resolver that is reached through the proxy.
    var resolvesRemotely: Bool {
        return mode == .remote
    }

    // Why the answer of the resolver of this machine is not used, when it is not.
    //
    // nil means the name is asked again from a resolver that is reached through
    // the proxy. The reason is spelled out when it is not.
    //
    // It matters because an answer that is empty and is not asked again is the
    // thing that is the hardest to find afterwards: the person sees a name that
    // does not resolve, and the log says nothing at all. The resolver of the
    // network answers "no such name" or an empty answer for every name it
    // does not know, and those names have to be asked again from somewhere
    // else - otherwise the browser says that the site does not exist, and the
    // app cannot say why.
    func remoteFallbackReason(name: String?, excluded: Bool) -> String? {
        // an excluded name is never asked again: no proxy server may learn it
        if excluded { return "the name is on the exclusion list" }
        // the remote mode is the one that says the proxy server resolves names.
        // the other two modes say that the resolver of this machine answers,
        // and an answer it cannot give is the answer of the network.
        guard resolvesRemotely else { return "the policy does not resolve names remotely" }
        // the answer has to say which name it is about, or it cannot be asked
        // again: the question is built out of the question of the answer
        guard let name, !name.isEmpty else { return "the answer carries no name" }
        if isExcluded(name) { return "the name is on the exclusion list" }
        return nil
    }

    // does this name match the exclusion list?
    func isExcluded(_ domain: String) -> Bool {
        let name = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !name.isEmpty else { return false }
        return excludedDomains.contains { DNSPolicy.matches(pattern: $0, name: name) }
    }

    // what to do with a query for this name
    func decision(for domain: String) -> DNSDecision {
        // an excluded name is answered by the resolver the system handed us and
        // is not recorded, so no proxy server ever learns it
        if isExcluded(domain) { return .excluded }
        // a configured resolver answers, the one the system handed us is the
        // fallback when there is none
        return .forward(resolver: preferredResolver)
    }

    // what the transparent proxy should hand to the proxy server for this name.
    // nil means the per-rule setting decides, which is what the system mode does.
    func addressing(for domain: String) -> DNSAddressing? {
        // an excluded name never becomes a proxy destination
        if isExcluded(domain) { return .address }
        // leak protection wins over every other setting: the proxy server resolves
        // the name, so the answer the local resolver gave can never be the address
        // the proxy connects to
        if leakProtection { return .hostname }
        switch mode {
        case .system: return nil
        case .local: return .address
        case .remote: return .hostname
        }
    }

    // splits "1.1.1.1" or "1.1.1.1:5353" into a host and a port. the default
    // port is 53, which is what a resolver listens on unless it says otherwise.
    static func normalizeResolver(_ raw: String) -> (host: String, port: UInt16)? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        // an ipv6 literal has colons of its own, so only split on the last one
        if let colon = trimmed.lastIndex(of: ":"), trimmed.filter({ $0 == ":" }).count == 1 {
            let host = String(trimmed[trimmed.startIndex..<colon])
            let portText = String(trimmed[trimmed.index(after: colon)...])
            guard let port = UInt16(portText), port > 0 else { return nil }
            return (host, port)
        }
        return (trimmed, 53)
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

    // the wire form, so the app can hand the policy to the extension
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

    // reads the wire form back. unknown or missing fields fall back to the default
    // so an older app talking to a newer extension still works
    static func fromDictionary(_ dict: [String: Any]) -> DNSPolicy {
        var policy = DNSPolicy()
        if let raw = dict["mode"] as? String, let parsed = DNSResolutionMode(rawValue: raw) {
            policy.mode = parsed
        }
        if let raw = dict["ipv6"] as? String, let parsed = IPv6Support.Choice(rawValue: raw) {
            policy.ipv6 = parsed
        }
        if let list = dict["excludedDomains"] as? [String] {
            policy.excludedDomains = list
        }
        if let list = dict["upstreamResolvers"] as? [String] {
            policy.upstreamResolvers = list
        }
        if let flag = dict["autoDetectUpstream"] as? Bool {
            policy.autoDetectUpstream = flag
        }
        if let flag = dict["leakProtection"] as? Bool {
            policy.leakProtection = flag
        }
        if let list = dict["remoteResolvers"] as? [String] {
            policy.remoteResolvers = list
        }
        if let flag = dict["askTheNetworkWhenTheRoadIsDark"] as? Bool {
            policy.askTheNetworkWhenTheRoadIsDark = flag
        }
        if let list = dict["machineResolvers"] as? [String] {
            policy.machineResolvers = list
        }
        return policy
    }
}

// The extension holds one policy. The DNS proxy provider cannot be sent a
// provider message, so the app hands the policy to the transparent proxy
// provider, which publishes it in the shared container; the DNS proxy provider
// reads it back from there.
final class DNSPolicyStore {
    static let shared = DNSPolicyStore()

    private let lock = NSLock()
    private var current = DNSPolicy()
    private var lastRead: TimeInterval = 0

    // re-read the shared file at most this often, so a burst of dns queries does
    // not turn into a burst of file reads
    private static let refreshInterval: TimeInterval = 2

    private init() {}

    var policy: DNSPolicy {
        refreshIfStale()
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    // takes the policy for this process
    func set(_ policy: DNSPolicy) {
        lock.lock()
        current = policy
        lastRead = ProcessInfo.processInfo.systemUptime
        lock.unlock()
    }

    // takes the policy and publishes it where the DNS proxy provider can find
    // it. the two providers are the same extension binary but not necessarily
    // the same process, so the shared container is what both can rely on.
    func publish(_ policy: DNSPolicy) {
        set(policy)
        guard let url = DNSPolicyStore.sharedURL,
              let data = try? JSONSerialization.data(withJSONObject: policy.toDictionary()) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func refreshIfStale() {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let age = now - lastRead
        lock.unlock()
        guard age > DNSPolicyStore.refreshInterval else { return }
        if let loaded = DNSPolicyStore.readShared() {
            set(loaded)
        } else {
            // nothing to read: remember the attempt, so the file system is not
            // asked on every query
            lock.lock()
            lastRead = now
            lock.unlock()
        }
    }

    static var sharedURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.com.sdpong.ProxiRoute")?
            .appendingPathComponent("dns_policy.json")
    }

    static func readShared() -> DNSPolicy? {
        guard let url = sharedURL else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return DNSPolicy.fromDictionary(dict)
    }
}
