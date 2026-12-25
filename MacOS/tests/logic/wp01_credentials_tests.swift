// WP01: the credential vault, the redacted proxy config and the optional
// passphrase encryption of an exported profile. Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) {
    if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") }
}

final class FakeStore: CredentialStoring {
    var values: [String: String] = [:]
    var storedCount = 0
    var removedCount = 0
    var failStore = false

    func password(for ref: CredentialRef) throws -> String? {
        if ref.provider != CredentialRef.keychainProvider {
            throw CredentialStoreError(operation: "provider", status: -1)
        }
        return values[ref.storageKey]
    }

    func store(password: String, for ref: CredentialRef) throws {
        if failStore { throw CredentialStoreError(operation: "store", status: -2) }
        if password.isEmpty {
            try remove(ref)
            return
        }
        values[ref.storageKey] = password
        storedCount += 1
    }

    func remove(_ ref: CredentialRef) throws {
        values.removeValue(forKey: ref.storageKey)
        removedCount += 1
    }
}

func configJSON(_ text: String) -> Data { Data(text.utf8) }

// MARK: - ProxyConfigRecord encodes no password

let legacy = configJSON("""
[
  {"id":"p1","name":"one","type":"socks5","host":"127.0.0.1","port":1080,
   "username":"u","password":"old-secret","sendDomain":false},
  {"id":"p2","name":"two","type":"http","host":"127.0.0.1","port":8080,
   "credentialRef":{"account":"proxyPassword.p2.cred","kind":"proxyPassword"},
   "sendAppId":true}
]
""")
let decoded = try! JSONDecoder().decode([ProxyConfigRecord].self, from: legacy)
t("legacy config keeps the plaintext password in memory only", decoded[0].password == "old-secret")
t("legacy config marks that the plaintext was present", decoded[0].legacyPasswordWasPresent)
t("legacy config has no credential ref yet", decoded[0].credentialRef == nil)
t("legacy config keeps sendDomain false", decoded[0].sendDomain == false)
t("new config decodes a credential ref", decoded[1].credentialRef?.account == "proxyPassword.p2.cred")
t("new config with a ref has no password in memory yet", decoded[1].password == nil)
let encoded = ProxyCredentialVault.encode(decoded)!
let encodedText = String(data: encoded, encoding: .utf8) ?? ""
t("encoded config has no plaintext password", !encodedText.contains("old-secret"))
t("encoded config has no password key", !encodedText.contains("\"password\""))
t("encoded config keeps the credential ref", encodedText.contains("proxyPassword.p2.cred"))
t("encoded config keeps the non-secret fields",
  encodedText.contains("\"sendDomain\":false") && encodedText.contains("\"sendAppId\":true"))

// MARK: - migration of plaintext preferences

let suite = "com.sdpong.ProxiRoute.wp01.tests.\(ProcessInfo.processInfo.processIdentifier)"
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }

let activeLegacy = configJSON("""
[{"id":"p1","name":"one","type":"socks5","host":"127.0.0.1","port":1080,
  "username":"u","password":"active-secret"}]
""")
let snapshotLegacy = configJSON("""
[{"id":"p2","name":"two","type":"http","host":"127.0.0.1","port":8080,
  "username":"u2","password":"snapshot-secret"}]
""")
defaults.set(activeLegacy, forKey: "proxyConfigs")
defaults.set(snapshotLegacy, forKey: "profile.Work.proxyConfigs")
let store = FakeStore()
let first = ProxyCredentialVault.migrateSnapshots(defaults: defaults, store: store)
t("migration rewrites the active and saved profiles", first.rewritten == 2 && first.errors == 0)
let activeAfter = defaults.data(forKey: "proxyConfigs")!
let snapshotAfter = defaults.data(forKey: "profile.Work.proxyConfigs")!
let activeText = String(data: activeAfter, encoding: .utf8) ?? ""
let snapshotText = String(data: snapshotAfter, encoding: .utf8) ?? ""
t("active preferences no longer hold the plaintext", !activeText.contains("active-secret") && !activeText.contains("\"password\""))
t("saved profile no longer holds the plaintext", !snapshotText.contains("snapshot-secret") && !snapshotText.contains("\"password\""))
t("each migrated proxy has a credential ref",
  activeText.contains("credentialRef") && snapshotText.contains("credentialRef"))
t("the keychain fake store holds both secrets", store.values.count == 2)
let loaded = ProxyCredentialVault.load(activeAfter, store: store)
t("loading the migrated profile resolves the password from the store", loaded.configs.first?.password == "active-secret")
t("loading the migrated profile needs no rewrite", loaded.migrated == false && loaded.errors == 0)
let second = ProxyCredentialVault.migrateSnapshots(defaults: defaults, store: store)
t("migration is idempotent", second.rewritten == 0 && second.errors == 0)
let heldRef = loaded.configs[0].credentialRef!
t("the credential ref keeps the proxy id in its account", heldRef.account.contains(".p1."))

// a store failure keeps the old preferences: the password is not lost
let failSuite = "com.sdpong.ProxiRoute.wp01.tests.fail.\(ProcessInfo.processInfo.processIdentifier)"
let failDefaults = UserDefaults(suiteName: failSuite)!
defer { failDefaults.removePersistentDomain(forName: failSuite) }
failDefaults.set(activeLegacy, forKey: "proxyConfigs")
let failing = FakeStore()
failing.failStore = true
let failed = ProxyCredentialVault.migrateSnapshots(defaults: failDefaults, store: failing)
t("a failed store reports an error and does not rewrite the preferences",
  failed.rewritten == 0 && failed.errors == 1
    && (failDefaults.data(forKey: "proxyConfigs").flatMap { String(data: $0, encoding: .utf8) } ?? "").contains("active-secret"))

// missing keychain item leaves the ref without a password, without an error
let missingStore = FakeStore()
let missing = ProxyCredentialVault.load(activeAfter, store: missingStore)
t("a missing keychain item resolves to no password", missing.configs.first?.password == nil)
t("a missing keychain item is not an error", missing.errors == 0)

// MARK: - store / clear / import helpers

var edited = ProxyConfigRecord(id: "p9", name: "nine", type: "socks5", host: "127.0.0.1", port: 1080,
                               username: "u", password: "first")
_ = ProxyCredentialVault.store(&edited, store: store)
let firstRef = edited.credentialRef!
t("a new proxy gets a credential ref", firstRef.isValid && firstRef.kind == .proxyPassword)
t("the secret is in the store", try! store.password(for: firstRef) == "first")
edited.password = "second"
_ = ProxyCredentialVault.store(&edited, store: store)
t("editing a proxy updates the same keychain item",
  edited.credentialRef == firstRef && (try! store.password(for: firstRef)) == "second")
ProxyCredentialVault.clear(&edited, store: store)
t("clearing removes the secret and the ref",
  edited.credentialRef == nil && edited.password == nil && (try! store.password(for: firstRef)) == nil)

var imported = ProxyConfigRecord(id: "i1", name: "imp", type: "socks5", host: "127.0.0.1", port: 1080,
                                 username: "u", password: "imported-secret")
_ = ProxyCredentialVault.prepareImported(&imported, store: store)
let importedRef = imported.credentialRef
t("an imported plaintext password gets a fresh ref", importedRef?.isValid == true)
t("the imported secret is in the store", (try! store.password(for: importedRef!)) == "imported-secret")
var unresolved = ProxyConfigRecord(id: "i2", name: "imp2", type: "socks5", host: "127.0.0.1", port: 1080,
                                   username: "u", password: nil,
                                   credentialRef: CredentialRef.make(kind: .proxyPassword, ownerId: "other", itemId: "none"))
_ = ProxyCredentialVault.prepareImported(&unresolved, store: store)
t("an unresolved imported ref is dropped", unresolved.credentialRef == nil && unresolved.password == nil)
var importedWithRef = ProxyConfigRecord(id: "i3", name: "imp3", type: "socks5", host: "127.0.0.1", port: 1080,
                                        username: "u", password: nil, credentialRef: importedRef)
_ = ProxyCredentialVault.prepareImported(&importedWithRef, store: store)
t("a resolvable imported ref reads the secret back", importedWithRef.password == "imported-secret")
t("an imported ref gets its own Keychain item", importedWithRef.credentialRef != nil && importedWithRef.credentialRef != importedRef)

// MARK: - encrypted export

let plain = Data(#"{"name":"work","proxyConfigs":[]}"#.utf8)
let sealed = try! ProfileEncryption.encrypt(plain, passphrase: "correct horse battery staple", iterations: 1000)
t("the encrypted envelope is recognised as encrypted", ProfileEncryption.isEncrypted(sealed))
t("the encrypted envelope is JSON with the format name", (String(data: sealed, encoding: .utf8) ?? "").contains(ProfileEncryption.format))
t("the encrypted envelope does not contain the plaintext", !(String(data: sealed, encoding: .utf8) ?? "").contains("\"work\""))
t("the encrypted envelope does not contain the passphrase", !(String(data: sealed, encoding: .utf8) ?? "").contains("correct horse"))
t("decrypting with the right passphrase returns the plaintext",
  (try! ProfileEncryption.decrypt(sealed, passphrase: "correct horse battery staple")) == plain)
var wrongPass = false
do { _ = try ProfileEncryption.decrypt(sealed, passphrase: "wrong") } catch ProfileEncryption.EncryptionError.wrongPassphrase { wrongPass = true } catch {}
t("decrypting with the wrong passphrase fails", wrongPass)
var emptyPass = false
do { _ = try ProfileEncryption.encrypt(plain, passphrase: "", iterations: 1000) } catch ProfileEncryption.EncryptionError.emptyPassphrase { emptyPass = true } catch {}
t("an empty passphrase is refused", emptyPass)
var notEncrypted = false
do { _ = try ProfileEncryption.decrypt(plain, passphrase: "x") } catch ProfileEncryption.EncryptionError.notEncrypted { notEncrypted = true } catch {}
t("plain data is not accepted as an encrypted envelope", notEncrypted)
var broken = false
if var obj = try? JSONSerialization.jsonObject(with: sealed) as? [String: Any] {
    obj["tag"] = "AAAA"
    let bad = try! JSONSerialization.data(withJSONObject: obj)
    do { _ = try ProfileEncryption.decrypt(bad, passphrase: "correct horse battery staple") } catch { broken = true }
}
t("a tampered envelope fails to decrypt", broken)

print(fails == 0 ? "wp01 credential tests: ALL PASS" : "wp01 credential tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
