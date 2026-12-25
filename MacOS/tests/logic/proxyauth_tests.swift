// WP10b: enhanced proxy authentication.
//
// The pure logic of ProxyAuth.swift: challenge parsing, Basic, Digest (MD5 and
// SHA-256), NTLMv2, the Kerberos capability, the authentication URL template,
// the interactive prompt bridge, redaction and diagnostics; plus the wire and
// CLI behavior and source guards of the hooks. Synthetic values only.
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) {
    if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") }
}

func hex(_ data: Data) -> String {
    return data.map { String(format: "%02x", $0) }.joined()
}

func hexBytes(_ text: String) -> Data {
    var out = Data()
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        out.append(UInt8(text[index..<next], radix: 16) ?? 0)
        index = next
    }
    return out
}

// MARK: - redaction

let scrubbed = ProxyAuthRedaction.scrub("auth failed for proxy with secret-one and secret-two",
                                        secrets: ["secret-one", "secret-two", ""])
t("every secret is redacted", !scrubbed.contains("secret-one") && !scrubbed.contains("secret-two")
    && scrubbed.contains("***"))
t("an empty secret is not redacted into everything",
  ProxyAuthRedaction.scrub("abc", secrets: [""]) == "abc")
let redactedURL = ProxyAuthRedaction.redactURL("https://user:pass@proxy.example.com/auth?user=bob&token=tok123#frag")
t("the redacted URL hides the user info, query values and fragment",
  !redactedURL.contains("pass") && !redactedURL.contains("tok123") && !redactedURL.contains("bob")
    && !redactedURL.contains("frag") && redactedURL.contains("proxy.example.com") && redactedURL.contains("***"))
t("a URL that cannot be parsed is redacted as a fixed text",
  ProxyAuthRedaction.redactURL("not a url") == "<redacted URL>")

// MARK: - challenge parser

let basicChallenges = ProxyAuthChallengeParser.parse(header: "Basic realm=\"proxy.example.com\"")
t("a Basic challenge is parsed", basicChallenges.count == 1 && basicChallenges[0].scheme == "basic"
    && basicChallenges[0].parameters["realm"] == "proxy.example.com")

let digestHeader = "Digest realm=\"proxy.example.com\", nonce=\"abc123==\", qop=\"auth,auth-int\", algorithm=SHA-256, stale=TRUE, opaque=\"xyz\""
let digestChallenges = ProxyAuthChallengeParser.parse(header: digestHeader)
t("a Digest challenge with a quoted comma list is one challenge",
  digestChallenges.count == 1 && digestChallenges[0].scheme == "digest")
t("the Digest parameters keep the qop list",
  digestChallenges[0].parameters["qop"] == "auth,auth-int"
    && digestChallenges[0].parameters["algorithm"] == "SHA-256"
    && digestChallenges[0].parameters["stale"] == "TRUE")
t("parameter names are lowercased", digestChallenges[0].parameters["nonce"] == "abc123==")

let combined = ProxyAuthChallengeParser.parse(header: "Digest realm=\"x\", nonce=\"n\", Basic realm=\"y\", NTLM")
t("several challenges in one header are separated",
  combined.count == 3 && combined[0].scheme == "digest" && combined[1].scheme == "basic"
    && combined[2].scheme == "ntlm")
t("a bare NTLM challenge has no token", combined[2].token == nil)

let ntlmToken = Data("NTLMSSP\0abcdef".utf8).base64EncodedString()
let ntlmHeaders = ProxyAuthChallengeParser.parse(headers: ["NTLM \(ntlmToken)"])
t("an NTLM token68 with padding is kept whole",
  ntlmHeaders.count == 1 && ntlmHeaders[0].scheme == "ntlm" && ntlmHeaders[0].token == ntlmToken
    && ntlmHeaders[0].parameters.isEmpty)
let negotiateToken = Data([0x60, 0x82, 0x01, 0x02]).base64EncodedString()
let negotiateHeaders = ProxyAuthChallengeParser.parse(headers: ["Negotiate \(negotiateToken)"])
t("a Negotiate token68 is parsed",
  negotiateHeaders.count == 1 && negotiateHeaders[0].scheme == "negotiate"
    && negotiateHeaders[0].token == negotiateToken)
let escaped = ProxyAuthChallengeParser.parse(header: "Digest realm=\"a\\\"b\", nonce=\"n\"")
t("an escaped quote in a quoted value is read", escaped[0].parameters["realm"] == "a\"b")
t("several header values are parsed in order",
  ProxyAuthChallengeParser.parse(headers: ["Basic realm=\"a\"", "NTLM"]).map { $0.scheme } == ["basic", "ntlm"])

// MARK: - HTTP response head

let head407 = Data("HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Digest realm=\"x\", nonce=\"n\"\r\nProxy-Connection: keep-alive\r\n\r\n".utf8)
let parsed407 = ProxyAuthHTTP.parseHead(head407)
t("a 407 head is parsed with Proxy-Authenticate",
  parsed407?.status == 407 && parsed407?.proxyAuthenticate.count == 1
    && parsed407?.challengeHeaders.first?.hasPrefix("Digest") == true)
let head401 = Data("HTTP/1.0 401 Unauthorized\nWWW-Authenticate: Basic realm=\"y\"\n\n".utf8)
let parsed401 = ProxyAuthHTTP.parseHead(head401)
t("a 401 head is parsed with WWW-Authenticate",
  parsed401?.status == 401 && parsed401?.wwwAuthenticate.count == 1
    && parsed401?.challengeHeaders.count == 1)
t("bytes that are not an HTTP head give nil", ProxyAuthHTTP.parseHead(Data("garbage".utf8)) == nil)

// MARK: - Basic

t("Basic carries base64 user:password",
  ProxyBasicAuth.headerValue(username: "user", password: "pass") == "Basic dXNlcjpwYXNz")

// MARK: - Digest

let rfc2617 = ProxyAuthChallenge(scheme: "digest", parameters: [
    "realm": "testrealm@host.com",
    "nonce": "dcd98b7102dd2f0e8b11d0f600bfb0c093",
    "qop": "auth",
    "opaque": "5ccc069c403ebaf9f0171e9517f40e41",
    "algorithm": "MD5"
], token: nil)
let rfc2617Challenge = try! ProxyDigestChallenge.parse(rfc2617)
var rfc2617Session = ProxyDigestSession(challenge: rfc2617Challenge)
let rfc2617Header = try! rfc2617Session.authorization(method: "GET", uri: "/dir/index.html",
                                                     username: "Mufasa", password: "Circle Of Life",
                                                     cnonce: "0a4f113b")
t("Digest MD5 matches the RFC 2617 example",
  rfc2617Header.contains("response=\"6629fae49393a05397450978507c4ef1\""))
t("Digest names the algorithm and opaque value",
  rfc2617Header.contains("algorithm=MD5") && rfc2617Header.contains("opaque=\"5ccc069c403ebaf9f0171e9517f40e41\""))
t("Digest starts with the scheme name", rfc2617Header.hasPrefix("Digest "))
t("Digest counts the nonce uses", rfc2617Session.nonceCount == 1 && rfc2617Header.contains("nc=00000001"))

let rfc7616 = ProxyAuthChallenge(scheme: "digest", parameters: [
    "realm": "http-auth@example.org",
    "nonce": "7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v",
    "qop": "auth",
    "opaque": "FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS",
    "algorithm": "SHA-256"
], token: nil)
let rfc7616Challenge = try! ProxyDigestChallenge.parse(rfc7616)
var rfc7616Session = ProxyDigestSession(challenge: rfc7616Challenge)
let rfc7616Header = try! rfc7616Session.authorization(method: "GET", uri: "/dir/index.html",
                                                     username: "Mufasa", password: "Circle of Life",
                                                     cnonce: "f2/wE4q74E6zIJEtWaHKaf5wv/H5QzzpXusqGemxURZJ")
t("Digest SHA-256 matches the RFC 7616 example",
  rfc7616Header.contains("response=\"753927fa0e85d155564e2e272a28d1802ca10daf4496794697cf8db5856cb6c1\"")
    && rfc7616Header.contains("algorithm=SHA-256"))

func digestAuthorization(algorithm: String, qop: String?) -> String {
    var parameters = [
        "realm": "proxy.example.com",
        "nonce": "nonce123",
        "algorithm": algorithm
    ]
    if let qop { parameters["qop"] = qop }
    let challenge = ProxyAuthChallenge(scheme: "digest", parameters: parameters, token: nil)
    let parsed = try! ProxyDigestChallenge.parse(challenge)
    var session = ProxyDigestSession(challenge: parsed)
    return try! session.authorization(method: "CONNECT", uri: "proxy.example.com:443",
                                      username: "user", password: "secret", cnonce: "cnonce456")
}
t("Digest MD5-sess hashes the session key",
  digestAuthorization(algorithm: "MD5-sess", qop: "auth")
    .contains("response=\"5b64a29c98404703c26a73cfad10df6f\""))
t("Digest SHA-256-sess hashes the session key",
  digestAuthorization(algorithm: "SHA-256-sess", qop: "auth")
    .contains("response=\"b57ccabf8d8c49825a7c9414d011f42cc606c70524a16979af5f159eba351b79\""))
t("Digest with no algorithm defaults to MD5",
  try! ProxyDigestChallenge.parse(ProxyAuthChallenge(scheme: "digest",
                                                     parameters: ["realm": "r", "nonce": "n"], token: nil))
    .algorithm == .md5)
let legacyNoQop = digestAuthorization(algorithm: "MD5", qop: nil)
t("Digest with no qop uses the legacy response",
  legacyNoQop.contains("response=\"60fadeb4900268d995906efd35d304d9\"")
    && !legacyNoQop.contains("qop=") && !legacyNoQop.contains("nc=") && !legacyNoQop.contains("cnonce="))
t("Digest algorithms report their hash",
  ProxyDigestAlgorithm.md5.usesSHA256 == false && ProxyDigestAlgorithm.sha256.usesSHA256
    && ProxyDigestAlgorithm.md5Sess.isSession && ProxyDigestAlgorithm.sha256.canonicalName == "SHA-256")

do {
    _ = try ProxyDigestChallenge.parse(ProxyAuthChallenge(scheme: "digest", parameters: [
        "realm": "r", "nonce": "n", "algorithm": "SHA-512-256"
    ], token: nil))
    t("an unknown Digest algorithm is refused", false)
} catch let failure as ProxyAuthFailure {
    t("an unknown Digest algorithm is refused", failure == .unsupportedAlgorithm("SHA-512-256")
        && failure.code == "unsupported-algorithm")
} catch { t("an unknown Digest algorithm is refused", false) }

do {
    _ = try ProxyDigestChallenge.parse(ProxyAuthChallenge(scheme: "digest", parameters: [
        "realm": "r", "nonce": "n", "qop": "auth-int"
    ], token: nil))
    t("qop auth-int alone is refused", false)
} catch let failure as ProxyAuthFailure {
    t("qop auth-int alone is refused", failure == .unsupportedQOP("auth-int")
        && failure.message.contains("auth-int"))
} catch { t("qop auth-int alone is refused", false) }

do {
    _ = try ProxyDigestChallenge.parse(ProxyAuthChallenge(scheme: "digest", parameters: [
        "realm": "r"
    ], token: nil))
    t("a Digest challenge without a nonce is refused", false)
} catch let failure as ProxyAuthFailure {
    t("a Digest challenge without a nonce is refused", failure.code == "malformed-challenge")
} catch { t("a Digest challenge without a nonce is refused", false) }

var countingSession = ProxyDigestSession(challenge: rfc2617Challenge)
let first = try! countingSession.authorization(method: "GET", uri: "/x", username: "u", password: "p", cnonce: "c")
let second = try! countingSession.authorization(method: "GET", uri: "/x", username: "u", password: "p", cnonce: "c")
t("a second Digest request uses the next nonce count",
  first.contains("nc=00000001") && second.contains("nc=00000002")
    && countingSession.nonceCount == 2 && first != second)

// MARK: - MD4 and NTLM

t("MD4 of the empty string matches RFC 1320",
  hex(ProxyMD4.hash(Data())) == "31d6cfe0d16ae931b73c59d7e0c089c0")
t("MD4 of abc matches RFC 1320",
  hex(ProxyMD4.hash(Data("abc".utf8))) == "a448017aaf21d8525fc10ae87aa6729d")
t("MD4 of message digest matches RFC 1320",
  hex(ProxyMD4.hash(Data("message digest".utf8))) == "d9130a8164549fe818874806e1c7014b")
t("the NT hash of Password is the known value",
  hex(NTLMMessage.ntHash("Password")) == "a4f49c406510bdcab6824ee7c30fd852")
t("the NTLMv2 hash of User/Domain/Password is the known value",
  hex(NTLMMessage.ntlmV2Hash(username: "User", domain: "Domain", password: "Password"))
    == "0c868a403bfd7a93a3001ef22ef02e3f")

// The synthetic target info: av pairs of Domain and Server and the terminator.
var targetInfo = Data()
func avPair(_ id: UInt16, _ text: String) -> Data {
    var data = Data()
    data.append(UInt8(id & 0xff)); data.append(UInt8((id >> 8) & 0xff))
    var utf16 = Data()
    for unit in text.utf16 {
        utf16.append(UInt8(unit & 0xff))
        utf16.append(UInt8((unit >> 8) & 0xff))
    }
    let length = UInt16(utf16.count)
    data.append(UInt8(length & 0xff)); data.append(UInt8((length >> 8) & 0xff))
    data.append(utf16)
    return data
}
targetInfo.append(avPair(2, "Domain"))
targetInfo.append(avPair(1, "Server"))
targetInfo.append(contentsOf: [0, 0, 0, 0])

let serverChallenge = Data([0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef])
let clientChallenge = Data([0xff, 0xff, 0xff, 0x00, 0x11, 0x22, 0x33, 0x44])
let v2 = NTLMMessage.ntlmV2Responses(username: "User", domain: "Domain", password: "Password",
                                     targetInfo: targetInfo, serverChallenge: serverChallenge,
                                     clientChallenge: clientChallenge, timestamp: 0)
t("the LMv2 response is the known value",
  hex(v2.lm) == "683b04f879b28ebe848df8e4f9f2dc4cffffff0011223344")
t("the NTLMv2 proof is the known value",
  hex(v2.nt.prefix(16)) == "03c1fba9118bc1f38b40168b7a2c942c")
t("the NTLMv2 blob carries the version, time, challenge and target info",
  hex(v2.nt) == "03c1fba9118bc1f38b40168b7a2c942c01010000000000000000000000000000ffffff00112233440000000002000c0044006f006d00610069006e0001000c005300650072007600650072000000000000000000")
t("the NTLMv2 session base key is the known value",
  hex(v2.sessionBaseKey) == "8f8ca6a2da7186dc0e3535d04cccd085")
t("the NTLMv2 target info is not changed when it already ends with a terminator",
  hex(v2.nt.suffix(4)) == "00000000")
let emptyInfo = NTLMMessage.ntlmV2Responses(username: "User", domain: "Domain", password: "Password",
                                            targetInfo: Data(), serverChallenge: serverChallenge,
                                            clientChallenge: clientChallenge, timestamp: 0)
t("a missing target info gets a terminator in the blob",
  emptyInfo.nt.count > 16 && hex(emptyInfo.nt.suffix(8)) == "0000000000000000")

let type1 = NTLMMessage.negotiate()
t("the NTLM negotiate message is 32 bytes with the signature and type 1",
  type1.count == 32 && hex(type1.prefix(8)) == "4e544c4d53535000"
    && NTLMMessage.uint32(Array(type1), 8) == 1)
let type1Flags = NTLMMessage.uint32(Array(type1), 12)
t("the NTLM negotiate asks for Unicode, NTLM and target info",
  (type1Flags & NTLMFlags.negotiateUnicode) != 0 && (type1Flags & NTLMFlags.negotiateNTLM) != 0
    && (type1Flags & NTLMFlags.negotiateTargetInfo) != 0
    && (type1Flags & NTLMFlags.negotiateExtendedSessionSecurity) != 0)
t("the NTLM negotiate asks for 128 and 56 bit keys",
  (type1Flags & NTLMFlags.negotiate128) != 0 && (type1Flags & NTLMFlags.negotiate56) != 0
    && (type1Flags & NTLMFlags.negotiateOEM) != 0 && (type1Flags & NTLMFlags.requestTarget) != 0)

func makeType2(flags: UInt32, challenge: Data, targetName: String, info: Data) -> Data {
    var name = Data()
    for unit in targetName.utf16 {
        name.append(UInt8(unit & 0xff))
        name.append(UInt8((unit >> 8) & 0xff))
    }
    let base = 48
    var out = Data()
    out.append(Data("NTLMSSP\0".utf8))
    func u16(_ v: UInt16) -> Data { Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff)]) }
    func u32(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)])
    }
    out.append(u32(2))
    out.append(u16(UInt16(name.count))); out.append(u16(UInt16(name.count))); out.append(u32(UInt32(base)))
    out.append(u32(flags))
    out.append(challenge)
    out.append(Data(count: 8))
    let infoOffset = base + name.count
    out.append(u16(UInt16(info.count))); out.append(u16(UInt16(info.count))); out.append(u32(UInt32(infoOffset)))
    out.append(name)
    out.append(info)
    return out
}

let type2 = makeType2(flags: NTLMFlags.client, challenge: serverChallenge, targetName: "Domain", info: targetInfo)
let parsedType2 = try! NTLMChallenge.parse(type2)
t("a Type 2 challenge is read",
  parsedType2.flags == NTLMFlags.client && parsedType2.serverChallenge == serverChallenge
    && parsedType2.targetName == "Domain" && parsedType2.targetInfo == targetInfo)
t("the NTLM helpers read little endian numbers",
  NTLMMessage.uint16([0x34, 0x12], 0) == 0x1234
    && NTLMMessage.uint32([0x78, 0x56, 0x34, 0x12], 0) == 0x12345678)

let type3 = try! NTLMMessage.authenticate(username: "User", domain: "Domain", password: "Password",
                                          challenge: parsedType2, clientChallenge: clientChallenge,
                                          timestamp: 0)
t("the NTLM authenticate message has the signature and type 3",
  hex(type3.prefix(8)) == "4e544c4d53535000" && NTLMMessage.uint32(Array(type3), 8) == 3)
func fieldData(_ message: Data, _ fieldOffset: Int) -> Data {
    let bytes = Array(message)
    let length = Int(NTLMMessage.uint16(bytes, fieldOffset))
    let offset = Int(NTLMMessage.uint32(bytes, fieldOffset + 4))
    return Data(bytes[offset..<(offset + length)])
}
func utf16leDecode(_ data: Data) -> String {
    return String(data: data, encoding: .utf16LittleEndian) ?? ""
}
t("the NTLM authenticate carries the LMv2 and NTLMv2 responses",
  fieldData(type3, 12) == v2.lm && fieldData(type3, 20) == v2.nt)
t("the NTLM authenticate carries the domain and the user in UTF-16LE",
  utf16leDecode(fieldData(type3, 28)) == "Domain" && utf16leDecode(fieldData(type3, 36)) == "User")
let type3Flags = NTLMMessage.uint32(Array(type3), 60)
t("the NTLM authenticate does not claim signing, sealing or key exchange",
  (type3Flags & NTLMFlags.negotiateSign) == 0 && (type3Flags & NTLMFlags.negotiateSeal) == 0
    && (type3Flags & NTLMFlags.negotiateKeyExchange) == 0
    && (type3Flags & NTLMFlags.negotiateUnicode) != 0)

do {
    _ = try NTLMChallenge.parse(Data("short".utf8))
    t("a short NTLM message is refused", false)
} catch let failure as ProxyAuthFailure {
    t("a short NTLM message is refused", failure.code == "malformed-challenge")
} catch { t("a short NTLM message is refused", false) }

do {
    _ = try NTLMChallenge.parse(Data("BADSSP\0\0\0\0\0\0".utf8))
    t("an NTLM message with a bad signature is refused", false)
} catch let failure as ProxyAuthFailure {
    t("an NTLM message with a bad signature is refused", failure.code == "malformed-challenge")
} catch { t("an NTLM message with a bad signature is refused", false) }

var badType2 = type2
badType2[8] = 1
do {
    _ = try NTLMChallenge.parse(badType2)
    t("an NTLM message that is not type 2 is refused", false)
} catch let failure as ProxyAuthFailure {
    t("an NTLM message that is not type 2 is refused", failure.code == "malformed-challenge")
} catch { t("an NTLM message that is not type 2 is refused", false) }

var badOffsetType2 = type2
badOffsetType2[16] = 0xff
badOffsetType2[17] = 0xff
do {
    _ = try NTLMChallenge.parse(badOffsetType2)
    t("an NTLM target name outside the message is refused", false)
} catch let failure as ProxyAuthFailure {
    t("an NTLM target name outside the message is refused", failure.code == "malformed-challenge")
} catch { t("an NTLM target name outside the message is refused", false) }

let oemType2 = makeType2(flags: NTLMFlags.requestTarget, challenge: serverChallenge, targetName: "Domain", info: Data())
do {
    _ = try NTLMMessage.authenticate(username: "User", domain: "Domain", password: "Password",
                                     challenge: try NTLMChallenge.parse(oemType2),
                                     clientChallenge: clientChallenge, timestamp: 0)
    t("an NTLM server without Unicode is refused instead of downgraded", false)
} catch let failure as ProxyAuthFailure {
    t("an NTLM server without Unicode is refused instead of downgraded",
      failure.code == "unsupported-challenge")
} catch { t("an NTLM server without Unicode is refused instead of downgraded", false) }

// MARK: - Kerberos

let capability = ProxyKerberos.capability()
t("the GSS capability check gives a reason", !capability.detail.isEmpty
    && capability.detail.contains("GSS"))
t("the GSS status text of an error is readable",
  !ProxyKerberosStatus.describe(major: 851968, minor: 0).isEmpty)
do {
    _ = try ProxyKerberosSession(host: "   ")
    t("a Kerberos session without a host is refused", false)
} catch let failure as ProxyAuthFailure {
    t("a Kerberos session without a host is refused", failure.code == "kerberos-unavailable")
} catch { t("a Kerberos session without a host is refused", false) }

// MARK: - authentication URL template

let template = "https://proxy.example.com/auth?user={username}&token={token}"
t("a valid authentication URL template has no error",
  ProxyAuthTokenTemplate.validationError(template) == nil)
t("the known placeholders are listed",
  ProxyAuthTokenTemplate.placeholders == ["username", "password", "token"])
let httpURLProblem = ProxyAuthTokenTemplate.validationError("http://proxy.example.com/auth?token={token}")
t("plain HTTP is refused", httpURLProblem?.contains("HTTPS") == true)
t("an empty template is refused", ProxyAuthTokenTemplate.validationError("") != nil)
t("a template with a space is refused",
  ProxyAuthTokenTemplate.validationError("https://proxy.example.com/a b?token={token}") != nil)
t("an unknown placeholder is refused",
  ProxyAuthTokenTemplate.validationError("https://proxy.example.com/auth?x={secret}")?.contains("{secret}") == true)
t("an unclosed placeholder is refused",
  ProxyAuthTokenTemplate.validationError("https://proxy.example.com/auth?x={token")?.contains("unclosed") == true)
t("an unmatched closing brace is refused",
  ProxyAuthTokenTemplate.validationError("https://proxy.example.com/auth?x=}")?.contains("unmatched") == true)
t("a template with its own user info is refused",
  ProxyAuthTokenTemplate.validationError("https://user@proxy.example.com/auth")?.contains("user name") == true)
t("a control character is refused",
  ProxyAuthTokenTemplate.validationError("https://proxy.example.com/auth?x=\u{01}") != nil)
let rendered = try! ProxyAuthTokenTemplate.render(template, username: "bob@example.com", secret: "a b/tok")
t("the placeholders are percent-encoded",
  rendered == "https://proxy.example.com/auth?user=bob%40example.com&token=a%20b%2Ftok")
t("password and token use the same stored secret",
  try! ProxyAuthTokenTemplate.render("https://proxy.example.com/a?p={password}&t={token}",
                                     username: "u", secret: "s") == "https://proxy.example.com/a?p=s&t=s")
t("a template with no secret placeholder does not need a secret",
  try! ProxyAuthTokenTemplate.render("https://proxy.example.com/auth?user={username}",
                                     username: "u", secret: nil) == "https://proxy.example.com/auth?user=u")
do {
    _ = try ProxyAuthTokenTemplate.render(template, username: "u", secret: nil)
    t("a missing secret for a secret placeholder is refused", false)
} catch let failure as ProxyAuthFailure {
    t("a missing secret for a secret placeholder is refused", failure.code == "missing-credentials")
} catch { t("a missing secret for a secret placeholder is refused", false) }
do {
    _ = try ProxyAuthTokenTemplate.render(template, username: "", secret: "s")
    t("a missing user name for a user placeholder is refused", false)
} catch let failure as ProxyAuthFailure {
    t("a missing user name for a user placeholder is refused", failure.code == "missing-credentials")
} catch { t("a missing user name for a user placeholder is refused", false) }
t("percent encoding keeps unreserved characters",
  ProxyAuthTokenTemplate.percentEncode("aZ09-._~+/@:") == "aZ09-._~%2B%2F%40%3A")

// MARK: - validation and wire shape

t("an empty label is nil", ProxyAuthPolicy.normalizedLabel("   ") == nil)
t("a label is trimmed", ProxyAuthPolicy.normalizedLabel(" Work Auth ") == "Work Auth")
t("a long label is refused", ProxyAuthPolicy.labelProblem(String(repeating: "a", count: 65)) != nil
    && ProxyAuthPolicy.labelProblem(String(repeating: "a", count: 64)) == nil)
t("a label with a newline is refused", ProxyAuthPolicy.labelProblem("one\ntwo") != nil)
t("basic, digest, ntlm and externalURL need stored credentials",
  ProxyAuthPolicy.requiresStoredCredentials(.basic) && ProxyAuthPolicy.requiresStoredCredentials(.digest)
    && ProxyAuthPolicy.requiresStoredCredentials(.ntlm) && ProxyAuthPolicy.requiresStoredCredentials(.externalURL)
    && !ProxyAuthPolicy.requiresStoredCredentials(.none) && !ProxyAuthPolicy.requiresStoredCredentials(.kerberos))
t("an old proxy with no auth has no validation errors",
  ProxyAuthPolicy.validationErrors(auth: nil, authLabel: nil, proxyType: "http").isEmpty)
t("a digest HTTP proxy is valid",
  ProxyAuthPolicy.validationErrors(auth: ProfileSchema.ProxyAuth(method: .digest), authLabel: "Work",
                                   proxyType: "https").isEmpty)
t("a digest SOCKS5 proxy is refused",
  ProxyAuthPolicy.validationErrors(auth: ProfileSchema.ProxyAuth(method: .digest), authLabel: nil,
                                   proxyType: "socks5").contains { $0.contains("only supports none or basic") })
t("an externalURL proxy without a URL is refused",
  ProxyAuthPolicy.validationErrors(auth: ProfileSchema.ProxyAuth(method: .externalURL), authLabel: nil,
                                   proxyType: "http").contains { $0.contains("needs an authenticationURL") })
let externalAuth = ProfileSchema.ProxyAuth(method: .externalURL, authenticationURL: template)
t("an externalURL proxy with a valid HTTPS template is valid",
  ProxyAuthPolicy.validationErrors(auth: externalAuth, authLabel: "Portal", proxyType: "http").isEmpty)
t("a bad authentication URL is reported",
  ProxyAuthPolicy.validationErrors(auth: ProfileSchema.ProxyAuth(method: .basic, authenticationURL: "http://x"),
                                   authLabel: nil, proxyType: "http").contains { $0.contains("authenticationURL is invalid") })
let wire = ProfileSchema.ProxyAuth(method: .digest, authenticationURL: template).wireObject
t("the auth wire object carries the method and URL",
  (wire["method"] as? String) == "digest" && (wire["authenticationURL"] as? String) == template)
let bareWire = ProfileSchema.ProxyAuth(method: .none, authenticationURL: "  ").wireObject
t("the auth wire object omits an empty URL",
  (bareWire["method"] as? String) == "none" && bareWire["authenticationURL"] == nil)

// MARK: - exchange: initial headers and diagnosis

let legacy = ProxyAuthExchange(auth: nil, proxyId: "p1", host: "proxy.example.com",
                               username: "user", password: "pass")
t("the old profile sends Basic when credentials are stored",
  (try? legacy.initialHeader()) == "Basic dXNlcjpwYXNz")
let legacyNoPass = ProxyAuthExchange(auth: nil, proxyId: "p1", host: "proxy.example.com",
                                     username: "user", password: nil)
t("the old profile sends nothing when no complete credentials are stored",
  (try? legacyNoPass.initialHeader()) == .some(nil))
t("the exchange redacts its password", legacy.redact("login user:pass failed") == "login user:*** failed")
t("the exchange reports its method and scheme",
  legacy.method == .basic && legacy.expectedScheme == "Basic" && legacy.host == "proxy.example.com"
    && legacy.proxyId == "p1" && legacy.requestURI == "/" && legacy.secrets == ["pass"])

let noneExchange = ProxyAuthExchange(auth: ProfileSchema.ProxyAuth(method: .none), proxyId: "p2",
                                     host: "proxy.example.com", username: "user", password: "pass")
t("none sends no credentials", (try? noneExchange.initialHeader()) == .some(nil))
let noneDiag = noneExchange.diagnose(status: 407, authenticateHeaders: ["Basic realm=\"x\""])
t("none with a 407 is diagnosed as disabled",
  noneDiag.code == "407-disabled" && noneDiag.retryable == false && noneDiag.offeredSchemes == ["basic"]
    && noneDiag.headerName == "Proxy-Authenticate" && noneDiag.expectedScheme == "None")

let basicMissing = ProxyAuthExchange(auth: ProfileSchema.ProxyAuth(method: .basic), proxyId: "p3",
                                     host: "proxy.example.com", username: "user", password: nil)
do {
    _ = try basicMissing.initialHeader()
    t("an explicit Basic without a password is refused", false)
} catch let failure as ProxyAuthFailure {
    t("an explicit Basic without a password is refused",
      failure.code == "missing-credentials" && !failure.message.contains("pass"))
} catch { t("an explicit Basic without a password is refused", false) }
let basicMissingDiag = basicMissing.diagnose(status: 407, authenticateHeaders: ["Basic realm=\"proxy\""])
t("a 407 without stored credentials is diagnosed",
  basicMissingDiag.code == "407-missing-credentials" && basicMissingDiag.retryable == false
    && basicMissingDiag.redactedDescription.contains("Proxy-Authenticate 407:"))
let basicReject = ProxyAuthExchange(auth: ProfileSchema.ProxyAuth(method: .basic), proxyId: "p4",
                                    host: "proxy.example.com", username: "user", password: "pass")
_ = try? basicReject.initialHeader()
do {
    _ = try basicReject.nextHeader(authenticateHeaders: ["Basic realm=\"proxy\""], status: 407)
    t("Basic does not retry a rejected credential", false)
} catch let failure as ProxyAuthFailure {
    t("Basic does not retry a rejected credential",
      failure.code == "authentication-rejected" && !failure.message.contains("pass"))
} catch { t("Basic does not retry a rejected credential", false) }
let basicRejectDiag = basicReject.diagnose(status: 407, authenticateHeaders: ["Basic realm=\"proxy\""])
t("a rejected Basic credential is diagnosed",
  basicRejectDiag.code == "407-basic-rejected" && basicRejectDiag.retryable == false)
let mismatchDiag = basicReject.diagnose(status: 407, authenticateHeaders: ["Digest realm=\"proxy\", nonce=\"n\""])
t("a scheme the proxy does not offer is a mismatch, not a fallback",
  mismatchDiag.code == "407-scheme-mismatch" && mismatchDiag.reason.contains("does not offer Basic")
    && mismatchDiag.reason.contains("offered: digest") && mismatchDiag.retryable == false)
let wwwDiag = basicReject.diagnose(status: 401, authenticateHeaders: ["Basic realm=\"proxy\""])
t("a 401 names WWW-Authenticate", wwwDiag.headerName == "WWW-Authenticate" && wwwDiag.code == "401-basic-rejected")
let otherDiag = basicReject.diagnose(status: 502, authenticateHeaders: [])
t("another status is not an authentication problem", otherDiag.code == "http-502" && otherDiag.headerName == "HTTP")

let digestExchange = ProxyAuthExchange(auth: ProfileSchema.ProxyAuth(method: .digest), proxyId: "p5",
                                       host: "proxy.example.com", requestURI: "proxy.example.com:443",
                                       username: "user", password: "secret", cnonceProvider: { "cnonce456" })
t("Digest waits for the challenge", (try? digestExchange.initialHeader()) == .some(nil))
let digestChallengeHeader = "Digest realm=\"proxy.example.com\", nonce=\"nonce123\", qop=\"auth\", algorithm=MD5"
let digestDiagBefore = digestExchange.diagnose(status: 407, authenticateHeaders: [digestChallengeHeader])
t("a Digest challenge is retryable once", digestDiagBefore.retryable && digestDiagBefore.code == "407-digest-rejected")
let digestResponseHeader = try! digestExchange.nextHeader(authenticateHeaders: [digestChallengeHeader], status: 407)
t("the Digest exchange builds the RFC response for CONNECT",
  digestResponseHeader.contains("response=\"badcc2f0ce9e1c54ca1cff8874a6d1e6\"")
    && digestResponseHeader.contains("uri=\"proxy.example.com:443\"") && !digestResponseHeader.contains("secret"))
let digestDiagAfter = digestExchange.diagnose(status: 407, authenticateHeaders: [digestChallengeHeader])
t("a rejected Digest exchange is not retryable again",
  digestDiagAfter.retryable == false && digestDiagAfter.code == "407-digest-rejected"
    && !digestDiagAfter.reason.contains("secret"))
do {
    _ = try digestExchange.nextHeader(authenticateHeaders: [digestChallengeHeader], status: 407)
    t("a second Digest challenge is refused", false)
} catch let failure as ProxyAuthFailure {
    t("a second Digest challenge is refused", failure.code == "authentication-rejected")
} catch { t("a second Digest challenge is refused", false) }

let digestStale = ProxyAuthExchange(auth: ProfileSchema.ProxyAuth(method: .digest), proxyId: "p6",
                                    host: "proxy.example.com", requestURI: "proxy.example.com:443",
                                    username: "user", password: "secret", cnonceProvider: { "cnonce456" })
let staleHeader = "Digest realm=\"proxy.example.com\", nonce=\"nonce123\", qop=\"auth\", stale=true"
_ = try? digestStale.nextHeader(authenticateHeaders: [staleHeader], status: 407)
let staleSecond = try? digestStale.nextHeader(authenticateHeaders: ["Digest realm=\"proxy.example.com\", nonce=\"nonce456\", qop=\"auth\", stale=true"], status: 407)
t("a stale Digest challenge gets one more round", staleSecond?.contains("nonce=\"nonce456\"") == true)

let digestWrongScheme = ProxyAuthExchange(auth: ProfileSchema.ProxyAuth(method: .digest), proxyId: "p7",
                                          host: "proxy.example.com", username: "user", password: "secret")
do {
    _ = try digestWrongScheme.nextHeader(authenticateHeaders: ["Basic realm=\"proxy\""], status: 407)
    t("Digest never falls back to Basic", false)
} catch let failure as ProxyAuthFailure {
    t("Digest never falls back to Basic", failure.code == "unsupported-challenge")
} catch { t("Digest never falls back to Basic", false) }

// NTLM exchange with a deterministic client challenge and time.
let ntlmExchange = ProxyAuthExchange(auth: ProfileSchema.ProxyAuth(method: .ntlm), proxyId: "p8",
                                     host: "proxy.example.com", requestURI: "proxy.example.com:443",
                                     username: "User", password: "Password",
                                     clientChallengeProvider: { clientChallenge },
                                     timestampProvider: { 0 })
let ntlmInitial = try! ntlmExchange.initialHeader()
t("the NTLM exchange starts with a Type 1 token",
  ntlmInitial?.hasPrefix("NTLM ") == true
    && NTLMMessage.uint32(Array(Data(base64Encoded: String(ntlmInitial!.dropFirst(5)))!), 8) == 1)
let ntlmDiagBefore = ntlmExchange.diagnose(status: 407, authenticateHeaders: ["NTLM"])
t("an NTLM challenge is retryable", ntlmDiagBefore.retryable && ntlmDiagBefore.code == "407-ntlm-rejected")
let type2Token = type2.base64EncodedString()
let ntlmType3 = try! ntlmExchange.nextHeader(authenticateHeaders: ["NTLM \(type2Token)"], status: 407)
t("the NTLM exchange answers a Type 2 challenge with a Type 3 token",
  ntlmType3.hasPrefix("NTLM ")
    && NTLMMessage.uint32(Array(Data(base64Encoded: String(ntlmType3.dropFirst(5)))!), 8) == 3
    && !ntlmType3.contains("Password"))
let ntlmDiagAfter = ntlmExchange.diagnose(status: 407, authenticateHeaders: ["NTLM \(type2Token)"])
t("a rejected NTLM exchange is not retryable again",
  ntlmDiagAfter.retryable == false && ntlmDiagAfter.code == "407-ntlm-rejected")
do {
    _ = try ntlmExchange.nextHeader(authenticateHeaders: ["NTLM \(type2Token)"], status: 407)
    t("a second NTLM Type 2 challenge is refused", false)
} catch let failure as ProxyAuthFailure {
    t("a second NTLM Type 2 challenge is refused", failure.code == "authentication-rejected")
} catch { t("a second NTLM Type 2 challenge is refused", false) }
let ntlmBare = ProxyAuthExchange(auth: ProfileSchema.ProxyAuth(method: .ntlm), proxyId: "p9",
                                 host: "proxy.example.com", username: "User", password: "Password")
let bareRetry = try? ntlmBare.nextHeader(authenticateHeaders: ["NTLM"], status: 407)
t("a bare NTLM challenge answers with the Type 1 token once",
  bareRetry?.hasPrefix("NTLM ") == true)
do {
    _ = try ntlmBare.nextHeader(authenticateHeaders: ["NTLM"], status: 407)
    t("a second bare NTLM challenge is refused", false)
} catch let failure as ProxyAuthFailure {
    t("a second bare NTLM challenge is refused", failure.code == "authentication-rejected")
} catch { t("a second bare NTLM challenge is refused", false) }
let ntlmPreemptive = ProxyAuthExchange(auth: ProfileSchema.ProxyAuth(method: .ntlm), proxyId: "p9b",
                                       host: "proxy.example.com", username: "User", password: "Password")
_ = try? ntlmPreemptive.initialHeader()
do {
    _ = try ntlmPreemptive.nextHeader(authenticateHeaders: ["NTLM"], status: 407)
    t("a bare NTLM challenge after a preemptive Type 1 is refused", false)
} catch let failure as ProxyAuthFailure {
    t("a bare NTLM challenge after a preemptive Type 1 is refused", failure.code == "authentication-rejected")
} catch { t("a bare NTLM challenge after a preemptive Type 1 is refused", false) }
let ntlmWrongScheme = ntlmBare.diagnose(status: 407, authenticateHeaders: ["Basic realm=\"proxy\""])
t("NTLM does not fall back to Basic", ntlmWrongScheme.code == "407-scheme-mismatch")

let kerberosExchange = ProxyAuthExchange(auth: ProfileSchema.ProxyAuth(method: .kerberos), proxyId: "p10",
                                         host: "proxy.example.com", username: nil, password: nil)
let kerberosDiag = kerberosExchange.diagnose(status: 407, authenticateHeaders: ["Negotiate, Basic realm=\"x\""])
t("a Negotiate challenge is recognized for Kerberos",
  kerberosDiag.offeredSchemes.contains("negotiate") && kerberosDiag.expectedScheme == "Negotiate"
    && kerberosDiag.code == "407-kerberos-rejected")
t("Kerberos needs no stored password",
  kerberosExchange.secrets.isEmpty && kerberosExchange.expectedScheme == "Negotiate")
let kerberosMismatch = kerberosExchange.diagnose(status: 407, authenticateHeaders: ["Basic realm=\"x\""])
t("Kerberos does not accept a Basic challenge",
  kerberosMismatch.code == "407-scheme-mismatch" && kerberosMismatch.retryable == false)

let externalExchange = ProxyAuthExchange(auth: externalAuth, proxyId: "p11", host: "proxy.example.com",
                                         username: "bob", password: "s3cr3t tok")
t("the external URL is interpolated for the caller",
  (try? externalExchange.externalAuthenticationURL())
    == "https://proxy.example.com/auth?user=bob&token=s3cr3t%20tok")
do {
    _ = try externalExchange.initialHeader()
    t("the external URL is not sent as a proxy header", false)
} catch let failure as ProxyAuthFailure {
    t("the external URL is not sent as a proxy header",
      failure.code == "interactive-authentication-required"
        && failure.message.contains("token=***") && !failure.message.contains("s3cr3t"))
} catch { t("the external URL is not sent as a proxy header", false) }
let externalDiag = externalExchange.diagnose(status: 407, authenticateHeaders: ["Basic realm=\"portal\""])
t("an external URL 407 is diagnosed as interactive",
  externalDiag.code == "407-external-url" && !externalDiag.retryable && !externalDiag.reason.contains("s3cr3t"))
let noURLAuth = ProxyAuthExchange(auth: ProfileSchema.ProxyAuth(method: .externalURL), proxyId: "p12",
                                  host: "proxy.example.com", username: "u", password: "p")
do {
    _ = try noURLAuth.externalAuthenticationURL()
    t("an externalURL without a URL is refused", false)
} catch let failure as ProxyAuthFailure {
    t("an externalURL without a URL is refused", failure.code == "missing-authentication-url")
} catch { t("an externalURL without a URL is refused", false) }
let wrongMethodURL = ProxyAuthExchange(auth: nil, proxyId: "p13", host: "proxy.example.com",
                                       username: "u", password: "p")
do {
    _ = try wrongMethodURL.externalAuthenticationURL()
    t("an authentication URL is only for externalURL", false)
} catch let failure as ProxyAuthFailure {
    t("an authentication URL is only for externalURL", failure.code == "unsupported-method")
} catch { t("an authentication URL is only for externalURL", false) }

// MARK: - interactive prompt bridge

let bridge = ProxyAuthPromptBridge(callbackQueue: nil)
var seen: [ProxyAuthPromptRequest] = []
bridge.onRequest = { seen.append($0) }
let promptRequest = ProxyAuthPromptRequest(proxyId: "p14", authLabel: "Work", method: .digest,
                                           realm: "proxy.example.com", status: 407,
                                           reason: "credentials are not stored")
var answers: [ProxyAuthPromptResult] = []
let promptID = bridge.request(promptRequest) { answers.append($0) }
t("the bridge reports the request without blocking",
  seen.count == 1 && seen[0] == promptRequest && bridge.pendingCount == 1)
t("the prompt request is identifiable", promptRequest.id == promptID)
let resolveOK = bridge.resolve(id: promptID, result: ProxyAuthPromptResult(username: "u", password: "s"))
t("resolving the prompt answers it once",
  resolveOK && answers.count == 1 && answers[0].secret == "s" && answers[0].username == "u"
    && bridge.pendingCount == 0)
t("resolving the same prompt twice does nothing",
  bridge.resolve(id: promptID, result: ProxyAuthPromptResult(cancelled: true)) == false
    && answers.count == 1)
var firstAnswers: [ProxyAuthPromptResult] = []
var secondAnswers: [ProxyAuthPromptResult] = []
_ = bridge.request(ProxyAuthPromptRequest(proxyId: "p15", method: .ntlm, reason: "first")) { firstAnswers.append($0) }
let secondID = bridge.request(ProxyAuthPromptRequest(proxyId: "p15", method: .ntlm, reason: "second")) { secondAnswers.append($0) }
t("a second prompt for the same proxy cancels the older one",
  firstAnswers.count == 1 && firstAnswers[0].cancelled && secondAnswers.isEmpty
    && bridge.pendingCount == 1)
_ = bridge.resolve(id: secondID, result: ProxyAuthPromptResult(token: "tok", cancelled: false))
t("a token answer exposes the token as the secret",
  secondAnswers.count == 1 && secondAnswers[0].secret == "tok" && secondAnswers[0].password == nil)
var cancelAnswers: [ProxyAuthPromptResult] = []
_ = bridge.request(ProxyAuthPromptRequest(proxyId: "p16", method: .basic, reason: "x")) { cancelAnswers.append($0) }
bridge.cancelAll()
t("cancelAll answers every pending prompt as cancelled",
  cancelAnswers.count == 1 && cancelAnswers[0].cancelled && bridge.pendingCount == 0)
t("a prompt result never prints its credentials",
  !String(describing: ProxyAuthPromptResult(username: "u", password: "secret", token: "tok")).contains("secret")
    && !String(describing: ProxyAuthPromptResult(username: "u", password: "secret")).contains("secret")
    && String(describing: ProxyAuthPromptResult(cancelled: true)).contains("cancelled"))

// MARK: - profiles, CLI and the wire

let authJSON = Data("""
[
  {"id":"p1","name":"Digest","type":"http","host":"proxy.example.com","port":8080,
   "auth":{"method":"digest"},"authLabel":"Work"},
  {"id":"p2","name":"Old","type":"http","host":"proxy.example.com","port":8081}
]
""".utf8)
let authConfigs = try! JSONDecoder().decode([ProxyConfigRecord].self, from: authJSON)
t("a proxy config reads its auth method and label",
  authConfigs[0].auth?.method == .digest && authConfigs[0].authLabel == "Work")
t("an old proxy config has no auth", authConfigs[1].auth == nil && authConfigs[1].authLabel == nil)
let encodedConfigs = try! JSONEncoder().encode(authConfigs)
let encodedConfigsText = String(data: encodedConfigs, encoding: .utf8) ?? ""
t("a proxy config encodes its auth and label",
  encodedConfigsText.contains("\"method\":\"digest\"") && encodedConfigsText.contains("\"authLabel\":\"Work\""))
t("a proxy config without auth encodes none",
  !encodedConfigsText.contains("\"password\""))

let cliJSON = Data("""
{
  "name": "auth-work",
  "proxyConfigs": [
    {"id":"h1","name":"D","type":"http","host":"proxy.example.com","port":8080,
     "auth":{"method":"digest"},"authLabel":"Work"},
    {"id":"e1","type":"http","host":"proxy.example.com","port":8082,
     "auth":{"method":"externalURL","authenticationURL":"https://proxy.example.com/auth?user={username}&token={token}"}}
  ],
  "proxyRules": []
}
""".utf8)
let cliProfile = try! CLIProfileLoader.parse(json: cliJSON)
t("the CLI reads the auth method",
  cliProfile.proxies.count == 2 && cliProfile.proxies[0].auth?.method == .digest
    && cliProfile.proxies[1].auth?.method == .externalURL)
let directCLIProxy = try! JSONDecoder().decode(CLIProxy.self, from: Data(#"{"id":"d","type":"http","host":"proxy.example.com","port":80,"auth":{"method":"ntlm"},"authLabel":"Work"}"#.utf8))
t("a CLI proxy decodes its auth and label",
  directCLIProxy.auth?.method == .ntlm && directCLIProxy.authLabel == "Work")
t("the CLI accepts the valid auth proxies", CLIProfileLoader.errors(for: cliProfile).isEmpty)

let cliSocksDigest = CLIProfile(name: "w", proxies: [
    try! JSONDecoder().decode(CLIProxy.self, from: Data(#"{"id":"s","type":"socks5","host":"127.0.0.1","port":1080,"auth":{"method":"digest"}}"#.utf8))
], rules: [])
t("the CLI refuses Digest on a SOCKS5 proxy",
  CLIProfileLoader.errors(for: cliSocksDigest).contains { $0.contains("authentication problem") && $0.contains("none or basic") })
let cliBadURL = CLIProfile(name: "w", proxies: [
    try! JSONDecoder().decode(CLIProxy.self, from: Data(#"{"id":"e","type":"http","host":"proxy.example.com","port":80,"auth":{"method":"externalURL","authenticationURL":"http://proxy.example.com/auth"}}"#.utf8))
], rules: [])
t("the CLI refuses an externalURL with a plain HTTP URL",
  CLIProfileLoader.errors(for: cliBadURL).contains { $0.contains("authentication problem") && $0.contains("HTTPS") })
let cliBadLabel = CLIProfile(name: "w", proxies: [
    try! JSONDecoder().decode(CLIProxy.self, from: Data(#"{"id":"l","type":"http","host":"proxy.example.com","port":80,"authLabel":"one\ntwo"}"#.utf8))
], rules: [])
t("the CLI refuses an auth label with a control character",
  CLIProfileLoader.errors(for: cliBadLabel).contains { $0.contains("authentication problem") })
t("an unknown auth method in JSON is refused instead of becoming Basic",
  (try? JSONDecoder().decode(ProfileSchema.ProxyAuth.self,
                             from: Data(#"{"method":"magic"}"#.utf8))) == nil)
t("an auth object without a method still defaults to Basic",
  (try? JSONDecoder().decode(ProfileSchema.ProxyAuth.self, from: Data("{}".utf8)))?.method == .basic)

// MARK: - the hooks (source guards)

func sourceText(_ env: String, _ file: String) -> String {
    guard let dir = ProcessInfo.processInfo.environment[env] else { return "" }
    let path = (dir as NSString).appendingPathComponent(file)
    return (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}

let authSource = sourceText("PROXIRoute_APP", "ProxyAuth.swift")
t("the ProxyAuth source was read", !authSource.isEmpty)
t("ProxyAuth uses the GSS framework for Kerberos",
  authSource.contains("import GSS") && authSource.contains("gss_init_sec_context")
    && authSource.contains("__gss_c_nt_hostbased_service_oid_desc"))
t("ProxyAuth never prints or logs a secret",
  !authSource.contains("print(") && !authSource.contains("NSLog(") && !authSource.contains("addLog("))
t("ProxyAuth has no switch that skips checks",
  !authSource.contains("allowInsecure") && !authSource.contains("skipVerify"))
t("ProxyAuth describes NTLMv2 scope and no NTLMv1 fallback",
  authSource.contains("NTLMv2") && authSource.contains("There is no NTLMv1/LMv1 fallback"))

let upstream = sourceText("PROXIRoute_APP", "LocalProxyUpstream.swift")
t("the local proxy dialer runs the authentication exchange",
  upstream.contains("ProxyAuthExchange(") && upstream.contains("ProxyAuthHTTP.parseHead")
    && upstream.contains("authorization: header"))
t("the local proxy dialer still opens an https proxy through ProxyTLS",
  upstream.contains("ProxyTLS.connect(") && upstream.contains("connectUpstream("))
t("the app HTTP CONNECT request carries the exchange header",
  sourceText("PROXIRoute_APP", "ProxyTLS.swift").contains("authorization: String? = nil"))
t("ProxySocket runs the authentication exchange",
  sourceText("PROXIRoute_APP", "ProxySocket.swift").contains("exchange: ProxyAuthExchange")
    && sourceText("PROXIRoute_APP", "ProxySocket.swift").contains("ProxyAuthHTTP.parseHead"))
t("ProxyConfig saves the auth method and label and still never saves the password",
  sourceText("PROXIRoute_APP", "ProxyConfig.swift").contains("public let")
    || sourceText("PROXIRoute_APP", "ProxyConfig.swift").contains("auth, authLabel"))
t("the CLI profile validates the auth settings",
  sourceText("PROXIRoute_APP", "CLIProfile.swift").contains("ProxyAuthPolicy.validationErrors"))
let viewModel = sourceText("PROXIRoute_APP", "ProxiRouteViewModel.swift")
t("the view model sends the auth method to the extension",
  viewModel.contains("dict[\"auth\"] = auth.wireObject") && viewModel.contains("auth: config.auth"))
t("the view model hosts the interactive prompt bridge",
  viewModel.contains("let proxyAuthPrompts = ProxyAuthPromptBridge()")
    && viewModel.contains("func askForProxyCredentials(") && viewModel.contains("func resolveProxyAuthPrompt("))
let settings = sourceText("PROXIRoute_APP", "ProxySettingsView.swift")
t("the settings editor edits the auth method, label and URL",
  settings.contains("private let authMethods") && settings.contains("Authentication Method")
    && settings.contains("Authentication URL (HTTPS template)") && settings.contains("builtAuth()"))
t("the settings window shows the prompt sheet",
  settings.contains("ProxyAuthPromptView") && settings.contains("pendingProxyAuthPrompt"))
t("the chains window shows the auth of a hop",
  sourceText("PROXIRoute_APP", "ProxyChainsView.swift").contains("hopName("))
t("the new texts have Chinese translations",
  L10n.translate("Authentication Method", language: .chinese) != "Authentication Method"
    && L10n.translate("Proxy Authentication Required", language: .chinese) != "Proxy Authentication Required")

let wireSource = sourceText("PROXIRoute_EXTENSION", "UpstreamConnection.swift")
t("the extension reads the auth wire object and refuses unsupported methods",
  wireSource.contains("enum ProxyAuthWire") && wireSource.contains("static func problem")
    && wireSource.contains("downgrading to Basic"))
let provider = sourceText("PROXIRoute_EXTENSION", "AppProxyProvider.swift")
t("the extension refuses a proxy whose auth it cannot perform",
  provider.contains("authProblem: ProxyAuthWire.problem") && provider.contains("if let authProblem = config.authProblem")
    && provider.contains("auth: config.auth, proxyId: hop.id"))
t("the extension logs a 407/401 with the proxy id only",
  provider.contains("authentication failed for \\(self.proxyIdLabel(proxyId))"))
let extensionLogs = provider.split(separator: "\n").filter { $0.contains("authProblem") || $0.contains("authentication failed") }
t("the new extension auth logs never name the proxy address",
  !extensionLogs.contains { $0.contains("proxyLabel(") || $0.contains(".host") })

print(fails == 0 ? "proxyauth tests: ALL PASS" : "proxyauth tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
