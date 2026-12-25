import Foundation

// WP08: the per-client limits and the labels of the clients of the gateway.
//
// Both are settings of the machine and not of a profile: a limit says how
// many connections one client of the network may hold at once, and a label
// is the name a person gives to the address of a client so that the window
// and the log say something a person recognises. They are stored under keys
// of their own beside the access policy, so that the routing options and the
// profiles keep their shape.
//
// A stored value that cannot be read is the old behaviour: no limit and no
// label. A label is a short text chosen by the person; no proxy address and
// no credential is ever kept in it.

// What may be kept for one client. The client is an address or a CIDR, the
// same shape the access policy uses. A limit of zero or less is not a limit.
struct GatewayClientLimit: Codable, Equatable {
    var client: String
    var maxConnections: Int

    // Whether the client of this address is the one of the limit.
    func matches(clientAddress: String) -> Bool {
        return AccessClientRule(cidr: client).matches(ip: clientAddress)
    }

    // The limit that is about this client, when there is one.
    //
    // An entry for the address itself wins over an entry for a subnet the
    // address is in, so that one terminal of a subnet can be held to a
    // limit of its own. Otherwise the first subnet that holds it decides.
    static func limit(for clientAddress: String, in limits: [GatewayClientLimit]) -> GatewayClientLimit? {
        let normalizedClient = AccessClientRule.normalizeCIDR(clientAddress)
        var subnet: GatewayClientLimit? = nil
        for limit in limits where limit.matches(clientAddress: clientAddress) {
            if let normalizedClient, AccessClientRule.normalizeCIDR(limit.client) == normalizedClient {
                return limit
            }
            if subnet == nil { subnet = limit }
        }
        return subnet
    }

    // The line of the log for a client that was turned away because of the
    // limit. It carries the address of the client, its label when it has one
    // and the transport, and nothing else: no proxy address and no
    // credential is ever written down.
    static func auditMessage(clientAddress: String, transport: String, label: String?) -> String {
        if let label, !label.isEmpty {
            return "A client was turned away by the client limit: \(clientAddress) (\(label)) (\(transport))"
        }
        return "A client was turned away by the client limit: \(clientAddress) (\(transport))"
    }
}

// Where the limits of the clients are kept.
enum GatewayClientLimitsStore {

    static let storageKey = "gatewayClientLimits"

    // What is stored. A value that was never written, or that does not
    // decode, is the old behaviour: there is no limit.
    static func load(from defaults: UserDefaults = .standard) -> [GatewayClientLimit] {
        guard let data = defaults.data(forKey: storageKey),
              let limits = try? JSONDecoder().decode([GatewayClientLimit].self, from: data) else {
            return []
        }
        return limits
    }

    static func save(_ limits: [GatewayClientLimit], to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(limits) else { return }
        defaults.set(data, forKey: storageKey)
    }

    // The limits as they are typed in the window: one per line, an address
    // or a CIDR and the number of connections after it. An entry that is not
    // valid is left out: a limit that cannot be read is not a limit.
    static func parseLimits(_ text: String) -> [GatewayClientLimit] {
        var limits: [GatewayClientLimit] = []
        let parts = text.components(separatedBy: CharacterSet(charactersIn: ",;\n\r"))
        for part in parts {
            let tokens = part.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard tokens.count >= 2,
                  let normalized = AccessClientRule.normalizeCIDR(tokens[0]),
                  let max = Int(tokens[1]), max > 0 else { continue }
            limits.append(GatewayClientLimit(client: normalized, maxConnections: max))
        }
        return limits
    }

    // The text of the limits, as the window shows them.
    static func formatLimits(_ limits: [GatewayClientLimit]) -> String {
        return limits.map { "\($0.client) \($0.maxConnections)" }.joined(separator: "\n")
    }
}

// Where the labels of the clients are kept: an address of a client and the
// name a person gave it. The name is shown next to the address; it does not
// change how a client is matched and it is never sent anywhere.
enum GatewayClientNamesStore {

    static let storageKey = "gatewayClientNames"

    static func load(from defaults: UserDefaults = .standard) -> [String: String] {
        guard let data = defaults.data(forKey: storageKey),
              let names = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return names
    }

    static func save(_ names: [String: String], to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(names) else { return }
        defaults.set(data, forKey: storageKey)
    }

    // The label of an address, when it has one. Both the address as written
    // and its normalized form are looked at, so that the label is found the
    // same way whether the address came from a socket or from the window.
    static func label(for address: String, in names: [String: String]) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let label = names[trimmed], !label.isEmpty { return label }
        if let normalized = AccessClientRule.normalizeCIDR(trimmed),
           let label = names[normalized], !label.isEmpty {
            return label
        }
        return nil
    }

    // The address as the window shows it: the address itself, with the label
    // beside it when it has one.
    static func displayName(for address: String, in names: [String: String]) -> String {
        guard let label = label(for: address, in: names) else { return address }
        return "\(address) (\(label))"
    }

    // The same, read from the store: for the places that have no list of
    // the names at hand, such as a line of the log that is written when a
    // client is turned away.
    static func label(for address: String, defaults: UserDefaults = .standard) -> String? {
        return label(for: address, in: load(from: defaults))
    }

    static func displayName(for address: String, defaults: UserDefaults = .standard) -> String {
        return displayName(for: address, in: load(from: defaults))
    }

    // The labels as they are typed in the window: one per line, the address
    // and the label after it. A line whose address is not an address or whose
    // label is empty is left out.
    static func parse(_ text: String) -> [String: String] {
        var names: [String: String] = [:]
        for line in text.components(separatedBy: CharacterSet(charactersIn: "\n\r")) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let pieces = trimmed.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard pieces.count == 2,
                  let normalized = AccessClientRule.normalizeCIDR(String(pieces[0])),
                  let label = sanitized(String(pieces[1])) else { continue }
            names[normalized] = label
        }
        return names
    }

    // The text of the labels, one per line in the order of the addresses.
    static func format(_ names: [String: String]) -> String {
        return names.keys.sorted().map { "\($0) \(names[$0] ?? "")" }.joined(separator: "\n")
    }

    // A label is one short line of text: the line breaks and the other
    // control characters would make it more than a line in the window and in
    // the log. The text is trimmed and cut to a length that fits a column.
    private static func sanitized(_ raw: String) -> String? {
        let cleaned = raw.unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) }
            .map { String($0) }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(32))
    }
}

// The connections that are open right now for every client, and the limits
// in force.
//
// The limiter is asked before a connection is taken any further and is told
// when the connection is over. A client that has reached its limit is turned
// away; a client that has no limit is always let in. The lock is held for a
// lookup and a count and nothing else, so the threads of the traffic do not
// wait for one another.
final class GatewayClientLimiter {

    private let lock = NSLock()
    private var limits: [GatewayClientLimit] = []
    private var active: [String: Int] = [:]

    init(limits: [GatewayClientLimit] = []) {
        self.limits = limits
    }

    func update(limits newLimits: [GatewayClientLimit]) {
        lock.lock()
        limits = newLimits
        lock.unlock()
    }

    // The limit that is about this client, when there is one. The flow of
    // the datagrams asks it as well, to count the flows of the client.
    func limit(for clientAddress: String) -> GatewayClientLimit? {
        lock.lock()
        defer { lock.unlock() }
        return GatewayClientLimit.limit(for: clientAddress, in: limits)
    }

    // Takes one place for the client. False when the client has reached its
    // limit: the connection must not be carried.
    func tryAcquire(clientAddress: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let max = GatewayClientLimit.limit(for: clientAddress, in: limits)?.maxConnections, max > 0,
           active[clientAddress, default: 0] >= max {
            return false
        }
        active[clientAddress, default: 0] += 1
        return true
    }

    // Gives back the place that tryAcquire took.
    func release(clientAddress: String) {
        lock.lock()
        defer { lock.unlock() }
        let count = (active[clientAddress] ?? 0) - 1
        if count <= 0 {
            active.removeValue(forKey: clientAddress)
        } else {
            active[clientAddress] = count
        }
    }

    // How many connections of the client are open right now.
    func activeCount(for clientAddress: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return active[clientAddress] ?? 0
    }
}
