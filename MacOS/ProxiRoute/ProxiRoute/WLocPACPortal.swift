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

// The content that the portal serves for the WLOC PAC.
//
// The portal shares the listening socket of the virtual PAC server, so there
// is no second port. It serves only the PAC file and a short status page; the
// location interception is done by the Reloc2 relay.
struct WLocPortalContent {

    let pac: Data
    let portalPort: Int
    let relayAddress: String

    var statusPage: Data {
        let shownRelay = WLocPortalHTTP.escapeHTML(relayAddress)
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
        <p>This Mac runs the Reloc2 WLOC relay. On the iPhone, keep the Wi-Fi
        HTTP proxy on Automatic and use the PAC URL below. No root CA profile
        is needed; remove any old ProxiRoute WLOC root CA profile from the
        iPhone.</p>
        <ul>
        <li><a href="\(WLocProtocol.pacPath)">Download PAC file</a></li>
        </ul>
        <p>PAC portal port: <code>\(portalPort)</code>. WLOC relay:
        <code>\(shownRelay)</code>.</p>
        <p>Requires an iOS version before the CVE-2026-114015 fix
        (18.7.13 / 27.3.1 / 17.7.12). Use only with authorized test devices
        and networks. This does not change the carrier's E911 information or
        the real GPS position of the phone; do not rely on it for emergency
        calls.</p>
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
        case .notFound:
            return WLocPortalHTTP.response(
                status: "404 Not Found",
                contentType: "text/plain; charset=utf-8",
                body: Data("Not Found\n".utf8),
                headOnly: headOnly)
        }
    }
}
