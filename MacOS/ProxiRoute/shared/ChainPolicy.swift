import Foundation

// WP00 frozen contract: how a proxy chain chooses its way out.
//
// The old chain is an ordered list of hops: every hop is walked through, and a
// hop that the health probe found down is skipped (ChainHealth.swift). That
// behaviour stays the default and is named `chain` here.
//
// `failover`, `loadbalance` and the sticky scopes are the shapes that WP07
// fills in. A profile without a policy decodes to the defaults below, which
// mean the old ordered chain. The raw values are part of the stored profile.
struct ChainPolicy: Codable, Equatable {
    enum Strategy: String, Codable, CaseIterable {
        // Walk the hops in order; an unreachable hop is skipped (existing behaviour).
        case chain
        // Try the proxies in order as alternatives; the next one is used when one fails.
        case failover
        // Distribute across healthy proxies.
        case loadbalance
    }

    enum Sticky: String, Codable, CaseIterable {
        // Every connection may pick another proxy.
        case none
        // The same process keeps the proxy it was given.
        case process
        // The same destination keeps the proxy it was given.
        case destination
    }

    enum UnhealthyFallback: String, Codable, CaseIterable {
        // The existing behaviour: when every hop is down, the chain is tried
        // as it is so the user sees the failure instead of a silent direct.
        case tryAll
        // Go out directly when no candidate is healthy.
        case direct
        // Fail the connection when no candidate is healthy.
        case fail
    }

    static let currentVersion = 1
    static let defaultProbeInterval: TimeInterval = 600
    static let defaultProbeTimeout: TimeInterval = 8

    // The version of this policy shape.
    var schemaVersion: Int
    // What the chain does.
    var strategy: Strategy
    // What a sticky strategy sticks to.
    var sticky: Sticky
    // Proxy id -> positive weight. Missing or non-positive means 1.
    var weights: [String: Int]
    // Whether an unreachable hop is skipped. Defaults to the existing behaviour.
    var skipUnhealthy: Bool
    // Seconds between probes; nil means defaultProbeInterval.
    var probeInterval: TimeInterval?
    // Seconds before a probe counts as failed; nil means defaultProbeTimeout.
    var probeTimeout: TimeInterval?
    // What happens when every hop is unreachable.
    var onAllUnhealthy: UnhealthyFallback

    enum CodingKeys: String, CodingKey {
        case schemaVersion, strategy, sticky, weights, skipUnhealthy
        case probeInterval, probeTimeout, onAllUnhealthy
    }

    init(schemaVersion: Int = ChainPolicy.currentVersion,
         strategy: Strategy = .chain,
         sticky: Sticky = .none,
         weights: [String: Int] = [:],
         skipUnhealthy: Bool = true,
         probeInterval: TimeInterval? = nil,
         probeTimeout: TimeInterval? = nil,
         onAllUnhealthy: UnhealthyFallback = .tryAll) {
        self.schemaVersion = schemaVersion
        self.strategy = strategy
        self.sticky = sticky
        self.weights = weights
        self.skipUnhealthy = skipUnhealthy
        self.probeInterval = probeInterval
        self.probeTimeout = probeTimeout
        self.onAllUnhealthy = onAllUnhealthy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? ChainPolicy.currentVersion
        let rawStrategy = try c.decodeIfPresent(String.self, forKey: .strategy) ?? Strategy.chain.rawValue
        strategy = Strategy(rawValue: rawStrategy) ?? .chain
        let rawSticky = try c.decodeIfPresent(String.self, forKey: .sticky) ?? Sticky.none.rawValue
        // "pid" was the name suggested by the field spike; it means process.
        if rawSticky == "pid" {
            sticky = .process
        } else {
            sticky = Sticky(rawValue: rawSticky) ?? .none
        }
        weights = try c.decodeIfPresent([String: Int].self, forKey: .weights) ?? [:]
        skipUnhealthy = try c.decodeIfPresent(Bool.self, forKey: .skipUnhealthy) ?? true
        probeInterval = try c.decodeIfPresent(TimeInterval.self, forKey: .probeInterval)
        probeTimeout = try c.decodeIfPresent(TimeInterval.self, forKey: .probeTimeout)
        let rawFallback = try c.decodeIfPresent(String.self, forKey: .onAllUnhealthy) ?? UnhealthyFallback.tryAll.rawValue
        onAllUnhealthy = UnhealthyFallback(rawValue: rawFallback) ?? .tryAll
    }

    // The effective values used by the runtime; nil keeps the existing defaults.
    var effectiveProbeInterval: TimeInterval { probeInterval ?? ChainPolicy.defaultProbeInterval }
    var effectiveProbeTimeout: TimeInterval { probeTimeout ?? ChainPolicy.defaultProbeTimeout }

    // A proxy without a weight has weight 1; a non-positive weight is treated as 1.
    func weight(forProxyId id: String) -> Int {
        let value = weights[id] ?? 1
        return value > 0 ? value : 1
    }
}
