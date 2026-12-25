import Foundation
import CoreFoundation

// WP00 frozen contract: profile vNext (schemaVersion 2).
//
// Canonical top-level keys stay the existing lower-camel keys so the CLI,
// PPX import and the app's stored working keys keep their shape:
//   schemaVersion, name, proxyConfigs, proxyRules, proxyChains,
//   dnsEnabled, dnsPolicy, trafficLoggingEnabled, closeToMenuBar,
//   runAtStartup, routing, plus unknown keys kept in additionalFields.
//
// A profile without `schemaVersion` is legacy (currently macOS exports and
// Windows "Version": "1.0"). `decode` migrates the legacy lowercase and
// PascalCase layouts into the vNext document; `encode` always writes
// schemaVersion 2 and never writes a plaintext password.
//
// Frozen new fields:
//   Proxy: credentialRef, auth, tls (legacy password is read into
//          legacyPassword for migration and is never encoded)
//   Rule:  id (stable, read legacy localId/Id), comment, outboundInterface,
//          clientMatch
//   Chain: policy (ChainPolicy)
//   Document: routing (Routing?), unknown fields preserved on every object

enum ProfileJSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([ProfileJSONValue])
    case object([String: ProfileJSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
            return
        }
        if let b = try? c.decode(Bool.self) {
            self = .bool(b)
            return
        }
        if let n = try? c.decode(Double.self) {
            self = .number(n)
            return
        }
        if let s = try? c.decode(String.self) {
            self = .string(s)
            return
        }
        if let a = try? c.decode([ProfileJSONValue].self) {
            self = .array(a)
            return
        }
        if let o = try? c.decode([String: ProfileJSONValue].self) {
            self = .object(o)
            return
        }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value")
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    static func from(_ any: Any) -> ProfileJSONValue? {
        if any is NSNull { return .null }
        if let s = any as? String { return .string(s) }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        }
        if let a = any as? [Any] {
            var out: [ProfileJSONValue] = []
            for item in a {
                guard let v = from(item) else { return nil }
                out.append(v)
            }
            return .array(out)
        }
        if let d = any as? [String: Any] {
            var out: [String: ProfileJSONValue] = [:]
            for (k, v) in d {
                guard let pv = from(v) else { return nil }
                out[k] = pv
            }
            return .object(out)
        }
        return nil
    }

    var objectValue: [String: ProfileJSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var intValue: Int? {
        if case .number(let n) = self, n.rounded() == n, n >= Double(Int.min), n <= Double(Int.max) {
            return Int(n)
        }
        return nil
    }
}

struct ProfileDynamicKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init(_ string: String) {
        self.stringValue = string
        self.intValue = nil
    }

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

enum ProfileSchema {
    static let currentVersion = 2
    static let legacyVersion = 1

    enum SchemaError: Error, Equatable {
        case notJSONObject
        case unsupportedVersion(Int)
        case missingField(String)
        case invalidValue(String)
    }

    // MARK: - proxies

    struct ProxyAuth: Codable, Equatable {
        enum Method: String, Codable, CaseIterable {
            case none
            case basic
            case digest
            case ntlm
            case kerberos
            case externalURL
        }

        var method: Method
        var authenticationURL: String?

        enum CodingKeys: String, CodingKey {
            case method, authenticationURL
        }

        init(method: Method = .basic, authenticationURL: String? = nil) {
            self.method = method
            self.authenticationURL = authenticationURL
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let raw = try c.decodeIfPresent(String.self, forKey: .method) {
                // WP10b: an unknown method is refused instead of being read as
                // Basic, so a profile never silently downgrades its auth.
                guard let parsed = Method(rawValue: raw) else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .method, in: c,
                        debugDescription: "unknown proxy authentication method '\(raw)'")
                }
                method = parsed
            } else {
                method = .basic
            }
            authenticationURL = try c.decodeIfPresent(String.self, forKey: .authenticationURL)
        }
    }

    struct ProxyTLS: Codable, Equatable {
        enum Trust: String, Codable, CaseIterable {
            case system
            case pinned
        }

        var serverName: String?
        var trust: Trust
        var pinnedCertificateSHA256: [String]

        enum CodingKeys: String, CodingKey {
            case serverName, trust, pinnedCertificateSHA256
        }

        init(serverName: String? = nil,
             trust: Trust = .system,
             pinnedCertificateSHA256: [String] = []) {
            self.serverName = serverName
            self.trust = trust
            self.pinnedCertificateSHA256 = pinnedCertificateSHA256
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            serverName = try c.decodeIfPresent(String.self, forKey: .serverName)
            let raw = try c.decodeIfPresent(String.self, forKey: .trust) ?? Trust.system.rawValue
            trust = Trust(rawValue: raw) ?? .system
            pinnedCertificateSHA256 = try c.decodeIfPresent([String].self, forKey: .pinnedCertificateSHA256) ?? []
        }
    }

    struct Proxy: Codable, Equatable {
        var id: String
        var name: String
        var type: String
        var host: String
        var port: Int
        var username: String?
        // The only place a password belongs in vNext.
        var credentialRef: CredentialRef?
        var sendDomain: Bool
        var sendAppId: Bool
        var auth: ProxyAuth?
        var tls: ProxyTLS?
        // Legacy plaintext read from an old profile so WP01 can move it to
        // the Keychain. It is never encoded.
        var legacyPassword: String?
        var additionalFields: [String: ProfileJSONValue]

        enum CodingKeys: String, CodingKey {
            case id, name, type, host, port, username, credentialRef
            case sendDomain, sendAppId, auth, tls
        }

        static let knownKeys: Set<String> = [
            "id", "name", "type", "host", "port", "username", "credentialRef",
            "sendDomain", "sendAppId", "auth", "tls"
        ]

        init(id: String,
             name: String = "",
             type: String = "",
             host: String = "",
             port: Int = 0,
             username: String? = nil,
             credentialRef: CredentialRef? = nil,
             sendDomain: Bool = true,
             sendAppId: Bool = false,
             auth: ProxyAuth? = nil,
             tls: ProxyTLS? = nil,
             legacyPassword: String? = nil,
             additionalFields: [String: ProfileJSONValue] = [:]) {
            self.id = id
            self.name = name
            self.type = type
            self.host = host
            self.port = port
            self.username = username
            self.credentialRef = credentialRef
            self.sendDomain = sendDomain
            self.sendAppId = sendAppId
            self.auth = auth
            self.tls = tls
            self.legacyPassword = legacyPassword
            self.additionalFields = additionalFields
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            type = (try c.decodeIfPresent(String.self, forKey: .type) ?? "").lowercased()
            host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
            if let n = try? c.decode(Int.self, forKey: .port) {
                port = n
            } else if let s = try? c.decode(String.self, forKey: .port), let n = Int(s) {
                port = n
            } else {
                port = 0
            }
            username = try c.decodeIfPresent(String.self, forKey: .username)
            credentialRef = try c.decodeIfPresent(CredentialRef.self, forKey: .credentialRef)
            sendDomain = try c.decodeIfPresent(Bool.self, forKey: .sendDomain) ?? true
            sendAppId = try c.decodeIfPresent(Bool.self, forKey: .sendAppId) ?? false
            auth = try c.decodeIfPresent(ProxyAuth.self, forKey: .auth)
            tls = try c.decodeIfPresent(ProxyTLS.self, forKey: .tls)
            let dc = try decoder.container(keyedBy: ProfileDynamicKey.self)
            legacyPassword = try dc.decodeIfPresent(String.self, forKey: ProfileDynamicKey("password"))
            var extras: [String: ProfileJSONValue] = [:]
            for key in dc.allKeys where !Proxy.knownKeys.contains(key.stringValue)
                && key.stringValue != "password" && key.stringValue != "Password" {
                extras[key.stringValue] = try dc.decode(ProfileJSONValue.self, forKey: key)
            }
            additionalFields = extras
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: ProfileDynamicKey.self)
            try c.encode(id, forKey: ProfileDynamicKey("id"))
            try c.encode(name, forKey: ProfileDynamicKey("name"))
            try c.encode(type, forKey: ProfileDynamicKey("type"))
            try c.encode(host, forKey: ProfileDynamicKey("host"))
            try c.encode(port, forKey: ProfileDynamicKey("port"))
            try c.encodeIfPresent(username, forKey: ProfileDynamicKey("username"))
            try c.encodeIfPresent(credentialRef, forKey: ProfileDynamicKey("credentialRef"))
            try c.encode(sendDomain, forKey: ProfileDynamicKey("sendDomain"))
            try c.encode(sendAppId, forKey: ProfileDynamicKey("sendAppId"))
            try c.encodeIfPresent(auth, forKey: ProfileDynamicKey("auth"))
            try c.encodeIfPresent(tls, forKey: ProfileDynamicKey("tls"))
            for (k, v) in additionalFields where !Proxy.knownKeys.contains(k)
                && k != "password" && k != "Password" && k != "legacyPassword" {
                try c.encode(v, forKey: ProfileDynamicKey(k))
            }
        }
    }

    // MARK: - rules

    struct RuleClientMatch: Codable, Equatable {
        var addresses: [String]
        var subnets: [String]
        var macs: [String]

        enum CodingKeys: String, CodingKey {
            case addresses, subnets, macs
        }

        init(addresses: [String] = [], subnets: [String] = [], macs: [String] = []) {
            self.addresses = addresses
            self.subnets = subnets
            self.macs = macs
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            addresses = try c.decodeIfPresent([String].self, forKey: .addresses) ?? []
            subnets = try c.decodeIfPresent([String].self, forKey: .subnets) ?? []
            macs = try c.decodeIfPresent([String].self, forKey: .macs) ?? []
        }

        var isEmpty: Bool { addresses.isEmpty && subnets.isEmpty && macs.isEmpty }
    }

    struct Rule: Codable, Equatable {
        var id: String
        var name: String
        var comment: String
        var processNames: String
        var targetHosts: String
        var targetPorts: String
        var ruleProtocol: String
        var action: String
        var enabled: Bool
        var outboundInterface: String
        var clientMatch: RuleClientMatch?
        var additionalFields: [String: ProfileJSONValue]

        enum CodingKeys: String, CodingKey {
            case id, name, comment, processNames, targetHosts, targetPorts
            case ruleProtocol = "protocol"
            case action, enabled, outboundInterface, clientMatch
        }

        static let knownKeys: Set<String> = [
            "id", "name", "comment", "processNames", "targetHosts", "targetPorts",
            "protocol", "action", "enabled", "outboundInterface", "clientMatch"
        ]

        init(id: String = UUID().uuidString,
             name: String = "",
             comment: String = "",
             processNames: String = "",
             targetHosts: String = "",
             targetPorts: String = "",
             ruleProtocol: String = "BOTH",
             action: String = "DIRECT",
             enabled: Bool = true,
             outboundInterface: String = "",
             clientMatch: RuleClientMatch? = nil,
             additionalFields: [String: ProfileJSONValue] = [:]) {
            self.id = id
            self.name = name
            self.comment = comment
            self.processNames = processNames
            self.targetHosts = targetHosts
            self.targetPorts = targetPorts
            self.ruleProtocol = ruleProtocol
            self.action = action
            self.enabled = enabled
            self.outboundInterface = outboundInterface
            self.clientMatch = clientMatch
            self.additionalFields = additionalFields
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let dc = try decoder.container(keyedBy: ProfileDynamicKey.self)
            let legacyId = try dc.decodeIfPresent(String.self, forKey: ProfileDynamicKey("localId"))
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? legacyId ?? UUID().uuidString
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            comment = try c.decodeIfPresent(String.self, forKey: .comment) ?? ""
            processNames = try c.decodeIfPresent(String.self, forKey: .processNames) ?? ""
            targetHosts = try c.decodeIfPresent(String.self, forKey: .targetHosts) ?? ""
            targetPorts = try c.decodeIfPresent(String.self, forKey: .targetPorts) ?? ""
            let proto = try c.decodeIfPresent(String.self, forKey: .ruleProtocol) ?? "BOTH"
            ruleProtocol = proto.uppercased()
            action = try c.decodeIfPresent(String.self, forKey: .action) ?? "DIRECT"
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
            outboundInterface = try c.decodeIfPresent(String.self, forKey: .outboundInterface) ?? ""
            clientMatch = try c.decodeIfPresent(RuleClientMatch.self, forKey: .clientMatch)
            var extras: [String: ProfileJSONValue] = [:]
            for key in dc.allKeys where !Rule.knownKeys.contains(key.stringValue)
                && key.stringValue != "localId" && key.stringValue != "LocalId" {
                extras[key.stringValue] = try dc.decode(ProfileJSONValue.self, forKey: key)
            }
            additionalFields = extras
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: ProfileDynamicKey.self)
            try c.encode(id, forKey: ProfileDynamicKey("id"))
            try c.encode(name, forKey: ProfileDynamicKey("name"))
            if !comment.isEmpty { try c.encode(comment, forKey: ProfileDynamicKey("comment")) }
            try c.encode(processNames, forKey: ProfileDynamicKey("processNames"))
            try c.encode(targetHosts, forKey: ProfileDynamicKey("targetHosts"))
            try c.encode(targetPorts, forKey: ProfileDynamicKey("targetPorts"))
            try c.encode(ruleProtocol, forKey: ProfileDynamicKey("protocol"))
            try c.encode(action, forKey: ProfileDynamicKey("action"))
            try c.encode(enabled, forKey: ProfileDynamicKey("enabled"))
            if !outboundInterface.isEmpty {
                try c.encode(outboundInterface, forKey: ProfileDynamicKey("outboundInterface"))
            }
            if let clientMatch = clientMatch, !clientMatch.isEmpty {
                try c.encode(clientMatch, forKey: ProfileDynamicKey("clientMatch"))
            }
            for (k, v) in additionalFields where !Rule.knownKeys.contains(k)
                && k != "localId" && k != "LocalId" {
                try c.encode(v, forKey: ProfileDynamicKey(k))
            }
        }
    }

    // MARK: - chains

    struct Chain: Codable, Equatable {
        var id: String
        var name: String
        var proxies: [String]
        var policy: ChainPolicy?
        var additionalFields: [String: ProfileJSONValue]

        enum CodingKeys: String, CodingKey {
            case id, name, proxies, policy
        }

        static let knownKeys: Set<String> = ["id", "name", "proxies", "policy"]

        init(id: String,
             name: String = "",
             proxies: [String] = [],
             policy: ChainPolicy? = nil,
             additionalFields: [String: ProfileJSONValue] = [:]) {
            self.id = id
            self.name = name
            self.proxies = proxies
            self.policy = policy
            self.additionalFields = additionalFields
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let dc = try decoder.container(keyedBy: ProfileDynamicKey.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            let canonical = try c.decodeIfPresent([String].self, forKey: .proxies)
            let legacy = try dc.decodeIfPresent([String].self, forKey: ProfileDynamicKey("proxyIds"))
            let legacyPascal = try dc.decodeIfPresent([String].self, forKey: ProfileDynamicKey("ProxyConfigIds"))
            proxies = canonical ?? legacy ?? legacyPascal ?? []
            policy = try c.decodeIfPresent(ChainPolicy.self, forKey: .policy)
            var extras: [String: ProfileJSONValue] = [:]
            for key in dc.allKeys where !Chain.knownKeys.contains(key.stringValue)
                && key.stringValue != "proxyIds" && key.stringValue != "ProxyConfigIds" {
                extras[key.stringValue] = try dc.decode(ProfileJSONValue.self, forKey: key)
            }
            additionalFields = extras
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: ProfileDynamicKey.self)
            try c.encode(id, forKey: ProfileDynamicKey("id"))
            try c.encode(name, forKey: ProfileDynamicKey("name"))
            try c.encode(proxies, forKey: ProfileDynamicKey("proxies"))
            try c.encodeIfPresent(policy, forKey: ProfileDynamicKey("policy"))
            for (k, v) in additionalFields where !Chain.knownKeys.contains(k)
                && k != "proxyIds" && k != "ProxyConfigIds" {
                try c.encode(v, forKey: ProfileDynamicKey(k))
            }
        }
    }

    // MARK: - routing / document

    struct Routing: Codable, Equatable {
        var globalMode: Bool
        var globalProxyId: String

        enum CodingKeys: String, CodingKey {
            case globalMode, globalProxyId
        }

        init(globalMode: Bool = false, globalProxyId: String = "DIRECT") {
            self.globalMode = globalMode
            self.globalProxyId = globalProxyId
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            globalMode = try c.decodeIfPresent(Bool.self, forKey: .globalMode) ?? false
            globalProxyId = try c.decodeIfPresent(String.self, forKey: .globalProxyId) ?? "DIRECT"
        }
    }

    struct Document: Codable, Equatable {
        var schemaVersion: Int
        var name: String
        var proxyConfigs: [Proxy]
        var proxyRules: [Rule]
        var proxyChains: [Chain]
        var dnsEnabled: Bool
        var dnsPolicy: ProfileJSONValue?
        var trafficLoggingEnabled: Bool
        var closeToMenuBar: Bool
        var runAtStartup: Bool
        var routing: Routing?
        var additionalFields: [String: ProfileJSONValue]

        enum CodingKeys: String, CodingKey {
            case schemaVersion, name, proxyConfigs, proxyRules, proxyChains
            case dnsEnabled, dnsPolicy, trafficLoggingEnabled, closeToMenuBar
            case runAtStartup, routing
        }

        static let knownKeys: Set<String> = [
            "schemaVersion", "name", "proxyConfigs", "proxyRules", "proxyChains",
            "dnsEnabled", "dnsPolicy", "trafficLoggingEnabled", "closeToMenuBar",
            "runAtStartup", "routing"
        ]

        init(schemaVersion: Int = ProfileSchema.currentVersion,
             name: String = "profile",
             proxyConfigs: [Proxy] = [],
             proxyRules: [Rule] = [],
             proxyChains: [Chain] = [],
             dnsEnabled: Bool = true,
             dnsPolicy: ProfileJSONValue? = nil,
             trafficLoggingEnabled: Bool = true,
             closeToMenuBar: Bool = false,
             runAtStartup: Bool = false,
             routing: Routing? = nil,
             additionalFields: [String: ProfileJSONValue] = [:]) {
            self.schemaVersion = schemaVersion
            self.name = name
            self.proxyConfigs = proxyConfigs
            self.proxyRules = proxyRules
            self.proxyChains = proxyChains
            self.dnsEnabled = dnsEnabled
            self.dnsPolicy = dnsPolicy
            self.trafficLoggingEnabled = trafficLoggingEnabled
            self.closeToMenuBar = closeToMenuBar
            self.runAtStartup = runAtStartup
            self.routing = routing
            self.additionalFields = additionalFields
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let dc = try decoder.container(keyedBy: ProfileDynamicKey.self)
            schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? ProfileSchema.currentVersion
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? "profile"
            proxyConfigs = try c.decodeIfPresent([Proxy].self, forKey: .proxyConfigs) ?? []
            proxyRules = try c.decodeIfPresent([Rule].self, forKey: .proxyRules) ?? []
            proxyChains = try c.decodeIfPresent([Chain].self, forKey: .proxyChains) ?? []
            dnsEnabled = try c.decodeIfPresent(Bool.self, forKey: .dnsEnabled) ?? true
            dnsPolicy = try c.decodeIfPresent(ProfileJSONValue.self, forKey: .dnsPolicy)
            trafficLoggingEnabled = try c.decodeIfPresent(Bool.self, forKey: .trafficLoggingEnabled) ?? true
            closeToMenuBar = try c.decodeIfPresent(Bool.self, forKey: .closeToMenuBar) ?? false
            runAtStartup = try c.decodeIfPresent(Bool.self, forKey: .runAtStartup) ?? false
            routing = try c.decodeIfPresent(Routing.self, forKey: .routing)
            var extras: [String: ProfileJSONValue] = [:]
            for key in dc.allKeys where !Document.knownKeys.contains(key.stringValue) {
                extras[key.stringValue] = try dc.decode(ProfileJSONValue.self, forKey: key)
            }
            additionalFields = extras
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: ProfileDynamicKey.self)
            try c.encode(schemaVersion, forKey: ProfileDynamicKey("schemaVersion"))
            try c.encode(name, forKey: ProfileDynamicKey("name"))
            try c.encode(proxyConfigs, forKey: ProfileDynamicKey("proxyConfigs"))
            try c.encode(proxyRules, forKey: ProfileDynamicKey("proxyRules"))
            try c.encode(proxyChains, forKey: ProfileDynamicKey("proxyChains"))
            try c.encode(dnsEnabled, forKey: ProfileDynamicKey("dnsEnabled"))
            try c.encodeIfPresent(dnsPolicy, forKey: ProfileDynamicKey("dnsPolicy"))
            try c.encode(trafficLoggingEnabled, forKey: ProfileDynamicKey("trafficLoggingEnabled"))
            try c.encode(closeToMenuBar, forKey: ProfileDynamicKey("closeToMenuBar"))
            try c.encode(runAtStartup, forKey: ProfileDynamicKey("runAtStartup"))
            try c.encodeIfPresent(routing, forKey: ProfileDynamicKey("routing"))
            for (k, v) in additionalFields where !Document.knownKeys.contains(k) {
                try c.encode(v, forKey: ProfileDynamicKey(k))
            }
        }
    }

    // MARK: - decode / encode

    // Decodes a vNext profile or migrates a legacy macOS/Windows profile.
    static func decode(_ data: Data) throws -> Document {
        guard let obj = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw SchemaError.notJSONObject
        }
        if let version = intValue(obj["schemaVersion"] ?? obj["SchemaVersion"]) {
            if version > currentVersion { throw SchemaError.unsupportedVersion(version) }
            if version >= currentVersion {
                let hasCanonical = obj["proxyConfigs"] != nil || obj["proxyRules"] != nil
                let hasPascal = obj["ProxyConfigs"] != nil || obj["ProxyRules"] != nil
                if !hasCanonical && hasPascal {
                    var migrated = try migrateLegacy(obj)
                    migrated.schemaVersion = currentVersion
                    return migrated
                }
                return try JSONDecoder().decode(Document.self, from: data)
            }
        }
        return try migrateLegacy(obj)
    }

    // Encodes a vNext profile. A legacy plaintext password is never written.
    static func encode(_ document: Document, prettyPrinted: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = prettyPrinted ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return try encoder.encode(document)
    }

    // MARK: - legacy migration helpers

    private static func firstValue(_ obj: [String: Any], _ keys: [String]) -> Any? {
        for key in keys {
            if let v = obj[key] { return v }
        }
        return nil
    }

    private static func stringValue(_ any: Any?) -> String? {
        if let s = any as? String { return s }
        return nil
    }

    private static func boolValue(_ any: Any?) -> Bool? {
        guard let any = any else { return nil }
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() {
            return n.boolValue
        }
        return nil
    }

    private static func intValue(_ any: Any?) -> Int? {
        guard let any = any else { return nil }
        if let i = any as? Int { return i }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let d = n.doubleValue
            if d.rounded() == d && d >= Double(Int.min) && d <= Double(Int.max) {
                return Int(d)
            }
        }
        return nil
    }

    private static func idString(_ any: Any?) -> String? {
        if let s = any as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let d = n.doubleValue
            if d.rounded() == d {
                return String(Int64(d))
            }
            return String(d)
        }
        return nil
    }

    private static func decodeModel<T: Decodable>(_ type: T.Type, from any: Any) throws -> T {
        guard JSONSerialization.isValidJSONObject(any) else {
            throw SchemaError.invalidValue(String(describing: type))
        }
        let data = try JSONSerialization.data(withJSONObject: any)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func extras(_ obj: [String: Any], known: Set<String>) -> [String: ProfileJSONValue] {
        var out: [String: ProfileJSONValue] = [:]
        for (k, v) in obj where !known.contains(k) {
            if let pv = ProfileJSONValue.from(v) { out[k] = pv }
        }
        return out
    }

    private static func parseProxy(_ obj: [String: Any]) throws -> Proxy {
        guard let id = idString(firstValue(obj, ["id", "Id"])) else {
            throw SchemaError.missingField("proxyConfigs[].id")
        }
        let type = (stringValue(firstValue(obj, ["type", "Type"])) ?? "").lowercased()
        let port = intValue(firstValue(obj, ["port", "Port"])) ?? 0
        let username = stringValue(firstValue(obj, ["username", "Username"]))
        let legacyPassword = stringValue(firstValue(obj, ["password", "Password"]))
        var ref: CredentialRef? = nil
        if let raw = firstValue(obj, ["credentialRef", "CredentialRef"]) {
            ref = try decodeModel(CredentialRef.self, from: raw)
        }
        var auth: ProxyAuth? = nil
        if let raw = firstValue(obj, ["auth", "Auth"]) {
            auth = try decodeModel(ProxyAuth.self, from: raw)
        }
        var tls: ProxyTLS? = nil
        if let raw = firstValue(obj, ["tls", "TLS"]) {
            tls = try decodeModel(ProxyTLS.self, from: raw)
        }
        let known: Set<String> = [
            "id", "Id", "name", "Name", "type", "Type", "host", "Host", "port", "Port",
            "username", "Username", "password", "Password", "credentialRef", "CredentialRef",
            "sendDomain", "SendDomainToProxy", "sendAppId", "SendAppIdToProxy",
            "auth", "Auth", "tls", "TLS"
        ]
        return Proxy(
            id: id,
            name: stringValue(firstValue(obj, ["name", "Name"])) ?? "",
            type: type,
            host: stringValue(firstValue(obj, ["host", "Host"])) ?? "",
            port: port,
            username: username,
            credentialRef: ref,
            sendDomain: boolValue(firstValue(obj, ["sendDomain", "SendDomainToProxy"])) ?? true,
            sendAppId: boolValue(firstValue(obj, ["sendAppId", "SendAppIdToProxy"])) ?? false,
            auth: auth,
            tls: tls,
            legacyPassword: legacyPassword,
            additionalFields: extras(obj, known: known)
        )
    }

    private static func parseRule(_ obj: [String: Any], chainIDs: Set<String>) throws -> Rule {
        let id = idString(firstValue(obj, ["id", "Id", "localId", "LocalId"])) ?? UUID().uuidString
        let rawAction = stringValue(firstValue(obj, ["action", "Action"])) ?? "DIRECT"
        let upperAction = rawAction.uppercased()
        let action: String
        if upperAction == "PROXY" {
            if let proxyId = idString(firstValue(obj, ["proxyConfigId", "ProxyConfigId"])) {
                action = chainIDs.contains(proxyId) ? "chain:\(proxyId)" : proxyId
            } else {
                action = "DIRECT"
            }
        } else if upperAction == "DIRECT" || upperAction == "BLOCK" {
            action = upperAction
        } else {
            action = rawAction
        }
        var hostParts: [String] = []
        if let h = stringValue(firstValue(obj, ["targetHosts", "TargetHosts"])), !h.isEmpty {
            hostParts.append(h)
        }
        if let d = stringValue(firstValue(obj, ["targetDomains", "TargetDomains"])), !d.isEmpty {
            hostParts.append(d)
        }
        var clientMatch: RuleClientMatch? = nil
        if let raw = firstValue(obj, ["clientMatch", "ClientMatch"]) {
            let decoded = try decodeModel(RuleClientMatch.self, from: raw)
            clientMatch = decoded.isEmpty ? nil : decoded
        }
        let known: Set<String> = [
            "id", "Id", "localId", "LocalId", "name", "Name", "comment", "Comment",
            "processNames", "ProcessName", "ProcessNames", "targetHosts", "TargetHosts",
            "targetDomains", "TargetDomains", "targetPorts", "TargetPorts",
            "protocol", "Protocol", "ruleProtocol", "action", "Action",
            "proxyConfigId", "ProxyConfigId", "enabled", "IsEnabled",
            "outboundInterface", "OutboundInterface", "clientMatch", "ClientMatch"
        ]
        return Rule(
            id: id,
            name: stringValue(firstValue(obj, ["name", "Name"])) ?? "",
            comment: stringValue(firstValue(obj, ["comment", "Comment"])) ?? "",
            processNames: stringValue(firstValue(obj, ["processNames", "ProcessName", "ProcessNames"])) ?? "",
            targetHosts: hostParts.joined(separator: ";"),
            targetPorts: stringValue(firstValue(obj, ["targetPorts", "TargetPorts"])) ?? "",
            ruleProtocol: (stringValue(firstValue(obj, ["protocol", "Protocol", "ruleProtocol"])) ?? "BOTH").uppercased(),
            action: action,
            enabled: boolValue(firstValue(obj, ["enabled", "IsEnabled"])) ?? true,
            outboundInterface: stringValue(firstValue(obj, ["outboundInterface", "OutboundInterface"])) ?? "",
            clientMatch: clientMatch,
            additionalFields: extras(obj, known: known)
        )
    }

    private static func parseChain(_ obj: [String: Any]) throws -> Chain {
        guard let id = idString(firstValue(obj, ["id", "Id"])) else {
            throw SchemaError.missingField("proxyChains[].id")
        }
        let wireHops = firstValue(obj, ["proxies", "proxyIds", "ProxyConfigIds"]) as? [Any] ?? []
        let hops = wireHops.compactMap { idString($0) }
        var policy: ChainPolicy? = nil
        if let raw = firstValue(obj, ["policy", "Policy"]) {
            policy = try decodeModel(ChainPolicy.self, from: raw)
        } else {
            let flatKeys = ["strategy", "sticky", "weights", "skipUnhealthy",
                            "probeInterval", "probeTimeout", "onAllUnhealthy"]
            if flatKeys.contains(where: { obj[$0] != nil }) {
                var flat: [String: Any] = [:]
                for k in flatKeys { if let v = obj[k] { flat[k] = v } }
                policy = try decodeModel(ChainPolicy.self, from: flat)
            }
        }
        let known: Set<String> = [
            "id", "Id", "name", "Name", "proxies", "proxyIds", "ProxyConfigIds",
            "policy", "Policy", "strategy", "sticky", "weights", "skipUnhealthy",
            "probeInterval", "probeTimeout", "onAllUnhealthy"
        ]
        return Chain(
            id: id,
            name: stringValue(firstValue(obj, ["name", "Name"])) ?? "",
            proxies: hops,
            policy: policy,
            additionalFields: extras(obj, known: known)
        )
    }

    private static func parseRouting(_ obj: [String: Any]) throws -> Routing? {
        if let raw = firstValue(obj, ["routing", "Routing"]) {
            return try decodeModel(Routing.self, from: raw)
        }
        if obj["globalMode"] != nil || obj["globalProxyId"] != nil {
            return Routing(globalMode: boolValue(obj["globalMode"]) ?? false,
                           globalProxyId: stringValue(obj["globalProxyId"]) ?? "DIRECT")
        }
        return nil
    }

    private static func migrateLegacy(_ obj: [String: Any]) throws -> Document {
        let proxyRaw = firstValue(obj, ["proxyConfigs", "ProxyConfigs"]) as? [[String: Any]] ?? []
        let ruleRaw = firstValue(obj, ["proxyRules", "ProxyRules"]) as? [[String: Any]] ?? []
        let chainRaw = firstValue(obj, ["proxyChains", "ProxyChains"]) as? [[String: Any]] ?? []
        let chains = try chainRaw.map { try parseChain($0) }
        let chainIDs = Set(chains.map { $0.id })
        let proxies = try proxyRaw.map { try parseProxy($0) }
        let rules = try ruleRaw.map { try parseRule($0, chainIDs: chainIDs) }
        var policyValue: ProfileJSONValue? = nil
        if let raw = firstValue(obj, ["dnsPolicy", "DnsPolicy"]), let pv = ProfileJSONValue.from(raw) {
            policyValue = pv
        }
        let known: Set<String> = [
            "schemaVersion", "SchemaVersion", "Version", "name", "Name",
            "proxyConfigs", "ProxyConfigs", "proxyRules", "ProxyRules",
            "proxyChains", "ProxyChains", "dnsEnabled", "DnsEnabled",
            "dnsPolicy", "DnsPolicy", "trafficLoggingEnabled", "IsTrafficLoggingEnabled",
            "closeToMenuBar", "CloseToTray", "runAtStartup", "RunAtStartup",
            "routing", "Routing", "globalMode", "globalProxyId"
        ]
        return Document(
            schemaVersion: currentVersion,
            name: stringValue(firstValue(obj, ["name", "Name"])) ?? "profile",
            proxyConfigs: proxies,
            proxyRules: rules,
            proxyChains: chains,
            dnsEnabled: boolValue(firstValue(obj, ["dnsEnabled", "DnsEnabled"])) ?? true,
            dnsPolicy: policyValue,
            trafficLoggingEnabled: boolValue(firstValue(obj, ["trafficLoggingEnabled", "IsTrafficLoggingEnabled"])) ?? true,
            closeToMenuBar: boolValue(firstValue(obj, ["closeToMenuBar", "CloseToTray"])) ?? false,
            runAtStartup: boolValue(firstValue(obj, ["runAtStartup", "RunAtStartup"])) ?? false,
            routing: try parseRouting(obj),
            additionalFields: extras(obj, known: known)
        )
    }
}
