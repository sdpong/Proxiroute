import Foundation

// Where the traffic of the network goes.
//
// The gateway mode has the same rules as the rest of the app and the same
// switches above them, and it reads them the same way. The extension reads
// them like this:
//
//   let globalAction = route.globalMode ? route.globalProxyId : nil
//   let action = matchedRule?.action ?? globalAction
//
// The rule that matched decides, and the global mode is the answer for the
// traffic that no rule names. This is the same order, and the reason is the
// same: a rule that names a program still decides what that program does,
// because the proxy server on this machine sends its own traffic out and
// handing that traffic back to it would never stop.
//
// The gateway has one thing the extension does not have: the traffic of the
// network has no program behind it. A client of the network is a phone or a
// laptop, and there is no program to name. So a rule that names a program is
// not about that traffic at all, and the gateway skips it.
//
// Everything else is the rules of the app, read the one way every mode reads
// them.
enum GatewayRouting {

    // The switches above the rules, as the gateway reads them.
    //
    // They are the settings of the app, read here so that the gateway does
    // not have to know where they come from.
    struct Options: Equatable {
        // everything goes to this proxy
        var globalMode = false
        // the proxy the global mode sends everything to. "DIRECT" is a proxy
        // of its own: it means everything goes out directly.
        var globalProxyId = "DIRECT"
        // the traffic of the local network stays local
        var localNetworkDirect = true
        // whether udp may go through a proxy
        var proxyUDP = true

        init() {}

        init(_ settings: RouteSettings) {
            globalMode = settings.globalMode
            globalProxyId = settings.globalProxyId
            localNetworkDirect = settings.localNetworkDirect
            proxyUDP = settings.proxyUDP
        }
    }

    // Where one flow goes.
    struct Decision: Equatable {
        let upstream: RuleUpstream
        // why the traffic did not go where it was supposed to go
        let note: String?

        init(upstream: RuleUpstream, note: String? = nil) {
            self.upstream = upstream
            self.note = note
        }
    }

    // The way out of a flow of the network.
    //
    // The rules are read first, and the global mode answers for the traffic
    // that no rule names. The order is the one the extension uses, so that a
    // person who writes a rule sees the same thing in both modes.
    static func decide(rules: [EngineRule],
                       proxies: [ProxyEndpoint],
                       chains: [String: [String]],
                       options: Options,
                       target: FlowTarget,
                       clientAddress: String? = nil,
                       clientMAC: String? = nil) -> Decision {
        let decision = ProxyRuleEngine.decide(rules: rules, target: target,
                                              proxies: proxies, chains: chains,
                                              clientAddress: clientAddress, clientMAC: clientMAC)

        // a rule named this traffic: it decides, and the global mode is not
        // looked at
        if decision.action != nil {
            return Decision(upstream: decision.upstream, note: decision.note)
        }

        // no rule named this traffic. the global mode is the answer for it,
        // and without the global mode the traffic goes out directly.
        guard options.globalMode else {
            return Decision(upstream: .direct, note: decision.note)
        }

        // The global mode names a proxy of the app. It may name one that is
        // not in the list any more, and then the traffic goes straight out
        // with a reason, the way a rule that names a proxy that is gone does.
        if options.globalProxyId == "DIRECT" {
            return Decision(upstream: .direct, note: decision.note)
        }
        guard let endpoint = proxies.first(where: { $0.id == options.globalProxyId }) else {
            return Decision(upstream: .direct,
                            note: "The proxy \(options.globalProxyId) is not in the list, the traffic goes straight out")
        }

        // udp may not go through a proxy: it goes out directly.
        //
        // A chain cannot carry a datagram either, and the engine has already
        // said so.
        if target.transport == .udp && !options.proxyUDP {
            return Decision(upstream: .direct, note: decision.note)
        }

        // The traffic of the local network is not part of the global mode: a
        // proxy on the internet cannot answer for a server on this network.
        //
        // The rules still decide - a rule that names this traffic says where
        // it goes - and this is about the traffic that no rule names.
        if options.localNetworkDirect, isLocalNetwork(target.address) {
            return Decision(upstream: .direct, note: decision.note)
        }

        return Decision(upstream: .proxy(endpoint), note: decision.note)
    }

    // What the gateway can take of a list of rules.
    //
    // The list of the rules goes into the gateway whole or not at all, so the
    // answer is about the whole list.
    struct Take: Equatable {
        // The actions that need a proxy or a chain that the gateway was not
        // given. They go in when the gateway mode is switched and the whole
        // set goes in with it.
        var missing: [String] = []
        // The actions that name something that is not in the list of the app
        // either: the rule is the one that is broken, and switching the
        // gateway mode does not make it right.
        var unknown: [String] = []
        // Whether the whole list can go into the gateway.
        var all: Bool { missing.isEmpty && unknown.isEmpty }
    }

    // What the gateway can take of a list of rules with the set it was given.
    //
    // The action of a rule is the id of a proxy or of a chain, so a rule
    // depends on the proxies and on the chains it names. Only the rules that
    // are on and that are about the traffic of the network are looked at: a
    // rule that is off is not read, and a rule that names a program is about
    // the traffic of this machine, which does not go through the gateway.
    //
    // Only the proxies and the chains that those rules really name are
    // looked at. A proxy that is in the list and that no rule names is not
    // the business of the rules: it must not stop them from going in, or
    // every proxy that is added would ask for the gateway to be switched.
    //
    // The set the gateway was given is the set that the filter of the machine
    // and the dns of this app were built with. A rule that names a proxy that
    // is not in that set - or that names one that is there but is a different
    // place now - would send the traffic of the network straight out instead
    // of through the proxy, so the rules are not given to the gateway then.
    static func whatTheGatewayCanTake(rules: [EngineRule],
                                       proxies: [ProxyEndpoint],
                                       chains: [String: [String]],
                                       as otherProxies: [ProxyEndpoint],
                                       otherChains: [String: [String]]) -> Take {
        var out = Take()
        for rule in rules {
            // a rule that is off is not read, and a rule that names a program
            // is about the traffic of this machine
            guard rule.enabled, !rule.hasProgram else { continue }
            let action = rule.action
            // the two actions that are not a proxy and not a chain
            if action == "DIRECT" || action == "BLOCK" { continue }
            if out.missing.contains(action) || out.unknown.contains(action) { continue }
            switch canTake(action: action, proxies: proxies, chains: chains,
                           as: otherProxies, otherChains: otherChains) {
            case .taken:
                continue
            case .missing:
                out.missing.append(action)
            case .unknown:
                out.unknown.append(action)
            }
        }
        return out
    }

    // Whether the gateway can take the action of a rule with the set it was
    // given.
    //
    // A proxy has to be the same place in both sets: the same kind, the same
    // host, the same port and the same name to get into it. The name of the
    // proxy is not compared: the person may have renamed it, and the traffic
    // goes to the same place either way.
    //
    // A chain has to be the same walk: the same proxies in the same order,
    // and every one of them has to be a proxy the gateway was given.
    //
    // A chain that cannot work is not taken either. The engine sends the
    // traffic of a chain that has no proxy in it, or a proxy that is not there,
    // or a proxy of a kind that cannot be in a chain, straight out - so such a
    // rule would let the traffic of the network out, and switching the gateway
    // mode would not make it right: the chain is broken in the app itself.
    private enum Verdict {
        case taken
        // the gateway was not given it: switching the gateway mode puts the
        // whole set in, and the rule goes in with it
        case missing
        // it is not in the list of the app either: the rule is the broken one
        case unknown
    }

    private static func canTake(action: String,
                                proxies: [ProxyEndpoint],
                                chains: [String: [String]],
                                as otherProxies: [ProxyEndpoint],
                                otherChains: [String: [String]]) -> Verdict {
        if let chainId = ProxyRuleEngine.chainId(from: action) {
            guard let hops = chains[chainId] else { return .unknown }
            // a chain that cannot work sends the traffic straight out
            guard !hops.isEmpty else { return .unknown }
            // The hops of the list of the app are looked at first: a chain that
            // is broken in the app is broken whatever the gateway was given,
            // and switching the gateway mode does not make it right.
            var endpoints: [ProxyEndpoint] = []
            for id in hops {
                guard let mine = proxies.first(where: { $0.id == id }) else { return .unknown }
                endpoints.append(mine)
            }
            // the same problems the engine finds when it walks a chain
            guard ProxyRuleEngine.chainProblems(endpoints).isEmpty else { return .unknown }
            // now the set that the gateway was given
            guard let otherHops = otherChains[chainId], otherHops == hops else { return .missing }
            for (index, id) in hops.enumerated() {
                guard let theirs = otherProxies.first(where: { $0.id == id }) else { return .missing }
                guard sameEndpoint(endpoints[index], theirs) else { return .missing }
            }
            return .taken
        }
        guard let mine = proxies.first(where: { $0.id == action }) else { return .unknown }
        guard let theirs = otherProxies.first(where: { $0.id == action }) else { return .missing }
        guard sameEndpoint(mine, theirs) else { return .missing }
        return .taken
    }

    // Whether the two proxies are the same place.
    private static func sameEndpoint(_ one: ProxyEndpoint, _ other: ProxyEndpoint) -> Bool {
        return one.type == other.type && one.host == other.host && one.port == other.port
            && one.username == other.username && one.password == other.password
    }

    // Whether the address is on the network of the clients.
    //
    // The clients of the network are on the network of the interface the
    // gateway mode runs on, and the machines they reach by name are on it
    // too: the printer of the office, the screen they cast to, the router
    // that gives out the addresses.
    //
    // The check is about the address the traffic was going to, and it asks
    // the same question the extension asks: is this place on this network or
    // on the network it is in?
    static func isLocalNetwork(_ address: String?) -> Bool {
        guard let address, !address.isEmpty else { return false }
        return LocalAddress.isLocal(address)
    }
}
