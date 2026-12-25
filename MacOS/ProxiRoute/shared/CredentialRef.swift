import Foundation

// WP00 frozen contract: a reference to a secret kept outside the profile.
//
// The profile and the preferences carry only this reference. The secret itself
// stays in the credential store named by `provider` (the Keychain on macOS).
// A missing reference means there is no credential; an empty string is not a
// valid reference.
//
// Field names are frozen for the round 158 work packages:
//   version, provider, service, account, kind, label
struct CredentialRef: Codable, Equatable, Hashable {
    // What the secret is for. The raw value is part of the stored profile.
    enum Kind: String, Codable, CaseIterable {
        case proxyPassword
        case proxyToken
        case serverPassword
        case subscriptionToken
        case authenticationURLToken
        case generic
    }

    static let currentVersion = 1
    static let keychainProvider = "keychain"
    static let defaultService = "com.sdpong.ProxiRoute.credentials"

    // The version of this reference shape.
    var version: Int
    // Where the secret is kept: "keychain" on macOS.
    var provider: String
    // The namespace inside the store.
    var service: String
    // The key inside the namespace. The account must stay stable across
    // profile renames: use a kind + owner id + item id, never the profile name.
    var account: String
    // What the secret is for.
    var kind: Kind
    // A non-secret display label. Never put the secret or a host name here.
    var label: String?

    enum CodingKeys: String, CodingKey {
        case version, provider, service, account, kind, label
    }

    init(version: Int = CredentialRef.currentVersion,
         provider: String = CredentialRef.keychainProvider,
         service: String = CredentialRef.defaultService,
         account: String,
         kind: Kind = .generic,
         label: String? = nil) {
        self.version = version
        self.provider = provider
        self.service = service
        self.account = account
        self.kind = kind
        self.label = label
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? CredentialRef.currentVersion
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? CredentialRef.keychainProvider
        service = try c.decodeIfPresent(String.self, forKey: .service) ?? CredentialRef.defaultService
        account = try c.decode(String.self, forKey: .account)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .generic
        label = try c.decodeIfPresent(String.self, forKey: .label)
    }

    // The reference is usable only when the three lookup parts are present.
    var isValid: Bool {
        let p = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = service.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = account.trimmingCharacters(in: .whitespacesAndNewlines)
        return !p.isEmpty && !s.isEmpty && !a.isEmpty && version > 0
    }

    // The account convention frozen for parallel work packages.
    static func account(kind: Kind, ownerId: String, itemId: String = UUID().uuidString) -> String {
        return "\(kind.rawValue).\(ownerId).\(itemId)"
    }

    // Makes a reference without touching the credential store.
    static func make(kind: Kind, ownerId: String, itemId: String = UUID().uuidString, label: String? = nil) -> CredentialRef {
        return CredentialRef(account: account(kind: kind, ownerId: ownerId, itemId: itemId), kind: kind, label: label)
    }

    // A stable, non-secret key for logs and comparisons.
    var storageKey: String { "\(provider)|\(service)|\(account)" }
}
