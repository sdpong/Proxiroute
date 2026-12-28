import Foundation
import Darwin

// The WLOC protocol pieces that are shared by the local portal and the tests.
//
// The first phase serves the PAC file, the root certificate and the
// configuration profile of the certificate. The HTTPS proxy that answers the
// WLOC requests comes in a later phase; the PAC and the host list are already
// shaped for it so the configuration does not have to change again.
enum WLocProtocol {

    // The Apple location service hosts that the phone uses for WLOC. The
    // gateway project also lists gsp-ssl.ls.apple.com, so it is included.
    static let defaultHosts = [
        "gs-loc.apple.com",
        "gs-loc-cn.apple.com",
        "gsp-ssl.ls.apple.com"
    ]

    static let pacPath = "/wloc.pac"
    static let mobileConfigPath = "/wloc-ca.mobileconfig"
    static let caCertificatePath = "/wloc-ca.cer"
    static let wlocPath = "/clls/wloc"

    static let pacFileName = "ProxiRoute-WLoc.pac"
    static let mobileConfigFileName = "ProxiRoute-WLoc-Root-CA.mobileconfig"
    static let caCertificateFileName = "ProxiRoute-WLoc-Root-CA.cer"

    enum PortalRoute: Equatable {
        case status
        case pac
        case mobileConfig
        case caCertificate
        case notFound
    }

    // The path of a portal request, without its query string.
    static func route(forPath raw: String) -> PortalRoute {
        let path = raw.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? raw
        switch path {
        case "/", "/index.html":
            return .status
        case pacPath:
            return .pac
        case mobileConfigPath:
            return .mobileConfig
        case caCertificatePath:
            return .caCertificate
        default:
            return .notFound
        }
    }

    // Normalizes one host name, or says it is not a host name.
    //
    // Only letters, digits and hyphens in the labels are accepted, so a host
    // that is written into the PAC file cannot break out of its string.
    static func normalizeHost(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while text.hasSuffix(".") { text.removeLast() }
        guard !text.isEmpty, text.utf8.count <= 253 else { return nil }
        let labels = text.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return nil }
        for label in labels {
            guard isValidLabel(label) else { return nil }
        }
        return text
    }

    private static func isValidLabel(_ label: Substring) -> Bool {
        guard !label.isEmpty, label.utf8.count <= 63 else { return false }
        guard let first = label.unicodeScalars.first, let last = label.unicodeScalars.last else {
            return false
        }
        guard first.value != 45, last.value != 45 else { return false }
        for scalar in label.unicodeScalars {
            let value = scalar.value
            let isLetter = value >= 97 && value <= 122
            let isDigit = value >= 48 && value <= 57
            if !(isLetter || isDigit || value == 45) { return false }
        }
        return true
    }

    // Splits the text of the host field into host names.
    static func splitHosts(_ text: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;"))
        return text.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    // The valid host names of a list, normalized and without duplicates.
    static func normalizedHosts(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in raw {
            guard let host = normalizeHost(item), !seen.contains(host) else { continue }
            seen.insert(host)
            out.append(host)
        }
        return out
    }

    // The entries of a host list that are not host names.
    static func invalidHosts(in raw: [String]) -> [String] {
        var out: [String] = []
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if normalizeHost(trimmed) == nil {
                out.append(trimmed)
            }
        }
        return out
    }

    // The PAC file for the local HTTPS proxy.
    //
    // Every host that is not a WLOC host stays DIRECT. A WLOC host is sent to
    // the local proxy address, with DIRECT as the fallback: the proxy itself
    // is added in a later phase, and until then the phone still reaches the
    // service directly instead of losing its connection.
    static func pacScript(proxyHost: String, proxyPort: Int, hosts: [String]) -> String? {
        let proxy = proxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isProxyHost(proxy) else { return nil }
        guard (1...65535).contains(proxyPort) else { return nil }
        let hostList = normalizedHosts(hosts)
        guard !hostList.isEmpty else { return nil }
        let conditions = hostList.map { name in
            "host === \"\(name)\" || dnsDomainIs(host, \".\(name)\")"
        }.joined(separator: " ||\n        ")
        return """
        // Generated by ProxiRoute. Only the Apple WLOC hosts use the local
        // proxy; every other request and every proxy failure stays DIRECT.
        function FindProxyForURL(url, host) {
            host = host.toLowerCase();
            if (\(conditions)) {
                return "PROXY \(proxy):\(proxyPort); DIRECT";
            }
            return "DIRECT";
        }
        """
    }

    private static func isProxyHost(_ text: String) -> Bool {
        var storage = in_addr()
        if inet_pton(AF_INET, text, &storage) == 1 { return true }
        return normalizeHost(text) != nil
    }

    // Whether a CONNECT target or a Host header belongs to one of the WLOC
    // hosts. A subdomain is allowed just like the PAC file allows it.
    static func hostMatches(_ host: String, hosts: [String]) -> Bool {
        guard let name = normalizeHost(host) else { return false }
        return normalizedHosts(hosts).contains { allowed in
            name == allowed || name.hasSuffix("." + allowed)
        }
    }

    // Whether a request path is the WLOC endpoint.
    static func isWLocPath(_ path: String) -> Bool {
        let pure = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? path
        return pure == wlocPath
    }
}
