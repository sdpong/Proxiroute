import Foundation
import Darwin

// WP00 frozen contract: who may use the proxy server and the gateway.
//
// The policy is a machine-local security setting and is not part of a
// portable profile. Its field names are frozen for WP02 (proxy server) and
// WP05 (gateway). A missing policy means the old behaviour: every client is
// allowed when the mode is on.
//
// Evaluation order, the same for both sides:
//   1. a client that matches `deniedClients` is denied;
//   2. a client that matches `trustedClients` is allowed;
//   3. otherwise `defaultPolicy` decides.
// CIDR entries are normalized (trimmed, host bits cleared, single addresses
// written with /32 or /128). Invalid entries are ignored by `decision` and
// reported by `validationErrors`.

enum AccessDefaultPolicy: String, Codable, CaseIterable {
    case allow
    case deny
}

enum AccessDecision: String, Equatable {
    case allow
    case deny
}

enum AccessClientIdentity: String, Codable, CaseIterable {
    // Match the CIDR only (the initial implementation).
    case ip
    // Match the CIDR and, when a rule names a MAC, the MAC too.
    case ipAndMAC
}

enum AccessRejectAction: String, Codable, CaseIterable {
    // Drop the connection without an answer (PF block drop, or close the socket).
    case drop
    // Refuse with a protocol answer where one exists (PF block return).
    case reject
}

// One client entry: a CIDR and an optional MAC refinement.
struct AccessClientRule: Codable, Equatable, Hashable {
    var cidr: String
    var mac: String?
    var label: String?

    init(cidr: String, mac: String? = nil, label: String? = nil) {
        self.cidr = cidr
        self.mac = mac
        self.label = label
    }

    // Normalizes a CIDR. A single address gets /32 (IPv4) or /128 (IPv6).
    // Returns nil for an invalid address or prefix.
    static func normalizeCIDR(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        let host = String(parts[0])
        var prefix: Int? = nil
        if parts.count == 2 {
            guard let p = Int(parts[1]), p >= 0 else { return nil }
            prefix = p
        }
        if let bytes = parseIPv4(host) {
            let p = prefix ?? 32
            guard p >= 0 && p <= 32 else { return nil }
            let masked = maskBytes(bytes, prefix: p)
            return "\(masked[0]).\(masked[1]).\(masked[2]).\(masked[3])/\(p)"
        }
        if let bytes = parseIPv6(host) {
            let p = prefix ?? 128
            guard p >= 0 && p <= 128 else { return nil }
            let masked = maskBytes(bytes, prefix: p)
            guard let text = formatIPv6(masked) else { return nil }
            return "\(text)/\(p)"
        }
        return nil
    }

    // Normalizes a MAC to lower-case colon-separated pairs.
    static func normalizeMAC(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let unified = text.replacingOccurrences(of: "-", with: ":")
        let parts = unified.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        var out: [String] = []
        for part in parts {
            guard part.count == 2, part.allSatisfy({ $0.isHexDigit }) else { return nil }
            out.append(String(part))
        }
        return out.joined(separator: ":")
    }

    // The rule with its CIDR and MAC normalized, or nil when it is invalid.
    var normalized: AccessClientRule? {
        guard let c = AccessClientRule.normalizeCIDR(cidr) else { return nil }
        var normalizedMAC: String? = nil
        if let mac = mac, !mac.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let m = AccessClientRule.normalizeMAC(mac) else { return nil }
            normalizedMAC = m
        }
        return AccessClientRule(cidr: c, mac: normalizedMAC, label: label)
    }

    var isValid: Bool { normalized != nil }

    // Whether a normalized rule names an IPv4 network.
    var isIPv4CIDR: Bool {
        guard let normalized = normalized else { return false }
        let host = normalized.cidr.split(separator: "/").first.map(String.init) ?? ""
        return AccessClientRule.parseIPv4(host) != nil
    }

    // Whether a normalized rule names an IPv6 network.
    //
    // WP14: the gateway writes a rule of the filter for each family, so an
    // ipv6 client of the network is kept out or taken in by the same policy
    // as an ipv4 one.
    var isIPv6CIDR: Bool {
        guard let normalized = normalized else { return false }
        let host = normalized.cidr.split(separator: "/").first.map(String.init) ?? ""
        return AccessClientRule.parseIPv6(host) != nil
    }

    // Whether the client matches this rule. Invalid rules never match.
    func matches(ip: String, mac clientMAC: String? = nil, identity: AccessClientIdentity = .ip) -> Bool {
        guard let rule = normalized,
              let net = AccessClientRule.parseCIDRNormalized(rule.cidr),
              let address = AccessClientRule.parseAddress(ip) else { return false }
        guard net.family == address.family else { return false }
        guard AccessClientRule.prefixEqual(net.bytes, address.bytes, prefix: net.prefix) else { return false }
        if identity == .ipAndMAC, let required = rule.mac {
            guard let clientMAC = clientMAC,
                  let got = AccessClientRule.normalizeMAC(clientMAC) else { return false }
            return got == required
        }
        return true
    }

    // MARK: - address parsing (pure Foundation/Darwin, no NetworkExtension)

    private struct ParsedCIDR {
        let family: Int32
        let bytes: [UInt8]
        let prefix: Int
    }

    private struct ParsedAddress {
        let family: Int32
        let bytes: [UInt8]
    }

    private static func parseIPv4(_ text: String) -> [UInt8]? {
        var addr = in_addr()
        let ok = text.withCString { inet_pton(AF_INET, $0, &addr) }
        guard ok == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func parseIPv6(_ text: String) -> [UInt8]? {
        var addr = in6_addr()
        let ok = text.withCString { inet_pton(AF_INET6, $0, &addr) }
        guard ok == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func formatIPv6(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 16 else { return nil }
        var addr = in6_addr()
        withUnsafeMutableBytes(of: &addr) { raw in
            for i in 0..<16 { raw[i] = bytes[i] }
        }
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let ok = withUnsafePointer(to: &addr) { ptr in
            buf.withUnsafeMutableBufferPointer { b in
                inet_ntop(AF_INET6, ptr, b.baseAddress, socklen_t(b.count))
            }
        }
        guard ok != nil else { return nil }
        return String(cString: buf)
    }

    private static func maskBytes(_ bytes: [UInt8], prefix: Int) -> [UInt8] {
        var out = bytes
        for i in 0..<out.count {
            let start = i * 8
            if start >= prefix {
                out[i] = 0
            } else if start + 8 > prefix {
                let keep = prefix - start
                let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - keep))
                out[i] &= mask
            }
        }
        return out
    }

    private static func prefixEqual(_ a: [UInt8], _ b: [UInt8], prefix: Int) -> Bool {
        guard a.count == b.count else { return false }
        let full = prefix / 8
        let rem = prefix % 8
        for i in 0..<full where a[i] != b[i] { return false }
        if rem > 0 {
            let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - rem))
            if (a[full] & mask) != (b[full] & mask) { return false }
        }
        return true
    }

    private static func parseAddress(_ raw: String) -> ParsedAddress? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let bytes = parseIPv4(text) {
            return ParsedAddress(family: AF_INET, bytes: bytes)
        }
        if let bytes = parseIPv6(text) {
            return ParsedAddress(family: AF_INET6, bytes: bytes)
        }
        return nil
    }

    private static func parseCIDRNormalized(_ normalized: String) -> ParsedCIDR? {
        let parts = normalized.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let p = Int(parts[1]) else { return nil }
        let host = String(parts[0])
        if let bytes = parseIPv4(host) {
            guard p >= 0 && p <= 32 else { return nil }
            return ParsedCIDR(family: AF_INET, bytes: bytes, prefix: p)
        }
        if let bytes = parseIPv6(host) {
            guard p >= 0 && p <= 128 else { return nil }
            return ParsedCIDR(family: AF_INET6, bytes: bytes, prefix: p)
        }
        return nil
    }
}

// Server authentication. The password is never inline: it is a CredentialRef.
struct ServerAuthenticationPolicy: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable {
        case none
        case usernamePassword
    }

    var mode: Mode
    var username: String?
    var passwordRef: CredentialRef?

    enum CodingKeys: String, CodingKey {
        case mode, username, passwordRef
    }

    init(mode: Mode = .none, username: String? = nil, passwordRef: CredentialRef? = nil) {
        self.mode = mode
        self.username = username
        self.passwordRef = passwordRef
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decodeIfPresent(String.self, forKey: .mode) ?? Mode.none.rawValue
        mode = Mode(rawValue: raw) ?? .none
        username = try c.decodeIfPresent(String.self, forKey: .username)
        passwordRef = try c.decodeIfPresent(CredentialRef.self, forKey: .passwordRef)
    }
}

struct GatewayAccessControl: Codable, Equatable {
    var enabled: Bool
    var defaultPolicy: AccessDefaultPolicy
    var trustedClients: [AccessClientRule]
    var deniedClients: [AccessClientRule]
    var clientIdentity: AccessClientIdentity
    var rejectAction: AccessRejectAction
    var auditDenied: Bool
    var auditAllowed: Bool

    enum CodingKeys: String, CodingKey {
        case enabled, defaultPolicy, trustedClients, deniedClients
        case clientIdentity, rejectAction, auditDenied, auditAllowed
    }

    init(enabled: Bool = false,
         defaultPolicy: AccessDefaultPolicy = .allow,
         trustedClients: [AccessClientRule] = [],
         deniedClients: [AccessClientRule] = [],
         clientIdentity: AccessClientIdentity = .ip,
         rejectAction: AccessRejectAction = .drop,
         auditDenied: Bool = true,
         auditAllowed: Bool = false) {
        self.enabled = enabled
        self.defaultPolicy = defaultPolicy
        self.trustedClients = trustedClients
        self.deniedClients = deniedClients
        self.clientIdentity = clientIdentity
        self.rejectAction = rejectAction
        self.auditDenied = auditDenied
        self.auditAllowed = auditAllowed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let rawDefault = try c.decodeIfPresent(String.self, forKey: .defaultPolicy) ?? AccessDefaultPolicy.allow.rawValue
        defaultPolicy = AccessDefaultPolicy(rawValue: rawDefault) ?? .allow
        trustedClients = try c.decodeIfPresent([AccessClientRule].self, forKey: .trustedClients) ?? []
        deniedClients = try c.decodeIfPresent([AccessClientRule].self, forKey: .deniedClients) ?? []
        let rawIdentity = try c.decodeIfPresent(String.self, forKey: .clientIdentity) ?? AccessClientIdentity.ip.rawValue
        clientIdentity = AccessClientIdentity(rawValue: rawIdentity) ?? .ip
        let rawReject = try c.decodeIfPresent(String.self, forKey: .rejectAction) ?? AccessRejectAction.drop.rawValue
        rejectAction = AccessRejectAction(rawValue: rawReject) ?? .drop
        auditDenied = try c.decodeIfPresent(Bool.self, forKey: .auditDenied) ?? true
        auditAllowed = try c.decodeIfPresent(Bool.self, forKey: .auditAllowed) ?? false
    }

    // The decision for one client. A disabled policy allows everyone.
    func decision(forIP ip: String, mac: String? = nil) -> AccessDecision {
        guard enabled else { return .allow }
        for rule in deniedClients where rule.matches(ip: ip, mac: mac, identity: clientIdentity) {
            return .deny
        }
        for rule in trustedClients where rule.matches(ip: ip, mac: mac, identity: clientIdentity) {
            return .allow
        }
        return defaultPolicy == .deny ? .deny : .allow
    }

    // Both address families are valid for the gateway since WP14: the helper
    // writes the translation and filtering rules of the family a client is
    // on, and the policy is kept out or taken in by the same rule for both.
    func validationErrors() -> [String] {
        var out: [String] = []
        for (i, rule) in trustedClients.enumerated() where rule.normalized == nil {
            out.append("gateway.trustedClients[\(i)] is invalid")
        }
        for (i, rule) in deniedClients.enumerated() where rule.normalized == nil {
            out.append("gateway.deniedClients[\(i)] is invalid")
        }
        return out
    }
}

struct ServerAccessControl: Codable, Equatable {
    var enabled: Bool
    var defaultPolicy: AccessDefaultPolicy
    var trustedClients: [AccessClientRule]
    var deniedClients: [AccessClientRule]
    var clientIdentity: AccessClientIdentity
    var auditDenied: Bool
    var auditAllowed: Bool
    var authentication: ServerAuthenticationPolicy

    enum CodingKeys: String, CodingKey {
        case enabled, defaultPolicy, trustedClients, deniedClients
        case clientIdentity, auditDenied, auditAllowed, authentication
    }

    init(enabled: Bool = false,
         defaultPolicy: AccessDefaultPolicy = .allow,
         trustedClients: [AccessClientRule] = [],
         deniedClients: [AccessClientRule] = [],
         clientIdentity: AccessClientIdentity = .ip,
         auditDenied: Bool = true,
         auditAllowed: Bool = false,
         authentication: ServerAuthenticationPolicy = ServerAuthenticationPolicy()) {
        self.enabled = enabled
        self.defaultPolicy = defaultPolicy
        self.trustedClients = trustedClients
        self.deniedClients = deniedClients
        self.clientIdentity = clientIdentity
        self.auditDenied = auditDenied
        self.auditAllowed = auditAllowed
        self.authentication = authentication
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let rawDefault = try c.decodeIfPresent(String.self, forKey: .defaultPolicy) ?? AccessDefaultPolicy.allow.rawValue
        defaultPolicy = AccessDefaultPolicy(rawValue: rawDefault) ?? .allow
        trustedClients = try c.decodeIfPresent([AccessClientRule].self, forKey: .trustedClients) ?? []
        deniedClients = try c.decodeIfPresent([AccessClientRule].self, forKey: .deniedClients) ?? []
        let rawIdentity = try c.decodeIfPresent(String.self, forKey: .clientIdentity) ?? AccessClientIdentity.ip.rawValue
        clientIdentity = AccessClientIdentity(rawValue: rawIdentity) ?? .ip
        auditDenied = try c.decodeIfPresent(Bool.self, forKey: .auditDenied) ?? true
        auditAllowed = try c.decodeIfPresent(Bool.self, forKey: .auditAllowed) ?? false
        authentication = try c.decodeIfPresent(ServerAuthenticationPolicy.self, forKey: .authentication) ?? ServerAuthenticationPolicy()
    }

    // The server can be reached over IPv4 or IPv6, so both CIDR families are allowed.
    func decision(forIP ip: String, mac: String? = nil) -> AccessDecision {
        guard enabled else { return .allow }
        for rule in deniedClients where rule.matches(ip: ip, mac: mac, identity: clientIdentity) {
            return .deny
        }
        for rule in trustedClients where rule.matches(ip: ip, mac: mac, identity: clientIdentity) {
            return .allow
        }
        return defaultPolicy == .deny ? .deny : .allow
    }

    func validationErrors() -> [String] {
        var out: [String] = []
        for (i, rule) in trustedClients.enumerated() where rule.normalized == nil {
            out.append("server.trustedClients[\(i)] is invalid")
        }
        for (i, rule) in deniedClients.enumerated() where rule.normalized == nil {
            out.append("server.deniedClients[\(i)] is invalid")
        }
        if authentication.mode == .usernamePassword {
            if (authentication.username ?? "").isEmpty {
                out.append("server.authentication.username is empty")
            }
            if authentication.passwordRef?.isValid != true {
                out.append("server.authentication.passwordRef is missing or invalid")
            }
        }
        return out
    }
}

struct AccessControlPolicy: Codable, Equatable {
    static let currentVersion = 1

    var schemaVersion: Int
    var gateway: GatewayAccessControl
    var server: ServerAccessControl

    enum CodingKeys: String, CodingKey {
        case schemaVersion, gateway, server
    }

    init(schemaVersion: Int = AccessControlPolicy.currentVersion,
         gateway: GatewayAccessControl = GatewayAccessControl(),
         server: ServerAccessControl = ServerAccessControl()) {
        self.schemaVersion = schemaVersion
        self.gateway = gateway
        self.server = server
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? AccessControlPolicy.currentVersion
        gateway = try c.decodeIfPresent(GatewayAccessControl.self, forKey: .gateway) ?? GatewayAccessControl()
        server = try c.decodeIfPresent(ServerAccessControl.self, forKey: .server) ?? ServerAccessControl()
    }

    func decisionForGateway(ip: String, mac: String? = nil) -> AccessDecision {
        return gateway.decision(forIP: ip, mac: mac)
    }

    func decisionForServer(ip: String, mac: String? = nil) -> AccessDecision {
        return server.decision(forIP: ip, mac: mac)
    }

    func validationErrors() -> [String] {
        return gateway.validationErrors() + server.validationErrors()
    }
}
