import Foundation

// A proxy chain: the proxies a connection walks through, in order.
//
// A rule's action names a chain with a "chain:" prefix, so a chain and a
// proxy can never be mistaken for one another, no matter what a proxy or a
// chain is called. The extension has the same rule (ChainAction in
// extension/ProxyChain.swift).
struct ProxyChain: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    // the ids of the proxies, in the order they are walked through
    var proxyIds: [String]
    // how the chain chooses its way out; nil is the ordered chain of old
    var policy: ChainPolicy?

    static let actionPrefix = RelaySelection.chainPrefix

    // the action a rule uses to point at this chain
    var action: String { ProxyChain.actionPrefix + id }

    var displayName: String {
        name.isEmpty ? L10n.t("Chain") : name
    }

    init(id: String = UUID().uuidString, name: String = "", proxyIds: [String] = [], policy: ChainPolicy? = nil) {
        self.id = id
        self.name = name
        self.proxyIds = proxyIds
        self.policy = policy
    }

    // The hops of a chain travel as json between the app, the command line and
    // the extension, and the key they travel under is "proxies": the Proxifier
    // import writes it, the command line reads it and the extension reads it.
    //
    // The app used to write "proxyIds" instead, and a profile saved that way
    // was read back with no hops at all: the chain looked empty, the extension
    // was given a chain with nothing to walk through and dropped it. Both keys
    // are read now, and "proxies" is the one that is written.
    enum CodingKeys: String, CodingKey {
        case id
        case name
        case proxies
        case proxyIds
        case policy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        if let hops = try c.decodeIfPresent([String].self, forKey: .proxies) {
            self.proxyIds = hops
        } else {
            self.proxyIds = try c.decodeIfPresent([String].self, forKey: .proxyIds) ?? []
        }
        // a chain saved before the policy existed has none, and behaves like the ordered chain
        self.policy = try c.decodeIfPresent(ChainPolicy.self, forKey: .policy)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(proxyIds, forKey: .proxies)
        // the policy is left out when there is none, so the shape of an old chain is unchanged
        try c.encodeIfPresent(policy, forKey: .policy)
    }

    // the chain as it travels on the wire between the app, the command line
    // and the extension: the same keys as the stored json, with the policy as
    // a plain object when the chain has one.
    func wireObject() -> [String: Any] {
        var out: [String: Any] = ["id": id, "name": name, "proxies": proxyIds]
        if let policy, let object = ProxyChain.policyObject(policy) {
            out["policy"] = object
        }
        return out
    }

    // the policy as a plain json object; the default ordered chain is left out
    private static func policyObject(_ policy: ChainPolicy) -> [String: Any]? {
        guard policy != ChainPolicy() else { return nil }
        guard let data = try? JSONEncoder().encode(policy),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }

    // A policy read from the wire. A missing policy means the ordered chain.
    // A policy this build does not know - a newer schema version, a strategy
    // it has not heard of, or something that is not an object - falls back to
    // the ordered chain and says why, so the caller can write it down.
    static func policy(fromWire value: Any?) -> (policy: ChainPolicy?, problem: String?) {
        guard let value else { return (nil, nil) }
        guard let dict = value as? [String: Any] else {
            return (nil, "the policy is not an object; the ordered chain is used")
        }
        if let version = (dict["schemaVersion"] as? NSNumber)?.intValue, version > ChainPolicy.currentVersion {
            return (nil, "the policy is version \(version) and this build knows \(ChainPolicy.currentVersion); the ordered chain is used")
        }
        if let raw = dict["strategy"] as? String, ChainPolicy.Strategy(rawValue: raw) == nil {
            return (nil, "the strategy '\(raw)' is not known; the ordered chain is used")
        }
        var problem: String? = nil
        if let raw = dict["sticky"] as? String, raw != "pid", ChainPolicy.Sticky(rawValue: raw) == nil {
            problem = "the sticky scope '\(raw)' is not known; none is used"
        }
        if let raw = dict["onAllUnhealthy"] as? String, ChainPolicy.UnhealthyFallback(rawValue: raw) == nil {
            problem = "the fallback '\(raw)' is not known; trying every hop is used"
        }
        guard JSONSerialization.isValidJSONObject(dict),
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let decoded = try? JSONDecoder().decode(ChainPolicy.self, from: data) else {
            return (nil, "the policy could not be read; the ordered chain is used")
        }
        return (decoded, problem)
    }

    // a chain read from the wire object, with its policy read the same way
    static func from(wire object: [String: Any]) -> (chain: ProxyChain, problem: String?) {
        let read = ProxyChain.policy(fromWire: object["policy"])
        let chain = ProxyChain(id: object["id"] as? String ?? UUID().uuidString,
                               name: object["name"] as? String ?? "",
                               proxyIds: ProxyChain.hops(from: object),
                               policy: read.policy)
        return (chain, read.problem)
    }

    // the hops of a chain that was read as a plain json object. the object can
    // come from a snapshot on disk, from an import or from the command line,
    // and each of them may spell the key its own way.
    static func hops(from object: [String: Any]) -> [String] {
        if let hops = object["proxies"] as? [String] { return hops }
        if let hops = object["proxyIds"] as? [String] { return hops }
        return []
    }

    // the chains of a snapshot, in the shape everything else reads
    static func list(from data: Data?) -> [ProxyChain] {
        guard let data, let chains = try? JSONDecoder().decode([ProxyChain].self, from: data) else { return [] }
        return chains
    }
}

extension ChainPolicy.Strategy {
    // the name of the strategy, as the windows show it
    var title: String {
        switch self {
        case .chain: return L10n.t("Ordered chain")
        case .failover: return L10n.t("Failover")
        case .loadbalance: return L10n.t("Load balancing")
        }
    }
}

extension ChainPolicy.Sticky {
    var title: String {
        switch self {
        case .none: return L10n.t("None")
        case .process: return L10n.t("Process")
        case .destination: return L10n.t("Destination")
        }
    }
}

extension ChainPolicy.UnhealthyFallback {
    var title: String {
        switch self {
        case .tryAll: return L10n.t("Try all in order")
        case .direct: return L10n.t("Go direct")
        case .fail: return L10n.t("Fail the connection")
        }
    }
}

extension ChainPolicy {
    // the names of the policy, as the windows show them
    var strategyTitle: String { strategy.title }
    var stickyTitle: String { sticky.title }
}

extension ProxyChain {
    // what is wrong with this chain, given the types of the proxies it names.
    // the extension checks the same things (ChainPlan in extension/ProxyChain.swift),
    // so a chain that the app accepts is one the extension can run.
    func problems(proxyTypes: [String: String]) -> [String] {
        var out: [String] = []
        if proxyIds.isEmpty {
            out.append(L10n.t("The chain has no proxy in it."))
            return out
        }
        for i in proxyIds.indices {
            let type = (proxyTypes[proxyIds[i]] ?? "").lowercased()
            if type.isEmpty {
                out.append(L10n.f("Proxy %@ of the chain does not exist.", "\(i + 1)"))
                continue
            }
            if type != "socks5" && type != "socks4" && type != "http" && type != "https" {
                out.append(L10n.f("Proxy %@ of the chain has the type '%@', it must be socks5, socks4, http or https.", "\(i + 1)", type))
                continue
            }
            // only the last hop may be an http or https proxy
            if (type == "http" || type == "https") && i != proxyIds.count - 1 {
                out.append(L10n.f("Proxy %@ of the chain is an HTTP or HTTPS proxy. Only the last proxy of a chain may be one.", "\(i + 1)"))
            }
        }
        for i in 1..<proxyIds.count where proxyIds[i] == proxyIds[i - 1] {
            out.append(L10n.t("The same proxy is used twice in a row."))
            break
        }
        return out
    }
}
