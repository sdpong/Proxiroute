import Foundation

// WP01: the proxy config that the app works with.
//
// `password` is the secret in memory while the app (or the CLI) runs. It is
// never encoded into the preferences or into an exported profile: the saved
// shape carries `credentialRef` and the Keychain keeps the secret.
//
// `legacyPasswordWasPresent` is a transient flag set by the decoder when an
// old preference or profile still had a `password` field. It tells the
// migration that the preferences have to be rewritten without the plaintext.
struct ProxyConfigRecord: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    let type: String
    let host: String
    let port: Int
    let username: String?
    var password: String?
    var credentialRef: CredentialRef?
    // same as the windows app: true = the proxy gets the host name the app resolved
    // (socks5h / CONNECT host:port), false = it gets the ip. per proxy, on by default
    var sendDomain: Bool
    // tell the proxy server which application the traffic comes from, so a server
    // that routes by application can do it. off by default: a server that does not
    // know about it ignores what is sent
    var sendAppId: Bool
    // WP10a: the TLS shape of an https proxy, in the frozen WP00 contract
    // (serverName?, trust system|pinned, pinnedCertificateSHA256[]). nil means
    // no TLS shape was saved; an https proxy still verifies the system trust.
    var tls: ProfileSchema.ProxyTLS?
    // WP10b: the proxy authentication method in the frozen WP00 contract
    // (method, authenticationURL?). nil keeps the old Basic behavior.
    var auth: ProfileSchema.ProxyAuth?
    // WP10b: a non-secret display label of the authentication of this proxy.
    var authLabel: String?
    // transient: not encoded, not part of the saved shape
    var legacyPasswordWasPresent: Bool = false

    // name is optional, show type and host:port either way
    var displayName: String {
        let server = "\(type.uppercased()) \(host):\(port)"
        return name.isEmpty ? server : "\(name) = \(server)"
    }

    enum CodingKeys: String, CodingKey {
        case id, name, type, host, port, username, credentialRef, sendDomain, sendAppId, tls, auth, authLabel
    }

    enum LegacyKeys: String, CodingKey {
        case password
    }

    init(id: String = UUID().uuidString,
         name: String = "",
         type: String,
         host: String,
         port: Int,
         username: String?,
         password: String?,
         credentialRef: CredentialRef? = nil,
         sendDomain: Bool = true,
         sendAppId: Bool = false,
         tls: ProfileSchema.ProxyTLS? = nil,
         auth: ProfileSchema.ProxyAuth? = nil,
         authLabel: String? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.credentialRef = credentialRef
        self.sendDomain = sendDomain
        self.sendAppId = sendAppId
        self.tls = tls
        self.auth = auth
        self.authLabel = authLabel
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try c.decode(String.self, forKey: .type)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decode(Int.self, forKey: .port)
        username = try c.decodeIfPresent(String.self, forKey: .username)
        credentialRef = try c.decodeIfPresent(CredentialRef.self, forKey: .credentialRef)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        password = try legacy.decodeIfPresent(String.self, forKey: .password)
        legacyPasswordWasPresent = password != nil
        sendDomain = try c.decodeIfPresent(Bool.self, forKey: .sendDomain) ?? true
        sendAppId = try c.decodeIfPresent(Bool.self, forKey: .sendAppId) ?? false
        tls = try c.decodeIfPresent(ProfileSchema.ProxyTLS.self, forKey: .tls)
        auth = try c.decodeIfPresent(ProfileSchema.ProxyAuth.self, forKey: .auth)
        authLabel = try c.decodeIfPresent(String.self, forKey: .authLabel)
    }

    // The synthesized encoder writes only the keys of CodingKeys; `password`
    // and `legacyPasswordWasPresent` are not among them.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        try c.encode(host, forKey: .host)
        try c.encode(port, forKey: .port)
        try c.encodeIfPresent(username, forKey: .username)
        try c.encodeIfPresent(credentialRef, forKey: .credentialRef)
        try c.encode(sendDomain, forKey: .sendDomain)
        try c.encode(sendAppId, forKey: .sendAppId)
        try c.encodeIfPresent(tls, forKey: .tls)
        try c.encodeIfPresent(auth, forKey: .auth)
        try c.encodeIfPresent(authLabel, forKey: .authLabel)
    }
}
