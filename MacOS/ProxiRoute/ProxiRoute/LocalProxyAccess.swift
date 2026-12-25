import Foundation
import Darwin

// WP02: the parts of the server access control that can be tried without a
// socket.
//
// The server checks the access policy before it reads the first byte of a
// client, asks for authentication on SOCKS5 (RFC 1929) and HTTP (Basic), and
// limits the senders of the udp relay. The decisions and the parsing of the
// credentials live here, with no AppKit and no NetworkExtension in them, so
// that the logic tests can look at every answer byte by byte.
enum LocalProxyAccess {

    // MARK: - admission

    // The decision for a client address. A policy that is off allows everyone.
    static func decision(forPeer peer: String, policy: ServerAccessControl) -> AccessDecision {
        return policy.decision(forIP: peer)
    }

    // The address of a client as the window and the policy know it.
    //
    // A client that comes over ipv4 on a socket of ipv6 gets an address that
    // says so: "::ffff:127.0.0.1". The plain address is the one the rules are
    // written against.
    static func peerAddress(_ address: sockaddr_in6) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        var addr = address
        let length = socklen_t(address.sin6_len)
        let ok = withUnsafePointer(to: &addr) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                getnameinfo(generic, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
        }
        guard ok == 0 else { return nil }
        var text = String(cString: host)
        if text.hasPrefix("::ffff:") {
            text = String(text.dropFirst("::ffff:".count))
        }
        return text
    }

    // The audit lines say the decision and the client and nothing else: no
    // password, no user name and no address of a proxy.
    static func deniedAuditMessage(peer: String) -> String {
        return "The client \(peer) was denied by the server access policy"
    }

    static func allowedAuditMessage(peer: String) -> String {
        return "The client \(peer) was allowed by the server access policy"
    }

    // MARK: - the CIDR lists of the window

    // The rules as the text the window edits: one CIDR per line.
    static func rulesText(_ rules: [AccessClientRule]) -> String {
        return rules.map { $0.cidr }.joined(separator: "\n")
    }

    // The text of the window as rules. A token that is not a valid CIDR is
    // kept as it is written, so that the validation reports it instead of
    // silently dropping what the person typed.
    static func parseRules(_ text: String) -> [AccessClientRule] {
        let separators = CharacterSet(charactersIn: ",;\n\r\t ")
        var out: [AccessClientRule] = []
        var seen = Set<String>()
        for raw in text.components(separatedBy: separators) {
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if token.isEmpty || seen.contains(token) { continue }
            seen.insert(token)
            out.append(AccessClientRule(cidr: token))
        }
        return out
    }

    // MARK: - the credentials

    // The password typed in the window is stored in the credential store and
    // only the reference is kept in the policy.
    //
    // An empty field leaves an existing reference untouched: the person did
    // not ask to change the password. Removing is explicit.
    @discardableResult
    static func applyPassword(_ typed: String,
                              to auth: inout ServerAuthenticationPolicy,
                              store: CredentialStoring,
                              label: String? = "Proxy Server") -> Bool {
        if typed.isEmpty { return true }
        let ref: CredentialRef
        if let existing = auth.passwordRef, existing.isValid, existing.kind == .serverPassword {
            ref = existing
        } else {
            ref = CredentialRef.make(kind: .serverPassword, ownerId: "localProxy", label: label)
        }
        do {
            try store.store(password: typed, for: ref)
        } catch {
            return false
        }
        auth.passwordRef = ref
        return true
    }

    static func removePassword(from auth: inout ServerAuthenticationPolicy, store: CredentialStoring) {
        if let ref = auth.passwordRef, ref.isValid {
            try? store.remove(ref)
        }
        auth.passwordRef = nil
    }

    // Whether the credentials of a client are the ones of the policy. A
    // missing user name, a missing reference, a missing item or a store that
    // fails all refuse the client.
    static func verify(username: String,
                       password: String,
                       policy: ServerAuthenticationPolicy,
                       store: CredentialStoring) -> Bool {
        guard policy.mode == .usernamePassword else { return true }
        guard let expectedUser = policy.username, !expectedUser.isEmpty else { return false }
        guard let ref = policy.passwordRef, ref.isValid else { return false }
        guard let expected = try? store.password(for: ref), !expected.isEmpty else {
            return false
        }
        let userOK = constantTimeEquals(username, expectedUser)
        let passOK = constantTimeEquals(password, expected)
        return userOK && passOK
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8)
        let y = Array(b.utf8)
        let count = max(x.count, y.count)
        var diff = x.count ^ y.count
        for i in 0..<count {
            let left: UInt8 = i < x.count ? x[i] : 0
            let right: UInt8 = i < y.count ? y[i] : 0
            diff |= Int(left ^ right)
        }
        return diff == 0
    }

    // MARK: - socks5 (RFC 1929)

    // The method the server answers with, or nil when none is acceptable.
    // With authentication off the old no-auth answer is kept.
    static func socks5Method(forOffered methods: [UInt8], policy: ServerAuthenticationPolicy) -> UInt8? {
        if policy.mode != .usernamePassword { return 0x00 }
        return methods.contains(0x02) ? 0x02 : nil
    }

    // The answer of the username/password subnegotiation: VER, STATUS.
    static func socks5AuthResponse(success: Bool) -> Data {
        return Data([0x01, success ? 0x00 : 0x01])
    }

    // MARK: - http basic

    // The value of a header, whatever the case of its name.
    static func headerValue(named name: String, in lines: [String]) -> String? {
        let wanted = name.lowercased() + ":"
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix(wanted) {
                return String(trimmed.dropFirst(wanted.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    // Whether a Proxy-Authorization header carries the credentials of the
    // policy. With authentication off every request is let through.
    static func httpBasicAuthorized(authorization: String?,
                                    policy: ServerAuthenticationPolicy,
                                    store: CredentialStoring) -> Bool {
        guard policy.mode == .usernamePassword else { return true }
        guard let authorization = authorization else { return false }
        let parts = authorization.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "basic" else { return false }
        let encoded = parts[1].trimmingCharacters(in: .whitespaces)
        guard let data = Data(base64Encoded: encoded),
              let text = String(data: data, encoding: .utf8) else { return false }
        guard let colon = text.firstIndex(of: ":") else { return false }
        let user = String(text[text.startIndex..<colon])
        let pass = String(text[text.index(after: colon)...])
        return verify(username: user, password: pass, policy: policy, store: store)
    }

    // The challenge of a proxy that wants Basic credentials.
    static func proxyAuthenticationRequiredResponse() -> Data {
        return Data("HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"ProxiRoute\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
    }
}
