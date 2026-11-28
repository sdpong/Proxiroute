import Foundation

// What the app does while the tunnel is down.
//
// The account C11 of the book of the diagnosis says that the app has to keep
// looking at the entry of the dns proxy while the tunnel is down, and that it
// must not write the entry on and must not give the provider a chance then.
// The report of the round of the thirtieth of November 2026 says it there
// (30.82.12).
//
// The rules that are checked here:
//   - a tunnel that has never been up does not close the gate
//   - a tunnel that has been up and went down closes the gate
//   - the gate is open again when the tunnel comes back
//   - the gate says that it closed only once, so that the line of the log is
//     the line of the event and not the line of every look of the app
//   - the chance of the provider is due at once when the tunnel comes back,
//     and the failures are not forgotten
//   - the app has the gate in front of the writing of the entry on
//   - the app has the gate in front of the chance of the provider
//   - the app does not have the gate in front of the writing of the entry
//     off: the machine must not be left in the dark
//   - the app keeps looking at the entry and keeps asking the machine while
//     the tunnel is down
//   - the app says out loud that the tunnel went down, and that it is up
//     again

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("tunnel down tests:")

// ---------------------------------------------------------------- the gate of the tunnel

// The tunnel has never been up: the gate is open.
//
// This is the start of the app, and the way out of the hold of the book of
// the provider has to work there: the chain of the round of the eighty ninth
// would be broken otherwise.
var gate = DNSWhenTheTunnelIsDown()
check(gate.canTheEntryBeWrittenOn,
      "a tunnel that has never been up: the entry can be written on")
check(gate.canTheProviderBeGivenAChance,
      "a tunnel that has never been up: the provider can be given a chance")

// The tunnel goes down before it was ever up: the gate stays open, and
// nothing is said about it. The gate was not closed, so there is no event
// to say.
check(gate.theTunnelWentDown() == false,
      "a tunnel that went down before it was up: the gate was not closed")
check(gate.canTheEntryBeWrittenOn,
      "a tunnel that went down before it was up: the entry can still be written on")
check(gate.canTheProviderBeGivenAChance,
      "a tunnel that went down before it was up: the provider can still be given a chance")

// The tunnel is up and it goes down: the gate is closed.
//
// The provider cannot answer while the tunnel is down: its way out is the
// tunnel. Writing the entry on then points the dns of the machine at a
// provider that has no way out, and the machine goes into the dark.
var down = DNSWhenTheTunnelIsDown()
check(down.theTunnelCameUp() == false,
      "a tunnel that comes up for the first time: it did not come back")
check(down.theTunnelWentDown() == true,
      "a tunnel that has been up and went down: the gate was just closed")
check(down.theTunnelWentDown() == false,
      "a tunnel that is still down: the gate was not closed again")
check(!down.canTheEntryBeWrittenOn,
      "a tunnel that has been up and went down: the entry is not written on")
check(!down.canTheProviderBeGivenAChance,
      "a tunnel that has been up and went down: the provider is not given a chance")

// The tunnel comes back: the gate is open again.
check(down.theTunnelCameUp() == true,
      "the tunnel came back: it came back")
check(down.theTunnelCameUp() == false,
      "a tunnel that is up: it did not come back again")
check(down.canTheEntryBeWrittenOn,
      "the tunnel came back: the entry can be written on again")
check(down.canTheProviderBeGivenAChance,
      "the tunnel came back: the provider can be given a chance again")

// The tunnel is up: the gate is open.
var up = DNSWhenTheTunnelIsDown()
up.theTunnelCameUp()
check(up.canTheEntryBeWrittenOn,
      "a tunnel that is up: the entry can be written on")
check(up.canTheProviderBeGivenAChance,
      "a tunnel that is up: the provider can be given a chance")

// ---------------------------------------------------------------- the clock of the chance

let start = Date(timeIntervalSince1970: 1_700_000_000)

// The chance of the provider is the writing of the entry on again, and the
// provider could not answer while the tunnel was down. So the chance waits
// for the wait of the hold while the tunnel is down.
var clock = DNSProviderChance()
clock.aChanceWasGiven(at: start)
clock.theChanceFailed()
clock.aChanceWasGiven(at: start.addingTimeInterval(400))
check(!clock.isDue(now: start.addingTimeInterval(400 + 299)),
      "the tunnel is down: the chance waits for the wait of the hold")

// The tunnel comes back: the chance is due at once.
//
// The tunnel coming back is a new thing, and the chance of it has not been
// given yet: the first chance after the tunnel comes back is due at once,
// and not in the time that was left of the interval of the last chance.
clock.theTunnelCameBack()
check(clock.lastChanceAt == nil,
      "the tunnel came back: the time of the last chance is forgotten")
check(clock.isDue(now: start.addingTimeInterval(400 + 1)),
      "the tunnel came back: the chance is due at once")
check(clock.isDue(now: start.addingTimeInterval(400 + 2)),
      "the tunnel came back: the chance stays due")

// The failures are not forgotten: they were real failures.
check(clock.failures == 1,
      "the tunnel came back: the failures of the chances that did not work are not forgotten")

// The clock of the chance runs on its own from there.
clock.aChanceWasGiven(at: start.addingTimeInterval(500))
check(!clock.isDue(now: start.addingTimeInterval(500 + 299)),
      "the tunnel came back: the wait of the chance is the grown one")

// ---------------------------------------------------------------- the shapes of the app

// The sources are found through the place the test was run from.
print("the gate of the tunnel is in the app:")
let appDir: URL
if let tests = ProcessInfo.processInfo.environment["PROXIRoute_TESTS"] {
    appDir = URL(fileURLWithPath: tests)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/ProxiRoute")
} else {
    appDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/ProxiRoute")
}
func source(_ name: String) -> String {
    let path = appDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
// The text between two marks, so that a branch of a switch can be looked at
// without the rest of the file.
func between(_ text: String, _ from: String, _ to: String) -> String {
    guard let start = text.range(of: from) else { return "" }
    let rest = text[start.upperBound...]
    guard let end = rest.range(of: to) else { return "" }
    return String(rest[rest.startIndex..<end.lowerBound])
}
// How often a text is written in a text.
func times(_ needle: String, in text: String) -> Int {
    return text.components(separatedBy: needle).count - 1
}

let viewModel = source("ProxiRouteViewModel.swift")
let chanceSource = source("DNSProviderChance.swift")
let gateSource = source("DNSWhenTheTunnelIsDown.swift")

check(!viewModel.isEmpty, "the source of the app is there to be looked at")
check(!gateSource.isEmpty, "the source of the gate of the tunnel is there to be looked at")

// The app keeps the gate of the tunnel.
check(viewModel.contains("private var whenTheTunnelIsDown = DNSWhenTheTunnelIsDown()"),
      "the app keeps the gate of the tunnel")

// The gate is closed when the tunnel goes down, in the place where the app
// sees that the tunnel is down, and in the place where the tunnel is stopped.
let theTunnelIsUp = between(viewModel,
                            "private func checkTunnelIsUp()",
                            "private func repairStoppedTunnel()")
check(theTunnelIsUp.contains("whenTheTunnelIsDown.theTunnelWentDown()"),
      "the app closes the gate when the app sees that the tunnel is down")
let theTunnelIsStopped = between(viewModel,
                                 "func stopProxy(completion:",
                                 "private func clearExtensionMemory(")
check(theTunnelIsStopped.contains("whenTheTunnelIsDown.theTunnelWentDown()"),
      "the app closes the gate when the tunnel is stopped")

// The gate is open again when the tunnel comes up, and the clock of the
// chance starts over with it.
let theTunnelCameUp = between(viewModel,
                               "private func setupLogPolling(session: NETunnelProviderSession)",
                               "private func startTunnelKeeper()")
check(theTunnelCameUp.contains("whenTheTunnelIsDown.theTunnelCameUp()"),
      "the app opens the gate when the tunnel comes up")
check(theTunnelCameUp.contains("providerChance.theTunnelCameBack()"),
      "the app starts the clock of the chance over when the tunnel comes up")

// The gate is in front of the chance of the provider: the chance is the
// writing of the entry on, and it is not given while the tunnel is down.
let leaveItOff = between(viewModel, "case .leaveItOff:", "case .writeItOn:")
check(leaveItOff.contains("whenTheTunnelIsDown.canTheProviderBeGivenAChance"),
      "the gate is in front of the chance of the provider")
check(leaveItOff.contains("giveTheProviderAnotherChanceIfItIsDue()"),
      "the chance of the provider is still given when the gate is open")
if let theGate = leaveItOff.range(of: "whenTheTunnelIsDown.canTheProviderBeGivenAChance"),
   let theChance = leaveItOff.range(of: "giveTheProviderAnotherChanceIfItIsDue()") {
    check(theGate.lowerBound < theChance.lowerBound,
          "the gate is in front of the chance of the provider, and not behind it")
} else {
    check(false, "the gate is in front of the chance of the provider, and not behind it")
}

// The gate is in front of the writing of the entry on: the entry is not
// written on while the tunnel is down.
let writeItOn = between(viewModel, "case .writeItOn:", "case .writeItOff:")
check(writeItOn.contains("whenTheTunnelIsDown.canTheEntryBeWrittenOn"),
      "the gate is in front of the writing of the entry on")
check(writeItOn.contains("applyDNSProxy(from: \"the check\")"),
      "the entry is still written on when the gate is open")
if let theGate = writeItOn.range(of: "whenTheTunnelIsDown.canTheEntryBeWrittenOn"),
   let theWrite = writeItOn.range(of: "applyDNSProxy(from: \"the check\")") {
    check(theGate.lowerBound < theWrite.lowerBound,
          "the gate is in front of the writing of the entry on, and not behind it")
} else {
    check(false, "the gate is in front of the writing of the entry on, and not behind it")
}

// The gate is not in front of the writing of the entry off: the machine must
// not be left in the dark.
let writeItOff = between(viewModel, "case .writeItOff:", "\n            }")
check(!writeItOff.contains("whenTheTunnelIsDown"),
      "the gate is not in front of the writing of the entry off: the machine must not be left in the dark")

// The entry is still looked at while the tunnel is down, and the provider is
// still asked whether it answers.
let checkTheProvider = between(viewModel, "case .checkTheProvider:", "case .leaveItOff:")
check(checkTheProvider.contains("self.checkTheDNSProxyAnswers()"),
      "the app still asks the provider whether it answers while the tunnel is down")
check(!theTunnelIsUp.contains("stopDNSCheckTimer"),
      "the app keeps looking at the entry while the tunnel is down")

// The lines of the log are said at the two events, and once each.
//
// The app looks at the entry every fifteen seconds and at the tunnel every
// ten seconds. A line that is said on every one of those looks would fill the
// log with the same words for as long as the tunnel is down, and the log is
// read for what happened, not for what is.
let theLineOfTheTunnelDown = "the tunnel is down: the entry of the dns proxy is not written on and the provider is not given a chance"
let theLineOfTheTunnelUp = "the tunnel is up again: the entry of the dns proxy is written on and the provider is given a chance at once"
check(times(theLineOfTheTunnelDown, in: viewModel) == 1,
      "the line of the tunnel going down is said in one place only")
check(times(theLineOfTheTunnelUp, in: viewModel) == 1,
      "the line of the tunnel coming back is said in one place only")
check(theTunnelIsUp.contains("sayTheTunnelIsDown()"),
      "the app says that the tunnel is down where it sees that the tunnel is down")
check(theTunnelCameUp.contains(theLineOfTheTunnelUp),
      "the app says that the tunnel is up again where the tunnel comes up")
check(!leaveItOff.contains("sayTheTunnelIsDown()"),
      "the gate says nothing in the branch that runs every fifteen seconds")
check(!writeItOn.contains("sayTheTunnelIsDown()"),
      "the gate says nothing in the branch that writes the entry on")
check(!writeItOff.contains("sayTheTunnelIsDown()"),
      "the gate says nothing in the branch that writes the entry off")

// The clock of the chance has the door of the tunnel that came back, and it
// does not forget the failures there.
check(chanceSource.contains("mutating func theTunnelCameBack()"),
      "the clock of the chance has a door for the tunnel that came back")
let theTunnelCameBack = between(chanceSource, "mutating func theTunnelCameBack()", "\n    }")
check(theTunnelCameBack.contains("lastChanceAt = nil"),
      "the tunnel that came back takes the time of the last chance away")
check(!theTunnelCameBack.contains("failures"),
      "the tunnel that came back does not forget the failures")

print("tunnel down tests: ok")
