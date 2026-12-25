import Foundation
import CryptoKit

// WP11: signed profile subscription.
//
// A subscription is one explicit HTTPS GET, started by the person pressing a
// button. There is no timer and no background refresh, and nothing is applied
// without the second, explicit "Apply" action.
//
// The manifest is a fixed JSON object:
//   {
//     "version": 1,
//     "keyId": "work",                       // names a key in the local trust store
//     "algorithm": "ed25519",
//     "payload": "<base64 of the profile document JSON>",
//     "signature": "<base64 Ed25519 signature over the decoded payload bytes>",
//     "publishedAt": "2026-12-25T00:00:00Z"  // optional, shown only
//   }
//
// The signed bytes are exactly the decoded `payload` bytes, so there is no
// canonical JSON rewriting to disagree about. The verification key comes from
// the local trust configuration (keyId -> base64 raw Ed25519 public key) and
// never from the manifest. A bad signature, an unknown keyId, a malformed
// manifest or a profile the frozen schema refuses is rejected before any
// profile is touched.
//
// Errors and logs never carry the URL (which may hold a token in its query
// or user info) or any credential: the messages are fixed texts.

struct ProfileSubscriptionManifest: Codable, Equatable {
    var version: Int
    var keyId: String
    var algorithm: String
    var payload: String
    var signature: String
    var publishedAt: String?
}

struct ProfileSubscriptionHTTPResponse {
    var statusCode: Int
    var headers: [String: String]
    var body: Data

    func header(_ name: String) -> String? {
        let wanted = name.lowercased()
        for (key, value) in headers where key.lowercased() == wanted { return value }
        return nil
    }
}

protocol ProfileSubscriptionFetching {
    func get(_ url: URL, ifNoneMatch: String?, timeout: TimeInterval, maxBytes: Int) throws -> ProfileSubscriptionHTTPResponse
}

enum ProfileSubscriptionError: Error, Equatable {
    case invalidURL
    case insecureURL
    case transport(String)
    case responseTooLarge
    case payloadTooLarge
    case unexpectedStatus(Int)
    case invalidManifest
    case unsupportedManifestVersion(Int)
    case unsupportedAlgorithm
    case unknownKeyId(String)
    case invalidPublicKey(String)
    case invalidSignature
    case invalidProfile(String)

    // A stable name for the failure, for tests and for a log line.
    var code: String {
        switch self {
        case .invalidURL: return "invalid_url"
        case .insecureURL: return "insecure_url"
        case .transport: return "transport"
        case .responseTooLarge: return "response_too_large"
        case .payloadTooLarge: return "payload_too_large"
        case .unexpectedStatus: return "unexpected_status"
        case .invalidManifest: return "invalid_manifest"
        case .unsupportedManifestVersion: return "unsupported_manifest_version"
        case .unsupportedAlgorithm: return "unsupported_algorithm"
        case .unknownKeyId: return "unknown_key_id"
        case .invalidPublicKey: return "invalid_public_key"
        case .invalidSignature: return "invalid_signature"
        case .invalidProfile: return "invalid_profile"
        }
    }

    var message: String {
        switch self {
        case .invalidURL:
            return L10n.t("The subscription URL is not a valid HTTPS address.")
        case .insecureURL:
            return L10n.t("The subscription URL must use HTTPS.")
        case .transport(let detail):
            return L10n.f("The subscription server could not be reached: %@", detail)
        case .responseTooLarge:
            return L10n.t("The subscription answer is larger than the limit.")
        case .payloadTooLarge:
            return L10n.t("The profile in the subscription is larger than the limit.")
        case .unexpectedStatus(let status):
            return L10n.f("The subscription server answered with HTTP %@.", "\(status)")
        case .invalidManifest:
            return L10n.t("The subscription answer is not a readable signed manifest.")
        case .unsupportedManifestVersion(let version):
            return L10n.f("The subscription manifest is version %@; this build reads version 1.", "\(version)")
        case .unsupportedAlgorithm:
            return L10n.t("The subscription manifest uses an unsupported signature algorithm.")
        case .unknownKeyId(let id):
            let safe = String(id.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }.prefix(64))
            return L10n.f("The subscription is signed with the unknown key \"%@\".", safe)
        case .invalidPublicKey(let id):
            let safe = String(id.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }.prefix(64))
            return L10n.f("The trusted key \"%@\" is not a valid Ed25519 public key.", safe)
        case .invalidSignature:
            return L10n.t("The signature of the subscription does not match the profile.")
        case .invalidProfile(let detail):
            return L10n.f("The signed profile cannot be read: %@", detail)
        }
    }
}

struct ProfileSubscriptionVerified: Equatable {
    var etag: String?
    var keyId: String
    var publishedAt: String?
    // The exact bytes that the signature covers, ready for the app's import.
    var payload: Data
    var document: ProfileSchema.Document
}

enum ProfileSubscriptionCheckResult: Equatable {
    // HTTP 304: nothing changed, nothing to apply.
    case notModified(etag: String?)
    // HTTP 200 with a valid signature and a readable profile.
    case verified(ProfileSubscriptionVerified)
}

struct ProfileSubscriptionClient {
    static let maxResponseBytes = 2 * 1024 * 1024
    static let maxPayloadBytes = 1024 * 1024
    static let defaultTimeout: TimeInterval = 15

    var trustedKeys: [String: String]
    var fetcher: ProfileSubscriptionFetching
    var timeout: TimeInterval = ProfileSubscriptionClient.defaultTimeout
    var maxResponseBytes: Int = ProfileSubscriptionClient.maxResponseBytes
    var maxPayloadBytes: Int = ProfileSubscriptionClient.maxPayloadBytes

    // One explicit check. etag is the ETag of the last verified answer (or of
    // the last 304): it is sent as If-None-Match.
    func check(urlString: String, etag: String?) throws -> ProfileSubscriptionCheckResult {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            throw ProfileSubscriptionError.invalidURL
        }
        guard url.scheme?.lowercased() == "https" else {
            throw ProfileSubscriptionError.insecureURL
        }
        let response: ProfileSubscriptionHTTPResponse
        do {
            response = try fetcher.get(url, ifNoneMatch: etag, timeout: timeout, maxBytes: maxResponseBytes)
        } catch let error as ProfileSubscriptionError {
            throw error
        } catch {
            throw ProfileSubscriptionError.transport(L10n.t("The subscription request failed."))
        }
        if response.statusCode == 304 {
            return .notModified(etag: response.header("etag") ?? etag)
        }
        guard response.statusCode == 200 else {
            throw ProfileSubscriptionError.unexpectedStatus(response.statusCode)
        }
        guard response.body.count <= maxResponseBytes else {
            throw ProfileSubscriptionError.responseTooLarge
        }
        guard let manifest = try? JSONDecoder().decode(ProfileSubscriptionManifest.self, from: response.body) else {
            throw ProfileSubscriptionError.invalidManifest
        }
        guard manifest.version == 1 else {
            throw ProfileSubscriptionError.unsupportedManifestVersion(manifest.version)
        }
        guard manifest.algorithm.lowercased() == "ed25519" else {
            throw ProfileSubscriptionError.unsupportedAlgorithm
        }
        guard let keyBase64 = trustedKeys[manifest.keyId] else {
            throw ProfileSubscriptionError.unknownKeyId(manifest.keyId)
        }
        guard let keyData = Data(base64Encoded: keyBase64),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            throw ProfileSubscriptionError.invalidPublicKey(manifest.keyId)
        }
        guard let payload = Data(base64Encoded: manifest.payload) else {
            throw ProfileSubscriptionError.invalidManifest
        }
        guard payload.count <= maxPayloadBytes else {
            throw ProfileSubscriptionError.payloadTooLarge
        }
        guard let signature = Data(base64Encoded: manifest.signature),
              publicKey.isValidSignature(signature, for: payload) else {
            throw ProfileSubscriptionError.invalidSignature
        }
        let document: ProfileSchema.Document
        do {
            document = try ProfileExchange.decode(payload)
        } catch let error as ProfileExchangeError {
            throw ProfileSubscriptionError.invalidProfile(error.message)
        } catch {
            throw ProfileSubscriptionError.invalidProfile(L10n.t("The profile could not be read."))
        }
        return .verified(ProfileSubscriptionVerified(
            etag: response.header("etag"),
            keyId: manifest.keyId,
            publishedAt: manifest.publishedAt,
            payload: payload,
            document: document))
    }

    // Applies a verified result through the app's own import path. Only the
    // explicit "Apply" action calls this; a 304 or a failed check imports
    // nothing and the import closure is not called.
    static func apply(_ result: ProfileSubscriptionCheckResult, importProfile: (Data) -> Bool) -> Bool {
        guard case .verified(let verified) = result else { return false }
        return importProfile(verified.payload)
    }
}

// The local trust configuration of subscriptions. The public keys never come
// from the manifest: they are written down by the person on this Mac.
enum ProfileSubscriptionTrust {
    static let defaultsKey = "profileSubscriptionTrustedKeys"

    // One `keyId=base64` per line.
    static func parse(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let eq = line.firstIndex(of: "=") else { continue }
            let id = line[..<eq].trimmingCharacters(in: .whitespaces)
            let key = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, !key.isEmpty else { continue }
            out[id] = key
        }
        return out
    }
}

// The production fetcher: an explicit, manual HTTPS GET with a limit of time
// and size. It does not follow a redirect to anything but HTTPS.
final class URLSessionProfileFetcher: ProfileSubscriptionFetching {
    func get(_ url: URL, ifNoneMatch: String?, timeout: TimeInterval, maxBytes: Int) throws -> ProfileSubscriptionHTTPResponse {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        let delegate = ProfileSubscriptionFetchDelegate(maxBytes: maxBytes)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let ifNoneMatch, !ifNoneMatch.isEmpty {
            request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }
        let task = session.dataTask(with: request)
        task.resume()
        if delegate.semaphore.wait(timeout: .now() + timeout + 5) == .timedOut {
            task.cancel()
            throw ProfileSubscriptionError.transport(L10n.t("The subscription request timed out."))
        }
        return try delegate.result()
    }
}

private final class ProfileSubscriptionFetchDelegate: NSObject, URLSessionDataDelegate {
    let semaphore = DispatchSemaphore(value: 0)
    private let maxBytes: Int
    private let lock = NSLock()
    private var response: HTTPURLResponse?
    private var body = Data()
    private var tooLarge = false
    private var failure: Error?
    private var finished = false

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.allow)
            return
        }
        if http.expectedContentLength > Int64(maxBytes) {
            lock.lock()
            tooLarge = true
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        lock.lock()
        self.response = http
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let over = body.count + data.count > maxBytes
        if over {
            tooLarge = true
        } else {
            body.append(data)
        }
        lock.unlock()
        if over { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let shouldSignal = !finished
        finished = true
        if failure == nil, let error = error, !tooLarge { failure = error }
        lock.unlock()
        if shouldSignal { semaphore.signal() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if let scheme = request.url?.scheme?.lowercased(), scheme == "https" {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }

    func result() throws -> ProfileSubscriptionHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        if tooLarge { throw ProfileSubscriptionError.responseTooLarge }
        if let failure = failure {
            throw ProfileSubscriptionError.transport(Self.transportMessage(for: failure))
        }
        guard let response = response else {
            throw ProfileSubscriptionError.transport(L10n.t("The subscription server could not be reached."))
        }
        return ProfileSubscriptionHTTPResponse(
            statusCode: response.statusCode,
            headers: response.allHeaderFields.reduce(into: [String: String]()) { out, pair in
                out["\(pair.key)"] = "\(pair.value)"
            },
            body: body)
    }

    private static func transportMessage(for error: Error) -> String {
        guard let urlError = error as? URLError else {
            return L10n.t("The subscription request failed.")
        }
        switch urlError.code {
        case .timedOut:
            return L10n.t("The subscription request timed out.")
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed:
            return L10n.t("The subscription server could not be reached.")
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot, .secureConnectionFailed:
            return L10n.t("The secure connection to the subscription server failed.")
        default:
            return L10n.t("The subscription request failed.")
        }
    }
}
