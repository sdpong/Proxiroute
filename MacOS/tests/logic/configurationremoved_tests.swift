// the tests of the moment the system took the configuration away.
//
// The extension says in the provider's stop callback that the system took the
// configuration of the dns proxy away:
//
//   DNS proxy stopping: the configuration was removed (10)
//
// The app reads that line out of the unified log. Before this round the app
// put it in the window and said nothing in its own log, and that silence is
// what made the night of the twenty sixth of November 2026 impossible to
// read: the system took the configuration away at twenty three hours and
// seven minutes, the app's write was refused a hundred and thirty nine
// milliseconds later, and nothing in the log of the app said that the system
// had taken it.
//
// These tests say three things: that the line of the removal is told apart
// from the other stops of the provider, that the moment of the event is put
// in the words of the log, and that the app says the moment out loud in its
// own log.
//
// The line says what happened and not who asked for it: the app takes the
// entry out of the system now and then, and the system tells the provider
// the same thing when it does. The other line - the one that says that the
// app did it - is the one that tells the two apart.

import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    if ok { print("  ok   \(what)") } else { failures += 1; print("  FAIL \(what)") }
}

// The three stops of the provider of the dns proxy, as the extension writes
// them. The first one is the removal, the second is a disable and the third
// is the start.
let removedRaw = "2026-11-26 23:07:09.306 Df com.sdpong.proxiroute.extension[699:9764b] [com.sdpong.proxiroute.extension:provider] DNS proxy stopping: the configuration was removed (10)"
let disabledRaw = "2026-11-26 23:06:38.455 Df com.sdpong.proxiroute.extension[699:95833] [com.sdpong.proxiroute.extension:provider] DNS proxy stopping: the configuration was disabled (9)"
let startingRaw = "2026-11-26 23:13:25.592 Df com.sdpong.proxiroute.extension[699:9763b] [com.sdpong.proxiroute.extension:provider] DNS proxy starting"

let removed = ExtensionLogReader.parseCompact(removedRaw)
let disabled = ExtensionLogReader.parseCompact(disabledRaw)
let starting = ExtensionLogReader.parseCompact(startingRaw)

check(removed != nil, "the line of the removal is read")
check(disabled != nil, "the line of the disable is read")
check(starting != nil, "the line of the start is read")

check(removed?.theConfigurationWasRemoved == true,
      "the system that took the configuration away is told apart")
check(disabled?.theConfigurationWasRemoved == false,
      "a configuration that was disabled is not a removal")
check(starting?.theConfigurationWasRemoved == false,
      "a start of the provider is not a removal")

// The moment of the event, in the words the log itself uses.
check(removed.map { ExtensionLogReader.theMoment(of: $0.date) } == "2026-11-26 23:07:09.306",
      "the moment of the removal is said as the log says it")
check(disabled.map { ExtensionLogReader.theMoment(of: $0.date) } == "2026-11-26 23:06:38.455",
      "the moment of the disable is said as the log says it")

// A line of the extension that has nothing to do with the provider is not a
// removal either.
let aName = ExtensionLogReader.parseCompact("2026-11-26 23:07:03.852 Df com.sdpong.proxiroute.extension[699:968b4] [com.sdpong.proxiroute.extension:provider] DNSStatus running road light queries 220 answers 122 names 40")
check(aName?.theConfigurationWasRemoved == false,
      "a line about the names of the machine is not a removal")
let aStop = ExtensionLogReader.parseCompact("2026-11-26 23:13:26.150 Df com.sdpong.proxiroute.extension[699:9763b] [com.sdpong.proxiroute.extension:provider] DNS proxy stopping: stopped by the user (1)")
check(aStop?.theConfigurationWasRemoved == false,
      "a provider that was stopped by the person is not a removal")

// The app says it out loud in its own log.
func readAppFile(_ name: String) -> String {
    let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
        .appendingPathComponent(name)
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
}
let viewModelSource = readAppFile("ProxiRouteViewModel.swift")
check(viewModelSource.contains("the configuration of the dns proxy was removed: the extension said"),
      "the app says in its own log that the configuration was removed")
check(viewModelSource.contains("line.theConfigurationWasRemoved"),
      "the app listens for the line of the removal")

if failures > 0 {
    print("  \(failures) check(s) failed")
    exit(1)
}
print("  all the checks are green")
exit(0)
