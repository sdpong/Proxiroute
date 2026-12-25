import Foundation

// WP03: one read-only diagnosis of the app, and a redacted bundle of what it found.
//
// The doctor takes facts that the caller has already read - the state of the
// extension, the helper, the DNS proxy entry, the local listener, the profile
// check and the update channel - and turns them into checks with a severity
// and a suggestion a person can act on.
//
// Nothing in this file touches the system: no preferences, no sockets, no
// network, no files except the bundle that `write` is told to write. That is
// what makes the whole of it testable without an installed app.
//
// The bundle is the only thing that leaves the machine. It is built from the
// fixed keys of `DiagnosticsReport` (there is no dictionary of facts in it),
// and every free-form string is passed through `DiagnosticsRedactor` before
// it is encoded, so a string that was handed in by mistake does not carry a
// password, a host name, an address, a path or a query string out.

// MARK: - the data of a report

enum DiagnosticSeverity: String, Codable, Equatable {
    case ok
    case warning
    case error
    case unknown
}

struct DiagnosticCheck: Codable, Equatable {
    let id: String
    let title: String
    let severity: DiagnosticSeverity
    let detail: String
    let suggestion: String
}

struct DiagnosticsSummary: Codable, Equatable {
    let ok: Int
    let warning: Int
    let error: Int
    let unknown: Int

    // The counts are always made from the checks themselves, so a summary
    // can never disagree with the list beside it.
    static func counts(_ checks: [DiagnosticCheck]) -> DiagnosticsSummary {
        var ok = 0
        var warning = 0
        var error = 0
        var unknown = 0
        for check in checks {
            switch check.severity {
            case .ok: ok += 1
            case .warning: warning += 1
            case .error: error += 1
            case .unknown: unknown += 1
            }
        }
        return DiagnosticsSummary(ok: ok, warning: warning, error: error, unknown: unknown)
    }
}

struct DiagnosticsReport: Codable, Equatable {
    let generatedAt: String
    let appVersion: String
    let build: String
    let osVersion: String
    let checks: [DiagnosticCheck]
    let summary: DiagnosticsSummary
}

// The state of the one DNS proxy slot of macOS, as the app can see it.
enum DNSProxyEntry: String, Codable, Equatable {
    // the entry of this app is in the system and it is on
    case oursOn = "ours-on"
    // the entry of this app is in the system and it is off
    case oursOff = "ours-off"
    // another app holds the slot
    case otherApp = "other-app"
    // the system did not say
    case unknown = "unknown"
}

// The facts the doctor reads. Everything is optional on purpose: a fact that
// could not be read is "unknown", and that is a different answer from "no".
// None of these fields is ever encoded into the bundle.
struct DiagnosticsFacts: Codable, Equatable {
    var appVersion: String? = nil
    var appBuild: String? = nil
    var osVersion: String? = nil

    // the system extension
    var extensionInstalled: Bool? = nil
    var extensionApproved: Bool? = nil
    var extensionVersion: String? = nil
    var bundledExtensionVersion: String? = nil
    var staleExtensionRecords: Int? = nil

    // the helper of the gateway mode
    var helperInstalled: Bool? = nil
    var helperRunning: Bool? = nil

    // the DNS proxy entry
    var dnsProxyEnabled: Bool? = nil
    var dnsEntry: DNSProxyEntry? = nil
    var dnsEntryOnHold: Bool? = nil

    // the running mode, the local listener and the gateway
    var runtimeMode: String? = nil
    var launchOrigin: String? = nil
    var localProxyServerEnabled: Bool? = nil
    var localProxyPortInUse: Bool? = nil
    var gatewayEnabled: Bool? = nil
    var gatewayRunning: Bool? = nil

    // the active profile: counts and validation results, never its contents
    var profileReadable: Bool? = nil
    var profileErrorCount: Int? = nil
    var profileWarningCount: Int? = nil
    var proxyCount: Int? = nil
    var ruleCount: Int? = nil
    var chainCount: Int? = nil

    // the build: signature, shared container and the unified log
    var developerSigned: Bool? = nil
    var sharedContainerReachable: Bool? = nil
    var unifiedLogReadable: Bool? = nil

    // the update channel: whether it is HTTPS and whether it answered
    var updateChannelSecure: Bool? = nil
    var updateChannelReachable: Bool? = nil
}

// MARK: - the checks

// Pure logic: facts in, report out. Nothing is read and nothing is changed here.
enum DiagnosticsDoctor {

    static func evaluate(_ facts: DiagnosticsFacts, now: Date = Date()) -> DiagnosticsReport {
        let checks = [
            extensionInstalled(facts),
            extensionApproval(facts),
            helperState(facts),
            dnsEntry(facts),
            ports(facts),
            profile(facts),
            signature(facts),
            updateChannel(facts),
            runningMode(facts)
        ]
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return DiagnosticsReport(
            generatedAt: formatter.string(from: now),
            appVersion: safeMeta(facts.appVersion),
            build: safeMeta(facts.appBuild),
            osVersion: safeMeta(facts.osVersion),
            checks: checks,
            summary: DiagnosticsSummary.counts(checks)
        )
    }

    private static func safeMeta(_ value: String?) -> String {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return "unknown" }
        return value
    }

    private static func extensionInstalled(_ facts: DiagnosticsFacts) -> DiagnosticCheck {
        let id = "extension.installed"
        let title = "System extension"
        guard let installed = facts.extensionInstalled else {
            return DiagnosticCheck(id: id, title: title, severity: .unknown,
                detail: "The installation state of the system extension is not known.",
                suggestion: "Start the tunnel once, or check the system extension in System Settings > General > Login Items & Extensions, then run the diagnosis again.")
        }
        if !installed {
            return DiagnosticCheck(id: id, title: title, severity: .error,
                detail: "The system extension is not installed.",
                suggestion: "Start the tunnel once and approve ProxiRoute in System Settings > Privacy & Security, then run the diagnosis again.")
        }
        let stale = max(0, facts.staleExtensionRecords ?? 0)
        let installedVersion = facts.extensionVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bundledVersion = facts.bundledExtensionVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !installedVersion.isEmpty, !bundledVersion.isEmpty, installedVersion != bundledVersion {
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "The extension in the system is version \(installedVersion), while this build carries version \(bundledVersion).",
                suggestion: "Take out older ProxiRoute extensions in Options, then start the tunnel so the extension of this build is installed.")
        }
        if stale > 0 {
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "The system extension is installed, and \(stale) stale record(s) of an older build are still registered.",
                suggestion: "Take out older ProxiRoute extensions in Options, then start the tunnel again.")
        }
        return DiagnosticCheck(id: id, title: title, severity: .ok,
            detail: "The system extension is installed and matches this build.",
            suggestion: "No action needed.")
    }

    private static func extensionApproval(_ facts: DiagnosticsFacts) -> DiagnosticCheck {
        let id = "extension.approval"
        let title = "Extension approval"
        guard let approved = facts.extensionApproved else {
            return DiagnosticCheck(id: id, title: title, severity: .unknown,
                detail: "Whether the system extension is approved is not known.",
                suggestion: "Open System Settings > Privacy & Security and check that ProxiRoute is allowed, then run the diagnosis again.")
        }
        if !approved {
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "The system extension is waiting for approval.",
                suggestion: "Open System Settings > Privacy & Security and allow ProxiRoute, then start the tunnel again.")
        }
        return DiagnosticCheck(id: id, title: title, severity: .ok,
            detail: "The system extension is approved.",
            suggestion: "No action needed.")
    }

    private static func helperState(_ facts: DiagnosticsFacts) -> DiagnosticCheck {
        let id = "helper.state"
        let title = "Gateway helper"
        let gatewayWanted = facts.gatewayEnabled == true || facts.runtimeMode == "gateway"
        guard let installed = facts.helperInstalled else {
            return DiagnosticCheck(id: id, title: title, severity: .unknown,
                detail: "Whether the helper of the gateway mode is installed is not known.",
                suggestion: "Open Settings > Helper of the Gateway Mode to check the helper, then run the diagnosis again.")
        }
        if !installed {
            if gatewayWanted {
                return DiagnosticCheck(id: id, title: title, severity: .error,
                    detail: "The gateway mode is on, but the helper of the gateway mode is not installed.",
                    suggestion: "Install the helper in Settings > Helper of the Gateway Mode, or turn the gateway mode off.")
            }
            return DiagnosticCheck(id: id, title: title, severity: .ok,
                detail: "The helper of the gateway mode is not installed. The gateway mode is not in use, and the tunnel does not need it.",
                suggestion: "Install the helper in Settings if the gateway mode or the IPv6 resolver handling is wanted.")
        }
        guard let running = facts.helperRunning else {
            return DiagnosticCheck(id: id, title: title, severity: .unknown,
                detail: "The helper of the gateway mode is installed, but whether it answers is not known.",
                suggestion: "Open Settings > Helper of the Gateway Mode and check its state.")
        }
        if !running {
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "The helper of the gateway mode is installed but does not answer.",
                suggestion: "Reinstall the helper in Settings > Helper of the Gateway Mode and check that its launch daemon is loaded.")
        }
        return DiagnosticCheck(id: id, title: title, severity: .ok,
            detail: "The helper of the gateway mode is installed and answers.",
            suggestion: "No action needed.")
    }

    private static func dnsEntry(_ facts: DiagnosticsFacts) -> DiagnosticCheck {
        let id = "dns.entry"
        let title = "DNS proxy entry"
        let dnsWanted = facts.dnsProxyEnabled ?? true
        let entry = facts.dnsEntry ?? .unknown

        if !dnsWanted {
            if entry == .oursOn {
                return DiagnosticCheck(id: id, title: title, severity: .warning,
                    detail: "The DNS proxy entry of ProxiRoute is on, although DNS is disabled for this profile.",
                    suggestion: "Turn Enable DNS on for the profile, or restart the app so the entry is turned off.")
            }
            return DiagnosticCheck(id: id, title: title, severity: .ok,
                detail: "The DNS proxy is disabled for this profile.",
                suggestion: "Turn Enable DNS on if any rule names a host.")
        }

        switch entry {
        case .oursOn:
            if facts.dnsEntryOnHold == true {
                return DiagnosticCheck(id: id, title: title, severity: .warning,
                    detail: "The DNS proxy entry is on, but the app is holding the provider off because the machine could not resolve a name.",
                    suggestion: "Wait for the app to give the provider another chance; if it does not come back, run the command line option --bring-the-dns-proxy-back.")
            }
            return DiagnosticCheck(id: id, title: title, severity: .ok,
                detail: "The DNS proxy entry of ProxiRoute is on.",
                suggestion: "No action needed.")
        case .oursOff:
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "The DNS proxy entry of ProxiRoute is off.",
                suggestion: "Start the tunnel so the app writes the entry, or turn Enable DNS off and on again.")
        case .otherApp:
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "Another app holds the single DNS proxy slot of macOS.",
                suggestion: "Remove or quit the other DNS proxy app in System Settings > Network > DNS, then start the tunnel again.")
        case .unknown:
            return DiagnosticCheck(id: id, title: title, severity: .unknown,
                detail: "The state of the DNS proxy entry could not be read.",
                suggestion: "Run the diagnosis again; if the system keeps silent, restart the app.")
        }
    }

    private static func ports(_ facts: DiagnosticsFacts) -> DiagnosticCheck {
        let id = "ports.local-listener"
        let title = "Local proxy port"
        guard let serverOn = facts.localProxyServerEnabled else {
            return DiagnosticCheck(id: id, title: title, severity: .unknown,
                detail: "Whether the built-in proxy server is on is not known.",
                suggestion: "Open Settings > Proxy Server to check whether the server is on.")
        }
        if !serverOn {
            return DiagnosticCheck(id: id, title: title, severity: .ok,
                detail: "The built-in proxy server is off, so it holds no port.",
                suggestion: "No action needed.")
        }
        guard let inUse = facts.localProxyPortInUse else {
            return DiagnosticCheck(id: id, title: title, severity: .unknown,
                detail: "The port of the built-in proxy server could not be checked.",
                suggestion: "Run the diagnosis again, or choose another port in Settings > Proxy Server.")
        }
        if inUse {
            return DiagnosticCheck(id: id, title: title, severity: .error,
                detail: "The port configured for the built-in proxy server is already in use by another process.",
                suggestion: "Choose another port in Settings > Proxy Server, or stop the process that holds the port.")
        }
        return DiagnosticCheck(id: id, title: title, severity: .ok,
            detail: "The port configured for the built-in proxy server is free.",
            suggestion: "No action needed.")
    }

    private static func profile(_ facts: DiagnosticsFacts) -> DiagnosticCheck {
        let id = "profile.validation"
        let title = "Profile validation"
        if facts.profileReadable == false {
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "No saved profile could be read.",
                suggestion: "Open the ProxiRoute app once to create the default profile, then run the diagnosis again.")
        }
        guard facts.profileErrorCount != nil || facts.profileWarningCount != nil else {
            return DiagnosticCheck(id: id, title: title, severity: .unknown,
                detail: "The active profile was not checked.",
                suggestion: "Open the app with a saved profile and run the diagnosis again.")
        }
        let errors = max(0, facts.profileErrorCount ?? 0)
        let warnings = max(0, facts.profileWarningCount ?? 0)
        if errors > 0 {
            return DiagnosticCheck(id: id, title: title, severity: .error,
                detail: "The active profile has \(errors) validation error(s) and \(warnings) warning(s).",
                suggestion: "Fix the proxy entries and rules in Proxy Settings and Proxy Rules, then run the diagnosis again.")
        }
        if warnings > 0 {
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "The active profile has no errors and \(warnings) warning(s).",
                suggestion: "Review the warnings in Proxy Rules; the profile still loads.")
        }
        let proxies = max(0, facts.proxyCount ?? 0)
        let rules = max(0, facts.ruleCount ?? 0)
        let chains = max(0, facts.chainCount ?? 0)
        return DiagnosticCheck(id: id, title: title, severity: .ok,
            detail: "The active profile is valid: \(proxies) proxy server(s), \(rules) rule(s) and \(chains) chain(s).",
            suggestion: "No action needed.")
    }

    private static func signature(_ facts: DiagnosticsFacts) -> DiagnosticCheck {
        let id = "signature.build"
        let title = "Build signature"
        guard let signed = facts.developerSigned else {
            return DiagnosticCheck(id: id, title: title, severity: .unknown,
                detail: "The signature of this build is not known.",
                suggestion: "Run the app from its bundle so the signature can be read.")
        }
        if !signed {
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "This build is signed ad hoc and carries no team id. macOS refuses the provider channel, the shared container and the running switches for such a build; traffic is still proxied.",
                suggestion: "Sign the app with a Developer ID certificate and a provisioning profile to get the provider channel and the shared container.")
        }
        if facts.sharedContainerReachable == false {
            return DiagnosticCheck(id: id, title: title, severity: .error,
                detail: "The build is signed by a developer, but the shared container it declares cannot be reached.",
                suggestion: "Check the App Group entitlement in the provisioning profile and sign the app again.")
        }
        if facts.unifiedLogReadable == false {
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "The build is signed by a developer, and the unified log cannot be read from this app.",
                suggestion: "Run the app outside a sandbox, or read the log of the extension in the Console app.")
        }
        return DiagnosticCheck(id: id, title: title, severity: .ok,
            detail: "The build is signed by a developer and the shared container is reachable.",
            suggestion: "No action needed.")
    }

    private static func updateChannel(_ facts: DiagnosticsFacts) -> DiagnosticCheck {
        let id = "update.channel"
        let title = "Update channel"
        if let secure = facts.updateChannelSecure, !secure {
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "The update manifest is not fetched over HTTPS.",
                suggestion: "Use a release channel that serves the update manifest over HTTPS.")
        }
        if facts.updateChannelReachable == false {
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: "The update channel could not be reached. Proxying is not affected by this.",
                suggestion: "Check the network or firewall for the update host; updating is optional.")
        }
        if facts.updateChannelSecure == nil && facts.updateChannelReachable == nil {
            return DiagnosticCheck(id: id, title: title, severity: .unknown,
                detail: "The update channel was not checked.",
                suggestion: "Check for updates in the app menu to test the update channel.")
        }
        let secureText = facts.updateChannelSecure == true ? "The update channel uses HTTPS." : "The update channel is configured."
        let reachText = facts.updateChannelReachable == true ? " It answered the last check." : ""
        return DiagnosticCheck(id: id, title: title, severity: .ok,
            detail: secureText + reachText,
            suggestion: "No action needed.")
    }

    private static func runningMode(_ facts: DiagnosticsFacts) -> DiagnosticCheck {
        let id = "runtime.mode"
        let title = "Running mode"
        guard let mode = facts.runtimeMode?.trimmingCharacters(in: .whitespacesAndNewlines), !mode.isEmpty else {
            return DiagnosticCheck(id: id, title: title, severity: .unknown,
                detail: "The running mode is not known.",
                suggestion: "Open Settings > Running Mode to check the mode.")
        }
        var parts = ["Running mode: \(mode)"]
        if let origin = facts.launchOrigin, !origin.isEmpty { parts.append("launched: \(origin)") }
        if let server = facts.localProxyServerEnabled { parts.append("proxy server: \(server ? "on" : "off")") }
        if let gateway = facts.gatewayEnabled { parts.append("gateway: \(gateway ? "on" : "off")") }
        let detail = parts.joined(separator: "; ") + "."
        if facts.gatewayEnabled == true && facts.gatewayRunning == false {
            return DiagnosticCheck(id: id, title: title, severity: .warning,
                detail: detail,
                suggestion: "Check the helper and the network interface in Settings > Gateway.")
        }
        return DiagnosticCheck(id: id, title: title, severity: .ok,
            detail: detail,
            suggestion: "No action needed.")
    }
}

// MARK: - redaction

// Everything that leaves the app in a bundle goes through here.
//
// The redactor is a denylist of shapes (credentials by key or by pattern, URLs
// and their query strings, e-mail addresses, IP addresses, host:port pairs,
// host names and paths) applied to every free-form string. It is called again
// on the whole report when the bundle is encoded, so even a detail that was
// handed to the report by mistake is cleaned before it is written.
enum DiagnosticsRedactor {

    static let placeholder = "[redacted]"

    static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = text
        // one line, no control characters: a report line is a line of text
        out = out.replacingOccurrences(of: "\r", with: " ")
        out = out.replacingOccurrences(of: "\n", with: " ")
        out = out.replacingOccurrences(of: "\t", with: " ")
        // complete URLs, with their scheme, host, path and query string
        out = replacing("[A-Za-z][A-Za-z0-9+.-]*://[^\\s\"'<>]+", in: out, with: "[url]")
        // a query string that was left without its URL
        out = replacing("\\?[^\\s\"'<>]*[=&][^\\s\"'<>]*", in: out, with: "[url]")
        // an authorization header that uses a scheme and a bare token
        out = replacing("(?i)\\b(?:bearer|basic)\\s+[A-Za-z0-9._~+/=-]+", in: out, with: placeholder)
        // credentials that are written as key = value or key: value
        let keys = "password|passwd|passphrase|pwd|pass|secret|token|access[_-]?token|refresh[_-]?token|api[_-]?key|apikey|credentialref|credentials|credential|username|user|login|account|authorization|cookie|session|email"
        out = replacing("(?i)\\b(?:\(keys))\\b\\s*[:=]\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s,;]+)", in: out, with: placeholder)
        // endpoints that are written as key = value
        out = replacing("(?i)\\b(?:proxyhost|proxy_host|hostname|host|server|proxy|address|port)\\b\\s*=\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s,;]+)", in: out, with: placeholder)
        // e-mail addresses
        out = replacing("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", in: out, with: placeholder)
        // a host and a port: a dotted host name, localhost, an IPv4 or a bracketed IPv6
        out = replacing("(?i)(?<![A-Za-z0-9])(?:[A-Za-z][A-Za-z0-9-]*(?:\\.[A-Za-z0-9-]+)+|localhost|(?:[0-9]{1,3}\\.){3}[0-9]{1,3}|\\[[0-9A-Fa-f:]+\\]):[0-9]{1,5}\\b", in: out, with: "[endpoint]")
        // IPv4 addresses
        out = replacing("\\b(?:(?:25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])\\.){3}(?:25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])\\b", in: out, with: "[ip]")
        // IPv6 addresses, with and without the compressed form
        out = replacing("\\b(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}\\b", in: out, with: "[ip]")
        out = replacing("\\b(?:[0-9A-Fa-f]{1,4}:){1,7}:(?:[0-9A-Fa-f]{1,4})?\\b", in: out, with: "[ip]")
        out = replacing("(?<![0-9A-Fa-f:])::(?:[0-9A-Fa-f]{1,4}:){0,6}[0-9A-Fa-f]{0,4}(?![0-9A-Fa-f:])", in: out, with: "[ip]")
        // a host name that stands on its own
        out = replacing("\\b(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\.)+[A-Za-z]{2,24}\\b", in: out, with: "[host]")
        // paths: a home folder or any absolute path
        out = replacing("(?<![A-Za-z0-9_])/(?:[A-Za-z0-9._-]+/)+[A-Za-z0-9._-]*", in: out, with: "[path]")
        // any sensitive word that is left in prose
        out = replacing("(?i)\\b(?:password|passwd|passphrase|pwd|secret|token|api[_-]?key|apikey|credentialref|credentials|credential|username|user|email|cookie|session|authorization|auth)\\b", in: out, with: placeholder)
        // whitespace is normalized, and a very long detail is cut
        out = out.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        if out.count > 1200 { out = String(out.prefix(1200)) }
        return out
    }

    // Rebuilds a report so that only the fixed fields exist and every string
    // in it has been through `redact`. The summary is counted again from the
    // cleaned checks.
    static func sanitize(_ report: DiagnosticsReport) -> DiagnosticsReport {
        let checks = report.checks.map { check -> DiagnosticCheck in
            DiagnosticCheck(
                id: stableID(check.id),
                title: redact(check.title),
                severity: check.severity,
                detail: redact(check.detail),
                suggestion: redact(check.suggestion)
            )
        }
        return DiagnosticsReport(
            generatedAt: redact(report.generatedAt),
            appVersion: redact(report.appVersion),
            build: redact(report.build),
            osVersion: redact(report.osVersion),
            checks: checks,
            summary: DiagnosticsSummary.counts(checks)
        )
    }

    // A check id is a stable key, not a sentence: only the characters of a
    // key are kept, and an id that names something sensitive is not kept at
    // all, so nothing can be hidden in an id.
    private static func stableID(_ id: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        let cleaned = String(id.filter { allowed.contains($0) }.prefix(64))
        let sensitive = ["password", "passwd", "secret", "token", "user", "credential", "email"]
        let lower = cleaned.lowercased()
        if cleaned.isEmpty || sensitive.contains(where: { lower.contains($0) }) { return "check" }
        return cleaned
    }

    private static func replacing(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}

// MARK: - the bundle

// The file that is saved. It carries a manifest and the checks of the report,
// and nothing else: no facts, no profile and no configuration.
enum DiagnosticsBundle {

    static let format = "proxiroute-diagnostics"
    static let version = 1

    struct Manifest: Codable, Equatable {
        let format: String
        let version: Int
        let generatedAt: String
        let appVersion: String
        let build: String
        let osVersion: String
        let summary: DiagnosticsSummary
    }

    struct Document: Codable, Equatable {
        let manifest: Manifest
        let checks: [DiagnosticCheck]
    }

    static func document(for report: DiagnosticsReport) -> Document {
        let safe = DiagnosticsRedactor.sanitize(report)
        return Document(
            manifest: Manifest(
                format: format,
                version: version,
                generatedAt: safe.generatedAt,
                appVersion: safe.appVersion,
                build: safe.build,
                osVersion: safe.osVersion,
                summary: DiagnosticsSummary.counts(safe.checks)
            ),
            checks: safe.checks
        )
    }

    static func encode(report: DiagnosticsReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document(for: report))
    }

    static func decode(_ data: Data) throws -> Document {
        return try JSONDecoder().decode(Document.self, from: data)
    }

    // Writes the bundle with one atomic write, so a reader never sees half a
    // file. The parent folder has to exist: the save panel and the caller of
    // the command line choose a place that does.
    static func write(report: DiagnosticsReport, to url: URL) throws {
        let data = try encode(report: report)
        try data.write(to: url, options: .atomic)
    }
}
