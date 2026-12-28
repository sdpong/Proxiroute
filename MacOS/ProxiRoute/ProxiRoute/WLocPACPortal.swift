import Foundation

// The small HTTP protocol of the portal.
enum WLocPortalHTTP {

    struct Request: Equatable {
        let method: String
        let path: String
    }

    static func parseRequest(_ head: Data) -> Request? {
        guard let lineEnd = head.range(of: Data("\r\n".utf8)) else { return nil }
        let lineData = head.subdata(in: head.startIndex..<lineEnd.lowerBound)
        let line = String(decoding: lineData, as: UTF8.self)
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            .map(String.init)
        guard parts.count >= 2 else { return nil }
        let method = parts[0].uppercased()
        let scalars = method.unicodeScalars
        guard !scalars.isEmpty, scalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else {
            return nil
        }
        let target = parts[1]
        guard target.hasPrefix("/") else { return nil }
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? target
        return Request(method: method, path: path)
    }

    static func response(status: String,
                         contentType: String,
                         body: Data,
                         headers: [String: String] = [:],
                         headOnly: Bool = false) -> Data {
        var text = "HTTP/1.1 \(status)\r\n"
        text += "Content-Type: \(contentType)\r\n"
        text += "Content-Length: \(body.count)\r\n"
        text += "Cache-Control: no-store\r\n"
        text += "X-Content-Type-Options: nosniff\r\n"
        text += "Connection: close\r\n"
        for key in headers.keys.sorted() {
            if let value = headers[key] {
                text += "\(key): \(value)\r\n"
            }
        }
        text += "\r\n"
        var out = Data(text.utf8)
        if !headOnly {
            out.append(body)
        }
        return out
    }

    static func escapeHTML(_ text: String) -> String {
        return text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// The content that the proxy server serves for the WLOC portal.
//
// The portal shares the listening socket of the local proxy server, so there
// is no second port. It only serves the PAC file, the root CA and the
// configuration profile.
struct WLocPortalContent {

    let pac: Data
    let mobileConfig: Data
    let certificate: Data
    let fingerprint: String
    let port: Int

    var statusPage: Data {
        let shownFingerprint = WLocPortalHTTP.escapeHTML(fingerprint)
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>ProxiRoute WLOC Portal</title>
        <style>
        body { font-family: -apple-system, sans-serif; margin: 24px; line-height: 1.5; }
        code { word-break: break-all; }
        li { margin: 8px 0; }
        </style>
        </head>
        <body>
        <h1>ProxiRoute WLOC Portal</h1>
        <p>Install the root CA first, then trust it on the phone in
        Settings &gt; General &gt; About &gt; Certificate Trust Settings.</p>
        <ul>
        <li><a href="\(WLocProtocol.mobileConfigPath)">Download root CA configuration profile</a></li>
        <li><a href="\(WLocProtocol.caCertificatePath)">Download root CA certificate (.cer)</a></li>
        <li><a href="\(WLocProtocol.pacPath)">Download PAC file</a></li>
        </ul>
        <p>Portal and proxy port: <code>\(port)</code>. The PAC uses this
        proxy server and only the WLOC requests are intercepted.</p>
        <p>Root CA SHA-256: <code>\(shownFingerprint)</code></p>
        <p>Use only with authorized test devices and networks. This does
        not change the carrier's E911 information or the real GPS position
        of the phone; do not rely on it for emergency calls.</p>
        </body>
        </html>
        """
        return Data(html.utf8)
    }

    func response(for request: WLocPortalHTTP.Request) -> Data {
        let headOnly = request.method == "HEAD"
        guard request.method == "GET" || headOnly else {
            return WLocPortalHTTP.response(
                status: "405 Method Not Allowed",
                contentType: "text/plain; charset=utf-8",
                body: Data("Method Not Allowed\n".utf8),
                headers: ["Allow": "GET, HEAD"],
                headOnly: headOnly)
        }
        switch WLocProtocol.route(forPath: request.path) {
        case .status:
            return WLocPortalHTTP.response(
                status: "200 OK",
                contentType: "text/html; charset=utf-8",
                body: statusPage,
                headOnly: headOnly)
        case .pac:
            return WLocPortalHTTP.response(
                status: "200 OK",
                contentType: "application/x-ns-proxy-autoconfig",
                body: pac,
                headers: ["Content-Disposition": "inline; filename=\"\(WLocProtocol.pacFileName)\""],
                headOnly: headOnly)
        case .mobileConfig:
            return WLocPortalHTTP.response(
                status: "200 OK",
                contentType: "application/x-apple-aspen-config",
                body: mobileConfig,
                headers: ["Content-Disposition": "attachment; filename=\"\(WLocProtocol.mobileConfigFileName)\""],
                headOnly: headOnly)
        case .caCertificate:
            return WLocPortalHTTP.response(
                status: "200 OK",
                contentType: "application/x-x509-ca-cert",
                body: certificate,
                headers: ["Content-Disposition": "attachment; filename=\"\(WLocProtocol.caCertificateFileName)\""],
                headOnly: headOnly)
        case .notFound:
            return WLocPortalHTTP.response(
                status: "404 Not Found",
                contentType: "text/plain; charset=utf-8",
                body: Data("Not Found\n".utf8),
                headOnly: headOnly)
        }
    }
}
