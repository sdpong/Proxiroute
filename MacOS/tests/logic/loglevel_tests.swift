// LogLevel: the five levels of the log, and the gate that lets the lines
// through.
//
// The level of the log is the quietest line that is written. A line says
// what it is, and the level says how much of the log is written down.
//
// The gates are three and they are in an order: the level first, then the
// name of the app's own question, then the table of the lines that were
// said. The name is a gate of its own and the level does not take it away:
// at debug the lines of the app's own questions are still not written.
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// MARK: - the five levels

t("there are five levels", LogLevel.allCases.count == 5)
t("the order is error, warning, notice, info, debug",
  LogLevel.allCases.map { $0.name } == ["error", "warning", "notice", "info", "debug"])
t("an error is quieter than a warning", LogLevel.error < LogLevel.warning)
t("a warning is quieter than a notice", LogLevel.warning < LogLevel.notice)
t("a notice is quieter than an info", LogLevel.notice < LogLevel.info)
t("an info is quieter than a debug", LogLevel.info < LogLevel.debug)

// The name is what is written down and what is handed over from the app to
// the extension, so it has to survive the trip.
for level in LogLevel.allCases {
    t("the name of \(level.name) is read back", LogLevel.level(named: level.name) == level)
}
t("the name of a level is read back in big letters", LogLevel.level(named: "DEBUG") == .debug)
t("the name of a level is read back with spaces around it", LogLevel.level(named: " info ") == .info)
t("a name that is not a level is not a level", LogLevel.level(named: "loud") == nil)
t("an empty name is not a level", LogLevel.level(named: "") == nil)
t("the number of a level is read back", LogLevel.level(raw: 4) == .debug)
t("a number that is not a level is not a level", LogLevel.level(raw: 9) == nil)

// MARK: - the gate

// What is written at a level of the log.
func written(at threshold: LogLevel) -> [LogLevel] {
    return LogLevel.allCases.filter { $0.isWritten(at: threshold) }
}

t("at the level of the error only the error is written",
  written(at: .error) == [.error])
t("at the level of the warning the error and the warning are written",
  written(at: .warning) == [.error, .warning])
t("at the level of the notice the error, the warning and the notice are written",
  written(at: .notice) == [.error, .warning, .notice])
t("at the level of the info everything but the debug is written",
  written(at: .info) == [.error, .warning, .notice, .info])
t("at the level of the debug everything is written",
  written(at: .debug) == [.error, .warning, .notice, .info, .debug])

// The debug level holds every level, including the debug lines themselves.
t("the debug level lets every level through",
  LogLevel.allCases.allSatisfy { $0.isWritten(at: .debug) })
t("the debug level is not held back by itself",
  LogLevel.debug.isWritten(at: .debug))

// MARK: - the level the app chooses

// The app hands the level over with the configuration of the provider, and
// the extension reads it there.
ProviderDiagnostics.theLevel = .info
ProviderDiagnostics.takeLevel(from: ["logLevel": "debug"])
t("the level of the configuration is taken", ProviderDiagnostics.theLevel == .debug)
ProviderDiagnostics.takeLevel(from: ["logLevel": "warning"])
t("the level of the configuration is taken again", ProviderDiagnostics.theLevel == .warning)
ProviderDiagnostics.takeLevel(from: ["logLevel": "loud"])
t("a level that is not known is left alone", ProviderDiagnostics.theLevel == .warning)
ProviderDiagnostics.takeLevel(from: ["somethingElse": "debug"])
t("a configuration without a level is left alone", ProviderDiagnostics.theLevel == .warning)
ProviderDiagnostics.takeLevel(from: nil)
t("no configuration at all is left alone", ProviderDiagnostics.theLevel == .warning)

// MARK: - the gates of the extension

let extensionDir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? ""
let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
func source(_ name: String, in folder: String) -> String {
    guard let text = try? String(contentsOfFile: folder + "/" + name, encoding: .utf8) else { return "" }
    return text
}
let diagnosticsSource = source("ProviderDiagnostics.swift", in: extensionDir)
let providerSource = source("DNSProxyProvider.swift", in: extensionDir)
let appProviderSource = source("AppProxyProvider.swift", in: extensionDir)
let viewModelSource = source("ProxiRouteViewModel.swift", in: appDir)
let readerSource = source("ExtensionLogReader.swift", in: appDir)

t("the sources were found",
  !diagnosticsSource.isEmpty && !providerSource.isEmpty && !appProviderSource.isEmpty
  && !viewModelSource.isEmpty && !readerSource.isEmpty)

// A piece of a source, from one mark to the next one.
func section(of source: String, from start: String, to end: String) -> String {
  guard let a = source.range(of: start),
        let b = source.range(of: end, range: a.upperBound..<source.endIndex) else { return "" }
  return String(source[a.lowerBound..<b.lowerBound])
}

// The order of the gates: the level first, then the name, then the table.
let theLevelGate = diagnosticsSource.range(of: "level.isWritten(at:")
let theNameGate = diagnosticsSource.range(of: "guard !OwnQuestions.isOurs(name) else { return }")
let theTableGate = diagnosticsSource.range(of: "guard shouldSay(key, every: interval) else { return }")
t("the gate of the level is in front of the gate of the name",
  theLevelGate != nil && theNameGate != nil && theLevelGate!.lowerBound < theNameGate!.lowerBound)
t("the gate of the name is in front of the table of the lines that were said",
  theNameGate != nil && theTableGate != nil && theNameGate!.lowerBound < theTableGate!.lowerBound)

// The name of the app's own question is a gate of its own: the level does
// not take it away.
t("the gate of the name is not behind the level of the debug",
  !diagnosticsSource.contains("if ProviderDiagnostics.theLevel == .debug"))
t("the name of the app's own question is still not written at the level of the debug",
  theNameGate != nil)

// The lines the app reads are not held back by the level: the window of the
// dns proxy would be empty without them.
t("there is a way to write a line that the app reads",
  diagnosticsSource.contains("static func noteTheState"))
t("the state of the dns proxy is written that way",
  providerSource.contains("ProviderDiagnostics.noteTheState(DNSStatusWriter.make("))
t("the road of the resolvers is written that way",
  providerSource.contains("ProviderDiagnostics.noteTheState(\"DNS road: dark\")"))

// Every line of the extension says what level it is.
func calls(in source: String) -> [String] {
    var out: [String] = []
    var rest = Substring(source)
    while let start = rest.range(of: "ProviderDiagnostics.note(") {
        var call = ""
        for line in rest[start.lowerBound...].split(separator: "\n", omittingEmptySubsequences: false) {
            call += line + "\n"
            if line.hasSuffix(")") { break }
        }
        out.append(call)
        rest = rest[start.upperBound...]
    }
    return out
}
let providerCalls = calls(in: providerSource)
t("the calls of the logger were found", providerCalls.count > 30)
let callsWithoutALevel = providerCalls.filter { !$0.contains("level:") }
t("every line of the provider says what level it is", callsWithoutALevel.isEmpty)

// MARK: - the app hands the level over

t("the level goes with the configuration of the tunnel",
  viewModelSource.contains("options[\"logLevel\"] = logLevel.name"))
t("the level goes with the configuration of the dns proxy",
  viewModelSource.contains("configuration[\"logLevel\"] = logLevel.name"))
t("a change of the level restarts the tunnel",
  viewModelSource.contains("restartTheTunnelForTheNewLevel()"))
t("the level is read out of the settings of the app",
  viewModelSource.contains("UserDefaults.standard.string(forKey: \"logLevel\")"))

// The app reads the log with the kinds of lines that the extension writes.
t("the app asks for the lines of the info and of the debug kind",
  readerSource.contains("\"--info\", \"--debug\""))

// MARK: - the log says what level it was written at

// A log that says nothing about the level it was written at cannot be read:
// at the level of the error the line that says the level is the only line
// that is there, and a log of errors that cannot say what it leaves out is a
// log that cannot be read either.
t("there is a way to write the level of the log whatever the level is",
  diagnosticsSource.contains("static func noteTheLevel"))
let noteTheLevelBody = section(of: diagnosticsSource, from: "static func noteTheLevel()", to: "\n    }")
t("the level of the log does not go through the level of the log",
  !noteTheLevelBody.isEmpty && !noteTheLevelBody.contains("isWritten(at:"))
t("the tunnel says what level the log was written at",
  appProviderSource.contains("ProviderDiagnostics.noteTheLevel()"))
t("the dns proxy says what level the log was written at",
  providerSource.contains("ProviderDiagnostics.noteTheLevel()"))

// MARK: - the two providers and the one level

// The dns proxy is a provider of its own and it reads the level out of its
// own configuration when it starts. The configuration is written again when
// the level changes, or the dns proxy would start with the level that was
// chosen before and would take the log of the tunnel down with it: the level
// is one for the whole extension, and the two providers share it.
//
// Measured on this machine on the second of December 2026: the level was
// changed to debug and to error, and the configuration of the dns proxy in
// the preferences of the system still said "info".
let setLogLevelBody = section(of: viewModelSource, from: "func setLogLevel(", to: "\n    func ")
t("the change of the level was found", !setLogLevelBody.isEmpty)
t("a change of the level writes the configuration of the dns proxy again",
  setLogLevelBody.contains("applyDNSProxy(from: \"the level of the log\")"))
t("a change of the level restarts the tunnel",
  setLogLevelBody.contains("restartTheTunnelForTheNewLevel()"))

// The level is left alone when the configuration does not carry one: the
// dns proxy starts without a level in some cases, and it must not take the
// level of the tunnel down with it.
ProviderDiagnostics.theLevel = .debug
ProviderDiagnostics.takeLevel(from: ["somethingElse": "info"])
t("a configuration of the dns proxy without a level leaves the level alone",
  ProviderDiagnostics.theLevel == .debug)

// MARK: - the activity log is a log as well

// The activity log of the extension is the window of the app, and the level
// of the log says how much of it is written down: a line that the level
// holds back is not in the window either.
t("the activity log of the extension is behind the gate of the level",
  appProviderSource.contains("guard level.isWritten(at: ProviderDiagnostics.theLevel) else { return }")
  && appProviderSource.contains("guard LogLevel.level(of: level).isWritten(at: ProviderDiagnostics.theLevel) else { return }"))
t("the activity log of the app is behind the gate of the level",
  viewModelSource.contains("guard AppLog.level(of: level).isWritten(at: AppLog.theLevel) else { return }"))

// The three words of the activity log and the five levels of the log are one
// rule and not two.
t("the word ERROR is the level of the error",
  LogLevel.level(of: "ERROR") == .error)
t("the word WARN is the level of the warning",
  LogLevel.level(of: "WARN") == .warning)
t("the word INFO is the level of the info",
  LogLevel.level(of: "INFO") == .info)
t("a word that is not one of the three is the level of the info",
  LogLevel.level(of: "hello") == .info)

// MARK: - the count of the names and the level of the log

// The count of the names is not held back by the level of the log: the
// level says how much of the log is written down, and not what the machine
// did. A count that stopped with the transcript would say that the program
// got no names when it got many, and the summary of the road would say the
// opposite of the truth.
let theCountOfTheNames = providerSource.range(of: "DNSTCPBook.shared.noteName(overTCP: kind == .tcp)")
t("the count of the names was found", theCountOfTheNames != nil)
if let theCountOfTheNames {
  let beforeTheCount = providerSource[providerSource.startIndex..<theCountOfTheNames.lowerBound]
  let theAnswer = beforeTheCount.range(of: "guard let remote = DNSParser.remoteAnswer(answer) else { return nil }")
  let theLevelInFront = theAnswer.map {
    let between = beforeTheCount[$0.upperBound...]
    return between.contains("theLevel") || between.contains("isWritten(at:")
  } ?? false
  t("the count of the names is not behind the gate of the level", !theLevelInFront)
}

print(fails == 0 ? "log level tests: ALL PASS" : "log level tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
