// WP09: CLI automation and the local control channel. Compiled as main.swift by run.sh.
import Foundation
import Darwin

var fails = 0
func t(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("  FAIL \(name)")
    }
}

func opts(_ args: [String]) -> CLIOptions? {
    if case .run(let o) = CLIArguments.parse(["proxiroute"] + args) { return o }
    return nil
}

func err(_ args: [String]) -> String? {
    if case .failure(let m) = CLIArguments.parse(["proxiroute"] + args) { return m }
    return nil
}

func jsonData(_ o: Any) -> Data {
    return try! JSONSerialization.data(withJSONObject: o)
}

func fileMode(_ path: String) -> mode_t {
    var info = stat()
    guard lstat(path, &info) == 0 else { return 0 }
    return info.st_mode & 0o777
}

func makeBase(_ label: String) -> URL {
    // A unix socket path has a small fixed limit (about a hundred bytes), and
    // the temporary folder of macOS is long. The folder below is private
    // (0700); its parent does not matter for the channel, whose own parent is
    // this folder and is checked by ControlChannel.
    let short = String(UUID().uuidString.prefix(8)).lowercased()
    let candidates = [
        URL(fileURLWithPath: "/private/tmp").appendingPathComponent("wp09-\(label)-\(short)"),
        FileManager.default.temporaryDirectory.appendingPathComponent("wp09-\(short)"),
    ]
    for url in candidates {
        if (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])) != nil {
            _ = chmod(url.path, 0o700)
            return url
        }
    }
    fatalError("no temporary folder for the test")
}

func makeDirectory(_ url: URL, mode: mode_t = 0o700) {
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    _ = chmod(url.path, mode)
}

// ---- parsing of the new options

for flag in ["--check", "--json", "--status", "--flows", "--kill", "--reload"] {
    t("\(flag) means the command line", CLIArguments.isCLI(["ProxiRoute", flag]))
}
t("--kill=12 means the command line", CLIArguments.isCLI(["ProxiRoute", "--kill=12"]))
t("--check with a profile parses", opts(["--check", "--profile", "work"])?.check == true)
t("--check reads a saved profile", opts(["--check", "--profile", "work"])?.profile == "work")
t("--check reads standard input", opts(["--check", "--profile", "-"])?.profile == "-")
t("--check reads a profile file", opts(["--check", "--profile", "/some/work.pbprofile"])?.profile == "/some/work.pbprofile")
t("--check alone needs a profile", err(["--check"])?.contains("--check needs a profile") == true)
t("--check without a profile does not fall to the old message",
  err(["--check"])?.contains("--profile is required") == false)
t("--json with --list-profiles parses", opts(["--list-profiles", "--json"])?.json == true)
t("--json with --check parses", opts(["--check", "--profile", "w", "--json"])?.json == true)
t("--json with --status parses", opts(["--status", "--json"])?.json == true)
t("--json with --flows parses", opts(["--flows", "--json"])?.json == true)
t("--json with --doctor parses", opts(["--doctor", "--json"])?.json == true && opts(["--doctor", "--json"])?.doctor == true)
t("--json alone is rejected", err(["--json"])?.contains("--json can only be used") == true)
t("--json with a plain run is rejected", err(["--profile", "w", "--json"])?.contains("--json can only be used") == true)
t("--json with --update is rejected", err(["--update", "--json"])?.contains("--json can only be used") == true)
t("--json with --help keeps the help", opts(["--help", "--json"])?.help == true)

t("--status alone needs no profile", opts(["--status"])?.status == true)
t("--flows alone needs no profile", opts(["--flows"])?.flows == true)
t("--reload alone needs no profile", opts(["--reload"])?.reload == true)
t("--status and --flows both parse", opts(["--status", "--flows"])?.status == true && opts(["--status", "--flows"])?.flows == true)
t("--kill takes a value", opts(["--kill", "42"])?.killFlowId == 42)
t("--kill with = takes a value", opts(["--kill=42"])?.killFlowId == 42)
t("--kill takes a big id", opts(["--kill", "18446744073709551615"])?.killFlowId == UInt64.max)
t("--kill needs a value", err(["--kill"])?.contains("requires a flow id") == true)
t("--kill followed by an option has no value", err(["--kill", "--status"])?.contains("requires a flow id") == true)
t("--kill rejects zero", err(["--kill", "0"])?.contains("positive number") == true)
t("--kill rejects a negative number", err(["--kill", "-1"])?.contains("positive number") == true)
t("--kill rejects text", err(["--kill", "abc"])?.contains("positive number") == true)
t("--kill= is empty", err(["--kill="])?.contains("positive number") == true)
t("--kill does not empty the value of another option", opts(["--profile", "w"])?.killFlowId == nil)
t("an unknown new-looking option is still refused", err(["--nope-wp09"])?.contains("Unknown option") == true)
t("old options still parse next to the new ones",
  opts(["--profile", "w", "--verbose", "2", "--status"]) == CLIOptions(status: true, profile: "w", verbose: 2))

// ---- the order of the query commands

t("check wins over doctor", CLIControl.query(in: opts(["--check", "--doctor", "--profile", "w"])!) == .check)
t("check wins over status", CLIControl.query(in: opts(["--check", "--status", "--profile", "w"])!) == .check)
t("doctor wins over status", CLIControl.query(in: opts(["--doctor", "--status"])!) == .doctor)
t("status wins over flows, kill and reload",
  CLIControl.query(in: opts(["--status", "--flows", "--kill", "3", "--reload"])!) == .status)
t("flows wins over kill and reload", CLIControl.query(in: opts(["--flows", "--kill", "3", "--reload"])!) == .flows)
t("kill wins over reload", CLIControl.query(in: opts(["--kill", "3", "--reload"])!) == .kill(3))
t("reload is the last query", CLIControl.query(in: opts(["--reload"])!) == .reload)
t("doctor alone is doctor", CLIControl.query(in: opts(["--doctor"])!) == .doctor)
t("a plain run has no query", CLIControl.query(in: opts(["--profile", "w"])!) == nil)

// ---- the stable exit codes and the help

t("exit code success is 0", CLIText.ExitCode.success.rawValue == 0)
t("exit code failure is 1", CLIText.ExitCode.failure.rawValue == 1)
t("exit code usage is 2", CLIText.ExitCode.usage.rawValue == 2)
for flag in ["--check", "--json", "--status", "--flows", "--kill <flow-id>", "--reload"] {
    t("the usage documents \(flag)", CLIArguments.usage.contains(flag))
}
for flag in ["--profile", "--list-profiles", "--verbose", "--update", "--version", "--help", "--diagnose",
             "--doctor [path]", "--log", "--take-the-dns-entry-away", "--dns-proxy-write-every"] {
    t("the usage still documents \(flag)", CLIArguments.usage.contains(flag))
}
t("the usage keeps the doctor wording of WP03",
  CLIArguments.usage.contains("read-only") && CLIArguments.usage.contains("tunnel is not started")
    && CLIArguments.usage.contains("exit code is 0"))
t("the usage documents the exit codes",
  CLIArguments.usage.contains("EXIT CODES:") && CLIArguments.usage.contains("warnings do not fail")
    && CLIArguments.usage.contains("argument error"))
t("the usage documents the order of the commands", CLIArguments.usage.contains("--list-profiles, --check, --doctor, --status, --flows"))
t("the usage says the control channel is local and same user", CLIArguments.usage.contains("0700") && CLIArguments.usage.contains("same user"))
t("the usage says --kill closes no process", CLIArguments.usage.contains("no process is killed"))

// ---- the report of --check

let proxyRow: [String: Any] = [
    "id": "p1", "name": "Office", "type": "socks5", "host": "203.0.113.9",
    "port": 1080, "username": "u", "password": "hunter2", "sendDomain": false
]
let proxy = try! JSONDecoder().decode(CLIProxy.self, from: jsonData(proxyRow))
let ruleRow: [String: Any] = [
    "processNames": "curl", "targetHosts": "*", "targetPorts": "*",
    "protocol": "TCP", "action": "p1", "enabled": true
]
var validProfile = CLIProfile(name: "work", proxies: [proxy], rules: [ruleRow])
validProfile.notes = ["import left one unsupported rule out"]

let okReport = CLICheckReport.make(profile: validProfile, errors: [], warnings: ["rule 1 goes direct"])
t("a profile with warnings is ok", okReport.ok)
t("warnings do not fail the check", okReport.exitCode == 0)
t("the check report counts proxies and rules", okReport.proxies == 1 && okReport.rules == 1)
t("the check report keeps the profile notes", okReport.notes == ["import left one unsupported rule out"])
let okText = okReport.textLines
t("the check text says OK", okText.first?.contains("Profile \"work\": OK") == true)
t("the check text lists the note", okText.contains { $0.hasPrefix("note:") })
t("the check text lists the warning", okText.contains { $0.hasPrefix("warning: rule 1 goes direct") })
t("the check text has no error line", !okText.contains { $0.hasPrefix("error:") })
let okJSON = CLIControl.jsonLine(okReport)
let okObject = (try? JSONSerialization.jsonObject(with: Data(okJSON.utf8))) as? [String: Any]
t("the check JSON has the fixed keys",
  Set((okObject ?? [:]).keys) == Set(["ok", "profile", "proxies", "rules", "errors", "warnings", "notes"]))
t("the check JSON says ok", (okObject?["ok"] as? Bool) == true)
t("the check JSON has the counts", (okObject?["proxies"] as? Int) == 1 && (okObject?["rules"] as? Int) == 1)
t("the check JSON carries the warning", (okObject?["warnings"] as? [String]) == ["rule 1 goes direct"])
t("the check JSON is one line", !okJSON.contains("\n"))
t("the check JSON has no secret", !okJSON.contains("hunter2") && !okJSON.lowercased().contains("password"))
t("the check text has no secret", !okText.joined().contains("hunter2"))

let badReport = CLICheckReport.make(profile: validProfile, errors: ["port 0 is not allowed"], warnings: [])
t("a profile with an error is not ok", !badReport.ok)
t("an error fails the check with 1", badReport.exitCode == 1)
t("the check text says INVALID", badReport.textLines.first?.contains("INVALID") == true)
t("the check text lists the error", badReport.textLines.contains { $0.hasPrefix("error: port 0 is not allowed") })
let badJSON = CLIControl.jsonLine(badReport)
let badObject = (try? JSONSerialization.jsonObject(with: Data(badJSON.utf8))) as? [String: Any]
t("the check JSON says not ok", (badObject?["ok"] as? Bool) == false)
t("the check JSON carries the error", (badObject?["errors"] as? [String]) == ["port 0 is not allowed"])

let loadFailure = CLICheckReport.failure(profile: "missing", message: "No saved profile named 'missing'.")
t("a profile that cannot be read is a failed check", !loadFailure.ok && loadFailure.exitCode == 1)
t("a load failure carries the message as an error", loadFailure.errors == ["No saved profile named 'missing'."])
t("a load failure has zero counts", loadFailure.proxies == 0 && loadFailure.rules == 0)
t("a load failure text names the problem", loadFailure.textLines.joined().contains("No saved profile named 'missing'"))

let escapeReport = CLICheckReport.failure(profile: "bad\u{1b}[31m", message: "boom\u{1b}[2J")
let escapeText = escapeReport.textLines.joined(separator: "\n")
t("the check text removes terminal escapes", !escapeText.contains("\u{1b}"))
let escapeJSON = CLIControl.jsonLine(escapeReport)
t("the check JSON escapes control characters", !escapeJSON.contains("\u{1b}"))
t("the check JSON stays valid with control characters",
  (try? JSONSerialization.jsonObject(with: Data(escapeJSON.utf8))) != nil)

// ---- the JSON helpers

let errorLine = CLIControl.jsonLine(CLIErrorReport(code: "no_controller", error: "No controller is running."))
let errorObject = (try? JSONSerialization.jsonObject(with: Data(errorLine.utf8))) as? [String: Any]
t("the error JSON says ok false", (errorObject?["ok"] as? Bool) == false)
t("the error JSON has the code", (errorObject?["code"] as? String) == "no_controller")
t("the error JSON has the message", (errorObject?["error"] as? String) == "No controller is running.")
t("the error JSON is one line", !errorLine.contains("\n"))
let listLine = CLIControl.jsonLine(CLIProfileList(profiles: ["Default", "work"], active: "Default"))
let listObject = (try? JSONSerialization.jsonObject(with: Data(listLine.utf8))) as? [String: Any]
t("the profile list JSON has the names", (listObject?["profiles"] as? [String]) == ["Default", "work"])
t("the profile list JSON has the active profile", (listObject?["active"] as? String) == "Default")
t("the profile list JSON is one line", !listLine.contains("\n"))
let emptyListLine = CLIControl.jsonLine(CLIProfileList(profiles: [], active: nil))
let emptyListObject = (try? JSONSerialization.jsonObject(with: Data(emptyListLine.utf8))) as? [String: Any]
t("the empty profile list JSON has an empty list", (emptyListObject?["profiles"] as? [String]) == [])
t("the empty profile list JSON decodes back",
  (try? JSONDecoder().decode(CLIProfileList.self, from: Data(emptyListLine.utf8))) == CLIProfileList(profiles: [], active: nil))

// ---- the safe name of a proxy and the live connection out of the extension

let labels = [
    ControlProxyLabel(id: "p1", name: "Office", type: "socks5", host: "secret.example", port: 1080),
    ControlProxyLabel(id: "p2", name: "", type: "http", host: "other.example", port: 8080)
]
t("a proxy display label becomes its name", ControlChannel.safeProxy("SOCKS5 secret.example:1080", proxies: labels) == "Office")
t("a proxy log label becomes its name", ControlChannel.safeProxy("the proxy p2", proxies: labels) == "proxy p2")
t("a proxy id becomes its name", ControlChannel.safeProxy("p1", proxies: labels) == "Office")
t("a chain is mapped part by part",
  ControlChannel.safeProxy("SOCKS5 secret.example:1080 -> HTTP other.example:8080", proxies: labels) == "Office -> proxy p2")
t("an unknown address becomes proxy", ControlChannel.safeProxy("HTTP 198.51.100.7:3128", proxies: labels) == "proxy")
t("DIRECT is kept", ControlChannel.safeProxy("DIRECT", proxies: labels) == "DIRECT")
t("BLOCK is kept", ControlChannel.safeProxy("BLOCK", proxies: labels) == "BLOCK")
t("an empty proxy label stays empty", ControlChannel.safeProxy("", proxies: labels) == "")
let mappedChain = ControlChannel.safeProxy("SOCKS5 secret.example:1080 -> HTTP 198.51.100.7:3128", proxies: labels)
t("the safe proxy text has no address",
  !mappedChain.contains("secret.example") && !mappedChain.contains("198.51.100.7"))

let flowRow: [String: Any] = [
    "id": NSNumber(value: 7), "protocol": "TCP", "process": "curl\n",
    "destination": "example.com", "port": 443,
    "proxy": "SOCKS5 203.0.113.9:1080",
    "up": 10, "down": 20, "age": 1.5, "idle": 0.5
]
let flow = CLIControl.flow(fromExtensionRow: flowRow, proxies: validProfile.proxies)!
t("a flow keeps its id", flow.id == 7)
t("a flow keeps its fields", flow.destination == "example.com" && flow.port == 443 && flow.protocolName == "TCP")
t("a flow counts its bytes", flow.bytesUp == 10 && flow.bytesDown == 20)
t("a flow keeps its times", flow.age == 1.5 && flow.idle == 0.5)
t("a flow is sanitized for the terminal", flow.process == "curl?")
t("a flow carries the safe proxy name", flow.proxy == "Office")
t("a flow from the extension is from the machine", flow.source == "machine")
let flowJSON = CLIControl.jsonLine(flow)
let flowObject = (try? JSONSerialization.jsonObject(with: Data(flowJSON.utf8))) as? [String: Any]
t("a flow JSON has exactly the fixed fields",
  Set((flowObject ?? [:]).keys) == Set(["id", "process", "destination", "port", "protocol", "proxy",
                                        "bytesUp", "bytesDown", "age", "idle", "source"]))
t("a flow JSON uses protocol as the key", (flowObject?["protocol"] as? String) == "TCP")
t("a flow JSON has no secret and no proxy address",
  !flowJSON.contains("hunter2") && !flowJSON.contains("203.0.113.9") && !flowJSON.lowercased().contains("password"))
t("a row without an id is dropped", CLIControl.flow(fromExtensionRow: ["protocol": "TCP"], proxies: []) == nil)
let otherFlow = CLIControl.flow(fromExtensionRow: [
    "id": NSNumber(value: 8), "proxy": "HTTP 198.51.100.7:3128", "age": Double.greatestFiniteMagnitude
], proxies: validProfile.proxies)!
t("an unknown proxy address does not leave the process", !CLIControl.jsonLine(otherFlow).contains("198.51.100.7"))

// ---- the terminal form of the answers

let sampleStatus = ControlStatus(controller: "gui", running: true, mode: "local",
                                 profile: "Default\n", pid: 123, flows: 2, providerChannel: "open")
let statusText = CLIControlText.statusLines(sampleStatus)
t("the status text names the controller", statusText.contains { $0.contains("gui") && $0.contains("123") })
t("the status text says running", statusText.contains("Running: yes"))
t("the status text names the mode", statusText.contains("Mode: local"))
t("the status text names the profile", statusText.contains("Profile: Default?"))
t("the status text names the flow count", statusText.contains("Flows: 2"))
t("the status text names the provider channel", statusText.contains("Provider channel: open"))
t("the status text removes terminal escapes",
  !CLIControlText.statusLines(ControlStatus(controller: "bad\u{1b}[31m", running: false, mode: "m\u{1b}",
                                            profile: nil, pid: 1, flows: nil, providerChannel: nil))
    .joined().contains("\u{1b}"))
t("the status text leaves out an absent flow count",
  !CLIControlText.statusLines(ControlStatus(controller: "cli", running: true, mode: "tunnel",
                                            profile: nil, pid: 1, flows: nil, providerChannel: nil))
    .contains { $0.hasPrefix("Flows:") })
t("the status text leaves out an absent profile",
  !CLIControlText.statusLines(ControlStatus(controller: "cli", running: true, mode: "tunnel",
                                            profile: nil, pid: 1, flows: nil, providerChannel: nil))
    .contains { $0.hasPrefix("Profile:") })

let flowText = CLIControlText.flowLines([flow])
t("the flow text lists the fields", flowText.count == 1 && flowText[0].contains("7 TCP") && flowText[0].contains("curl?")
  && flowText[0].contains("example.com:443") && flowText[0].contains("via Office") && flowText[0].contains("up=10")
  && flowText[0].contains("down=20") && flowText[0].contains("age=1.5s") && flowText[0].contains("idle=0.5s")
  && flowText[0].contains("[machine]"))
t("the flow text has no address", !flowText.joined().contains("203.0.113.9"))
t("no live connections is said", CLIControlText.flowLines([]) == ["No live connections."])
let hugeFlow = ControlFlow(id: 9, process: "p", destination: "d", port: 1, protocolName: "UDP",
                           proxy: "proxy", bytesUp: 0, bytesDown: 0, age: Double.greatestFiniteMagnitude,
                           idle: 0, source: "machine")
t("a huge age does not crash the text", CLIControlText.flowLines([hugeFlow]).count == 1)

// ---- the token and the authentication

t("two equal tokens match", ControlChannel.sameToken("abc123", "abc123"))
t("two different tokens do not match", !ControlChannel.sameToken("abc123", "abc124"))
t("tokens of different lengths do not match", !ControlChannel.sameToken("abc", "abcd"))
t("empty tokens do not match", !ControlChannel.sameToken("", ""))
t("the same user with the right token is authorized",
  ControlChannel.isAuthorized(peerUID: getuid(), expectedToken: "tok", presentedToken: "tok"))
t("another user is not authorized",
  !ControlChannel.isAuthorized(peerUID: getuid() + 1, expectedToken: "tok", presentedToken: "tok"))
t("a peer without a uid is not authorized",
  !ControlChannel.isAuthorized(peerUID: nil, expectedToken: "tok", presentedToken: "tok"))
t("the wrong token is not authorized",
  !ControlChannel.isAuthorized(peerUID: getuid(), expectedToken: "tok", presentedToken: "bad"))
t("a missing token is not authorized",
  !ControlChannel.isAuthorized(peerUID: getuid(), expectedToken: "tok", presentedToken: nil))

var socketPair = [Int32](repeating: -1, count: 2)
let pairMade = socketPair.withUnsafeMutableBufferPointer { buffer -> Int32 in
    return socketpair(AF_UNIX, SOCK_STREAM, 0, buffer.baseAddress)
}
t("a unix socket pair is made", pairMade == 0)
if pairMade == 0 {
    t("the peer of a socket pair is the same user", ControlChannel.peerIsSameUser(socketPair[0]))
    t("the peer uid of a socket pair is ours", ControlChannel.peerUser(socketPair[0]) == getuid())
    Darwin.close(socketPair[0])
    Darwin.close(socketPair[1])
}
t("a bad descriptor is not the same user", !ControlChannel.peerIsSameUser(-1))
t("a bad descriptor has no peer uid", ControlChannel.peerUser(-1) == nil)

// ---- the folder and the token file

let base = makeBase("dir")
defer { try? FileManager.default.removeItem(at: base) }

let channelDir = base.appendingPathComponent("channel")
try! ControlChannel.prepareDirectory(channelDir)
t("the channel folder is made 0700", fileMode(channelDir.path) == 0o700)
t("the channel folder is a directory", FileManager.default.fileExists(atPath: channelDir.path, isDirectory: nil))

let looseDir = base.appendingPathComponent("loose")
makeDirectory(looseDir, mode: 0o755)
try! ControlChannel.prepareDirectory(looseDir)
t("an existing app folder of 0755 is tightened to 0700", fileMode(looseDir.path) == 0o700)

let linkDir = base.appendingPathComponent("link")
try! FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: channelDir)
do {
    try ControlChannel.prepareDirectory(linkDir)
    t("a symlinked channel folder is refused", false)
} catch let error as ControlChannelError {
    t("a symlinked channel folder is refused", error.code == "insecure_channel")
} catch {
    t("a symlinked channel folder is refused", false)
}

let openDir = base.appendingPathComponent("open")
makeDirectory(openDir, mode: 0o777)
t("the world-writable parent cannot be prepared",
  { () -> Bool in
      do {
          try ControlChannel.prepareDirectory(openDir.appendingPathComponent("channel"))
          return false
      } catch let error as ControlChannelError {
          return error.code == "insecure_channel"
      } catch {
          return false
      }
  }())
_ = chmod(openDir.path, 0o700)

let tokenDir = base.appendingPathComponent("token")
try! ControlChannel.prepareDirectory(tokenDir)
let token = try! ControlChannel.writeToken(in: tokenDir)
t("a token is 64 hex characters", token.count == 64 && token.allSatisfy { $0.isHexDigit })
t("the token file is 0600", fileMode(ControlChannel.tokenURL(in: tokenDir).path) == 0o600)
t("the token reads back", (try? ControlChannel.readToken(in: tokenDir)) == token)
let secondToken = try! ControlChannel.writeToken(in: tokenDir)
t("a new token replaces the old one", secondToken != token && (try? ControlChannel.readToken(in: tokenDir)) == secondToken)

_ = chmod(ControlChannel.tokenURL(in: tokenDir).path, 0o644)
do {
    _ = try ControlChannel.readToken(in: tokenDir)
    t("a token readable by others is refused", false)
} catch let error as ControlChannelError {
    t("a token readable by others is refused", error.code == "insecure_channel")
} catch {
    t("a token readable by others is refused", false)
}
_ = chmod(ControlChannel.tokenURL(in: tokenDir).path, 0o600)

unlink(ControlChannel.tokenURL(in: tokenDir).path)
let tokenTarget = base.appendingPathComponent("token-target.txt")
FileManager.default.createFile(atPath: tokenTarget.path, contents: Data("keep".utf8),
                               attributes: [.posixPermissions: 0o600])
try! FileManager.default.createSymbolicLink(at: ControlChannel.tokenURL(in: tokenDir),
                                            withDestinationURL: tokenTarget)
do {
    _ = try ControlChannel.readToken(in: tokenDir)
    t("a symlinked token file is refused", false)
} catch let error as ControlChannelError {
    t("a symlinked token file is refused", error.code == "insecure_channel")
} catch {
    t("a symlinked token file is refused", false)
}

// ---- no controller

let emptyDir = base.appendingPathComponent("empty")
try! ControlChannel.prepareDirectory(emptyDir)
do {
    _ = try ControlChannelClient.request(command: "status", directory: emptyDir)
    t("a request without a controller fails", false)
} catch let error as ControlChannelError {
    t("a request without a controller is no_controller", error.code == "no_controller")
    t("the no-controller message is clear", error.message.contains("No ProxiRoute controller is running"))
} catch {
    t("a request without a controller fails", false)
}
do {
    _ = try ControlChannelClient.request(command: "status", directory: base.appendingPathComponent("missing"))
    t("a request in a missing folder fails", false)
} catch let error as ControlChannelError {
    t("a request in a missing folder is no_controller", error.code == "no_controller")
} catch {
    t("a request in a missing folder fails", false)
}

// ---- the server and the client over a real unix socket

let serverDir = base.appendingPathComponent("server")
var serverStarted = false
let server = ControlChannelServer(directory: serverDir) { request in
    switch request.command ?? "" {
    case "status":
        return ControlResponse(ok: true, status: sampleStatus)
    case "flows":
        return ControlResponse(ok: true, flows: [flow])
    case "kill":
        if request.id == 7 { return ControlResponse(ok: true, killed: true) }
        return ControlResponse(ok: false, code: "not_found",
                               error: "No live connection with id \(request.id ?? 0).", killed: false)
    case "reload":
        return ControlResponse(ok: true, reloaded: true, message: "Profile reloaded.")
    default:
        return ControlResponse.failure(code: "unknown_command", message: "Unknown command.")
    }
}
do {
    try server.start()
    serverStarted = true
} catch {
    t("the control server starts: \(error)", false)
}
t("the control server is listening", serverStarted)
let serverSocket = ControlChannel.socketURL(in: serverDir).path
let serverToken = ControlChannel.tokenURL(in: serverDir).path
t("the control socket is 0600", fileMode(serverSocket) == 0o600)
t("the control folder is 0700", fileMode(serverDir.path) == 0o700)
t("the control token file is 0600", fileMode(serverToken) == 0o600)
t("the control socket is a socket", { var info = stat(); return lstat(serverSocket, &info) == 0 && (info.st_mode & S_IFMT) == S_IFSOCK }())

if serverStarted {
    let statusAnswer = try! ControlChannelClient.request(command: "status", directory: serverDir)
    t("status round-trip is ok", statusAnswer.ok)
    t("status round-trip carries the state", statusAnswer.status == sampleStatus)
    let flowsAnswer = try! ControlChannelClient.request(command: "flows", directory: serverDir)
    t("flows round-trip is ok", flowsAnswer.ok)
    t("flows round-trip carries the flows", flowsAnswer.flows == [flow])
    let flowsJSON = CLIControl.jsonLine(flowsAnswer)
    t("the flows answer has no secret or address",
      !flowsJSON.contains("hunter2") && !flowsJSON.contains("203.0.113.9") && !flowsJSON.contains("token"))
    let killAnswer = try! ControlChannelClient.request(command: "kill", flowId: 7, directory: serverDir)
    t("kill round-trip closes the flow", killAnswer.ok && killAnswer.killed == true)
    let missingAnswer = try! ControlChannelClient.request(command: "kill", flowId: 99, directory: serverDir)
    t("kill of an unknown flow is not_found", !missingAnswer.ok && missingAnswer.code == "not_found" && missingAnswer.killed == false)
    let reloadAnswer = try! ControlChannelClient.request(command: "reload", directory: serverDir)
    t("reload round-trip is ok", reloadAnswer.ok && reloadAnswer.reloaded == true)
    t("reload round-trip has its message", reloadAnswer.message == "Profile reloaded.")

    // bad requests and authentication
    let goodToken = try! ControlChannel.readToken(in: serverDir)
    let wrongToken = try! ControlChannelClient.transact(
        line: ControlChannel.encodeLine(ControlRequest(token: "wrong", command: "status", id: nil))!,
        directory: serverDir)
    t("the wrong token is unauthorized", !wrongToken.ok && wrongToken.code == "unauthorized")
    let missingToken = try! ControlChannelClient.transact(
        line: Data("{\"command\":\"status\"}".utf8), directory: serverDir)
    t("a missing token is unauthorized", !missingToken.ok && missingToken.code == "unauthorized")
    let badJSON = try! ControlChannelClient.transact(line: Data("not json".utf8), directory: serverDir)
    t("bad JSON is bad_request", !badJSON.ok && badJSON.code == "bad_request")
    let emptyLine = try! ControlChannelClient.transact(line: Data(), directory: serverDir)
    t("an empty request is bad_request", !emptyLine.ok && emptyLine.code == "bad_request")
    let noCommand = try! ControlChannelClient.transact(
        line: ControlChannel.encodeLine(ControlRequest(token: goodToken, command: nil, id: nil))!,
        directory: serverDir)
    t("a request without a command is bad_request", !noCommand.ok && noCommand.code == "bad_request")
    let killNoId = try! ControlChannelClient.transact(
        line: ControlChannel.encodeLine(ControlRequest(token: goodToken, command: "kill", id: nil))!,
        directory: serverDir)
    t("kill without an id is bad_request", !killNoId.ok && killNoId.code == "bad_request")
    let unknown = try! ControlChannelClient.transact(
        line: ControlChannel.encodeLine(ControlRequest(token: goodToken, command: "format", id: nil))!,
        directory: serverDir)
    t("an unknown command is unknown_command", !unknown.ok && unknown.code == "unknown_command")
    let oversized = Data(repeating: 0x61, count: ControlChannel.maxRequestBytes + 10)
    let tooLarge = try! ControlChannelClient.transact(line: oversized, directory: serverDir)
    t("a request over the limit is too_large", !tooLarge.ok && tooLarge.code == "too_large")

    // a second controller on the same folder is refused and the first still answers
    let second = ControlChannelServer(directory: serverDir) { _ in ControlResponse(ok: true) }
    do {
        try second.start()
        t("a second controller is refused", false)
    } catch let error as ControlChannelError {
        t("a second controller is refused", error.code == "already_running")
    } catch {
        t("a second controller is refused", false)
    }
    let afterSecond = try! ControlChannelClient.request(command: "status", directory: serverDir)
    t("the first controller still answers after the second was refused", afterSecond.ok)
    t("the token of the running controller was not replaced",
      (try? ControlChannel.readToken(in: serverDir)) == goodToken)
}

server.stop()
t("stopping removes the socket file", !FileManager.default.fileExists(atPath: serverSocket))
t("stopping removes the token file", !FileManager.default.fileExists(atPath: serverToken))
t("a request after stop is no_controller",
  { () -> Bool in
      do {
          _ = try ControlChannelClient.request(command: "status", directory: serverDir)
          return false
      } catch let error as ControlChannelError {
          return error.code == "no_controller"
      } catch {
          return false
      }
  }())

// ---- stale and unsafe paths

let staleDir = base.appendingPathComponent("stale")
try! ControlChannel.prepareDirectory(staleDir)
let stalePath = ControlChannel.socketURL(in: staleDir).path
let rawSocket = socket(AF_UNIX, SOCK_STREAM, 0)
if rawSocket >= 0, var address = ControlChannel.socketAddress(path: stalePath) {
    let length = socklen_t(address.sun_len)
    _ = withUnsafePointer(to: &address) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            Darwin.bind(rawSocket, generic, length)
        }
    }
    Darwin.close(rawSocket)
}
t("a stale socket file is there before the start", FileManager.default.fileExists(atPath: stalePath))
let staleServer = ControlChannelServer(directory: staleDir) { _ in
    return ControlResponse(ok: true, status: sampleStatus)
}
var staleStarted = false
do {
    try staleServer.start()
    staleStarted = true
} catch {
    t("the server replaces a stale socket", false)
}
t("the server replaces a stale socket", staleStarted)
if staleStarted {
    let answer = try? ControlChannelClient.request(command: "status", directory: staleDir)
    t("the server on the stale path answers", answer?.ok == true)
}
staleServer.stop()
t("the stale path is gone after the stop", !FileManager.default.fileExists(atPath: stalePath))

let nonSocketDir = base.appendingPathComponent("nonsocket")
try! ControlChannel.prepareDirectory(nonSocketDir)
let nonSocketPath = ControlChannel.socketURL(in: nonSocketDir).path
FileManager.default.createFile(atPath: nonSocketPath, contents: Data("x".utf8))
let nonSocketServer = ControlChannelServer(directory: nonSocketDir) { _ in ControlResponse(ok: true) }
do {
    try nonSocketServer.start()
    t("a regular file at the socket path is refused", false)
} catch let error as ControlChannelError {
    t("a regular file at the socket path is refused", error.code == "insecure_channel")
} catch {
    t("a regular file at the socket path is refused", false)
}
t("the regular file at the socket path is left alone", FileManager.default.fileExists(atPath: nonSocketPath))

let symlinkServerDir = base.appendingPathComponent("symlink-server")
try! ControlChannel.prepareDirectory(symlinkServerDir)
let tokenTarget2 = base.appendingPathComponent("token-target-2.txt")
FileManager.default.createFile(atPath: tokenTarget2.path, contents: Data("keep".utf8),
                               attributes: [.posixPermissions: 0o600])
try! FileManager.default.createSymbolicLink(at: ControlChannel.tokenURL(in: symlinkServerDir),
                                            withDestinationURL: tokenTarget2)
let symlinkServer = ControlChannelServer(directory: symlinkServerDir) { _ in ControlResponse(ok: true) }
do {
    try symlinkServer.start()
    t("a server with a symlinked token file is refused", false)
} catch let error as ControlChannelError {
    t("a server with a symlinked token file is refused", error.code == "insecure_channel")
} catch {
    t("a server with a symlinked token file is refused", false)
}
t("the symlinked token target is untouched",
  (try? String(contentsOf: tokenTarget2, encoding: .utf8)) == "keep")
t("a refused start leaves no socket behind",
  !FileManager.default.fileExists(atPath: ControlChannel.socketURL(in: symlinkServerDir).path))

// ---- the shape of the sources and the sensitive fields

if let app = ProcessInfo.processInfo.environment["PROXIRoute_APP"] {
    let control = (try? String(contentsOfFile: app + "/ControlChannel.swift", encoding: .utf8)) ?? ""
    let controlLower = control.lowercased()
    t("the source of the channel is there", !control.isEmpty)
    t("the channel checks the peer with getpeereid", control.contains("getpeereid"))
    t("the channel makes the folder 0700 and the socket 0600",
      control.contains("0o700") && control.contains("0o600"))
    t("the channel opens the token without following a link", control.contains("O_NOFOLLOW"))
    t("the channel uses the timeout rule for sockets and polls",
      control.contains("SocketTimeout.timeValue") && control.contains("SocketTimeout.milliseconds"))
    t("the channel refuses a socket writable by others", control.contains("0o666") == false)
    t("the channel has no temporary path", !control.contains("/tmp/"))
    t("the channel speaks of no secret field",
      !controlLower.contains("password") && !controlLower.contains("credential"))
    t("the channel checks the peer uid before it answers", control.contains("peer == getuid()"))

    let runner = (try? String(contentsOfFile: app + "/CLIRunner.swift", encoding: .utf8)) ?? ""
    let queryPosition = runner.range(of: "CLIControl.query(in: options)")?.lowerBound
    let lockPosition = runner.range(of: "guard takeLock()")?.lowerBound
    t("the query commands run before the controller lock",
      queryPosition != nil && lockPosition != nil && queryPosition! < lockPosition!)
    t("the client queries take no lock of their own",
      !(runner.range(of: "private static func runControl") != nil
        && String(runner[runner.range(of: "private static func runControl")!.lowerBound...]).prefix(4000).contains("takeLock()")))
    t("the check reads the profile through the shared loader",
      runner.contains("try loadProfile(spec)") && runner.contains("runCheck"))
    t("the doctor of WP03 is kept in the command line",
      runner.contains("runDoctor(path: options.doctorPath, json: options.json)"))
    t("the CLI controller starts the control server",
      runner.contains("startControlServer()") && runner.contains("ControlChannelServer"))
    t("the CLI controller reloads through the shared loader", runner.contains("CLI.loadProfile(spec)"))
    t("the CLI controller never kills a process for a flow",
      runner.contains("killFlow") && !runner.contains("Darwin.kill(") && !runner.contains("kill(pid"))

    let gui = (try? String(contentsOfFile: app + "/ProxiRouteGUI.swift", encoding: .utf8)) ?? ""
    t("the GUI starts the control channel at launch", gui.contains("startControlChannel()"))
    t("the GUI stops the control channel when it terminates", gui.contains("controlServer?.stop()"))
    t("the GUI handler answers every command",
      ["case \"status\":", "case \"flows\":", "case \"kill\":", "case \"reload\":"].allSatisfy { gui.contains($0) })
    let viewModel = (try? String(contentsOfFile: app + "/ProxiRouteViewModel.swift", encoding: .utf8)) ?? ""
    t("the view model exposes the reload used by the GUI handler", viewModel.contains("func reloadActiveProfile()"))

    let arguments = (try? String(contentsOfFile: app + "/CLIArguments.swift", encoding: .utf8)) ?? ""
    t("the usage keeps the doctor of WP03",
      arguments.contains("--doctor [path]") && arguments.contains("read-only")
        && arguments.contains("tunnel is not started") && arguments.contains("exit code is 0"))
    let cliControl = (try? String(contentsOfFile: app + "/CLIControl.swift", encoding: .utf8)) ?? ""
    t("the check report has no secret field",
      !cliControl.lowercased().contains("password") && !cliControl.lowercased().contains("credential"))
} else {
    t("PROXIRoute_APP is set", false)
}

print(fails == 0 ? "wp09 cli automation tests: ALL PASS" : "wp09 cli automation tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
