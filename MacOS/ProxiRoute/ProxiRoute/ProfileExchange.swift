import Foundation

// WP11: the one place where a frozen profile document (ProfileSchema, the
// schemaVersion 2 contract) is turned into the shapes the app and the command
// line work with, and back. The command line, the app's import/export and the
// signed subscription all come through here, so the three cannot drift.
//
// The plain (unlocalized) English messages are kept for the terminal: the
// command line prints them the same way it prints its other errors.

enum ProfileExchangeError: Error, Equatable {
    case notJSONObject
    case unsupportedVersion(Int)
    case missingField(String)
    case invalidValue(String)
    case unreadable

    var message: String {
        switch self {
        case .notJSONObject:
            return "The profile is not valid JSON."
        case .unsupportedVersion(let version):
            return "The profile was written by schemaVersion \(version); this build reads up to schemaVersion \(ProfileSchema.currentVersion)."
        case .missingField(let field):
            return "The profile is missing \(field)."
        case .invalidValue(let what):
            return "The profile has an invalid value in \(what)."
        case .unreadable:
            return "The profile could not be read."
        }
    }
}

enum ProfileExchange {
    // The pieces of a profile as the app stores them in its preferences.
    struct StoredProfile {
        var name: String
        var proxyConfigs: [ProxyConfigRecord]
        var rules: [[String: Any]]
        var chains: [ProxyChain]
        var dnsEnabled: Bool
        var dnsPolicy: [String: Any]?
        var trafficLoggingEnabled: Bool
        var closeToMenuBar: Bool
        var runAtStartup: Bool
        var routing: ProfileSchema.Routing?
    }

    // A profile that came in from a document, ready to be written into a new
    // profile of the app: the plaintext passwords of a legacy profile were
    // moved to the credential store and are not in the records.
    struct ImportedProfile {
        var name: String
        var proxies: [ProxyConfigRecord]
        var rules: [[String: Any]]
        var chains: [ProxyChain]
        var dnsEnabled: Bool
        var dnsPolicy: [String: Any]?
        var trafficLoggingEnabled: Bool
        var closeToMenuBar: Bool
        var runAtStartup: Bool
        var notes: [String]
    }

    // Decodes a legacy macOS profile, a Windows/Linux PascalCase profile or a
    // schemaVersion 2 document through the frozen migrator.
    static func decode(_ data: Data) throws -> ProfileSchema.Document {
        do {
            return try ProfileSchema.decode(data)
        } catch let error as ProfileSchema.SchemaError {
            switch error {
            case .notJSONObject: throw ProfileExchangeError.notJSONObject
            case .unsupportedVersion(let version): throw ProfileExchangeError.unsupportedVersion(version)
            case .missingField(let field): throw ProfileExchangeError.missingField(field)
            case .invalidValue(let what): throw ProfileExchangeError.invalidValue(what)
            }
        } catch {
            // JSONSerialization reports text that is not JSON at all with its
            // own error; the contract calls that "not a JSON object".
            if (try? JSONSerialization.jsonObject(with: data)) == nil {
                throw ProfileExchangeError.notJSONObject
            }
            throw ProfileExchangeError.unreadable
        }
    }

    // The schemaVersion 2 document of a profile the app stores. A plaintext
    // password is never put into it: the stored record's in-memory password is
    // ignored and only its credentialRef travels.
    static func document(from stored: StoredProfile) -> ProfileSchema.Document {
        let proxies = stored.proxyConfigs.map { config in
            ProfileSchema.Proxy(
                id: config.id,
                name: config.name,
                type: config.type,
                host: config.host,
                port: config.port,
                username: config.username,
                credentialRef: config.credentialRef,
                sendDomain: config.sendDomain,
                sendAppId: config.sendAppId,
                auth: config.auth,
                tls: config.tls)
        }
        let rules = stored.rules.map { rule(from: $0) }
        let chains = stored.chains.map { chain in
            ProfileSchema.Chain(id: chain.id, name: chain.name, proxies: chain.proxyIds, policy: chain.policy)
        }
        return ProfileSchema.Document(
            schemaVersion: ProfileSchema.currentVersion,
            name: stored.name,
            proxyConfigs: proxies,
            proxyRules: rules,
            proxyChains: chains,
            dnsEnabled: stored.dnsEnabled,
            dnsPolicy: stored.dnsPolicy.flatMap { ProfileJSONValue.from($0) },
            trafficLoggingEnabled: stored.trafficLoggingEnabled,
            closeToMenuBar: stored.closeToMenuBar,
            runAtStartup: stored.runAtStartup,
            routing: stored.routing)
    }

    // The pieces of a new profile out of a document. A legacy plaintext
    // password is moved to the credential store; a credentialRef that resolves
    // on this Mac is copied to an item of its own, and one that does not
    // resolve is dropped so the user is asked for the password again.
    static func imported(from document: ProfileSchema.Document, credentialStore: CredentialStoring) -> ImportedProfile {
        let proxies = document.proxyConfigs.map { proxy -> ProxyConfigRecord in
            var record = ProxyConfigRecord(
                id: proxy.id,
                name: proxy.name,
                type: proxy.type,
                host: proxy.host,
                port: proxy.port,
                username: proxy.username,
                password: proxy.legacyPassword,
                credentialRef: proxy.credentialRef,
                sendDomain: proxy.sendDomain,
                sendAppId: proxy.sendAppId,
                tls: proxy.tls,
                auth: proxy.auth)
            _ = ProxyCredentialVault.prepareImported(&record, store: credentialStore)
            return record
        }
        var notes: [String] = []
        let chains = document.proxyChains.map { chain -> ProxyChain in
            let read = ProxyChain.from(wire: chainDictionary(from: chain))
            if let problem = read.problem { notes.append(problem) }
            return read.chain
        }
        let rules = document.proxyRules.map { ruleDictionary(from: $0) }
        var dnsPolicy: [String: Any]? = nil
        if let value = document.dnsPolicy, let object = jsonObject(from: value) as? [String: Any] {
            dnsPolicy = object
        }
        return ImportedProfile(
            name: document.name,
            proxies: proxies,
            rules: rules,
            chains: chains,
            dnsEnabled: document.dnsEnabled,
            dnsPolicy: dnsPolicy,
            trafficLoggingEnabled: document.trafficLoggingEnabled,
            closeToMenuBar: document.closeToMenuBar,
            runAtStartup: document.runAtStartup,
            notes: notes)
    }

    // The command line profile of a document. Proxies keep their credentialRef
    // and the legacy plaintext password in memory for the run; rules and
    // chains keep the dictionary shape the CLI already sends and checks.
    static func cliProfile(from document: ProfileSchema.Document) -> CLIProfile {
        let proxies = document.proxyConfigs.map { proxy in
            CLIProxy(
                id: proxy.id,
                name: proxy.name,
                type: proxy.type,
                host: proxy.host,
                port: proxy.port,
                username: proxy.username,
                password: proxy.legacyPassword,
                credentialRef: proxy.credentialRef,
                sendDomain: proxy.sendDomain,
                sendAppId: proxy.sendAppId,
                tls: proxy.tls,
                auth: proxy.auth)
        }
        let rules = document.proxyRules.map { ruleDictionary(from: $0) }
        let chains = document.proxyChains.map { chainDictionary(from: $0) }
        var dnsPolicy: [String: Any]? = nil
        if let value = document.dnsPolicy, let object = jsonObject(from: value) as? [String: Any] {
            dnsPolicy = object
        }
        return CLIProfile(
            name: document.name,
            proxies: proxies,
            rules: rules,
            dnsEnabled: document.dnsEnabled,
            dnsPolicy: dnsPolicy,
            chains: chains)
    }

    // A rule in the shape the preferences, the rules window, the extension
    // payload and the command line read. The stable `id`, the known fields and
    // every unknown field the contract kept are all written down.
    static func ruleDictionary(from rule: ProfileSchema.Rule) -> [String: Any] {
        var out: [String: Any] = [
            "id": rule.id,
            "name": rule.name,
            "processNames": rule.processNames,
            "targetHosts": rule.targetHosts,
            "targetPorts": rule.targetPorts,
            "protocol": rule.ruleProtocol,
            "action": rule.action,
            "enabled": rule.enabled
        ]
        if !rule.comment.isEmpty { out["comment"] = rule.comment }
        if !rule.outboundInterface.isEmpty { out["outboundInterface"] = rule.outboundInterface }
        if let match = rule.clientMatch, !match.isEmpty {
            out["clientMatch"] = [
                "addresses": match.addresses,
                "subnets": match.subnets,
                "macs": match.macs
            ]
        }
        for (key, value) in rule.additionalFields {
            if let object = jsonObject(from: value) { out[key] = object }
        }
        return out
    }

    // MARK: - helpers

    private static func rule(from dict: [String: Any]) -> ProfileSchema.Rule {
        func text(_ keys: [String]) -> String? {
            for key in keys {
                if let value = dict[key] as? String { return value }
            }
            return nil
        }
        let rawID = text(["id", "localId", "Id", "LocalId"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = (rawID?.isEmpty == false ? rawID : nil) ?? UUID().uuidString
        var clientMatch: ProfileSchema.RuleClientMatch? = nil
        if let raw = dict["clientMatch"],
           let data = try? JSONSerialization.data(withJSONObject: raw),
           let match = try? JSONDecoder().decode(ProfileSchema.RuleClientMatch.self, from: data),
           !match.isEmpty {
            clientMatch = match
        }
        let known: Set<String> = [
            "id", "localId", "Id", "LocalId", "name", "comment", "processNames",
            "targetHosts", "targetPorts", "protocol", "ruleProtocol", "action",
            "enabled", "outboundInterface", "clientMatch"
        ]
        var extras: [String: ProfileJSONValue] = [:]
        for (key, value) in dict where !known.contains(key) {
            if let pv = ProfileJSONValue.from(value) { extras[key] = pv }
        }
        return ProfileSchema.Rule(
            id: id,
            name: text(["name"]) ?? "",
            comment: text(["comment"]) ?? "",
            processNames: text(["processNames"]) ?? "",
            targetHosts: text(["targetHosts"]) ?? "",
            targetPorts: text(["targetPorts"]) ?? "",
            ruleProtocol: (text(["protocol", "ruleProtocol"]) ?? "BOTH").uppercased(),
            action: text(["action"]) ?? "DIRECT",
            enabled: (dict["enabled"] as? Bool) ?? true,
            outboundInterface: text(["outboundInterface"]) ?? "",
            clientMatch: clientMatch,
            additionalFields: extras)
    }

    // A chain as the wire and the CLI read it: id, name, proxies and the
    // policy when it has one, plus any unknown field the contract kept.
    private static func chainDictionary(from chain: ProfileSchema.Chain) -> [String: Any] {
        if let data = try? JSONEncoder().encode(chain),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object
        }
        return ["id": chain.id, "name": chain.name, "proxies": chain.proxies]
    }

    private static func jsonObject(from value: ProfileJSONValue) -> Any? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }
}
