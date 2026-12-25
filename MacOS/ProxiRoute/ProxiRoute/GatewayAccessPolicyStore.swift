import Foundation

// WP05: where the gateway access policy of this machine is kept.
//
// The policy is a setting of the machine and not of a profile: it says who
// may use this machine as a gateway, and it is not carried from one profile
// to another. It is stored under a key of its own next to the routing
// options, so that the existing routeSettings shape does not change.
//
// A stored value that cannot be read is the old behaviour: the policy is off
// and every client is allowed.
enum GatewayAccessPolicyStore {

    static let storageKey = "gatewayAccessControl"

    // What is stored. A value that was never written, or that does not
    // decode, is the old behaviour: the policy is off, the default policy
    // allows every client, and there are no rules.
    static func load(from defaults: UserDefaults = .standard) -> GatewayAccessControl {
        guard let data = defaults.data(forKey: storageKey),
              let policy = try? JSONDecoder().decode(GatewayAccessControl.self, from: data) else {
            return GatewayAccessControl()
        }
        return policy
    }

    // Saves the policy.
    static func save(_ policy: GatewayAccessControl, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(policy) else { return }
        defaults.set(data, forKey: storageKey)
    }

    // The rules of a list of clients, as they are typed in the window: one
    // per line, or separated by commas. A rule is a CIDR and, when it is
    // given, a MAC after it. An entry that is not valid is kept as it was
    // written, so that validationErrors can point at it.
    static func parseClientList(_ text: String) -> [AccessClientRule] {
        var rules: [AccessClientRule] = []
        let parts = text.components(separatedBy: CharacterSet(charactersIn: ",;\n\r"))
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            let cidr = tokens.first ?? trimmed
            let mac = tokens.count > 1 ? tokens[1] : nil
            rules.append(AccessClientRule(cidr: cidr, mac: mac))
        }
        return rules
    }

    // The text of a list of clients, as the window shows it.
    static func formatClientList(_ rules: [AccessClientRule]) -> String {
        return rules.map { rule in
            if let mac = rule.mac, !mac.isEmpty { return "\(rule.cidr) \(mac)" }
            return rule.cidr
        }.joined(separator: "\n")
    }
}

// WP05: the second line of admission in the app.
//
// The filter of the machine is the first line, and it is the one that keeps
// a denied client out before any traffic is taken in. The app checks the
// client again when a connection or a datagram arrives, so that a policy
// that changed while connections were open, or a filter that did not take a
// rule, is still not a way in. The checks are values of their own so that
// they can be tried without a machine.
enum GatewayClientAdmission {

    // The decision for one client of the gateway. The traffic of this
    // machine is never refused by a policy of the clients: it is the machine
    // itself, not a client of the network.
    static func decision(clientAddress: String,
                         ownAddresses: Set<String>,
                         policy: GatewayAccessControl) -> AccessDecision {
        if ownAddresses.contains(clientAddress) { return .allow }
        return policy.decision(forIP: clientAddress)
    }

    // The line of the log for a decision, or nothing when the policy does
    // not ask for that decision to be audited. The line carries the address
    // of the client and the transport and nothing else: no proxy address and
    // no credential is ever written down.
    static func auditMessage(clientAddress: String,
                             transport: String,
                             decision: AccessDecision,
                             policy: GatewayAccessControl) -> String? {
        guard policy.enabled else { return nil }
        switch decision {
        case .deny:
            guard policy.auditDenied else { return nil }
            return "A client was denied by the access control policy: \(clientAddress) (\(transport))"
        case .allow:
            guard policy.auditAllowed else { return nil }
            return "A client was allowed by the access control policy: \(clientAddress) (\(transport))"
        }
    }
}
