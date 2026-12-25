import Foundation

// The health of the proxies a chain walks through.
//
// A chain is only as good as its weakest hop: when one of them is down, every
// connection that uses the chain fails, even though the other hops are fine.
// The extension probes the hops of every chain from time to time, skips the
// ones that do not answer, and puts them back when they answer again.
//
// The rules are kept apart from the sockets so that they can be tested.
enum ChainHealth {

    // What the last probe of a hop said.
    enum State: String {
        // nothing was probed yet
        case unknown
        // the hop answered
        case healthy
        // the hop did not answer
        case unreachable
    }

    // One proxy of a chain, as far as the health is concerned.
    struct Hop: Equatable {
        // the id of the proxy in the app, so the state can be remembered per proxy
        let id: String
        let host: String
        let port: Int
        // socks5, socks4 or http
        let type: String

        var label: String {
            return "\(type.uppercased()) \(host):\(port)"
        }

        // The label that may be written down in the log.
        //
        // The address of the proxy is not written down: the log of the machine
        // is read by other people sometimes, and the address of a remote proxy
        // is not theirs to read.  The id of the proxy is enough for the person
        // who owns the machine, and it is the id that the rules and the list of
        // the proxies use as well.
        var safeLabel: String {
            return "the proxy \(id)"
        }
    }

    // How often the hops are probed.
    //
    // Ten minutes: a proxy that is down is usually down for a while, and a probe
    // every minute would only make noise.
    static let probeInterval: TimeInterval = 600

    // The hops a chain walks through, minus the ones that are known to be down.
    //
    // A hop that is only suspected to be down is still used: the state can be
    // old, and a chain that quietly drops a hop sends the traffic out of the
    // wrong place.
    static func usable(_ hops: [Hop], state: [String: State]) -> [Hop] {
        let up = hops.filter { state[$0.id] != .unreachable }
        // every hop is down: the chain is tried as it is, so the user sees the
        // failure of the proxy instead of a silent direct connection
        return up.isEmpty ? hops : up
    }

    // The hops whose probe is due.
    //
    // A hop that was never probed is due right away, so a chain that was just
    // set up does not wait ten minutes for its first answer.
    static func due(_ hops: [Hop], lastProbe: [String: Date], now: Date, interval: TimeInterval = probeInterval) -> [Hop] {
        return hops.filter { hop in
            guard let last = lastProbe[hop.id] else { return true }
            return now.timeIntervalSince(last) >= interval
        }
    }

    // The state a hop moves to when the probe says so.
    static func state(alive: Bool) -> State {
        return alive ? .healthy : .unreachable
    }

    // The probe interval and timeout of one hop, from the policy of the chain
    // the hop is in.
    struct ProbeSettings: Equatable {
        let interval: TimeInterval
        let timeout: TimeInterval
    }

    // The probe settings of every hop of every chain. A hop that sits in more
    // than one chain is probed as often as the shortest interval asks and is
    // given the longest timeout, so a slow chain is not cut off by a fast one.
    static func probeSettings(chains: [String: [String]], policies: [String: ChainPolicy]) -> [String: ProbeSettings] {
        var out: [String: ProbeSettings] = [:]
        for (chainId, hops) in chains {
            let policy = policies[chainId] ?? ChainPolicy()
            let settings = ProbeSettings(interval: policy.effectiveProbeInterval,
                                         timeout: policy.effectiveProbeTimeout)
            for hop in hops {
                if let old = out[hop] {
                    out[hop] = ProbeSettings(interval: min(old.interval, settings.interval),
                                             timeout: max(old.timeout, settings.timeout))
                } else {
                    out[hop] = settings
                }
            }
        }
        return out
    }

    // What a chain does with one connection.
    enum Route: Equatable {
        // the hops to walk through, in order: the walk of a chain, or the one
        // hop that failover and load balancing chose
        case hops([String])
        // every hop is down and the policy says to go out directly
        case direct
        // every hop is down and the policy says to refuse the connection
        case fail
    }
}

// The policy a chain carries on the wire from the app.
//
// The extension and the app are two targets: the decoder of the wire lives
// here as well as ProxyChain.policy(fromWire:) in the app. Both read the same
// keys and fall back the same way.
enum ChainPolicyWire {
    // A missing policy is the ordered chain. A policy this build does not know
    // - a newer schema version, a strategy it has not heard of, or something
    // that is not an object - falls back to the ordered chain and says why.
    static func read(_ value: Any?) -> (policy: ChainPolicy, problem: String?) {
        guard let value else { return (ChainPolicy(), nil) }
        guard let dict = value as? [String: Any] else {
            return (ChainPolicy(), "the policy is not an object; the ordered chain is used")
        }
        if let version = (dict["schemaVersion"] as? NSNumber)?.intValue, version > ChainPolicy.currentVersion {
            return (ChainPolicy(), "the policy is version \(version) and this build knows \(ChainPolicy.currentVersion); the ordered chain is used")
        }
        if let raw = dict["strategy"] as? String, ChainPolicy.Strategy(rawValue: raw) == nil {
            return (ChainPolicy(), "the strategy '\(raw)' is not known; the ordered chain is used")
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
            return (ChainPolicy(), "the policy could not be read; the ordered chain is used")
        }
        return (decoded, problem)
    }
}

// The rotation and the stickiness of the chains that balance, kept between
// connections.
//
// One connection at a time takes the lock, so a flow of one thread cannot
// read a half-written map of another. The state of a chain is forgotten when
// the chain or its policy changes, and when the caller asks for it.
final class ChainPolicyState {
    private let lock = NSLock()
    // the next place in the weighted rotation of a chain
    private var cursors: [String: Int] = [:]
    // chain -> sticky key -> the proxy id the key was given
    private var sticky: [String: [String: String]] = [:]
    // the hops and the policy the state of a chain was built for
    private var hopsOfChain: [String: [String]] = [:]
    private var policyOfChain: [String: ChainPolicy] = [:]

    // The way through a chain for one connection.
    //
    // A hop that is known to be down is left out unless the policy says not
    // to skip it; when every hop is down the fallback of the policy decides.
    // The ordered chain walks what is left in order, failover takes the first
    // one, and load balancing takes one place of the weighted rotation, or
    // the proxy a sticky key was given while it is still a candidate.
    func route(chainId: String, hops: [String], policy: ChainPolicy,
               health: [String: ChainHealth.State], stickyKey: String?) -> ChainHealth.Route {
        lock.lock()
        defer { lock.unlock() }
        // the chain or its policy changed: what was remembered no longer fits
        if hopsOfChain[chainId] != hops || policyOfChain[chainId] != policy {
            hopsOfChain[chainId] = hops
            policyOfChain[chainId] = policy
            cursors.removeValue(forKey: chainId)
            sticky.removeValue(forKey: chainId)
        }
        guard !hops.isEmpty else { return .hops([]) }
        let healthy: [String]
        if policy.skipUnhealthy {
            healthy = hops.filter { health[$0] != .unreachable }
        } else {
            healthy = hops
        }
        var candidates = healthy
        if candidates.isEmpty {
            switch policy.onAllUnhealthy {
            case .direct:
                return .direct
            case .fail:
                return .fail
            case .tryAll:
                // the existing behaviour: the chain is tried as it is
                candidates = hops
            }
        }
        switch policy.strategy {
        case .chain:
            return .hops(candidates)
        case .failover:
            return .hops([candidates[0]])
        case .loadbalance:
            let key = policy.sticky == .none ? nil : stickyKey
            if let key, let remembered = sticky[chainId]?[key], candidates.contains(remembered) {
                return .hops([remembered])
            }
            // a proxy with weight n takes n places of the ring, and every
            // pick moves one place on. the ring is walked by its weights and
            // not built, so a large weight costs nothing.
            let weights = candidates.map { policy.weight(forProxyId: $0) }
            var total = 0
            for weight in weights {
                let (sum, overflow) = total.addingReportingOverflow(weight)
                total = overflow ? Int.max : sum
            }
            let cursor = cursors[chainId] ?? 0
            var at = cursor % total
            var chosen = candidates[0]
            for (index, weight) in weights.enumerated() {
                if at < weight {
                    chosen = candidates[index]
                    break
                }
                at -= weight
            }
            let next = cursor + 1
            cursors[chainId] = next >= total ? 0 : next
            if let key {
                var map = sticky[chainId] ?? [:]
                map[key] = chosen
                sticky[chainId] = map
            }
            return .hops([chosen])
        }
    }

    // Forgets what was remembered about a chain: its sticky keys and its
    // place in the rotation.
    func reset(chainId: String) {
        lock.lock()
        cursors.removeValue(forKey: chainId)
        sticky.removeValue(forKey: chainId)
        hopsOfChain.removeValue(forKey: chainId)
        policyOfChain.removeValue(forKey: chainId)
        lock.unlock()
    }
}
