import Foundation
import CFNetwork
import Darwin

// The HTTP parsing of the WLOC proxy.
enum WLocProxyHTTP {

    struct ConnectTarget: Equatable {
        let host: String
        let port: Int
    }

    struct RequestHead: Equatable {
        let method: String
        let path: String
        let headers: [String: String]
    }

    static func parseConnectRequest(_ data: Data) -> ConnectTarget? {
        guard let headerRange = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = data.subdata(in: data.startIndex..<headerRange.lowerBound)
        let text = String(decoding: head, as: UTF8.self)
        guard let firstLine = text.components(separatedBy: "\r\n").first else { return nil }
        let parts = firstLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            .map(String.init)
        guard parts.count >= 2, parts[0].uppercased() == "CONNECT" else { return nil }
        let target = parts[1]
        var hostPart = target
        var portPart: String?
        if target.hasPrefix("[") {
            guard let closing = target.firstIndex(of: "]") else { return nil }
            hostPart = String(target[target.index(after: target.startIndex)..<closing])
            let rest = target[target.index(after: closing)...]
            if rest.hasPrefix(":") { portPart = String(rest.dropFirst()) }
        } else if let colon = target.lastIndex(of: ":") {
            hostPart = String(target[..<colon])
            portPart = String(target[target.index(after: colon)...])
        }
        guard let host = WLocProtocol.normalizeHost(hostPart) else { return nil }
        let port: Int
        if let portPart {
            guard let parsed = Int(portPart), (1...65535).contains(parsed) else { return nil }
            port = parsed
        } else {
            port = 443
        }
        return ConnectTarget(host: host, port: port)
    }

    static func parseRequestHead(_ data: Data) -> RequestHead? {
        guard let headerRange = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = data.subdata(in: data.startIndex..<headerRange.lowerBound)
        let text = String(decoding: head, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        guard let firstLine = lines.first else { return nil }
        let parts = firstLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            .map(String.init)
        guard parts.count >= 2 else { return nil }
        let method = parts[0].uppercased()
        guard method.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else {
            return nil
        }
        var path = parts[1]
        if let scheme = path.range(of: "://") {
            let afterScheme = path[scheme.upperBound...]
            if let slash = afterScheme.firstIndex(of: "/") {
                path = String(afterScheme[slash...])
            } else {
                path = "/"
            }
        }
        guard path.hasPrefix("/") else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let field = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: separator)...])
                .trimmingCharacters(in: .whitespaces)
            if !field.isEmpty { headers[field] = value }
        }
        return RequestHead(method: method, path: path, headers: headers)
    }

    static func headerValue(_ name: String, in headers: [String: String]) -> String? {
        let wanted = name.lowercased()
        return headers.first { $0.key.lowercased() == wanted }?.value
    }

    private static func reason(for statusCode: Int) -> String {
        switch statusCode {
        case 200: return "OK"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 502: return "Bad Gateway"
        default: return HTTPURLResponse.localizedString(forStatusCode: statusCode)
        }
    }

    static func response(statusCode: Int, headers: [String: String], body: Data) -> Data {
        let reason = WLocProxyHTTP.reason(for: statusCode)
        var text = "HTTP/1.1 \(statusCode) \(reason)\r\n"
        for key in headers.keys.sorted() {
            let lower = key.lowercased()
            if lower == "content-length" || lower == "transfer-encoding"
                || lower == "connection" || lower == "content-encoding" {
                continue
            }
            if let value = headers[key] {
                text += "\(key): \(value)\r\n"
            }
        }
        text += "Content-Length: \(body.count)\r\n"
        text += "Connection: close\r\n\r\n"
        var output = Data(text.utf8)
        output.append(body)
        return output
    }
}

// The upstream proxy of a WLOC host, as the WLOC tunnel needs it.
struct WLocUpstreamProxy {
    let type: String
    let host: String
    let port: Int
}

// What the local proxy server needs to intercept the WLOC HTTPS requests.
struct WLocProxyConfiguration {
    let hosts: [String]
    let tlsCertificates: [Any]
    let location: WLocLockedLocation?
    let portal: WLocPortalContent
    // The upstream proxy chosen for a WLOC host, or nil when the request
    // goes straight out. The local proxy server sets this from its own
    // "The Way Out" setting, so a forwarded WLOC request follows the same
    // route as the rest of the traffic of the phone.
    var upstreamProxy: ((String) -> WLocUpstreamProxy?)? = nil
}

// Terminates TLS for one CONNECT connection that was accepted by the local
// proxy server and answers the WLOC request or forwards it upstream.
//
// The caller owns the socket: the streams do not close the native socket,
// and LocalProxyServer closes the descriptor when the connection is over.
final class WLocProxyTunnel {

    private let configuration: WLocProxyConfiguration

    init(configuration: WLocProxyConfiguration) {
        self.configuration = configuration
    }

    func handle(clientFD: Int32, host: String) {
        var readRef: Unmanaged<CFReadStream>?
        var writeRef: Unmanaged<CFWriteStream>?
        CFStreamCreatePairWithSocket(kCFAllocatorDefault, clientFD, &readRef, &writeRef)
        guard let cfRead = readRef?.takeRetainedValue(),
              let cfWrite = writeRef?.takeRetainedValue() else {
            return
        }
        let closeKey = CFStreamPropertyKey(rawValue: kCFStreamPropertyShouldCloseNativeSocket)
        let sslKey = CFStreamPropertyKey(rawValue: kCFStreamPropertySSLSettings)
        CFReadStreamSetProperty(cfRead, closeKey, kCFBooleanFalse)
        CFWriteStreamSetProperty(cfWrite, closeKey, kCFBooleanFalse)
        let sslSettings = [
            kCFStreamSSLIsServer as String: true,
            kCFStreamSSLCertificates as String: configuration.tlsCertificates
        ] as CFDictionary
        CFReadStreamSetProperty(cfRead, sslKey, sslSettings)
        CFWriteStreamSetProperty(cfWrite, sslKey, sslSettings)

        let readOpen = CFReadStreamOpen(cfRead)
        let writeOpen = CFWriteStreamOpen(cfWrite)
        guard readOpen, writeOpen else {
            if readOpen { CFReadStreamClose(cfRead) }
            if writeOpen { CFWriteStreamClose(cfWrite) }
            return
        }
        let input = cfRead as InputStream
        let output = cfWrite as OutputStream
        defer {
            input.close()
            output.close()
        }
        handleTLSRequest(input: input, output: output, host: host)
    }

    private func handleTLSRequest(input: InputStream, output: OutputStream, host: String) {
        guard let buffer = readUntil(input, marker: Data("\r\n\r\n".utf8), limit: 256 * 1024),
              let delimiter = buffer.range(of: Data("\r\n\r\n".utf8)),
              let parsed = WLocProxyHTTP.parseRequestHead(buffer) else {
            return
        }
        let lengthText = WLocProxyHTTP.headerValue("Content-Length", in: parsed.headers) ?? "0"
        guard let contentLength = Int(lengthText.trimmingCharacters(in: .whitespaces)),
              contentLength >= 0, contentLength <= 16 * 1024 * 1024 else {
            return
        }
        var body = Data(buffer[delimiter.upperBound..<buffer.endIndex])
        if body.count < contentLength {
            guard let rest = readExact(input, count: contentLength - body.count) else { return }
            body.append(rest)
        } else if body.count > contentLength {
            body = body.prefix(contentLength)
        }

        if parsed.method == "POST",
           WLocProtocol.isWLocPath(parsed.path),
           let location = configuration.location,
           let synthetic = try? WLocResponseBuilder.buildResponseBody(fromRequestBody: body,
                                                                       location: location) {
            let response = WLocProxyHTTP.response(
                statusCode: 200,
                headers: ["Content-Type": "application/x-www-form-urlencoded"],
                body: synthetic)
            _ = writeAll(output, response)
            return
        }

        guard let upstream = performUpstreamRequest(parsed, body: body, host: host) else {
            let response = WLocProxyHTTP.response(
                statusCode: 502,
                headers: ["Content-Type": "text/plain; charset=utf-8"],
                body: Data("Bad Gateway\n".utf8))
            _ = writeAll(output, response)
            return
        }
        let response = WLocProxyHTTP.response(statusCode: upstream.statusCode,
                                              headers: upstream.headers,
                                              body: upstream.body)
        _ = writeAll(output, response)
    }

    private func performUpstreamRequest(_ parsed: WLocProxyHTTP.RequestHead,
                                        body: Data,
                                        host: String) -> WLocUpstreamResponse? {
        guard let url = URL(string: "https://\(host)\(parsed.path)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = parsed.method
        request.httpBody = body.isEmpty ? nil : body
        request.timeoutInterval = 15
        for (field, value) in parsed.headers {
            let lower = field.lowercased()
            if lower == "host" || lower == "connection" || lower == "proxy-connection"
                || lower == "content-length" || lower == "accept-encoding" {
                continue
            }
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.setValue(host, forHTTPHeaderField: "Host")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        let config = URLSessionConfiguration.ephemeral
        var proxyDictionary: [AnyHashable: Any] = [:]
        if let endpoint = configuration.upstreamProxy?(host) {
            switch endpoint.type.lowercased() {
            case "socks5":
                proxyDictionary[kCFNetworkProxiesSOCKSEnable as String] = 1
                proxyDictionary[kCFNetworkProxiesSOCKSProxy as String] = endpoint.host
                proxyDictionary[kCFNetworkProxiesSOCKSPort as String] = endpoint.port
            case "http", "https":
                proxyDictionary[kCFNetworkProxiesHTTPSEnable as String] = 1
                proxyDictionary[kCFNetworkProxiesHTTPSProxy as String] = endpoint.host
                proxyDictionary[kCFNetworkProxiesHTTPSPort as String] = endpoint.port
            default:
                break
            }
        }
        config.connectionProxyDictionary = proxyDictionary
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        let semaphore = DispatchSemaphore(value: 0)
        let box = WLocUpstreamBox()
        session.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }
            guard error == nil, let http = response as? HTTPURLResponse else { return }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let field = key as? String {
                    headers[field] = "\(value)"
                }
            }
            box.set(WLocUpstreamResponse(statusCode: http.statusCode,
                                         headers: headers,
                                         body: data ?? Data()))
        }.resume()
        _ = semaphore.wait(timeout: .now() + 20)
        session.invalidateAndCancel()
        return box.get()
    }

    private func readUntil(_ stream: InputStream, marker: Data, limit: Int) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < limit {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
                if data.range(of: marker) != nil { return data }
            } else {
                return nil
            }
        }
        return nil
    }

    private func readExact(_ stream: InputStream, count: Int) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < count {
            let remaining = min(buffer.count, count - data.count)
            let read = stream.read(&buffer, maxLength: remaining)
            if read > 0 {
                data.append(contentsOf: buffer[0..<read])
            } else {
                return nil
            }
        }
        return data
    }

    private func writeAll(_ stream: OutputStream, _ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let written = stream.write(base.advanced(by: offset), maxLength: raw.count - offset)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }
}

private struct WLocUpstreamResponse {
    let statusCode: Int
    let headers: [String: String]
    let body: Data
}

private final class WLocUpstreamBox {
    private let lock = NSLock()
    private var stored: WLocUpstreamResponse?

    func set(_ response: WLocUpstreamResponse) {
        lock.lock()
        stored = response
        lock.unlock()
    }

    func get() -> WLocUpstreamResponse? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
