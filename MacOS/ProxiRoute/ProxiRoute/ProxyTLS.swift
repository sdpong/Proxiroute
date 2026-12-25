import Foundation
import Darwin
import Security
import CryptoKit

// WP10a: HTTPS proxy (TLS to the proxy).
//
// The `https` proxy type is an HTTP CONNECT proxy whose connection is wrapped
// in TLS. The certificate of the proxy is always verified against the system
// trust store; pinning a SHA-256 certificate fingerprint is an extra check on
// top of that and never replaces the system verification. There is no switch
// to skip the verification, and a configuration that cannot be verified is
// refused instead of falling back to a plaintext connection.
//
// The profile shape is the frozen WP00 `ProfileSchema.ProxyTLS`:
//   serverName?, trust = system|pinned, pinnedCertificateSHA256[]

extension ProfileSchema.ProxyTLS {
    // The fingerprints that are real SHA-256 fingerprints, in the order they
    // were written, normalized to 64 lowercase hex characters.
    var normalizedPinnedSHA256: [String] {
        pinnedCertificateSHA256.compactMap { ProxyTLS.normalizeFingerprint($0) }
    }

    // What is wrong with this TLS configuration, in words that the CLI and
    // the editor can show. An empty list means the configuration is usable.
    var validationErrors: [String] {
        var out: [String] = []
        if let rawName = serverName {
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && name.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
                out.append("serverName must not contain white space")
            }
        }
        for raw in pinnedCertificateSHA256 where ProxyTLS.normalizeFingerprint(raw) == nil {
            out.append("every pinnedCertificateSHA256 entry must be 64 hexadecimal characters (SHA-256)")
            break
        }
        if trust == .pinned && normalizedPinnedSHA256.isEmpty {
            out.append("pinned trust needs at least one certificate SHA-256 fingerprint")
        }
        return out
    }

    // The object the extension receives on the wire. The key names are the
    // frozen contract names.
    var wireObject: [String: Any] {
        var out: [String: Any] = [
            "trust": trust.rawValue,
            "pinnedCertificateSHA256": pinnedCertificateSHA256
        ]
        if let name = serverName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            out["serverName"] = name
        }
        return out
    }
}

// MARK: - the TLS connection to the proxy

// A TLS session over a socket that is already open. The app's dialer keeps
// using a socket so that the relay can poll it; the TLS session sits on top
// of the same socket and encrypts everything that goes through it.
enum ProxyTLS {
    // A SHA-256 fingerprint as 64 lowercase hex characters. Colons, dashes
    // and white space between the bytes are accepted and removed, and the
    // letters may be upper or lower case. Anything else is not a fingerprint.
    static func normalizeFingerprint(_ raw: String) -> String? {
        var cleaned = ""
        for character in raw {
            if character == ":" || character == "-" || character == " " || character == "\t"
                || character == "\n" || character == "\r" {
                continue
            }
            cleaned.append(character)
        }
        guard cleaned.count == 64 else { return nil }
        let allowed = Set("0123456789abcdefABCDEF")
        guard cleaned.allSatisfy({ allowed.contains($0) }) else { return nil }
        return cleaned.lowercased()
    }

    enum ReadResult {
        case data(Data)
        case wouldBlock
        case closed
    }

    static let defaultTimeout: TimeInterval = 15

    // The name the certificate is verified against: the configured server
    // name, or the host of the proxy when none was configured.
    static func effectiveServerName(configured: String?, host: String) -> String {
        let trimmed = (configured ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? host.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    final class Connection {
        private let context: SSLContext
        private let fdPointer: UnsafeMutablePointer<Int32>
        private var pending = Data()
        private var closed = false

        fileprivate init(context: SSLContext, fdPointer: UnsafeMutablePointer<Int32>) {
            self.context = context
            self.fdPointer = fdPointer
        }

        deinit {
            close()
        }

        // Sends all the bytes through the TLS session.
        func write(_ data: Data) -> Bool {
            guard !closed else { return false }
            guard !data.isEmpty else { return true }
            return data.withUnsafeBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return false }
                var sent = 0
                while sent < raw.count {
                    var processed = 0
                    let status = SSLWrite(context, base.advanced(by: sent), raw.count - sent, &processed)
                    sent += processed
                    if status == errSecSuccess { continue }
                    if status == errSSLWouldBlock && processed > 0 { continue }
                    return false
                }
                return true
            }
        }

        // Reads whatever decrypted bytes are available. The socket underneath
        // is blocking with the timeout of the dialer, so a read that times out
        // comes back as wouldBlock instead of waiting for ever.
        func readSome(maxLength: Int = 65536) -> ReadResult {
            guard !closed else { return .closed }
            if !pending.isEmpty {
                let count = min(pending.count, max(1, maxLength))
                let chunk = pending.subdata(in: pending.startIndex..<pending.index(pending.startIndex, offsetBy: count))
                pending.removeFirst(count)
                return .data(chunk)
            }
            var buffer = [UInt8](repeating: 0, count: max(1, maxLength))
            var processed = 0
            let status = SSLRead(context, &buffer, buffer.count, &processed)
            if processed > 0 {
                return .data(Data(buffer[0..<processed]))
            }
            switch status {
            case errSecSuccess, errSSLWouldBlock:
                return .wouldBlock
            default:
                return .closed
            }
        }

        // Reads a proxy reply up to the end of its headers. Bytes that arrive
        // after the headers belong to the tunnel and are kept for the relay.
        func readUntil(_ marker: Data, limit: Int = 16384) -> Data? {
            var out = Data()
            while out.count < limit {
                switch readSome(maxLength: 4096) {
                case .data(let chunk):
                    out.append(chunk)
                    if let range = out.range(of: marker) {
                        let extra = out.subdata(in: range.upperBound..<out.endIndex)
                        if !extra.isEmpty { pending = extra + pending }
                        return out.subdata(in: out.startIndex..<range.upperBound)
                    }
                case .wouldBlock, .closed:
                    return nil
                }
            }
            return nil
        }

        func httpConnect(host: String, port: Int, username: String?, password: String?) -> (Bool, String) {
            let request = ProxyHTTPConnect.request(host: host, port: port, username: username, password: password)
            guard write(request) else { return (false, "write failed") }
            guard let head = readUntil(Data("\r\n\r\n".utf8)) else { return (false, "no response") }
            return ProxyHTTPConnect.outcome(from: head)
        }

        func close() {
            guard !closed else { return }
            closed = true
            _ = SSLClose(context)
            fdPointer.deallocate()
        }
    }

    // Opens a TLS session on an open socket and verifies the proxy's
    // certificate. Returns nil when the handshake or the verification fails:
    // the caller closes the socket and the connection is refused.
    static func connect(fd: Int32,
                        host: String,
                        tls: ProfileSchema.ProxyTLS?,
                        timeout: TimeInterval = ProxyTLS.defaultTimeout,
                        log: ((String) -> Void)? = nil) -> Connection? {
        let serverName = effectiveServerName(configured: tls?.serverName, host: host)
        guard !serverName.isEmpty else {
            log?("HTTPS proxy TLS verification failed: there is no server name to verify")
            return nil
        }

        let requirePinned = (tls?.trust ?? .system) == .pinned
        var allowed = Set<String>()
        if let tls {
            for raw in tls.pinnedCertificateSHA256 {
                guard let normalized = ProxyTLS.normalizeFingerprint(raw) else {
                    if requirePinned {
                        log?("HTTPS proxy TLS verification failed: a pinned fingerprint is not a SHA-256 hex string")
                        return nil
                    }
                    continue
                }
                allowed.insert(normalized)
            }
        }
        if requirePinned && allowed.isEmpty {
            log?("HTTPS proxy TLS verification failed: pinned trust has no valid certificate fingerprint")
            return nil
        }

        // The wait of the handshake goes through the same rule as every other
        // socket of the program.
        var tv = SocketTimeout.timeValue(timeout)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        guard let context = SSLCreateContext(nil, SSLProtocolSide.clientSide, SSLConnectionType.streamType) else {
            log?("HTTPS proxy TLS context could not be made")
            return nil
        }
        SSLSetIOFuncs(context, proxyTLSRead, proxyTLSWrite)
        let fdPointer = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        fdPointer.pointee = fd
        guard SSLSetConnection(context, UnsafeRawPointer(fdPointer)) == errSecSuccess else {
            fdPointer.deallocate()
            log?("HTTPS proxy TLS connection could not be set")
            return nil
        }
        let nameStatus = serverName.withCString { SSLSetPeerDomainName(context, $0, strlen($0)) }
        guard nameStatus == errSecSuccess else {
            _ = SSLClose(context)
            fdPointer.deallocate()
            log?("HTTPS proxy TLS server name could not be set")
            return nil
        }
        SSLSetProtocolVersionMin(context, SSLProtocol.tlsProtocol12)
        SSLSetSessionOption(context, SSLSessionOption.breakOnServerAuth, true)

        var status = SSLHandshake(context)
        if status == errSSLPeerAuthCompleted {
            var trust: SecTrust?
            let trustStatus = SSLCopyPeerTrust(context, &trust)
            guard trustStatus == errSecSuccess, let trust else {
                _ = SSLClose(context)
                fdPointer.deallocate()
                log?("HTTPS proxy TLS verification failed: the proxy certificate could not be read")
                return nil
            }
            guard verify(trust: trust, serverName: serverName, requirePinned: requirePinned,
                         allowed: allowed, log: log) else {
                _ = SSLClose(context)
                fdPointer.deallocate()
                return nil
            }
            status = SSLHandshake(context)
        }
        guard status == errSecSuccess else {
            _ = SSLClose(context)
            fdPointer.deallocate()
            log?("HTTPS proxy TLS handshake failed (status \(status))")
            return nil
        }
        return Connection(context: context, fdPointer: fdPointer)
    }

    // The certificate is always evaluated against the system trust store with
    // the expected server name. A pinned configuration adds the fingerprint
    // check on top of that; it never skips the system verification.
    private static func verify(trust: SecTrust,
                               serverName: String,
                               requirePinned: Bool,
                               allowed: Set<String>,
                               log: ((String) -> Void)?) -> Bool {
        let certs = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
        guard !certs.isEmpty else {
            log?("HTTPS proxy TLS verification failed for \(serverName): the proxy presented no certificate")
            return false
        }
        let policy = SecPolicyCreateSSL(true, serverName as CFString)
        var evaluation: SecTrust?
        guard SecTrustCreateWithCertificates(certs as CFArray, policy, &evaluation) == errSecSuccess,
              let evaluation else {
            log?("HTTPS proxy TLS verification failed for \(serverName): the certificate chain could not be evaluated")
            return false
        }
        var error: CFError?
        guard SecTrustEvaluateWithError(evaluation, &error) else {
            var detail = "not trusted"
            if let error {
                detail = (CFErrorCopyDescription(error) as String?) ?? detail
            }
            log?("HTTPS proxy TLS verification failed for \(serverName): certificate is not trusted by the system (\(detail))")
            return false
        }
        guard requirePinned else { return true }
        guard !allowed.isEmpty else {
            log?("HTTPS proxy TLS verification failed for \(serverName): pinned trust has no certificate fingerprint")
            return false
        }
        for cert in certs {
            let der = SecCertificateCopyData(cert) as Data
            let digest = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
            if allowed.contains(digest) { return true }
        }
        log?("HTTPS proxy TLS verification failed for \(serverName): the certificate fingerprint is not in the pinned list")
        return false
    }
}

// The I/O callbacks of SecureTransport over the socket the dialer opened.
private func proxyTLSRead(_ connection: SSLConnectionRef,
                          _ data: UnsafeMutableRawPointer,
                          _ dataLength: UnsafeMutablePointer<Int>) -> OSStatus {
    let fd = connection.load(as: Int32.self)
    let wanted = dataLength.pointee
    var got = 0
    while got < wanted {
        let count = Darwin.recv(fd, data.advanced(by: got), wanted - got, 0)
        if count > 0 {
            got += count
            continue
        }
        if count == 0 {
            dataLength.pointee = got
            return errSSLClosedGraceful
        }
        if errno == EINTR { continue }
        dataLength.pointee = got
        return errSSLWouldBlock
    }
    dataLength.pointee = got
    return errSecSuccess
}

private func proxyTLSWrite(_ connection: SSLConnectionRef,
                           _ data: UnsafeRawPointer,
                           _ dataLength: UnsafeMutablePointer<Int>) -> OSStatus {
    let fd = connection.load(as: Int32.self)
    let wanted = dataLength.pointee
    var sent = 0
    while sent < wanted {
        let count = Darwin.send(fd, data.advanced(by: sent), wanted - sent, 0)
        if count > 0 {
            sent += count
            continue
        }
        if count < 0 && errno == EINTR { continue }
        dataLength.pointee = sent
        return errSSLWouldBlock
    }
    dataLength.pointee = sent
    return errSecSuccess
}

// The request line and the answer of an HTTP CONNECT proxy, shared by the
// plaintext and the TLS connections so the two speak the same words.
enum ProxyHTTPConnect {
    static func request(host: String, port: Int, username: String?, password: String?,
                        authorization: String? = nil) -> Data {
        let target = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        var text = "CONNECT \(target):\(port) HTTP/1.1\r\nHost: \(target):\(port)\r\n"
        if let authorization, !authorization.isEmpty {
            // WP10b: the value is already built (Basic, Digest, NTLM or
            // Negotiate) by the authentication exchange.
            text += "Proxy-Authorization: \(authorization)\r\n"
        } else if let username, let password {
            let credentials = Data("\(username):\(password)".utf8).base64EncodedString()
            text += "Proxy-Authorization: Basic \(credentials)\r\n"
        }
        text += "\r\n"
        return Data(text.utf8)
    }

    static func outcome(from head: Data) -> (Bool, String) {
        let response = String(decoding: head, as: UTF8.self)
        let firstLine = response.split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .first.map(String.init) ?? "no response"
        return (response.contains(" 200"), firstLine)
    }
}
