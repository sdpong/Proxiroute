import Foundation
import Network
import NetworkExtension
import Security
import CryptoKit

// The connection to an upstream proxy.
//
// The extension used to talk to the proxy with NWTCPConnection. The
// NetworkExtension framework still has it, but it is the wrapper of the
// nw_connection_t that came before the Network framework, and it is hidden
// in Swift 6. It also cannot say which interface the connection has to leave
// through: that is a property of NWParameters, and only the modern
// NWConnection takes them.
//
// So the two are put behind one small protocol. The relay code needs three
// things from a connection - write bytes, read bytes, give up - and it does
// not care which one it got.
//
// The connection that is bound to an interface is the modern one. The plain
// one is the old wrapper, kept for the case where the user did not ask for
// an interface: it is the connection the extension has always made, and
// changing it would change the behaviour of every existing setup.
protocol UpstreamConnection: AnyObject {
    func write(_ data: Data, completion: @escaping (Error?) -> Void)
    func readMinimumLength(_ minimum: Int, maximumLength: Int, completion: @escaping (Data?, Error?) -> Void)
    // the writing side is closed, the reading side stays open
    func writeClose()
    func cancel()
}

// MARK: - the old wrapper

extension NWTCPConnection: UpstreamConnection {
    func write(_ data: Data, completion: @escaping (Error?) -> Void) {
        write(data, completionHandler: completion)
    }

    func readMinimumLength(_ minimum: Int, maximumLength: Int, completion: @escaping (Data?, Error?) -> Void) {
        readMinimumLength(minimum, maximumLength: maximumLength, completionHandler: completion)
    }
}

// MARK: - the TLS shape on the wire

// WP10a: the TLS settings of an https proxy travel as the frozen WP00 object:
// { serverName?, trust: "system"|"pinned", pinnedCertificateSHA256: [...] }.
// An object that cannot be read gives nil, and an https proxy with no TLS
// object still verifies the system trust of its certificate.
enum ProxyTLSWire {
    static func read(_ value: Any?) -> ProfileSchema.ProxyTLS? {
        guard let dict = value as? [String: Any],
              JSONSerialization.isValidJSONObject(dict),
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let tls = try? JSONDecoder().decode(ProfileSchema.ProxyTLS.self, from: data) else { return nil }
        return tls
    }
}

// MARK: - the authentication shape on the wire

// WP10b: the authentication of a proxy travels as the frozen WP00 object:
// { method, authenticationURL? }. The old profiles carry no object at all and
// keep the old Basic behavior. The extension data path performs none and basic;
// digest, ntlm, kerberos and externalURL are refused with a clear reason
// instead of being downgraded to Basic.
enum ProxyAuthWire {
    static func read(_ value: Any?) -> ProfileSchema.ProxyAuth? {
        guard let dict = value as? [String: Any],
              JSONSerialization.isValidJSONObject(dict),
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let auth = try? JSONDecoder().decode(ProfileSchema.ProxyAuth.self, from: data) else { return nil }
        return auth
    }

    // Nil when the extension can use the object; the reason in words otherwise.
    static func problem(_ value: Any?) -> String? {
        guard let value else { return nil }
        guard let dict = value as? [String: Any] else {
            return "the proxy authentication object could not be read"
        }
        let raw = (dict["method"] as? String ?? "basic").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let method = ProfileSchema.ProxyAuth.Method(rawValue: raw) else {
            return "the proxy authentication method '\(raw)' is not known"
        }
        if method == .externalURL {
            let url = (dict["authenticationURL"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if url.isEmpty { return "the externalURL authentication has no authenticationURL" }
            if !url.lowercased().hasPrefix("https://") { return "the authenticationURL must use HTTPS" }
        }
        switch method {
        case .none, .basic:
            return nil
        case .digest, .ntlm, .kerberos, .externalURL:
            return "the extension data path does not support \(method.rawValue) proxy authentication; the connection is refused instead of downgrading to Basic"
        }
    }
}

// MARK: - the connection that knows its interface

// An NWConnection that leaves through the interface the user picked.
//
// NWConnection refuses to send or to receive before it is ready, and the
// handshake code writes and reads right away, so both are held back until
// the connection is up. The order is kept: what was written first is
// written first.
final class BoundUpstreamConnection: UpstreamConnection {

    private let connection: NWConnection
    private let lock = NSLock()
    private var isReady = false
    private var isDone = false
    private var failure: Error?
    private var queuedWrites: [(Data, (Error?) -> Void)] = []
    private var queuedRead: ((Int, Int, (Data?, Error?) -> Void))?

    init(host: String, port: String, interface: NWInterface?, queue: DispatchQueue,
         tls: ProfileSchema.ProxyTLS? = nil,
         onTLSFailure: ((String) -> Void)? = nil) {
        // The endpoint is built here and not handed in: the old wrapper and
        // the modern connection want two different kinds of endpoint, and the
        // extension has the old one in its hands.
        let endpointPort = Network.NWEndpoint.Port(rawValue: UInt16(port) ?? 0) ?? Network.NWEndpoint.Port(rawValue: 0)!
        let endpoint = Network.NWEndpoint.hostPort(host: Network.NWEndpoint.Host(host), port: endpointPort)
        let parameters: NWParameters
        if let tls = tls {
            // WP10a: TLS to the https proxy. The system trust is always
            // evaluated for the expected server name; a pinned configuration
            // adds the certificate SHA-256 check on top of it and never
            // replaces the system verification.
            let tlsOptions = NWProtocolTLS.Options()
            let secOptions = tlsOptions.securityProtocolOptions
            let configured = tls.serverName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let serverName = configured.isEmpty ? host : configured
            sec_protocol_options_set_tls_server_name(secOptions, serverName)
            sec_protocol_options_set_min_tls_protocol_version(secOptions, .TLSv12)
            let requirePinned = tls.trust == .pinned
            let allowed = Set(tls.pinnedCertificateSHA256.compactMap { BoundUpstreamConnection.normalizeFingerprint($0) })
            let report = onTLSFailure
            sec_protocol_options_set_verify_block(secOptions, { _, secTrust, complete in
                let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
                let ok = BoundUpstreamConnection.verify(trust: trust,
                                                        serverName: serverName,
                                                        requirePinned: requirePinned,
                                                        allowed: allowed,
                                                        report: report)
                complete(ok)
            }, queue)
            parameters = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        } else {
            parameters = NWParameters.tcp
        }
        parameters.allowLocalEndpointReuse = true
        // no interface asked for: the system picks the route, the way it
        // always did
        if let interface = interface {
            parameters.requiredInterface = interface
        }
        connection = NWConnection(to: endpoint, using: parameters)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.becameReady()
            case .failed(let error):
                self?.failed(with: error)
            case .cancelled:
                self?.failed(with: nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func write(_ data: Data, completion: @escaping (Error?) -> Void) {
        lock.lock()
        if isDone {
            let error = failure
            lock.unlock()
            completion(error)
            return
        }
        if !isReady {
            queuedWrites.append((data, completion))
            lock.unlock()
            return
        }
        lock.unlock()
        sendNow(data, completion: completion)
    }

    func readMinimumLength(_ minimum: Int, maximumLength: Int, completion: @escaping (Data?, Error?) -> Void) {
        lock.lock()
        if isDone {
            let error = failure
            lock.unlock()
            completion(nil, error)
            return
        }
        if !isReady {
            // only one read is ever outstanding: the relay code asks for the
            // next one when the current one is answered
            queuedRead = (minimum, maximumLength, completion)
            lock.unlock()
            return
        }
        lock.unlock()
        receiveNow(minimum, maximumLength: maximumLength, completion: completion)
    }

    // The writing side is closed: the peer sees the end of the stream, and
    // the reading side stays open for the answer that is still to come.
    func writeClose() {
        connection.send(content: nil, completion: .contentProcessed { _ in })
    }

    func cancel() {
        lock.lock()
        isDone = true
        isReady = false
        let writes = queuedWrites
        queuedWrites = []
        let read = queuedRead
        queuedRead = nil
        lock.unlock()

        for (_, completion) in writes { completion(nil) }
        read?.2(nil, nil)
        connection.cancel()
    }

    // MARK: the two halves

    private func becameReady() {
        lock.lock()
        if isDone { lock.unlock(); return }
        isReady = true
        let writes = queuedWrites
        queuedWrites = []
        let read = queuedRead
        queuedRead = nil
        lock.unlock()

        for (data, completion) in writes {
            sendNow(data, completion: completion)
        }
        if let read = read {
            receiveNow(read.0, maximumLength: read.1, completion: read.2)
        }
    }

    private func failed(with error: Error?) {
        lock.lock()
        if isDone { lock.unlock(); return }
        isDone = true
        isReady = false
        failure = error
        let writes = queuedWrites
        queuedWrites = []
        let read = queuedRead
        queuedRead = nil
        lock.unlock()

        for (_, completion) in writes { completion(error) }
        read?.2(nil, error)
        connection.cancel()
    }

    private func sendNow(_ data: Data, completion: @escaping (Error?) -> Void) {
        connection.send(content: data, completion: .contentProcessed { error in
            completion(error)
        })
    }

    private func receiveNow(_ minimum: Int, maximumLength: Int, completion: @escaping (Data?, Error?) -> Void) {
        connection.receive(minimumIncompleteLength: minimum, maximumLength: maximumLength) { data, _, isComplete, error in
            if let error = error {
                completion(nil, error)
            } else if isComplete, data == nil {
                // the peer closed the connection: that is not an error, it is
                // the end of the stream
                completion(nil, nil)
            } else {
                completion(data, nil)
            }
        }
    }

    // MARK: - TLS verification of an https proxy

    // A SHA-256 fingerprint as 64 lowercase hex characters; colons, dashes
    // and white space are accepted and removed, and the letters may be
    // upper or lower case.
    private static func normalizeFingerprint(_ raw: String) -> String? {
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

    // Evaluates the system trust for the expected server name and, when the
    // configuration is pinned, also checks that a certificate of the chain
    // has one of the pinned SHA-256 fingerprints. Any failure refuses the
    // connection; the reason is logged without any credential.
    private static func verify(trust: SecTrust,
                              serverName: String,
                              requirePinned: Bool,
                              allowed: Set<String>,
                              report: ((String) -> Void)?) -> Bool {
        let certs = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
        guard !certs.isEmpty else {
            report?("HTTPS proxy TLS verification failed for \(serverName): the proxy presented no certificate")
            return false
        }
        let policy = SecPolicyCreateSSL(true, serverName as CFString)
        var evaluation: SecTrust?
        guard SecTrustCreateWithCertificates(certs as CFArray, policy, &evaluation) == errSecSuccess,
              let evaluation else {
            report?("HTTPS proxy TLS verification failed for \(serverName): the certificate chain could not be evaluated")
            return false
        }
        var error: CFError?
        guard SecTrustEvaluateWithError(evaluation, &error) else {
            var detail = "not trusted"
            if let error {
                detail = (CFErrorCopyDescription(error) as String?) ?? detail
            }
            report?("HTTPS proxy TLS verification failed for \(serverName): certificate is not trusted by the system (\(detail))")
            return false
        }
        guard requirePinned else { return true }
        guard !allowed.isEmpty else {
            report?("HTTPS proxy TLS verification failed for \(serverName): pinned trust has no certificate fingerprint")
            return false
        }
        for cert in certs {
            let der = SecCertificateCopyData(cert) as Data
            let digest = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
            if allowed.contains(digest) { return true }
        }
        report?("HTTPS proxy TLS verification failed for \(serverName): the certificate fingerprint is not in the pinned list")
        return false
    }
}
