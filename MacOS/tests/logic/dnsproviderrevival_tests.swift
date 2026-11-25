import Foundation

// The way out of a hold that has no way out.
//
// The round 89 found the circle that the round 87 closed half of. The entry
// of the dns proxy says "on", the system does not call the provider, the app
// sees that the provider is not there, and it turns the entry off so that
// the machine asks the resolver of the network again.
//
// But the entry being off is the reason the system does not call the
// provider, and the provider answering is the only thing that lets the entry
// be on again. The circle had no way out: the app was started again by hand,
// and a new app has an empty book.
//
// This file is the way out that the app gives itself. While the hold is on,
// the entry is written on again from time to time, the system is asked
// whether the provider answers, and the hold is let go when it does.
//
// The price is said out loud: while the entry is on and the provider is not
// there, the machine has no name at all. That is worse than plain text, and
// it is the reason the wait between two chances grows when the provider does
// not come back.
//
// The rules that are checked here:
//   - the three steps are tried in the order they are written down
//   - a step that was tried is not tried again
//   - one chance tries one step: a chance that tried all three of them would
//     keep the machine without its names three times as long
//   - the first chance is always due
//   - the wait between two chances grows with every chance that did not work,
//     and it stops at ten minutes
//   - the app asks for the chance where the hold says "leave it off"
//   - the app writes the entry off again when the provider does not come back
//   - the app asks the machine for a name before it lets the hold go
//   - the command line can do it by hand, and it tries the three steps one
//     after the other

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("dns provider revival tests:")

// ---------------------------------------------------------------- the three steps

check(DNSProviderRevival.allSteps.count == 3,
      "there are three steps to bring the provider back")
check(DNSProviderRevival.allSteps[0] == .writeTheEntryOn,
      "the first step is writing the entry on again")
check(DNSProviderRevival.allSteps[1] == .turnItOffAndOn,
      "the second step is turning the entry off and on again")
check(DNSProviderRevival.allSteps[2] == .takeItOutAndPutItBack,
      "the third step is taking the entry out and putting it back")

// the steps are told apart by the program that acts on them
check(DNSProviderRevival.Step.writeTheEntryOn != DNSProviderRevival.Step.turnItOffAndOn,
      "writing it on and turning it off and on are two things")
check(DNSProviderRevival.Step.turnItOffAndOn != DNSProviderRevival.Step.takeItOutAndPutItBack,
      "turning it off and on and taking it out are two things")
check(DNSProviderRevival.Result.theProviderIsBack != DNSProviderRevival.Result.theProviderIsNotBack,
      "the provider being back and not being back are two things")
check(DNSProviderRevival.Result.theSystemRefused != DNSProviderRevival.Result.theProviderIsBack,
      "the system refusing and the provider being back are two things")
check(DNSProviderRevival.Result.theSystemRefused != DNSProviderRevival.Result.theProviderIsNotBack,
      "the system refusing and the provider not being back are two things")

// ---------------------------------------------------------------- the steps one after the other

// the first step that was not tried is the one that comes next
check(DNSProviderRevival.nextStep(after: [:]) == .writeTheEntryOn,
      "the first step of all is the entry being written on again")
check(DNSProviderRevival.nextStep(after: [.writeTheEntryOn: .theProviderIsNotBack]) == .turnItOffAndOn,
      "after the first step the second one comes")
check(DNSProviderRevival.nextStep(after: [.writeTheEntryOn: .theProviderIsNotBack,
                                          .turnItOffAndOn: .theProviderIsNotBack]) == .takeItOutAndPutItBack,
      "after two steps the third one comes")
check(DNSProviderRevival.nextStep(after: [.writeTheEntryOn: .theProviderIsBack]) == .turnItOffAndOn,
      "a step that worked is not tried again either")

// all three steps tried: there is nothing left to try
check(DNSProviderRevival.nextStep(after: [.writeTheEntryOn: .theProviderIsBack,
                                          .turnItOffAndOn: .theProviderIsNotBack,
                                          .takeItOutAndPutItBack: .theProviderIsNotBack]) == nil,
      "three steps tried: there is no step left")

// ---------------------------------------------------------------- one step per chance

// The chance of the app tries one step: a chance that tried all three of
// them would keep the machine without its names three times as long.
check(DNSProviderRevival.step(forChance: 0) == .writeTheEntryOn,
      "the first chance writes the entry on again")
check(DNSProviderRevival.step(forChance: 1) == .turnItOffAndOn,
      "the second chance turns the entry off and on again")
check(DNSProviderRevival.step(forChance: 2) == .takeItOutAndPutItBack,
      "the third chance takes the entry out and puts it back")
check(DNSProviderRevival.step(forChance: 3) == .writeTheEntryOn,
      "the fourth chance starts the steps over again")
check(DNSProviderRevival.step(forChance: 7) == .turnItOffAndOn,
      "the steps keep on turning round")
check(DNSProviderRevival.step(forChance: 0) != DNSProviderRevival.step(forChance: 1),
      "two chances in a row do not try the same step")

// ---------------------------------------------------------------- when a chance is due

let now = Date()

// the first chance is always due: the provider is not there and the app has
// just started
check(DNSProviderRevival.isDue(lastAttempt: nil, now: now, interval: 300),
      "a chance that was never given is due at once")

// a chance that was just given is not due
check(!DNSProviderRevival.isDue(lastAttempt: now.addingTimeInterval(-10), now: now, interval: 300),
      "a chance that was given ten seconds ago is not due yet")
check(!DNSProviderRevival.isDue(lastAttempt: now.addingTimeInterval(-299), now: now, interval: 300),
      "a chance that was given four minutes and fifty nine seconds ago is not due yet")

// the wait is the wait
check(DNSProviderRevival.isDue(lastAttempt: now.addingTimeInterval(-300), now: now, interval: 300),
      "a chance that was given five minutes ago is due")
check(DNSProviderRevival.isDue(lastAttempt: now.addingTimeInterval(-3600), now: now, interval: 300),
      "a chance that was given an hour ago is due")

// ---------------------------------------------------------------- the wait between two chances

check(DNSProviderRevival.interval(afterFailures: 0) == 300,
      "the first wait is five minutes")
check(DNSProviderRevival.interval(afterFailures: 1) == 300,
      "the wait after one failure is five minutes")
check(DNSProviderRevival.interval(afterFailures: 2) == 600,
      "the wait after two failures is ten minutes")
check(DNSProviderRevival.interval(afterFailures: 3) == 600,
      "the wait after three failures is ten minutes")
check(DNSProviderRevival.interval(afterFailures: 10) == 600,
      "the wait after ten failures is ten minutes")
check(DNSProviderRevival.interval(afterFailures: 100) <= DNSProviderRevival.maximumInterval,
      "the wait never grows past the maximum")
check(DNSProviderRevival.interval(afterFailures: 0) >= DNSProviderRevival.firstInterval,
      "the wait is never shorter than the first one")

// ---------------------------------------------------------------- the numbers of the program

check(DNSProviderRevival.firstInterval == 300,
      "the first wait of the program is five minutes")
check(DNSProviderRevival.maximumInterval == 600,
      "the largest wait of the program is ten minutes")
check(DNSProviderRevival.waitForTheProvider == 30,
      "the provider is given thirty seconds to come back")
check(DNSProviderRevival.waitBetweenTheTwoWrites == 2,
      "the two writes of the second step are two seconds apart")

// ---------------------------------------------------------------- the way out is in the app

// The sources are found through the place the test was run from.
print("the way out is in the app:")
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
let viewModel = source("ProxiRouteViewModel.swift")
let cliArguments = source("CLIArguments.swift")
let cliRunner = source("CLIRunner.swift")

// The chance is given where the hold says "leave it off": that is the one
// place where the entry is off because the provider was not there.
check(viewModel.contains("giveTheProviderAnotherChanceIfItIsDue()"),
      "the app has a way to give the provider another chance")
let leaveItOff = between(viewModel, "case .leaveItOff:", "case .writeItOn:")
check(leaveItOff.contains("giveTheProviderAnotherChanceIfItIsDue()"),
      "the chance is given where the hold says to leave the entry off")

// The chance is only for the hold of the provider book: the hold of the
// fallback has its own way out.
let theChance = between(viewModel,
                        "private func giveTheProviderAnotherChanceIfItIsDue()",
                        "private func giveTheProviderAnotherChance()")
check(theChance.contains("guard providerBook.isHolding() else { return }"),
      "the chance is only for the hold of the provider book")

// One step per chance.
check(viewModel.contains("steps: [step]"),
      "a chance of the app tries one step only")

// The provider that comes back is not enough: the machine has to be able to
// get an answer for a name as well, or the entry goes off again and the
// machine asks the resolver of the network.
check(viewModel.contains("askTheMachine"),
      "the app asks the machine whether it can get a name")
check(viewModel.contains("machineHasAName: !dark"),
      "the answer of the machine is what the book is told")

// The entry goes off again when the provider does not come back: the machine
// asks the resolver of the network and has a name.
let didNotComeBack = between(viewModel, "The provider of the DNS proxy did not come back.", "private func theProviderIsThere()")
check(didNotComeBack.contains("applyDNSProxy()"),
      "the entry is written off again when the provider does not come back")

// The wait grows with every chance that did not work.
check(viewModel.contains("providerChancesThatFailed += 1"),
      "the app counts the chances that did not work")
check(viewModel.contains("providerChancesThatFailed = 0"),
      "the count of the chances that did not work is forgotten when one works")

// A refusal by the system is not a failed chance: nothing was tried, the
// entry was not touched, and the chance comes again at the next look.
let theRefusal = between(viewModel, "if refused {", "self.providerChances += 1")
check(theRefusal.contains("lastProviderChanceAt = nil"),
      "a chance that the system refused comes again at the next look")
check(!theRefusal.contains("providerChancesThatFailed += 1"),
      "a chance that the system refused is not a failed chance")
check(!theRefusal.contains("providerChances += 1"),
      "a chance that the system refused does not change the step")

// The revival says what the system answered when it would not read or write
// the entry: a refusal that is not said is a refusal nobody can see.
let revival = source("DNSProviderRevival.swift")
check(revival.contains("could not be read for the chance"),
      "the revival says what the system answered when it would not read the entry")
check(revival.contains("could not be written on again"),
      "the revival says what the system answered when it would not write the entry")
check(revival.contains("theSystemRefused"),
      "the refusal of the system is an answer of its own")

// ---------------------------------------------------------------- the way out is on the command line too

check(cliArguments.contains("--bring-the-dns-proxy-back"),
      "the command line has the way out in it")
check(cliArguments.contains("o.bringTheDNSProxyBack = true"),
      "the command line takes the way out")
check(cliRunner.contains("bringTheDNSProxyBack()"),
      "the command line does the way out")
check(cliRunner.contains("DNSProviderRevival.bringItBack("),
      "the command line uses the same steps the app uses")
// The command line tries the three steps one after the other: it does not
// give the steps of its own, so the whole list of them is tried.
check(!cliRunner.contains("steps: ["),
      "the command line tries the three steps one after the other")

print("dns provider revival tests: ok")
