import Foundation
import Security

// WP01: storage of the secrets that the profile only references.
//
// A CredentialRef is what the preferences and the exported profile carry. The
// secret itself goes to the Keychain on macOS. The protocol lets the logic
// tests run with a fake store and no keychain.

protocol CredentialStoring {
    func password(for ref: CredentialRef) throws -> String?
    func store(password: String, for ref: CredentialRef) throws
    func remove(_ ref: CredentialRef) throws
}

struct CredentialStoreError: Error, Equatable {
    let operation: String
    let status: OSStatus
}

final class KeychainCredentialStore: CredentialStoring {
    static let shared = KeychainCredentialStore()

    private let lock = NSLock()
    // The secrets that were read in this run of the app. A keychain item is
    // read once: the second question about the same item is answered from
    // here, so the person is not asked for the same item again and again.
    private var cache: [String: String] = [:]

    private func baseQuery(for ref: CredentialRef) -> [String: Any] {
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ref.service,
            kSecAttrAccount as String: ref.account
        ]
    }

    private func check(_ ref: CredentialRef) throws {
        guard ref.isValid else {
            throw CredentialStoreError(operation: "invalid-ref", status: errSecParam)
        }
        guard ref.provider == CredentialRef.keychainProvider else {
            throw CredentialStoreError(operation: "unsupported-provider", status: errSecParam)
        }
    }

    func password(for ref: CredentialRef) throws -> String? {
        try check(ref)
        lock.lock()
        defer { lock.unlock() }
        if let known = cache[ref.storageKey] { return known }
        var query = baseQuery(for: ref)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw CredentialStoreError(operation: "read", status: status)
        }
        guard let data = result as? Data,
              let text = String(data: data, encoding: .utf8) else {
            throw CredentialStoreError(operation: "decode", status: errSecDecode)
        }
        cache[ref.storageKey] = text
        return text
    }

    func store(password: String, for ref: CredentialRef) throws {
        try check(ref)
        if password.isEmpty {
            try remove(ref)
            return
        }
        let data = Data(password.utf8)
        lock.lock()
        defer { lock.unlock() }
        let query = baseQuery(for: ref)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: ref.label ?? "ProxiRoute credential"
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = ref.label ?? "ProxiRoute credential"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw CredentialStoreError(operation: "store", status: status)
        }
        cache[ref.storageKey] = password
    }

    func remove(_ ref: CredentialRef) throws {
        try check(ref)
        lock.lock()
        defer { lock.unlock() }
        let status = SecItemDelete(baseQuery(for: ref) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CredentialStoreError(operation: "delete", status: status)
        }
        cache.removeValue(forKey: ref.storageKey)
    }
}

// The moves between the in-memory proxy list and the credential store.
//
// A ProxyConfigRecord read from an old preference or an old exported profile
// still has a plaintext `password`. `load` moves it to the store, adds a
// CredentialRef and says that the preferences have to be written again. When
// the preferences already have only a ref, `load` reads the secret back into
// memory and nothing has to be written.
enum ProxyCredentialVault {
    struct LoadResult {
        var configs: [ProxyConfigRecord]
        var migrated: Bool
        var errors: Int
    }

    static func encode(_ configs: [ProxyConfigRecord]) -> Data? {
        // ProxyConfigRecord.encode never writes `password`.
        return try? JSONEncoder().encode(configs)
    }

    static func load(_ data: Data, store: CredentialStoring) -> LoadResult {
        return load(data, store: store, readSecrets: true)
    }

    // readSecrets is false when a snapshot is only looked at for old plaintext
    // passwords: the secret of a ref that is already in the keychain does not
    // have to be read to move a plaintext password of the same snapshot.
    static func load(_ data: Data, store: CredentialStoring, readSecrets: Bool) -> LoadResult {
        guard let decoded = try? JSONDecoder().decode([ProxyConfigRecord].self, from: data) else {
            return LoadResult(configs: [], migrated: false, errors: 1)
        }
        return load(decoded, store: store, readSecrets: readSecrets)
    }

    static func load(_ decoded: [ProxyConfigRecord], store: CredentialStoring, readSecrets: Bool = true) -> LoadResult {
        var configs = decoded
        var migrated = false
        var errors = 0
        var legacyFailed = false
        for i in configs.indices {
            let hadLegacy = configs[i].legacyPasswordWasPresent
            if let pw = configs[i].password, !pw.isEmpty {
                if configs[i].credentialRef == nil || !(configs[i].credentialRef?.isValid ?? false) {
                    configs[i].credentialRef = CredentialRef.make(
                        kind: .proxyPassword,
                        ownerId: configs[i].id,
                        label: configs[i].name.isEmpty ? nil : configs[i].name)
                    migrated = true
                }
                if let ref = configs[i].credentialRef, hadLegacy {
                    do {
                        try store.store(password: pw, for: ref)
                        configs[i].legacyPasswordWasPresent = false
                        migrated = true
                    } catch {
                        errors += 1
                        legacyFailed = true
                    }
                }
            } else if readSecrets, configs[i].password == nil,
                      let ref = configs[i].credentialRef, ref.isValid {
                do {
                    configs[i].password = try store.password(for: ref)
                } catch {
                    errors += 1
                }
            }
        }
        // If a legacy plaintext could not be moved to the keychain, the old
        // preferences must stay untouched: writing the list now would drop the
        // password without having stored it.
        if legacyFailed { migrated = false }
        return LoadResult(configs: configs, migrated: migrated, errors: errors)
    }

    // Stores the password of a proxy that is added or edited. The caller still
    // holds the same config in memory for the extension.
    @discardableResult
    static func store(_ config: inout ProxyConfigRecord, store: CredentialStoring) -> Bool {
        guard let pw = config.password, !pw.isEmpty else { return true }
        if config.credentialRef == nil || !(config.credentialRef?.isValid ?? false) {
            config.credentialRef = CredentialRef.make(
                kind: .proxyPassword,
                ownerId: config.id,
                label: config.name.isEmpty ? nil : config.name)
        }
        guard let ref = config.credentialRef else { return false }
        do {
            try store.store(password: pw, for: ref)
            config.legacyPasswordWasPresent = false
            return true
        } catch {
            return false
        }
    }

    static func clear(_ config: inout ProxyConfigRecord, store: CredentialStoring) {
        if let ref = config.credentialRef, ref.isValid {
            try? store.remove(ref)
        }
        config.credentialRef = nil
        config.password = nil
        config.legacyPasswordWasPresent = false
    }

    // Prepares a proxy that comes in from an exported profile. A plaintext
    // password gets a fresh ref (never overwriting an item another profile may
    // use). A ref that does not resolve on this machine is dropped so the user
    // is asked for the password again instead of silently sending no auth.
    @discardableResult
    static func prepareImported(_ config: inout ProxyConfigRecord, store: CredentialStoring) -> Bool {
        config.legacyPasswordWasPresent = false
        if let pw = config.password, !pw.isEmpty {
            config.credentialRef = CredentialRef.make(
                kind: .proxyPassword,
                ownerId: config.id,
                label: config.name.isEmpty ? nil : config.name)
            guard let ref = config.credentialRef else { return false }
            do {
                try store.store(password: pw, for: ref)
            } catch {
                config.credentialRef = nil
                config.password = nil
                return false
            }
            return true
        }
        if let ref = config.credentialRef, ref.isValid {
            if let pw = try? store.password(for: ref), !pw.isEmpty {
                // A profile imported on this machine gets its own Keychain
                // item: editing or deleting this profile must not change the
                // profile the reference came from.
                config.credentialRef = CredentialRef.make(
                    kind: .proxyPassword,
                    ownerId: config.id,
                    label: config.name.isEmpty ? nil : config.name)
                guard let fresh = config.credentialRef else { return false }
                do {
                    try store.store(password: pw, for: fresh)
                } catch {
                    config.credentialRef = nil
                    config.password = nil
                    return false
                }
                config.password = pw
                return true
            }
            config.credentialRef = nil
            config.password = nil
            return true
        }
        config.credentialRef = nil
        config.password = nil
        return false
    }

    // Moves every old plaintext password of the preferences, active and saved
    // profiles, to the store. Returns the number of keys rewritten and the
    // number of failed entries.
    static func migrateSnapshots(defaults: UserDefaults, store: CredentialStoring) -> (rewritten: Int, errors: Int) {
        var rewritten = 0
        var errors = 0
        let keys = defaults.dictionaryRepresentation().keys.filter {
            $0 == "proxyConfigs" || ($0.hasPrefix("profile.") && $0.hasSuffix(".proxyConfigs"))
        }.sorted()
        for key in keys {
            guard let data = defaults.data(forKey: key) else { continue }
            // Look only for old plaintext passwords here. A snapshot whose
            // passwords are already references is left alone: reading every
            // secret of every profile would ask the person for the keychain
            // password once per item on every start.
            let result = load(data, store: store, readSecrets: false)
            errors += result.errors
            if result.migrated, let encoded = encode(result.configs) {
                defaults.set(encoded, forKey: key)
                rewritten += 1
            }
        }
        return (rewritten, errors)
    }
}
