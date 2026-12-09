import Foundation

// What the app does while the tunnel is down.
//
// The account C11 of the book of the diagnosis says that the app has to keep
// looking at the entry of the dns proxy while the tunnel is down. The report
// of the round of the twenty eighth of November 2026 (30.92.2) says it there.
//
// The round of the twenty eighth of November also put a gate in front of the
// writing of the entry on and in front of the chance of the provider, on the
// premise that the provider cannot answer while the tunnel is down - its way
// out is the tunnel. That premise was measured to be false on the twenty
// eighth of November 2026 (30.93.2): while the app believed the tunnel to be
// down, the provider answered, over a door that does not go through the
// tunnel.
//
// So the gate is taken back, and the rules that are checked here are:
//   - the type of the tunnel has no gate in it
//   - the app has no gate in front of the writing of the entry on
//   - the app has no gate in front of the chance of the provider
//   - the app has no gate in front of the writing of the entry off either
//   - the tunnel does not touch the clock of the chance
//   - the app keeps looking at the entry and keeps asking the machine while
//     the tunnel is down
//   - the type remembers the tunnel, and it says the two events out loud
//     once each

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

// ---------------------------------------------------------------- the memory of the tunnel

// The tunnel is down, and the app says so once.
var tunnel = DNSWhenTheTunnelIsDown()
check(tunnel.isTheTunnelDown == false,
      "a tunnel that has not gone down is not down")
check(tunnel.theTunnelWentDown() == true,
      "the tunnel going down is said once")
check(tunnel.isTheTunnelDown,
      "the app knows that the tunnel is down")
check(tunnel.theTunnelWentDown() == false,
      "the tunnel going down is not said again while it stays down")
check(tunnel.theTunnelCameUp() == true,
      "the tunnel coming back is said once")
check(tunnel.isTheTunnelDown == false,
      "the app knows that the tunnel is up again")
check(tunnel.theTunnelCameUp() == false,
      "the tunnel coming back is not said again while it stays up")

// The state can be given from the outside, so that a test can start in the
// middle of a tunnel that is down.
var begun = DNSWhenTheTunnelIsDown(isTheTunnelDown: true)
check(begun.isTheTunnelDown,
      "a tunnel that is down can be given to the app")
check(begun.theTunnelCameUp() == true,
      "a tunnel that was down says that it came back")

// ---------------------------------------------------------------- the gate is not there

var appDir: URL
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
let tunnelSource = source("DNSWhenTheTunnelIsDown.swift")

check(!viewModel.isEmpty, "the source of the app is there to be looked at")
check(!tunnelSource.isEmpty, "the source of the memory of the tunnel is there to be looked at")

// The type of the tunnel has no gate in it.
check(!tunnelSource.contains("canTheEntryBeWrittenOn"),
      "the memory of the tunnel does not say whether the entry may be written on")
check(!tunnelSource.contains("canTheProviderBeGivenAChance"),
      "the memory of the tunnel does not say whether the provider may be given a chance")
check(!tunnelSource.contains("hasTheTunnelBeenUp"),
      "the memory of the tunnel does not keep a gate that a tunnel that has never been up would not close")

// The app has no gate in front of the chance of the provider: the chance is
// the writing of the entry on, and the provider answers while the tunnel is
// down (it was measured on the twenty eighth of November 2026).
let leaveItOff = between(viewModel, "case .leaveItOff:", "case .writeItOn:")
check(!leaveItOff.contains("whenTheTunnelIsDown"),
      "the app does not ask the tunnel before it gives the chance of the provider")
check(leaveItOff.contains("giveTheProviderAnotherChanceIfItIsDue()"),
      "the chance of the provider is given while the tunnel is down as it is at any other time")

// The app has no gate in front of the writing of the entry on.
let writeItOn = between(viewModel, "case .writeItOn:", "case .writeItOff:")
check(!writeItOn.contains("whenTheTunnelIsDown"),
      "the app does not ask the tunnel before it writes the entry on")
check(writeItOn.contains("applyDNSProxy(from: \"the check\")"),
      "the entry is written on while the tunnel is down as it is at any other time")

// The app has no gate in front of the writing of the entry off either: the
// machine must not be left in the dark.
let writeItOff = between(viewModel, "case .writeItOff:", "case .checkTheProvider:")
check(!writeItOff.contains("whenTheTunnelIsDown"),
      "the app does not ask the tunnel before it writes the entry off")

// The tunnel does not touch the clock of the chance.
check(!chanceSource.contains("theTunnelCameBack"),
      "the clock of the chance does not have a door for the tunnel")
check(!viewModel.contains("providerChance.theTunnelCameBack()"),
      "the app does not start the clock of the chance over when the tunnel comes back")

// The app keeps looking at the entry while the tunnel is down.
let theTunnelIsUp = between(viewModel,
                            "private func checkTunnelIsUp()",
                            "private func repairStoppedTunnel()")
check(!theTunnelIsUp.contains("stopDNSCheckTimer()"),
      "the timer that looks at the entry of the dns proxy is not stopped when the tunnel goes down")
check(!theTunnelIsUp.contains("stopProxy()"),
      "the tunnel going down does not stop the proxy of the app")

// The app keeps the memory of the tunnel, and it says the two events out
// loud, once each.
check(viewModel.contains("private var whenTheTunnelIsDown = DNSWhenTheTunnelIsDown()"),
      "the app keeps the memory of the tunnel")
check(theTunnelIsUp.contains("whenTheTunnelIsDown.theTunnelWentDown()"),
      "the app remembers that the tunnel went down where it sees that it is down")
let theTunnelIsStopped = between(viewModel,
                                 "func stopProxy(completion:",
                                 "private func clearExtensionMemory(")
check(theTunnelIsStopped.contains("whenTheTunnelIsDown.theTunnelWentDown()"),
      "the app remembers that the tunnel went down when the tunnel is stopped")
let theTunnelCameUp = between(viewModel,
                               "private func setupLogPolling(session: NETunnelProviderSession, round: Int)",
                               "private func startTunnelKeeper()")
check(theTunnelCameUp.contains("whenTheTunnelIsDown.theTunnelCameUp()"),
      "the app remembers that the tunnel came up where the tunnel comes up")

// The app looks at the tunnel every ten seconds. A line that is said on
// every one of those looks would fill the log with the same words for as long
// as the tunnel is down, and the log is read for what happened, not for what
// is.
let theLineOfTheTunnelDown = "the tunnel is down: the app keeps looking at the entry of the dns proxy and the provider"
let theLineOfTheTunnelUp = "the tunnel is up again: the app keeps looking at the entry of the dns proxy and the provider"
check(times(theLineOfTheTunnelDown, in: viewModel) == 1,
      "the line of the tunnel going down is said in one place only")
check(times(theLineOfTheTunnelUp, in: viewModel) == 1,
      "the line of the tunnel coming back is said in one place only")
check(theTunnelIsUp.contains("sayTheTunnelIsDown()"),
      "the app says that the tunnel is down where it sees that the tunnel is down")
check(theTunnelCameUp.contains(theLineOfTheTunnelUp),
      "the app says that the tunnel is up again where the tunnel comes up")
check(!leaveItOff.contains("sayTheTunnelIsDown()"),
      "the branch that runs every fifteen seconds says nothing about the tunnel")
check(!writeItOn.contains("sayTheTunnelIsDown()"),
      "the branch that writes the entry on says nothing about the tunnel")
check(!writeItOff.contains("sayTheTunnelIsDown()"),
      "the branch that writes the entry off says nothing about the tunnel")

print("tunnel down tests: ok")
