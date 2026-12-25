import Foundation
import CryptoKit
import GSS

// WP10b: enhanced proxy authentication.
//
// This file is the pure logic of the proxy authentication: the parsing of the
// challenges of a proxy (401/407), the messages of Basic, Digest, NTLM and
// Kerberos/SPNEGO, the safe interpolation of an authentication URL, the
// non-blocking bridge of an interactive prompt and the diagnosis of a failed
// authentication.
//
// The secrets never go to a log, to the preferences or to an exported profile:
// the profile carries only a CredentialRef (WP01) and the password in memory
// was read from the credential store. Every diagnostic string made here is
// redacted before it is given to a caller.
//
// Supported scope:
//   - Basic: RFC 7617.
//   - Digest: RFC 2617 / RFC 7616 with MD5, MD5-sess, SHA-256 and SHA-256-sess,
//     qop=auth and the legacy no-qop form.
//   - NTLM: NTLMv2 responses only (Type 1, Type 2 parse, Type 3 with LMv2 and
//     NTLMv2). There is no NTLMv1/LMv1 fallback and no signing/sealing or MIC:
//     a server that demands them is refused instead of being downgraded to.
//   - Kerberos: the SPNEGO/Kerberos token of the GSS framework of macOS. The
//     service principal is HTTP@<proxy host>. When the machine has no usable
//     Kerberos credential the failure is clean and says so.
//   - externalURL: the authentication URL is a template whose placeholders are
//     filled from the credential store at run time. It is never sent as a proxy
//     authorization header; the caller opens it and asks for the token.

// MARK: - errors and redaction

enum ProxyAuthFailure: Error, Equatable {
    case missingCredentials
    case unsupportedMethod(String)
    case missingAuthenticationURL
    case invalidAuthenticationURL(String)
    case malformedChallenge(String)
    case unsupportedChallenge(String)
    case unsupportedAlgorithm(String)
    case unsupportedQOP(String)
    case authenticationRejected(status: Int, detail: String)
    case interactiveAuthenticationRequired(String)
    case kerberosUnavailable(String)

    // A short, stable code for diagnostics.
    var code: String {
        switch self {
        case .missingCredentials: return "missing-credentials"
        case .unsupportedMethod: return "unsupported-method"
        case .missingAuthenticationURL: return "missing-authentication-url"
        case .invalidAuthenticationURL: return "invalid-authentication-url"
        case .malformedChallenge: return "malformed-challenge"
        case .unsupportedChallenge: return "unsupported-challenge"
        case .unsupportedAlgorithm: return "unsupported-algorithm"
        case .unsupportedQOP: return "unsupported-qop"
        case .authenticationRejected: return "authentication-rejected"
        case .interactiveAuthenticationRequired: return "interactive-authentication-required"
        case .kerberosUnavailable: return "kerberos-unavailable"
        }
    }

    // The message is already free of secrets: every place that builds one
    // scrubs the secret it knows first.
    var message: String {
        switch self {
        case .missingCredentials:
            return "no credentials are stored for this proxy"
        case .unsupportedMethod(let name):
            return "the proxy authentication method '\(name)' is not supported here"
        case .missingAuthenticationURL:
            return "no authentication URL is configured for this proxy"
        case .invalidAuthenticationURL(let reason):
            return "the authentication URL is invalid: \(reason)"
        case .malformedChallenge(let reason):
            return "the challenge of the proxy could not be read: \(reason)"
        case .unsupportedChallenge(let reason):
            return "the challenge of the proxy is not supported: \(reason)"
        case .unsupportedAlgorithm(let name):
            return "the digest algorithm '\(name)' is not supported"
        case .unsupportedQOP(let name):
            return "the digest qop '\(name)' is not supported"
        case .authenticationRejected(let status, let detail):
            return "the proxy rejected the credentials (HTTP \(status)): \(detail)"
        case .interactiveAuthenticationRequired(let url):
            return "the proxy needs an interactive authentication; open \(url)"
        case .kerberosUnavailable(let reason):
            return "Kerberos authentication is not available: \(reason)"
        }
    }
}

enum ProxyAuthRedaction {
    // Replaces every non-empty secret in the text with "***".
    static func scrub(_ text: String, secrets: [String]) -> String {
        var out = text
        for secret in secrets where !secret.isEmpty {
            out = out.replacingOccurrences(of: secret, with: "***")
        }
        return out
    }

    // The scheme, host and path of a URL with the user information, the query
    // and the fragment hidden. A URL that cannot be parsed becomes a fixed
    // text instead of being printed as it is.
    static func redactURL(_ raw: String) -> String {
        guard var components = URLComponents(string: raw),
              let scheme = components.scheme, !scheme.isEmpty,
              let host = components.host, !host.isEmpty else { return "<redacted URL>" }
        if components.user != nil { components.user = "***" }
        if components.password != nil { components.password = "***" }
        if let items = components.queryItems {
            components.queryItems = items.map { URLQueryItem(name: $0.name, value: "***") }
        }
        if components.fragment != nil { components.fragment = "***" }
        return components.string ?? "<redacted URL>"
    }
}

// MARK: - HTTP response head and challenge parser

struct ProxyAuthHTTPHead: Equatable {
    let status: Int
    let statusLine: String
    let proxyAuthenticate: [String]
    let wwwAuthenticate: [String]

    // The challenge headers of the status: 407 uses Proxy-Authenticate, 401
    // uses WWW-Authenticate. The other one is read as a fallback.
    var challengeHeaders: [String] {
        if status == 407 {
            return proxyAuthenticate.isEmpty ? wwwAuthenticate : proxyAuthenticate
        }
        return wwwAuthenticate.isEmpty ? proxyAuthenticate : wwwAuthenticate
    }
}

enum ProxyAuthHTTP {
    // Reads the status line and the authentication headers of a response head.
    // Nil means the bytes are not an HTTP response.
    static func parseHead(_ data: Data) -> ProxyAuthHTTPHead? {
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n").flatMap { $0.components(separatedBy: "\n") }
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/"), let status = Int(parts[1]) else { return nil }
        var proxyHeaders: [String] = []
        var wwwHeaders: [String] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.isEmpty { continue }
            if name == "proxy-authenticate" { proxyHeaders.append(value) }
            if name == "www-authenticate" { wwwHeaders.append(value) }
        }
        return ProxyAuthHTTPHead(status: status, statusLine: first,
                                 proxyAuthenticate: proxyHeaders, wwwAuthenticate: wwwHeaders)
    }
}

struct ProxyAuthChallenge: Equatable {
    // The scheme in lowercase ("basic", "digest", "ntlm", "negotiate", ...).
    let scheme: String
    // The parameters with their names in lowercase.
    let parameters: [String: String]
    // The token68 of the challenge (the NTLM or Negotiate token), if any.
    let token: String?
}

enum ProxyAuthChallengeParser {
    // All the challenges of the given header values. One header value may hold
    // several challenges separated by commas, and the quoted values keep their
    // commas.
    static func parse(headers: [String]) -> [ProxyAuthChallenge] {
        var out: [ProxyAuthChallenge] = []
        for header in headers {
            out.append(contentsOf: parse(header: header))
        }
        return out
    }

    static func parse(header: String) -> [ProxyAuthChallenge] {
        var out: [ProxyAuthChallenge] = []
        let chars = Array(header)
        var i = 0

        func isTokenChar(_ c: Character) -> Bool {
            if c.isLetter || c.isNumber { return true }
            return "!#$%&'*+-.^_`|~".contains(c)
        }
        func skipSpaces() {
            while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
        }
        func readToken() -> String {
            var s = ""
            while i < chars.count && isTokenChar(chars[i]) {
                s.append(chars[i])
                i += 1
            }
            return s
        }
        func readQuoted() -> String {
            i += 1
            var s = ""
            var escaped = false
            while i < chars.count {
                let c = chars[i]
                i += 1
                if escaped {
                    s.append(c)
                    escaped = false
                    continue
                }
                if c == "\\" {
                    escaped = true
                    continue
                }
                if c == "\"" { break }
                s.append(c)
            }
            return s
        }
        func readValue() -> String {
            skipSpaces()
            if i < chars.count && chars[i] == "\"" { return readQuoted() }
            var s = ""
            while i < chars.count && chars[i] != "," && chars[i] != " " && chars[i] != "\t" {
                s.append(chars[i])
                i += 1
            }
            return s
        }
        func readToken68() -> String {
            var s = ""
            while i < chars.count && chars[i] != "," && chars[i] != " " && chars[i] != "\t" {
                s.append(chars[i])
                i += 1
            }
            return s
        }
        // A parameter is a token followed by '=' and a quoted or token value.
        // A token68 that ends with padding '=' does not look like one.
        func nextIsParameter() -> Bool {
            var j = i
            while j < chars.count && (chars[j] == " " || chars[j] == "\t") { j += 1 }
            var hasToken = false
            while j < chars.count && isTokenChar(chars[j]) {
                hasToken = true
                j += 1
            }
            guard hasToken else { return false }
            while j < chars.count && (chars[j] == " " || chars[j] == "\t") { j += 1 }
            guard j < chars.count && chars[j] == "=" else { return false }
            j += 1
            guard j < chars.count else { return false }
            return chars[j] == "\"" || isTokenChar(chars[j])
        }

        while i < chars.count {
            skipSpaces()
            if i < chars.count && chars[i] == "," {
                i += 1
                continue
            }
            guard i < chars.count else { break }
            let scheme = readToken()
            if scheme.isEmpty {
                i += 1
                continue
            }
            var parameters: [String: String] = [:]
            var token: String? = nil
            skipSpaces()
            if i < chars.count && chars[i] != "," && !nextIsParameter() {
                let candidate = readToken68()
                if !candidate.isEmpty { token = candidate }
            }
            while i < chars.count {
                skipSpaces()
                if i < chars.count && chars[i] == "," {
                    i += 1
                    skipSpaces()
                    if i >= chars.count { break }
                    if !nextIsParameter() { break }
                    continue
                }
                if i >= chars.count { break }
                let key = readToken()
                if key.isEmpty {
                    i += 1
                    continue
                }
                skipSpaces()
                if i < chars.count && chars[i] == "=" {
                    i += 1
                    parameters[key.lowercased()] = readValue()
                } else if token == nil {
                    token = key + readToken68()
                }
                skipSpaces()
                if i < chars.count && chars[i] != "," && chars[i] != " " && chars[i] != "\t" { break }
            }
            out.append(ProxyAuthChallenge(scheme: scheme.lowercased(), parameters: parameters, token: token))
        }
        return out
    }
}

// MARK: - Basic

enum ProxyBasicAuth {
    static func headerValue(username: String, password: String) -> String {
        let raw = Data("\(username):\(password)".utf8).base64EncodedString()
        return "Basic \(raw)"
    }
}

// MARK: - Digest

enum ProxyDigestAlgorithm: String, CaseIterable {
    case md5 = "MD5"
    case md5Sess = "MD5-sess"
    case sha256 = "SHA-256"
    case sha256Sess = "SHA-256-sess"

    var isSession: Bool { self == .md5Sess || self == .sha256Sess }
    var usesSHA256: Bool { self == .sha256 || self == .sha256Sess }
    var canonicalName: String { rawValue }

    static func named(_ raw: String) throws -> ProxyDigestAlgorithm {
        let lowered = raw.trimmingCharacters(in: .whitespaces).lowercased()
        for candidate in ProxyDigestAlgorithm.allCases where candidate.rawValue.lowercased() == lowered {
            return candidate
        }
        throw ProxyAuthFailure.unsupportedAlgorithm(raw)
    }
}

struct ProxyDigestChallenge: Equatable {
    let realm: String
    let nonce: String
    let opaque: String?
    let qop: [String]
    let algorithm: ProxyDigestAlgorithm
    let stale: Bool
    let charset: String?

    static func parse(_ challenge: ProxyAuthChallenge) throws -> ProxyDigestChallenge {
        guard challenge.scheme == "digest" else {
            throw ProxyAuthFailure.unsupportedChallenge("not a Digest challenge")
        }
        let p = challenge.parameters
        guard let realm = p["realm"], let nonce = p["nonce"], !nonce.isEmpty else {
            throw ProxyAuthFailure.malformedChallenge("the Digest challenge needs realm and nonce")
        }
        let algorithm: ProxyDigestAlgorithm
        if let raw = p["algorithm"], !raw.isEmpty {
            algorithm = try ProxyDigestAlgorithm.named(raw)
        } else {
            algorithm = .md5
        }
        var qops: [String] = []
        if let raw = p["qop"] {
            qops = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { !$0.isEmpty }
            if !qops.isEmpty && !qops.contains("auth") {
                throw ProxyAuthFailure.unsupportedQOP(raw)
            }
        }
        let stale = (p["stale"] ?? "").lowercased() == "true"
        let opaque = p["opaque"].flatMap { $0.isEmpty ? nil : $0 }
        let charset = p["charset"].flatMap { $0.isEmpty ? nil : $0 }
        return ProxyDigestChallenge(realm: realm, nonce: nonce, opaque: opaque, qop: qops,
                                    algorithm: algorithm, stale: stale, charset: charset)
    }
}

struct ProxyDigestSession {
    let challenge: ProxyDigestChallenge
    private(set) var nonceCount: UInt32 = 0

    init(challenge: ProxyDigestChallenge) {
        self.challenge = challenge
    }

    // The Proxy-Authorization value of the next request. The nonce count
    // starts at one and grows by one on every call.
    mutating func authorization(method: String, uri: String, username: String, password: String,
                                cnonce: String) throws -> String {
        nonceCount &+= 1
        let nc = String(format: "%08x", nonceCount)
        let algorithm = challenge.algorithm
        let first = hash(algorithm, "\(username):\(challenge.realm):\(password)")
        let ha1: String
        if algorithm.isSession {
            ha1 = hash(algorithm, "\(first):\(challenge.nonce):\(cnonce)")
        } else {
            ha1 = first
        }
        let ha2 = hash(algorithm, "\(method):\(uri)")
        let response: String
        let usesQop = !challenge.qop.isEmpty
        if usesQop {
            response = hash(algorithm, "\(ha1):\(challenge.nonce):\(nc):\(cnonce):auth:\(ha2)")
        } else {
            response = hash(algorithm, "\(ha1):\(challenge.nonce):\(ha2)")
        }
        var parts = [
            "username=\"\(quoted(username))\"",
            "realm=\"\(quoted(challenge.realm))\"",
            "nonce=\"\(quoted(challenge.nonce))\"",
            "uri=\"\(quoted(uri))\"",
            "response=\"\(response)\"",
            "algorithm=\(algorithm.canonicalName)"
        ]
        if usesQop {
            parts.append("qop=auth")
            parts.append("nc=\(nc)")
            parts.append("cnonce=\"\(quoted(cnonce))\"")
        }
        if let opaque = challenge.opaque {
            parts.append("opaque=\"\(quoted(opaque))\"")
        }
        return "Digest " + parts.joined(separator: ", ")
    }

    private func hash(_ algorithm: ProxyDigestAlgorithm, _ text: String) -> String {
        let data = Data(text.utf8)
        if algorithm.usesSHA256 {
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        return Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func quoted(_ value: String) -> String {
        var out = ""
        for c in value {
            if c == "\\" || c == "\"" { out.append("\\") }
            out.append(c)
        }
        return out
    }
}

// MARK: - NTLM

// MD4 (RFC 1320), needed by the NT hash of NTLM. CryptoKit has no MD4, so the
// small pure Swift implementation is here.
enum ProxyMD4 {
    static func hash(_ data: Data) -> Data {
        var message = [UInt8](data)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 0, to: 64, by: 8) {
            message.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }
        var a0: UInt32 = 0x67452301
        var b0: UInt32 = 0xefcdab89
        var c0: UInt32 = 0x98badcfe
        var d0: UInt32 = 0x10325476
        let secondOrder = [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15]
        let thirdOrder = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15]
        let shifts2: [UInt32] = [3, 5, 9, 13]
        let shifts3: [UInt32] = [3, 9, 11, 15]
        var offset = 0
        while offset < message.count {
            var x = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 {
                let j = offset + i * 4
                x[i] = UInt32(message[j])
                    | (UInt32(message[j + 1]) << 8)
                    | (UInt32(message[j + 2]) << 16)
                    | (UInt32(message[j + 3]) << 24)
            }
            var a = a0, b = b0, c = c0, d = d0
            for i in 0..<16 {
                let f = (b & c) | (~b & d)
                let s = ProxyMD4.shifts1[i]
                let temp = ProxyMD4.rol(a &+ f &+ x[i], s)
                a = d; d = c; c = b; b = temp
            }
            for i in 0..<16 {
                let f = (b & c) | (b & d) | (c & d)
                let temp = ProxyMD4.rol(a &+ f &+ x[secondOrder[i]] &+ 0x5a827999, shifts2[i % 4])
                a = d; d = c; c = b; b = temp
            }
            for i in 0..<16 {
                let f = b ^ c ^ d
                let temp = ProxyMD4.rol(a &+ f &+ x[thirdOrder[i]] &+ 0x6ed9eba1, shifts3[i % 4])
                a = d; d = c; c = b; b = temp
            }
            a0 = a0 &+ a
            b0 = b0 &+ b
            c0 = c0 &+ c
            d0 = d0 &+ d
            offset += 64
        }
        var out = Data()
        for word in [a0, b0, c0, d0] {
            out.append(UInt8(word & 0xff))
            out.append(UInt8((word >> 8) & 0xff))
            out.append(UInt8((word >> 16) & 0xff))
            out.append(UInt8((word >> 24) & 0xff))
        }
        return out
    }

    private static let shifts1: [UInt32] = [3, 7, 11, 19, 3, 7, 11, 19, 3, 7, 11, 19, 3, 7, 11, 19]

    private static func rol(_ value: UInt32, _ amount: UInt32) -> UInt32 {
        return (value << amount) | (value >> (32 - amount))
    }
}

enum NTLMFlags {
    static let negotiateUnicode: UInt32 = 0x00000001
    static let negotiateOEM: UInt32 = 0x00000002
    static let requestTarget: UInt32 = 0x00000004
    static let negotiateNTLM: UInt32 = 0x00000200
    static let negotiateAlwaysSign: UInt32 = 0x00008000
    static let negotiateExtendedSessionSecurity: UInt32 = 0x00080000
    static let negotiateTargetInfo: UInt32 = 0x00800000
    static let negotiateVersion: UInt32 = 0x02000000
    static let negotiate128: UInt32 = 0x20000000
    static let negotiateKeyExchange: UInt32 = 0x40000000
    static let negotiate56: UInt32 = 0x80000000
    static let negotiateSign: UInt32 = 0x00000010
    static let negotiateSeal: UInt32 = 0x00000020

    static let client: UInt32 = negotiateUnicode | negotiateOEM | requestTarget | negotiateNTLM
        | negotiateAlwaysSign | negotiateExtendedSessionSecurity | negotiateTargetInfo
        | negotiate128 | negotiate56
}

struct NTLMChallenge: Equatable {
    let flags: UInt32
    let serverChallenge: Data
    let targetName: String
    let targetInfo: Data

    // Reads a Type 2 message (the challenge of the server).
    static func parse(_ token: Data) throws -> NTLMChallenge {
        let bytes = [UInt8](token)
        guard bytes.count >= 48 else {
            throw ProxyAuthFailure.malformedChallenge("the NTLM challenge is shorter than 48 bytes")
        }
        guard Array(bytes[0..<8]) == Array("NTLMSSP\0".utf8) else {
            throw ProxyAuthFailure.malformedChallenge("the NTLM signature is missing")
        }
        guard NTLMMessage.uint32(bytes, 8) == 2 else {
            throw ProxyAuthFailure.malformedChallenge("the NTLM message is not a challenge (type 2)")
        }
        let flags = NTLMMessage.uint32(bytes, 20)
        let serverChallenge = Data(bytes[24..<32])
        let nameLength = Int(NTLMMessage.uint16(bytes, 12))
        let nameOffset = Int(NTLMMessage.uint32(bytes, 16))
        let infoLength = Int(NTLMMessage.uint16(bytes, 40))
        let infoOffset = Int(NTLMMessage.uint32(bytes, 44))
        var targetName = ""
        if nameLength > 0 {
            guard nameOffset + nameLength <= bytes.count else {
                throw ProxyAuthFailure.malformedChallenge("the NTLM target name is outside the message")
            }
            let chunk = Data(bytes[nameOffset..<(nameOffset + nameLength)])
            if (flags & NTLMFlags.negotiateUnicode) != 0 {
                targetName = String(data: chunk, encoding: .utf16LittleEndian) ?? ""
            } else {
                targetName = String(decoding: chunk, as: UTF8.self)
            }
        }
        var targetInfo = Data()
        if infoLength > 0 {
            guard infoOffset + infoLength <= bytes.count else {
                throw ProxyAuthFailure.malformedChallenge("the NTLM target info is outside the message")
            }
            targetInfo = Data(bytes[infoOffset..<(infoOffset + infoLength)])
        }
        return NTLMChallenge(flags: flags, serverChallenge: serverChallenge,
                             targetName: targetName, targetInfo: targetInfo)
    }
}

enum NTLMMessage {
    static let signature = Data("NTLMSSP\0".utf8)

    // A Type 1 message (the negotiate of the client).
    static func negotiate(flags: UInt32 = NTLMFlags.client) -> Data {
        var out = Data()
        out.append(signature)
        appendUInt32(&out, 1)
        appendUInt32(&out, flags)
        appendField(&out, length: 0, offset: 0)
        appendField(&out, length: 0, offset: 0)
        return out
    }

    static func ntHash(_ password: String) -> Data {
        return ProxyMD4.hash(utf16le(password))
    }

    static func ntlmV2Hash(username: String, domain: String, password: String) -> Data {
        let key = SymmetricKey(data: ntHash(password))
        let identity = utf16le(username.uppercased() + domain)
        return Data(HMAC<Insecure.MD5>.authenticationCode(for: identity, using: key))
    }

    // The LMv2 and NTLMv2 responses and the session base key of one challenge.
    static func ntlmV2Responses(username: String, domain: String, password: String,
                                targetInfo: Data, serverChallenge: Data, clientChallenge: Data,
                                timestamp: UInt64) -> (lm: Data, nt: Data, sessionBaseKey: Data) {
        let v2Hash = ntlmV2Hash(username: username, domain: domain, password: password)
        let key = SymmetricKey(data: v2Hash)
        let lm = Data(HMAC<Insecure.MD5>.authenticationCode(for: serverChallenge + clientChallenge, using: key))
            + clientChallenge
        var serverName = targetInfo
        if serverName.count < 4 || !serverName.suffix(4).elementsEqual([0, 0, 0, 0]) {
            serverName.append(contentsOf: [0, 0, 0, 0])
        }
        var blob = Data([0x01, 0x01, 0, 0, 0, 0, 0, 0])
        var time = timestamp
        for _ in 0..<8 {
            blob.append(UInt8(time & 0xff))
            time >>= 8
        }
        blob.append(clientChallenge)
        blob.append(contentsOf: [0, 0, 0, 0])
        blob.append(serverName)
        blob.append(contentsOf: [0, 0, 0, 0])
        let proof = Data(HMAC<Insecure.MD5>.authenticationCode(for: serverChallenge + blob, using: key))
        let nt = proof + blob
        let sessionKey = Data(HMAC<Insecure.MD5>.authenticationCode(for: proof, using: key))
        return (lm, nt, sessionKey)
    }

    // A Type 3 message (the authenticate of the client) with NTLMv2 responses.
    static func authenticate(username: String, domain: String, password: String,
                             challenge: NTLMChallenge, clientChallenge: Data,
                             timestamp: UInt64) throws -> Data {
        guard challenge.serverChallenge.count == 8 else {
            throw ProxyAuthFailure.malformedChallenge("the NTLM server challenge is not 8 bytes")
        }
        guard clientChallenge.count == 8 else {
            throw ProxyAuthFailure.malformedChallenge("the NTLM client challenge is not 8 bytes")
        }
        guard (challenge.flags & NTLMFlags.negotiateUnicode) != 0 else {
            throw ProxyAuthFailure.unsupportedChallenge("the NTLM server did not negotiate Unicode; NTLMv2 needs it")
        }
        let responses = ntlmV2Responses(username: username, domain: domain, password: password,
                                        targetInfo: challenge.targetInfo,
                                        serverChallenge: challenge.serverChallenge,
                                        clientChallenge: clientChallenge, timestamp: timestamp)
        let domainData = utf16le(domain)
        let userData = utf16le(username)
        let workstation = Data()
        let sessionKey = Data()
        let flags = challenge.flags & ~(NTLMFlags.negotiateVersion | NTLMFlags.negotiateKeyExchange
            | NTLMFlags.negotiateSign | NTLMFlags.negotiateSeal)
        let base = 64
        let domainOffset = base
        let userOffset = domainOffset + domainData.count
        let workstationOffset = userOffset + userData.count
        let lmOffset = workstationOffset + workstation.count
        let ntOffset = lmOffset + responses.lm.count
        let keyOffset = ntOffset + responses.nt.count
        var out = Data()
        out.append(signature)
        appendUInt32(&out, 3)
        appendField(&out, length: responses.lm.count, offset: lmOffset)
        appendField(&out, length: responses.nt.count, offset: ntOffset)
        appendField(&out, length: domainData.count, offset: domainOffset)
        appendField(&out, length: userData.count, offset: userOffset)
        appendField(&out, length: workstation.count, offset: workstationOffset)
        appendField(&out, length: sessionKey.count, offset: keyOffset)
        appendUInt32(&out, flags)
        out.append(domainData)
        out.append(userData)
        out.append(workstation)
        out.append(responses.lm)
        out.append(responses.nt)
        out.append(sessionKey)
        return out
    }

    static func uint16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    static func uint32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func utf16le(_ text: String) -> Data {
        var out = Data()
        for unit in text.utf16 {
            out.append(UInt8(unit & 0xff))
            out.append(UInt8((unit >> 8) & 0xff))
        }
        return out
    }

    private static func appendUInt16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 24) & 0xff))
    }

    private static func appendField(_ data: inout Data, length: Int, offset: Int) {
        appendUInt16(&data, UInt16(clamping: length))
        appendUInt16(&data, UInt16(clamping: length))
        appendUInt32(&data, UInt32(clamping: offset))
    }
}

// MARK: - Kerberos / SPNEGO through GSS

enum ProxyKerberosStatus {
    // The text of a GSS status, for the clean error of a missing credential.
    static func describe(major: OM_uint32, minor: OM_uint32) -> String {
        let gssText = text(status: major, type: 1)
        let mechText = text(status: minor, type: 2)
        var parts: [String] = []
        if let gssText, !gssText.isEmpty { parts.append(gssText) }
        if let mechText, !mechText.isEmpty { parts.append(mechText) }
        if parts.isEmpty { parts.append("GSS major \(major), minor \(minor)") }
        return parts.joined(separator: "; ")
    }

    private static func text(status: OM_uint32, type: Int32) -> String? {
        var minorStatus: OM_uint32 = 0
        var context: OM_uint32 = 0
        var buffer = gss_buffer_desc(length: 0, value: nil)
        let major = gss_display_status(&minorStatus, status, type, nil, &context, &buffer)
        guard major == GSS_S_COMPLETE else { return nil }
        defer {
            if buffer.value != nil {
                var ignored: OM_uint32 = 0
                _ = gss_release_buffer(&ignored, &buffer)
            }
        }
        guard let value = buffer.value, buffer.length > 0 else { return nil }
        let raw = Data(bytes: value, count: buffer.length)
        return String(decoding: raw, as: UTF8.self)
    }
}

enum ProxyKerberos {
    struct Capability: Equatable {
        let available: Bool
        let detail: String
    }

    // Whether the macOS GSS framework offers a mechanism at all. No credential
    // and no network are involved in this check.
    static func capability() -> Capability {
        var minorStatus: OM_uint32 = 0
        var mechs: gss_OID_set? = nil
        let major = gss_indicate_mechs(&minorStatus, &mechs)
        var count = 0
        if let set = mechs {
            count = Int(set.pointee.count)
            var releasable = mechs
            var ignored: OM_uint32 = 0
            _ = gss_release_oid_set(&ignored, &releasable)
        }
        guard major == GSS_S_COMPLETE, count > 0 else {
            return Capability(available: false,
                              detail: "the macOS GSS framework reported no security mechanism (major \(major), minor \(minorStatus))")
        }
        return Capability(available: true, detail: "the macOS GSS framework offers \(count) security mechanism(s)")
    }
}

// One SPNEGO/Kerberos exchange with a proxy. The service principal is
// HTTP@<proxy host>, the usual name of an HTTP proxy service.
final class ProxyKerberosSession {
    private var context: gss_ctx_id_t?
    private var target: gss_name_t?
    private(set) var complete = false

    init(host: String) throws {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ProxyAuthFailure.kerberosUnavailable("the proxy host is empty; no Kerberos service principal can be built")
        }
        var minorStatus: OM_uint32 = 0
        var rawName = Array("HTTP@\(trimmed)".utf8)
        var name: gss_name_t? = nil
        let major = rawName.withUnsafeMutableBytes { raw -> OM_uint32 in
            var desc = gss_buffer_desc(length: raw.count, value: raw.baseAddress)
            return gss_import_name(&minorStatus, &desc, &__gss_c_nt_hostbased_service_oid_desc, &name)
        }
        guard major == GSS_S_COMPLETE, let imported = name else {
            throw ProxyAuthFailure.kerberosUnavailable(
                "the Kerberos service principal could not be imported (\(ProxyKerberosStatus.describe(major: major, minor: minorStatus)))")
        }
        target = imported
    }

    deinit {
        var minorStatus: OM_uint32 = 0
        if context != nil {
            var existing: gss_ctx_id_t? = context
            _ = gss_delete_sec_context(&minorStatus, &existing, nil)
            context = nil
        }
        if target != nil {
            var name: gss_name_t? = target
            _ = gss_release_name(&minorStatus, &name)
            target = nil
        }
    }

    // One step of the GSS context. The token of the server goes in (when
    // there is one) and the token of the client comes out (when there is one).
    func step(inputToken: Data?) throws -> Data? {
        guard let target else {
            throw ProxyAuthFailure.kerberosUnavailable("the Kerberos session has no service principal")
        }
        var minorStatus: OM_uint32 = 0
        var output = gss_buffer_desc(length: 0, value: nil)
        var returnFlags: OM_uint32 = 0
        var timeRec: OM_uint32 = 0
        var actualMech: gss_OID? = nil
        var input = inputToken ?? Data()
        let major: OM_uint32 = input.withUnsafeMutableBytes { raw -> OM_uint32 in
            var desc = gss_buffer_desc(length: raw.count, value: raw.count > 0 ? raw.baseAddress : nil)
            return gss_init_sec_context(&minorStatus, nil, &context, target, nil, 0, 0, nil,
                                        &desc, &actualMech, &output, &returnFlags, &timeRec)
        }
        var token: Data? = nil
        if output.length > 0, let value = output.value {
            token = Data(bytes: value, count: output.length)
        }
        if output.value != nil {
            var ignored: OM_uint32 = 0
            _ = gss_release_buffer(&ignored, &output)
        }
        if major == GSS_S_COMPLETE {
            complete = true
            return token
        }
        // GSS_S_CONTINUE_NEEDED is 1 in the GSS header; the macro is not
        // imported into Swift.
        if major == 1 {
            return token
        }
        throw ProxyAuthFailure.kerberosUnavailable(
            "Kerberos/SPNEGO authentication is not available (\(ProxyKerberosStatus.describe(major: major, minor: minorStatus)))")
    }
}

// MARK: - Authentication URL / token template

enum ProxyAuthTokenTemplate {
    // The only placeholders a template may use. The values are filled from the
    // credential store at run time and are never saved in the profile.
    static let placeholders: [String] = ["username", "password", "token"]

    // Nil when the template is usable; the reason in words otherwise.
    static func validationError(_ template: String) -> String? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "it is empty" }
        if trimmed.count > 4096 { return "it is longer than 4096 characters" }
        if trimmed != template { return "it has white space at its ends" }
        for scalar in template.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7f {
                return "it contains a control character"
            }
            if scalar == " " { return "it contains a space" }
        }
        guard let components = URLComponents(string: template) else {
            return "it is not a valid URL"
        }
        guard components.scheme?.lowercased() == "https" else {
            return "it must use HTTPS"
        }
        guard let host = components.host, !host.isEmpty else {
            return "it has no host"
        }
        if components.user != nil || components.password != nil {
            return "it must not carry a user name or a password of its own"
        }
        // Every brace must be a known placeholder.
        var index = template.startIndex
        while index < template.endIndex {
            let c = template[index]
            if c == "}" { return "it has an unmatched closing brace" }
            if c == "{" {
                guard let close = template[index...].firstIndex(of: "}") else {
                    return "it has an unclosed placeholder"
                }
                let name = String(template[template.index(after: index)..<close])
                if !placeholders.contains(name) {
                    return "it uses the unknown placeholder '{\(name)}'"
                }
                index = template.index(after: close)
                continue
            }
            index = template.index(after: index)
        }
        return nil
    }

    // Fills the placeholders with percent-encoded values. A placeholder whose
    // value is missing is an error; nothing is left half filled.
    static func render(_ template: String, username: String, secret: String?) throws -> String {
        if let problem = validationError(template) {
            throw ProxyAuthFailure.invalidAuthenticationURL(problem)
        }
        var out = template
        let usesSecret = template.contains("{password}") || template.contains("{token}")
        let usesUsername = template.contains("{username}")
        if usesUsername && username.isEmpty {
            throw ProxyAuthFailure.missingCredentials
        }
        if usesSecret {
            guard let secret, !secret.isEmpty else { throw ProxyAuthFailure.missingCredentials }
        }
        if usesUsername {
            out = out.replacingOccurrences(of: "{username}", with: percentEncode(username))
        }
        if usesSecret, let secret {
            let encoded = percentEncode(secret)
            out = out.replacingOccurrences(of: "{password}", with: encoded)
            out = out.replacingOccurrences(of: "{token}", with: encoded)
        }
        return out
    }

    // RFC 3986 unreserved characters stay as they are; everything else is
    // percent-encoded with upper case hex.
    static func percentEncode(_ value: String) -> String {
        var out = ""
        for byte in value.utf8 {
            let c = Character(UnicodeScalar(byte))
            if (c >= "A" && c <= "Z") || (c >= "a" && c <= "z") || (c >= "0" && c <= "9")
                || c == "-" || c == "." || c == "_" || c == "~" {
                out.append(c)
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }
}

// MARK: - validation of the configuration

extension ProfileSchema.ProxyAuth {
    // The shape the app sends to the extension, with the frozen key names.
    var wireObject: [String: Any] {
        var out: [String: Any] = ["method": method.rawValue]
        if let url = authenticationURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            out["authenticationURL"] = url
        }
        return out
    }
}

enum ProxyAuthPolicy {
    // Whether the method needs a user name and a secret from the credential
    // store. Kerberos uses the ticket of the system and none uses nothing.
    static func requiresStoredCredentials(_ method: ProfileSchema.ProxyAuth.Method) -> Bool {
        switch method {
        case .basic, .digest, .ntlm, .externalURL: return true
        case .none, .kerberos: return false
        }
    }

    // The label of the authentication of a proxy, trimmed; nil when it is
    // empty. The label is only a display text and is never a secret.
    static func normalizedLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func labelProblem(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if trimmed.count > 64 { return "the authentication label is longer than 64 characters" }
        for scalar in trimmed.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7f {
                return "the authentication label contains a control character"
            }
        }
        return nil
    }

    // What is wrong with the authentication of a proxy of this type. An empty
    // list means it is usable. A method that the type cannot carry is refused
    // here instead of being downgraded at run time.
    static func validationErrors(auth: ProfileSchema.ProxyAuth?, authLabel: String?,
                                 proxyType: String) -> [String] {
        var out: [String] = []
        if let problem = labelProblem(authLabel) { out.append(problem) }
        guard let auth else { return out }
        let type = proxyType.lowercased()
        if type == "socks5" || type == "socks4" {
            switch auth.method {
            case .none, .basic: break
            default:
                out.append("the \(type) proxy only supports none or basic proxy authentication, not \(auth.method.rawValue)")
            }
        }
        let rawURL = auth.authenticationURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if auth.method == .externalURL {
            if rawURL.isEmpty {
                out.append("the externalURL authentication needs an authenticationURL")
            } else if let problem = ProxyAuthTokenTemplate.validationError(rawURL) {
                out.append("the authenticationURL is invalid: \(problem)")
            }
        } else if !rawURL.isEmpty, let problem = ProxyAuthTokenTemplate.validationError(rawURL) {
            out.append("the authenticationURL is invalid: \(problem)")
        }
        return out
    }
}

// MARK: - diagnosis

struct ProxyAuthDiagnosis: Equatable {
    let status: Int
    let headerName: String
    let offeredSchemes: [String]
    let expectedScheme: String
    let reason: String
    let retryable: Bool
    let code: String

    // One line for the log and the window. The reason was redacted when it was
    // made, so no secret can be in it.
    var redactedDescription: String {
        return "\(headerName) \(status): \(reason)"
    }
}

// MARK: - randomness

enum ProxyAuthRandom {
    static func bytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        var out = Data(count: count)
        for i in 0..<count {
            out[i] = UInt8.random(in: 0...255, using: &generator)
        }
        return out
    }

    static func cnonce() -> String {
        return bytes(16).map { String(format: "%02x", $0) }.joined()
    }

    // The time of NTLM: 100 nanosecond intervals since 1601-01-01 UTC.
    static func windowsTimestamp(_ date: Date = Date()) -> UInt64 {
        let seconds = date.timeIntervalSince1970 + 11_644_473_600
        if seconds <= 0 { return 0 }
        return UInt64(seconds * 10_000_000)
    }
}

// MARK: - one exchange with a proxy

// The state of the authentication of one connection to one proxy. A caller
// asks for the initial header, sends its request, and on 401/407 gives the
// challenge headers back and asks for the next header.
final class ProxyAuthExchange {
    let method: ProfileSchema.ProxyAuth.Method
    let proxyId: String
    let host: String
    let requestURI: String

    private let username: String?
    private let password: String?
    private let authenticationURL: String?
    private let legacy: Bool
    private let cnonceProvider: (() -> String)?
    private let clientChallengeProvider: (() -> Data)?
    private let timestampProvider: (() -> UInt64)?

    private var digest: ProxyDigestSession?
    private var kerberos: ProxyKerberosSession?
    private var ntlmType1Sent = false
    private var ntlmType3Sent = false
    private var attempts = 0
    private let maxAttempts = 4

    // auth == nil is the old profile: Basic is sent when a user name and a
    // password are both stored, and nothing is sent when they are not.
    init(auth: ProfileSchema.ProxyAuth?, proxyId: String, host: String, requestURI: String = "/",
         username: String?, password: String?,
         cnonceProvider: (() -> String)? = nil,
         clientChallengeProvider: (() -> Data)? = nil,
         timestampProvider: (() -> UInt64)? = nil) {
        self.method = auth?.method ?? .basic
        self.legacy = auth == nil
        self.authenticationURL = auth?.authenticationURL
        self.proxyId = proxyId
        self.host = host
        self.requestURI = requestURI
        self.username = username
        self.password = password
        self.cnonceProvider = cnonceProvider
        self.clientChallengeProvider = clientChallengeProvider
        self.timestampProvider = timestampProvider
    }

    var secrets: [String] {
        if let password, !password.isEmpty { return [password] }
        return []
    }

    var expectedScheme: String {
        switch method {
        case .none: return "None"
        case .basic: return "Basic"
        case .digest: return "Digest"
        case .ntlm: return "NTLM"
        case .kerberos: return "Negotiate"
        case .externalURL: return "Authentication URL"
        }
    }

    func redact(_ text: String) -> String {
        return ProxyAuthRedaction.scrub(text, secrets: secrets)
    }

    private var hasCredentials: Bool {
        return !(username ?? "").isEmpty && !(password ?? "").isEmpty
    }

    // The first Proxy-Authorization value, or nil when the first request goes
    // out without one (Digest waits for the challenge, legacy Basic without
    // credentials sends nothing).
    func initialHeader() throws -> String? {
        switch method {
        case .none:
            return nil
        case .basic:
            if legacy {
                guard let user = username, let pass = password else { return nil }
                return ProxyBasicAuth.headerValue(username: user, password: pass)
            }
            guard let user = username, let pass = password, !user.isEmpty, !pass.isEmpty else {
                throw ProxyAuthFailure.missingCredentials
            }
            return ProxyBasicAuth.headerValue(username: user, password: pass)
        case .digest:
            return nil
        case .ntlm:
            guard hasCredentials else { throw ProxyAuthFailure.missingCredentials }
            ntlmType1Sent = true
            return "NTLM " + NTLMMessage.negotiate().base64EncodedString()
        case .kerberos:
            let session = try ProxyKerberosSession(host: host)
            kerberos = session
            let token = try session.step(inputToken: nil)
            guard let token, !token.isEmpty else {
                if session.complete { return nil }
                throw ProxyAuthFailure.kerberosUnavailable("the Kerberos exchange produced no token")
            }
            return "Negotiate " + token.base64EncodedString()
        case .externalURL:
            let url = try externalAuthenticationURL()
            throw ProxyAuthFailure.interactiveAuthenticationRequired(ProxyAuthRedaction.redactURL(url))
        }
    }

    // The URL of the authentication template with the placeholders filled.
    func externalAuthenticationURL() throws -> String {
        guard method == .externalURL else {
            throw ProxyAuthFailure.unsupportedMethod(method.rawValue)
        }
        guard let template = authenticationURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !template.isEmpty else {
            throw ProxyAuthFailure.missingAuthenticationURL
        }
        return try ProxyAuthTokenTemplate.render(template, username: username ?? "", secret: password)
    }

    // The next Proxy-Authorization value after a challenge. Throws when the
    // challenge does not fit the configured method: the method is never
    // changed to a weaker one on the way.
    func nextHeader(authenticateHeaders: [String], status: Int = 407) throws -> String {
        attempts += 1
        if attempts > maxAttempts {
            throw ProxyAuthFailure.authenticationRejected(
                status: status, detail: redact("the proxy rejected the \(expectedScheme) credentials"))
        }
        let challenges = ProxyAuthChallengeParser.parse(headers: authenticateHeaders)
        switch method {
        case .none:
            throw ProxyAuthFailure.authenticationRejected(
                status: status, detail: "authentication is disabled for this proxy")
        case .basic:
            if !hasCredentials {
                throw ProxyAuthFailure.missingCredentials
            }
            throw ProxyAuthFailure.authenticationRejected(
                status: status, detail: redact("the proxy rejected the Basic credentials"))
        case .digest:
            guard let raw = challenges.first(where: { $0.scheme == "digest" }) else {
                throw ProxyAuthFailure.unsupportedChallenge("the proxy did not send a Digest challenge")
            }
            let parsed = try ProxyDigestChallenge.parse(raw)
            if let existing = digest {
                // A stale challenge is the one way a second Digest round is
                // allowed; anything else is a refusal of the credentials.
                if existing.challenge.stale && parsed.stale && attempts <= 2 {
                    digest = nil
                } else {
                    throw ProxyAuthFailure.authenticationRejected(
                        status: status, detail: redact("the proxy rejected the Digest credentials"))
                }
            }
            guard let user = username, let pass = password, !user.isEmpty, !pass.isEmpty else {
                throw ProxyAuthFailure.missingCredentials
            }
            var session = ProxyDigestSession(challenge: parsed)
            let header = try session.authorization(method: "CONNECT", uri: requestURI,
                                                   username: user, password: pass,
                                                   cnonce: cnonceProvider?() ?? ProxyAuthRandom.cnonce())
            digest = session
            return header
        case .ntlm:
            guard let raw = challenges.first(where: { $0.scheme == "ntlm" }) else {
                throw ProxyAuthFailure.unsupportedChallenge("the proxy did not send an NTLM challenge")
            }
            if let token = raw.token, !token.isEmpty {
                if ntlmType3Sent {
                    throw ProxyAuthFailure.authenticationRejected(
                        status: status, detail: redact("the proxy rejected the NTLM credentials"))
                }
                guard let decoded = Data(base64Encoded: token) else {
                    throw ProxyAuthFailure.malformedChallenge("the NTLM challenge is not base64")
                }
                let challenge = try NTLMChallenge.parse(decoded)
                guard let user = username, let pass = password, !user.isEmpty, !pass.isEmpty else {
                    throw ProxyAuthFailure.missingCredentials
                }
                let clientChallenge = clientChallengeProvider?() ?? ProxyAuthRandom.bytes(8)
                let timestamp = timestampProvider?() ?? ProxyAuthRandom.windowsTimestamp()
                let response = try NTLMMessage.authenticate(username: user, domain: "", password: pass,
                                                            challenge: challenge, clientChallenge: clientChallenge,
                                                            timestamp: timestamp)
                ntlmType3Sent = true
                return "NTLM " + response.base64EncodedString()
            }
            if !ntlmType1Sent {
                ntlmType1Sent = true
                return "NTLM " + NTLMMessage.negotiate().base64EncodedString()
            }
            throw ProxyAuthFailure.authenticationRejected(
                status: status, detail: redact("the proxy rejected the NTLM credentials"))
        case .kerberos:
            let session: ProxyKerberosSession
            if let existing = kerberos {
                session = existing
            } else {
                session = try ProxyKerberosSession(host: host)
                kerberos = session
            }
            var input: Data? = nil
            if let raw = challenges.first(where: { $0.scheme == "negotiate" || $0.scheme == "kerberos" || $0.scheme == "spnego" }),
               let token = raw.token, !token.isEmpty {
                guard let decoded = Data(base64Encoded: token) else {
                    throw ProxyAuthFailure.malformedChallenge("the Negotiate challenge is not base64")
                }
                input = decoded
            }
            let output = try session.step(inputToken: input)
            if let output, !output.isEmpty {
                return "Negotiate " + output.base64EncodedString()
            }
            if session.complete {
                throw ProxyAuthFailure.authenticationRejected(
                    status: status, detail: "the proxy rejected the Kerberos credentials")
            }
            throw ProxyAuthFailure.kerberosUnavailable("the Kerberos exchange produced no token")
        case .externalURL:
            let url = try externalAuthenticationURL()
            throw ProxyAuthFailure.interactiveAuthenticationRequired(ProxyAuthRedaction.redactURL(url))
        }
    }

    // What the failed authentication means, in words that can be shown and
    // logged. The offered schemes come from the challenge headers.
    func diagnose(status: Int, authenticateHeaders: [String]) -> ProxyAuthDiagnosis {
        let challenges = ProxyAuthChallengeParser.parse(headers: authenticateHeaders)
        var offered: [String] = []
        for challenge in challenges where !offered.contains(challenge.scheme) {
            offered.append(challenge.scheme)
        }
        let headerName: String
        if status == 407 {
            headerName = "Proxy-Authenticate"
        } else if status == 401 {
            headerName = "WWW-Authenticate"
        } else {
            headerName = "HTTP"
        }
        let schemeList = offered.isEmpty ? "none" : offered.joined(separator: ", ")
        var reason: String
        var code: String
        var retryable = false

        if status != 407 && status != 401 {
            reason = "the proxy answered HTTP \(status)"
            code = "http-\(status)"
        } else if offered.isEmpty {
            reason = "the proxy requires authentication (HTTP \(status)) but sent no challenge header"
            code = "\(status)-no-challenge"
        } else if method == .none {
            reason = "the proxy requires authentication (offered: \(schemeList)) but proxy authentication is disabled for this proxy"
            code = "\(status)-disabled"
        } else if method == .externalURL {
            reason = "the proxy requires authentication (offered: \(schemeList)); open the authentication URL and supply the token"
            code = "\(status)-external-url"
        } else if !offered.contains(where: { challengeMatches($0) }) {
            reason = "the proxy does not offer \(expectedScheme) authentication (offered: \(schemeList))"
            code = "\(status)-scheme-mismatch"
        } else if ProxyAuthPolicy.requiresStoredCredentials(method) && !hasCredentials {
            reason = "the proxy requires \(expectedScheme) authentication (offered: \(schemeList)) but no credentials are stored for this proxy"
            code = "\(status)-missing-credentials"
        } else if method == .kerberos && kerberos?.complete == false && attempts >= maxAttempts {
            reason = "the Kerberos exchange did not finish with the proxy (offered: \(schemeList))"
            code = "\(status)-kerberos-incomplete"
        } else {
            switch method {
            case .basic:
                reason = "the proxy rejected the Basic credentials"
                code = "\(status)-basic-rejected"
            case .digest:
                reason = "the proxy rejected the Digest credentials"
                code = "\(status)-digest-rejected"
            case .ntlm:
                reason = "the proxy rejected the NTLM credentials"
                code = "\(status)-ntlm-rejected"
            case .kerberos:
                reason = "the proxy rejected the Kerberos credentials"
                code = "\(status)-kerberos-rejected"
            default:
                reason = "the proxy rejected the \(expectedScheme) credentials"
                code = "\(status)-rejected"
            }
        }

        if status == 407 || status == 401 {
            switch method {
            case .digest:
                retryable = digest == nil && offered.contains("digest") && hasCredentials && attempts < maxAttempts
            case .ntlm:
                retryable = attempts < maxAttempts && offered.contains("ntlm") && hasCredentials && !ntlmType3Sent
            case .kerberos:
                retryable = attempts < maxAttempts && offered.contains(where: { $0 == "negotiate" || $0 == "kerberos" || $0 == "spnego" })
                    && kerberos?.complete != true
            default:
                retryable = false
            }
        }

        return ProxyAuthDiagnosis(status: status, headerName: headerName, offeredSchemes: offered,
                                  expectedScheme: expectedScheme, reason: redact(reason),
                                  retryable: retryable, code: code)
    }

    private func challengeMatches(_ scheme: String) -> Bool {
        switch method {
        case .basic: return scheme == "basic"
        case .digest: return scheme == "digest"
        case .ntlm: return scheme == "ntlm"
        case .kerberos: return scheme == "negotiate" || scheme == "kerberos" || scheme == "spnego"
        case .none, .externalURL: return false
        }
    }
}

// MARK: - interactive prompt bridge

// The request of an interactive authentication: the proxy needs credentials
// that are not stored. It carries only non-secret values.
struct ProxyAuthPromptRequest: Identifiable, Equatable {
    let id: UUID
    let proxyId: String
    let authLabel: String?
    let method: ProfileSchema.ProxyAuth.Method
    let realm: String?
    let status: Int
    let reason: String

    init(id: UUID = UUID(), proxyId: String, authLabel: String? = nil,
         method: ProfileSchema.ProxyAuth.Method, realm: String? = nil,
         status: Int = 407, reason: String) {
        self.id = id
        self.proxyId = proxyId
        self.authLabel = authLabel
        self.method = method
        self.realm = realm
        self.status = status
        self.reason = reason
    }
}

struct ProxyAuthPromptResult: Equatable {
    let username: String?
    let password: String?
    let token: String?
    let cancelled: Bool

    init(username: String? = nil, password: String? = nil, token: String? = nil, cancelled: Bool = false) {
        self.username = username
        self.password = password
        self.token = token
        self.cancelled = cancelled
    }

    // The secret of the prompt: the token when one was given, the password
    // otherwise. Empty strings are treated as missing.
    var secret: String? {
        if let token, !token.isEmpty { return token }
        if let password, !password.isEmpty { return password }
        return nil
    }
}

extension ProxyAuthPromptResult: CustomStringConvertible {
    // Never prints the credentials.
    var description: String {
        return cancelled ? "ProxyAuthPromptResult(cancelled)" : "ProxyAuthPromptResult(provided)"
    }
}

// The non-blocking bridge between the code that needs credentials and the UI
// that asks for them. The caller never waits on the thread of the window: the
// request goes to the callback queue and the completion is called when the UI
// resolves it. Only one prompt per proxy is pending at a time.
final class ProxyAuthPromptBridge {
    private let lock = NSLock()
    private let callbackQueue: DispatchQueue?
    private var pending: [UUID: (request: ProxyAuthPromptRequest, completion: (ProxyAuthPromptResult) -> Void)] = [:]

    // Called on the callback queue with the request to show.
    var onRequest: ((ProxyAuthPromptRequest) -> Void)?

    // Nil means the callback is called right away (the tests use that); the
    // app uses the main queue.
    init(callbackQueue: DispatchQueue? = .main) {
        self.callbackQueue = callbackQueue
    }

    @discardableResult
    func request(_ request: ProxyAuthPromptRequest,
                 completion: @escaping (ProxyAuthPromptResult) -> Void) -> UUID {
        var older: [(ProxyAuthPromptResult) -> Void] = []
        lock.lock()
        for (id, entry) in pending where entry.request.proxyId == request.proxyId {
            older.append(entry.completion)
            pending.removeValue(forKey: id)
        }
        pending[request.id] = (request, completion)
        let callback = onRequest
        lock.unlock()
        for old in older {
            old(ProxyAuthPromptResult(cancelled: true))
        }
        if let callback {
            if let queue = callbackQueue {
                queue.async { callback(request) }
            } else {
                callback(request)
            }
        }
        return request.id
    }

    // Resolves one pending request. Returns false when it was already gone
    // (a double answer, or a cancelled prompt).
    @discardableResult
    func resolve(id: UUID, result: ProxyAuthPromptResult) -> Bool {
        lock.lock()
        guard let entry = pending.removeValue(forKey: id) else {
            lock.unlock()
            return false
        }
        lock.unlock()
        entry.completion(result)
        return true
    }

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }

    // The proxy of the window or the tunnel went away: every pending prompt
    // is answered as cancelled.
    func cancelAll() {
        lock.lock()
        let entries = pending
        pending = [:]
        lock.unlock()
        for entry in entries.values {
            entry.completion(ProxyAuthPromptResult(cancelled: true))
        }
    }
}
