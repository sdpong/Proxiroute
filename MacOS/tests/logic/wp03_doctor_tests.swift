// WP03: the read-only diagnostics doctor, the redacted bundle and the
// `--doctor` command line option. Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("  FAIL \(name)")
    }
}

func check(_ report: DiagnosticsReport, _ id: String) -> DiagnosticCheck? {
    return report.checks.first { $0.id == id }
}

func severity(_ report: DiagnosticsReport, _ id: String) -> DiagnosticSeverity? {
    return check(report, id)?.severity
}

func healthyFacts() -> DiagnosticsFacts {
    var f = DiagnosticsFacts()
    f.appVersion = "1.2.3"
    f.appBuild = "158"
    f.osVersion = "macOS 27.3"
    f.extensionInstalled = true
    f.extensionApproved = true
    f.extensionVersion = "21"
    f.bundledExtensionVersion = "21"
    f.staleExtensionRecords = 0
    f.helperInstalled = true
    f.helperRunning = true
    f.dnsProxyEnabled = true
    f.dnsEntry = .oursOn
    f.dnsEntryOnHold = false
    f.runtimeMode = "local"
    f.launchOrigin = "by hand"
    f.localProxyServerEnabled = false
    f.localProxyPortInUse = false
    f.gatewayEnabled = false
    f.gatewayRunning = false
    f.profileReadable = true
    f.profileErrorCount = 0
    f.profileWarningCount = 0
    f.proxyCount = 2
    f.ruleCount = 3
    f.chainCount = 0
    f.developerSigned = true
    f.sharedContainerReachable = true
    f.unifiedLogReadable = true
    f.updateChannelSecure = true
    f.updateChannelReachable = true
    return f
}

// ---- the healthy report
let epoch = Date(timeIntervalSince1970: 0)
let healthyReport = DiagnosticsDoctor.evaluate(healthyFacts(), now: epoch)
t("a report has nine checks", healthyReport.checks.count == 9)
t("every check has a unique id", Set(healthyReport.checks.map { $0.id }).count == healthyReport.checks.count)
t("every check has a title, a detail and a suggestion",
  healthyReport.checks.allSatisfy { !$0.title.isEmpty && !$0.detail.isEmpty && !$0.suggestion.isEmpty })
t("the expected checks are there",
  Set(healthyReport.checks.map { $0.id }) == [
    "extension.installed", "extension.approval", "helper.state", "dns.entry",
    "ports.local-listener", "profile.validation", "signature.build",
    "update.channel", "runtime.mode"
  ])
t("a healthy machine has no error", healthyReport.summary.error == 0)
t("a healthy machine has no warning", healthyReport.summary.warning == 0)
t("a healthy machine has no unknown", healthyReport.summary.unknown == 0)
t("a healthy machine has nine ok checks", healthyReport.summary.ok == 9)
t("the summary is counted from the checks", healthyReport.summary == DiagnosticsSummary.counts(healthyReport.checks))
t("the metadata is carried", healthyReport.appVersion == "1.2.3" && healthyReport.build == "158" && healthyReport.osVersion == "macOS 27.3")
t("the generation time is ISO 8601", healthyReport.generatedAt == "1970-01-01T00:00:00Z")

// ---- an empty set of facts is all unknown and does not crash
let emptyReport = DiagnosticsDoctor.evaluate(DiagnosticsFacts(), now: epoch)
t("empty facts still give every check", emptyReport.checks.count == 9)
t("empty facts are reported as unknown", emptyReport.summary.unknown == 9 && emptyReport.summary.error == 0)
t("unknown facts still have a suggestion", emptyReport.checks.allSatisfy { !$0.suggestion.isEmpty })
t("missing metadata is named unknown", emptyReport.appVersion == "unknown" && emptyReport.build == "unknown" && emptyReport.osVersion == "unknown")

// ---- the system extension
var f = healthyFacts(); f.extensionInstalled = false
t("a missing extension is an error", severity(DiagnosticsDoctor.evaluate(f), "extension.installed") == .error)
t("a missing extension has a suggestion",
  !(check(DiagnosticsDoctor.evaluate(f), "extension.installed")?.suggestion.isEmpty ?? true))
f = healthyFacts(); f.extensionInstalled = nil
t("an unknown installation is unknown", severity(DiagnosticsDoctor.evaluate(f), "extension.installed") == .unknown)
f = healthyFacts(); f.extensionApproved = false
t("an unapproved extension is a warning", severity(DiagnosticsDoctor.evaluate(f), "extension.approval") == .warning)
f = healthyFacts(); f.extensionApproved = nil
t("an unknown approval is unknown", severity(DiagnosticsDoctor.evaluate(f), "extension.approval") == .unknown)
f = healthyFacts(); f.extensionVersion = "20"
t("an older installed extension is a warning", severity(DiagnosticsDoctor.evaluate(f), "extension.installed") == .warning)
f = healthyFacts(); f.staleExtensionRecords = 2
let staleReport = DiagnosticsDoctor.evaluate(f)
t("stale extension records are a warning", severity(staleReport, "extension.installed") == .warning)
t("stale extension records are counted", check(staleReport, "extension.installed")?.detail.contains("2 stale") == true)

// ---- the gateway helper
f = healthyFacts(); f.helperInstalled = false
let helperLocal = DiagnosticsDoctor.evaluate(f)
t("a missing helper without the gateway mode is not an error", severity(helperLocal, "helper.state") == .ok)
f = healthyFacts(); f.helperInstalled = false; f.runtimeMode = "gateway"
t("a missing helper in the gateway mode is an error", severity(DiagnosticsDoctor.evaluate(f), "helper.state") == .error)
f = healthyFacts(); f.helperInstalled = false; f.gatewayEnabled = true
t("a missing helper with the gateway on is an error", severity(DiagnosticsDoctor.evaluate(f), "helper.state") == .error)
f = healthyFacts(); f.helperRunning = false
t("a helper that does not answer is a warning", severity(DiagnosticsDoctor.evaluate(f), "helper.state") == .warning)
f = healthyFacts(); f.helperRunning = nil
t("an unknown helper state is unknown", severity(DiagnosticsDoctor.evaluate(f), "helper.state") == .unknown)
f = healthyFacts(); f.helperInstalled = nil
t("an unknown helper installation is unknown", severity(DiagnosticsDoctor.evaluate(f), "helper.state") == .unknown)

// ---- the DNS proxy entry
f = healthyFacts(); f.dnsEntry = nil
t("an unknown DNS entry is unknown", severity(DiagnosticsDoctor.evaluate(f), "dns.entry") == .unknown)
f = healthyFacts(); f.dnsEntry = .oursOff
t("our DNS entry that is off is a warning", severity(DiagnosticsDoctor.evaluate(f), "dns.entry") == .warning)
f = healthyFacts(); f.dnsEntry = .otherApp
t("another app holding the DNS slot is a warning", severity(DiagnosticsDoctor.evaluate(f), "dns.entry") == .warning)
f = healthyFacts(); f.dnsEntry = .unknown
t("the unknown DNS slot state is unknown", severity(DiagnosticsDoctor.evaluate(f), "dns.entry") == .unknown)
f = healthyFacts(); f.dnsEntryOnHold = true
t("a held off provider is a warning", severity(DiagnosticsDoctor.evaluate(f), "dns.entry") == .warning)
f = healthyFacts(); f.dnsProxyEnabled = false; f.dnsEntry = .oursOn
t("a DNS entry still on with DNS disabled is a warning", severity(DiagnosticsDoctor.evaluate(f), "dns.entry") == .warning)
f = healthyFacts(); f.dnsProxyEnabled = false; f.dnsEntry = .oursOff
t("a DNS entry off with DNS disabled is fine", severity(DiagnosticsDoctor.evaluate(f), "dns.entry") == .ok)
f = healthyFacts(); f.dnsProxyEnabled = false; f.dnsEntry = .otherApp
t("another DNS app is not a problem when DNS is disabled", severity(DiagnosticsDoctor.evaluate(f), "dns.entry") == .ok)

// ---- the local proxy port
f = healthyFacts(); f.localProxyServerEnabled = nil
t("an unknown server state is unknown", severity(DiagnosticsDoctor.evaluate(f), "ports.local-listener") == .unknown)
f = healthyFacts(); f.localProxyServerEnabled = false
t("a server that is off holds no port", severity(DiagnosticsDoctor.evaluate(f), "ports.local-listener") == .ok)
f = healthyFacts(); f.localProxyServerEnabled = true; f.localProxyPortInUse = true
t("a port already in use is an error", severity(DiagnosticsDoctor.evaluate(f), "ports.local-listener") == .error)
f = healthyFacts(); f.localProxyServerEnabled = true; f.localProxyPortInUse = false
t("a free port is fine", severity(DiagnosticsDoctor.evaluate(f), "ports.local-listener") == .ok)
f = healthyFacts(); f.localProxyServerEnabled = true; f.localProxyPortInUse = nil
t("a port that could not be checked is unknown", severity(DiagnosticsDoctor.evaluate(f), "ports.local-listener") == .unknown)

// ---- the profile check
f = healthyFacts(); f.profileErrorCount = 2; f.profileWarningCount = 1
let profileError = DiagnosticsDoctor.evaluate(f)
t("profile errors are an error", severity(profileError, "profile.validation") == .error)
t("profile errors are counted and not printed", check(profileError, "profile.validation")?.detail == "The active profile has 2 validation error(s) and 1 warning(s).")
f = healthyFacts(); f.profileWarningCount = 3
t("profile warnings are a warning", severity(DiagnosticsDoctor.evaluate(f), "profile.validation") == .warning)
f = healthyFacts(); f.profileReadable = false
t("an unreadable profile is a warning", severity(DiagnosticsDoctor.evaluate(f), "profile.validation") == .warning)
f = healthyFacts(); f.profileErrorCount = nil; f.profileWarningCount = nil
t("an unchecked profile is unknown", severity(DiagnosticsDoctor.evaluate(f), "profile.validation") == .unknown)
f = healthyFacts(); f.proxyCount = 4; f.ruleCount = 7; f.chainCount = 1
t("a valid profile reports counts only", check(DiagnosticsDoctor.evaluate(f), "profile.validation")?.detail.contains("4 proxy server(s), 7 rule(s) and 1 chain(s)") == true)

// ---- the signature and the shared container
f = healthyFacts(); f.developerSigned = false
let adhoc = DiagnosticsDoctor.evaluate(f)
t("an ad-hoc build is a warning", severity(adhoc, "signature.build") == .warning)
t("the ad-hoc warning has a suggestion", !(check(adhoc, "signature.build")?.suggestion.isEmpty ?? true))
f = healthyFacts(); f.developerSigned = nil
t("an unknown signature is unknown", severity(DiagnosticsDoctor.evaluate(f), "signature.build") == .unknown)
f = healthyFacts(); f.sharedContainerReachable = false
t("a signed build without its shared container is an error", severity(DiagnosticsDoctor.evaluate(f), "signature.build") == .error)
f = healthyFacts(); f.unifiedLogReadable = false
t("a signed build whose log cannot be read is a warning", severity(DiagnosticsDoctor.evaluate(f), "signature.build") == .warning)

// ---- the update channel
f = healthyFacts(); f.updateChannelSecure = nil; f.updateChannelReachable = nil
t("an unchecked update channel is unknown", severity(DiagnosticsDoctor.evaluate(f), "update.channel") == .unknown)
f = healthyFacts(); f.updateChannelSecure = false
t("an update channel without HTTPS is a warning", severity(DiagnosticsDoctor.evaluate(f), "update.channel") == .warning)
f = healthyFacts(); f.updateChannelReachable = false
t("an unreachable update channel is a warning", severity(DiagnosticsDoctor.evaluate(f), "update.channel") == .warning)
f = healthyFacts(); f.updateChannelReachable = nil
t("an HTTPS update channel that was not probed is fine", severity(DiagnosticsDoctor.evaluate(f), "update.channel") == .ok)

// ---- the running mode
f = healthyFacts(); f.runtimeMode = nil
t("an unknown running mode is unknown", severity(DiagnosticsDoctor.evaluate(f), "runtime.mode") == .unknown)
f = healthyFacts(); f.runtimeMode = "gateway"; f.gatewayEnabled = true; f.gatewayRunning = false
t("a gateway that is wanted but not running is a warning", severity(DiagnosticsDoctor.evaluate(f), "runtime.mode") == .warning)
f = healthyFacts(); f.runtimeMode = "server"; f.localProxyServerEnabled = true
let serverMode = DiagnosticsDoctor.evaluate(f)
t("the running mode check is ok in server mode", severity(serverMode, "runtime.mode") == .ok)
t("the running mode names the launch origin", check(serverMode, "runtime.mode")?.detail.contains("by hand") == true)

// ---- odd facts do not crash and are clamped
var odd = DiagnosticsFacts()
odd.appVersion = "1.2.3 password=hunter2\nsecond line"
odd.osVersion = "   "
odd.runtimeMode = ""
odd.extensionInstalled = true
odd.extensionVersion = "1.0"
odd.bundledExtensionVersion = "2.0"
odd.staleExtensionRecords = -5
odd.profileReadable = true
odd.profileErrorCount = -2
odd.profileWarningCount = -1
odd.localProxyServerEnabled = true
odd.localProxyPortInUse = nil
odd.dnsEntry = .otherApp
odd.updateChannelSecure = false
let oddReport = DiagnosticsDoctor.evaluate(odd)
t("odd facts still give every check", oddReport.checks.count == 9)
t("negative profile counts are clamped", severity(oddReport, "profile.validation") == .ok)
t("negative stale records do not crash", severity(oddReport, "extension.installed") == .warning)
t("a blank metadata field becomes unknown", oddReport.osVersion == "unknown")
let oddBare = DiagnosticsFacts()
t("a default fact set does not crash", DiagnosticsDoctor.evaluate(oddBare).checks.count == 9)

// ---- the redactor
let dirty = "password=hunter2 username: alice secret=s3cr3t token=abc123 "
    + "Authorization: Bearer abcdef123456 https://proxy.example.com:8443/v1/connect?token=abc123&x=1 "
    + "proxy 203.0.113.7 v6 2001:db8::1 host proxy.internal.example.com:1080 "
    + "user alice@example.com path /Users/alice/Library/Application Support/ProxiRoute/a.log"
let clean = DiagnosticsRedactor.redact(dirty)
let forbidden = [
    "hunter2", "alice", "s3cr3t", "abc123", "abcdef123456", "example.com",
    "proxy.internal", "203.0.113.7", "2001:db8", "8443", "1080", "/Users",
    "password", "passwd", "secret", "token", "username", "user", "credential", "email"
]
for word in forbidden {
    t("redacted text has no '\(word)'", !clean.lowercased().contains(word))
}
t("a redacted password is replaced", clean.contains(DiagnosticsRedactor.placeholder))
t("a URL is replaced", clean.contains("[url]"))
t("an IP address is replaced", clean.contains("[ip]"))
t("a host and port is replaced", clean.contains("[endpoint]"))
t("a path is replaced", clean.contains("[path]"))
t("redaction leaves no newline", !clean.contains("\n"))
t("plain text is left alone",
  DiagnosticsRedactor.redact("The system extension is installed. version 1.2.3 on macOS 27.3.")
    == "The system extension is installed. version 1.2.3 on macOS 27.3.")
t("localhost and its port are redacted",
  !DiagnosticsRedactor.redact("listener localhost:8888").contains("8888"))
t("a bracketed IPv6 endpoint is redacted",
  !DiagnosticsRedactor.redact("connect [::1]:8080").contains("8080"))
t("a query string without a URL is redacted",
  !DiagnosticsRedactor.redact("asked ?token=abc&x=1").lowercased().contains("token"))
t("an e-mail address is redacted",
  !DiagnosticsRedactor.redact("contact alice@example.com").contains("example.com"))
t("quoted passwords are redacted",
  !DiagnosticsRedactor.redact("password=\"a b c\"").contains("a b c"))
t("control characters become spaces", DiagnosticsRedactor.redact("a\nb\tc") == "a b c")
t("a long detail is cut", DiagnosticsRedactor.redact(String(repeating: "a", count: 3000)).count == 1200)
t("the empty string stays empty", DiagnosticsRedactor.redact("") == "")

// ---- the bundle: sanitizing, whitelisting and round-trip
let malicious = DiagnosticsReport(
    generatedAt: "2026-12-24T22:11:00Z",
    appVersion: "1.2.3",
    build: "158",
    osVersion: "macOS 27.3",
    checks: [
        DiagnosticCheck(id: "profile.validation", title: "Profile password=hunter2", severity: .warning,
                        detail: dirty, suggestion: "See https://proxy.example.com:8443/?token=abc123 for alice@example.com"),
        DiagnosticCheck(id: "bad id/../password", title: "Plain", severity: .ok,
                        detail: "nothing to see", suggestion: "No action needed.")
    ],
    summary: DiagnosticsSummary(ok: 0, warning: 1, error: 0, unknown: 0)
)
let maliciousData = try! DiagnosticsBundle.encode(report: malicious)
let maliciousText = String(data: maliciousData, encoding: .utf8)!
let maliciousLower = maliciousText.lowercased()
for word in forbidden {
    t("the encoded bundle has no '\(word)'", !maliciousLower.contains(word))
}
t("the encoded bundle is JSON", (try? JSONSerialization.jsonObject(with: maliciousData)) != nil)
let object = (try? JSONSerialization.jsonObject(with: maliciousData)) as? [String: Any] ?? [:]
t("only the manifest and the checks are written", Set(object.keys) == ["manifest", "checks"])
let manifestObject = object["manifest"] as? [String: Any] ?? [:]
t("the manifest has the fixed keys",
  Set(manifestObject.keys) == ["format", "version", "generatedAt", "appVersion", "build", "osVersion", "summary"])
let checkObjects = object["checks"] as? [[String: Any]] ?? []
t("every check has the fixed keys",
  checkObjects.count == 2 && checkObjects.allSatisfy { Set($0.keys) == ["id", "title", "severity", "detail", "suggestion"] })
t("a clean id is kept", checkObjects.first?["id"] as? String == "profile.validation")
t("a dirty id is replaced by a stable one", checkObjects.last?["id"] as? String == "check")
t("the severity is kept", checkObjects.first?["severity"] as? String == "warning")
let decodedMalicious = try! DiagnosticsBundle.decode(maliciousData)
t("the summary is counted again from the clean checks", decodedMalicious.manifest.summary == DiagnosticsSummary.counts(decodedMalicious.checks))

let healthyData = try! DiagnosticsBundle.encode(report: healthyReport)
let healthyText = String(data: healthyData, encoding: .utf8)!
t("the healthy bundle has the format name", healthyText.contains(DiagnosticsBundle.format))
t("the healthy bundle carries no forbidden word",
  !forbidden.contains { healthyText.lowercased().contains($0) })
t("encoding the same report twice gives the same bytes",
  (try? DiagnosticsBundle.encode(report: healthyReport)) == healthyData)
let healthyDecoded = try! DiagnosticsBundle.decode(healthyData)
t("the round-trip keeps the format", healthyDecoded.manifest.format == DiagnosticsBundle.format)
t("the round-trip keeps the version", healthyDecoded.manifest.version == DiagnosticsBundle.version)
t("the round-trip keeps the metadata",
  healthyDecoded.manifest.generatedAt == healthyReport.generatedAt && healthyDecoded.manifest.appVersion == healthyReport.appVersion
    && healthyDecoded.manifest.build == healthyReport.build && healthyDecoded.manifest.osVersion == healthyReport.osVersion)
t("the round-trip keeps the summary", healthyDecoded.manifest.summary == healthyReport.summary)
t("the round-trip keeps every check unchanged", healthyDecoded.checks == healthyReport.checks)
t("sanitizing a healthy report changes nothing",
  DiagnosticsRedactor.sanitize(healthyReport) == healthyReport)

// the odd report is cleaned too
let oddData = try! DiagnosticsBundle.encode(report: oddReport)
let oddText = String(data: oddData, encoding: .utf8) ?? ""
t("the odd report is written without the password", !oddText.lowercased().contains("hunter2") && !oddText.lowercased().contains("password"))

// ---- the atomic write
let target = FileManager.default.temporaryDirectory.appendingPathComponent("wp03-doctor-\(UUID().uuidString).json")
defer { try? FileManager.default.removeItem(at: target) }
do {
    try DiagnosticsBundle.write(report: healthyReport, to: target)
    t("the bundle file exists", FileManager.default.fileExists(atPath: target.path))
    let saved = try Data(contentsOf: target)
    t("the saved file is the encoded bundle", saved == healthyData)
    let savedDecoded = try DiagnosticsBundle.decode(saved)
    t("the saved file decodes", savedDecoded.manifest.format == DiagnosticsBundle.format && savedDecoded.checks == healthyReport.checks)
    try DiagnosticsBundle.write(report: malicious, to: target)
    let replaced = String(data: try Data(contentsOf: target), encoding: .utf8) ?? ""
    t("a second write replaces the file atomically", replaced.contains("\"manifest\"") && !replaced.lowercased().contains("hunter2"))
} catch {
    t("the bundle could be written: \(error)", false)
}

// ---- the command line option
func opts(_ args: [String]) -> CLIOptions? {
    if case .run(let o) = CLIArguments.parse(["proxiroute"] + args) { return o }
    return nil
}
func err(_ args: [String]) -> String? {
    if case .failure(let m) = CLIArguments.parse(["proxiroute"] + args) { return m }
    return nil
}
t("--doctor means the command line", CLIArguments.isCLI(["ProxiRoute", "--doctor"]))
t("--doctor=path means the command line", CLIArguments.isCLI(["ProxiRoute", "--doctor=/tmp/report.json"]))
t("--doctor alone parses", opts(["--doctor"])?.doctor == true)
t("--doctor alone has no path", opts(["--doctor"])?.doctorPath == nil)
t("--doctor with a path", opts(["--doctor", "out.json"])?.doctorPath == "out.json")
t("--doctor with a path containing spaces", opts(["--doctor", "my report.json"])?.doctorPath == "my report.json")
t("--doctor with an inline path", opts(["--doctor=out.json"])?.doctorPath == "out.json")
t("--doctor= without a path is rejected", err(["--doctor="])?.contains("file path") == true)
t("--doctor needs no profile", opts(["--doctor"]) != nil)
t("--doctor followed by another option has no path", opts(["--doctor", "--verbose", "2"])?.doctorPath == nil)
t("--doctor and another option both parse", opts(["--doctor", "--verbose", "2"])?.verbose == 2)
t("--diagnose still parses and does not turn the doctor on",
  opts(["--diagnose"])?.diagnose == true && opts(["--diagnose"])?.doctor == false)
t("a profile does not turn the doctor on", opts(["--profile", "w"])?.doctor == false)
t("the usage documents --doctor", CLIArguments.usage.contains("--doctor [path]"))
t("the usage says the doctor is read-only and starts no tunnel",
  CLIArguments.usage.contains("read-only") && CLIArguments.usage.contains("tunnel is not started"))
t("the usage says the exit code", CLIArguments.usage.contains("exit code is 0"))

print(fails == 0 ? "wp03 doctor tests: ALL PASS" : "wp03 doctor tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
