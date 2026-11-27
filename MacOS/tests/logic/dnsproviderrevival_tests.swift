import Foundation
import NetworkExtension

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

// ---------------------------------------------------------------- the step that is named is the step that is tried

// The chance of the app names the step it wants to try, and that step has to
// be the one that is tried. The walk of the steps used to start at the first
// step of the list of all of them every time, so the second and the third
// chance of the app tried nothing at all and said "the provider did not come
// back" without asking anybody anything.
check(DNSProviderRevival.nextStep(after: [:], among: [.turnItOffAndOn]) == .turnItOffAndOn,
      "a chance that names the second step tries the second step")
check(DNSProviderRevival.nextStep(after: [:], among: [.takeItOutAndPutItBack]) == .takeItOutAndPutItBack,
      "a chance that names the third step tries the third step")
check(DNSProviderRevival.nextStep(after: [:], among: [.takeItOutAndPutItBack, .writeTheEntryOn]) == .takeItOutAndPutItBack,
      "the steps that are given are tried in the order they are given")
check(DNSProviderRevival.nextStep(after: [.turnItOffAndOn: .theProviderIsNotBack],
                                  among: [.turnItOffAndOn, .writeTheEntryOn]) == .writeTheEntryOn,
      "a step that was tried is not tried again, and the next one of the list comes")
check(DNSProviderRevival.nextStep(after: [.turnItOffAndOn: .theProviderIsNotBack],
                                  among: [.turnItOffAndOn]) == nil,
      "one step that was tried: there is nothing left to try")

// The chance itself, without a machine: the step that is named has to be the
// step that is acted upon.
//
// This is the test that would have found the mistake of the two rounds before:
// the chance named the second step, nothing was tried, and the app said "the
// provider did not come back".
var triedSteps: [DNSProviderRevival.Step] = []
var toldResults: [DNSProviderRevival.Result] = []
var toldRefused: Bool?
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    steps: [.turnItOffAndOn],
    waitForTheProvider: { false },
    readTheEntry: { then in then(nil, nil) },
    doTheStep: { step, _, then in
        triedSteps.append(step)
        then(true, nil)
    },
    done: { results, refused, _ in
        toldResults = Array(results.values)
        toldRefused = refused
    })
check(triedSteps == [.turnItOffAndOn],
      "a chance that names the second step acts on the second step")
check(toldResults == [.theProviderIsNotBack],
      "the step that was tried is the one that is told about")
check(toldRefused == false,
      "a step that was tried and did not work is not a refusal of the system")

// The same chance with the third step.
triedSteps = []
toldResults = []
toldRefused = nil
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    steps: [.takeItOutAndPutItBack],
    waitForTheProvider: { false },
    readTheEntry: { then in then(nil, nil) },
    doTheStep: { step, _, then in
        triedSteps.append(step)
        then(true, nil)
    },
    done: { results, refused, _ in
        toldResults = Array(results.values)
        toldRefused = refused
    })
check(triedSteps == [.takeItOutAndPutItBack],
      "a chance that names the third step acts on the third step")

// The chance that names the first step acts on the first step.
triedSteps = []
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    steps: [.writeTheEntryOn],
    waitForTheProvider: { true },
    readTheEntry: { then in then(nil, nil) },
    doTheStep: { step, _, then in
        triedSteps.append(step)
        then(true, nil)
    },
    done: { _, _, _ in })
check(triedSteps == [.writeTheEntryOn],
      "a chance that names the first step acts on the first step")

// A chance with all three steps tries them one after the other.
triedSteps = []
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    waitForTheProvider: { false },
    readTheEntry: { then in then(nil, nil) },
    doTheStep: { step, _, then in
        triedSteps.append(step)
        then(true, nil)
    },
    done: { _, _, _ in })
check(triedSteps == [.writeTheEntryOn, .turnItOffAndOn, .takeItOutAndPutItBack],
      "a chance with all three steps tries all three of them, one after the other")

// A chance that names one step does not try the other two.
triedSteps = []
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    steps: [.turnItOffAndOn],
    waitForTheProvider: { false },
    readTheEntry: { then in then(nil, nil) },
    doTheStep: { step, _, then in
        triedSteps.append(step)
        then(true, nil)
    },
    done: { _, _, _ in })
check(triedSteps.count == 1,
      "a chance that names one step tries one step only")

// The system that refuses: the step is tried again once, and the chance
// says so when the second one is refused as well.
triedSteps = []
toldRefused = nil
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    steps: [.writeTheEntryOn],
    waitForTheProvider: { false },
    readTheEntry: { then in then(nil, nil) },
    doTheStep: { step, _, then in
        triedSteps.append(step)
        then(false, "the system said no")
    },
    done: { _, refused, _ in toldRefused = refused })
check(triedSteps == [.writeTheEntryOn, .writeTheEntryOn],
      "a step that the system refuses is tried again once")
check(toldRefused == true,
      "a step that the system refuses is a refusal of the system and not a failure of the provider")

// The system that refuses the first write and takes the second one.
//
// The refusal "configuration is stale" is one write wide: the configuration
// of the system was replaced between the read and the write, and the write
// after it - with the copy that is read again - goes through. So the chance
// is not lost when the system refuses it once: it is tried again with the
// entry read again, and it does not wait for the next look of the app.
var theReads = 0
var theTries = 0
toldRefused = nil
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    steps: [.writeTheEntryOn],
    waitForTheProvider: { true },
    readTheEntry: { then in
        theReads += 1
        then(nil, nil)
    },
    doTheStep: { _, _, then in
        theTries += 1
        then(theTries > 1, theTries > 1 ? nil : "configuration is stale [domain: NEDNSProxyErrorDomain, code: 3]")
    },
    done: { _, refused, _ in toldRefused = refused })
check(theReads == 2,
      "the entry is read again when the system refused the write")
check(theTries == 2,
      "the step is tried again when the system refused the write")
check(toldRefused == false,
      "a chance that the system takes the second time is not a refusal")

// The system that refuses every time: the step is not tried for ever.
theReads = 0
theTries = 0
toldRefused = nil
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    steps: [.writeTheEntryOn],
    waitForTheProvider: { false },
    readTheEntry: { then in
        theReads += 1
        then(nil, nil)
    },
    doTheStep: { _, _, then in
        theTries += 1
        then(false, "configuration is stale [domain: NEDNSProxyErrorDomain, code: 3]")
    },
    done: { _, refused, _ in toldRefused = refused })
check(theTries == 2,
      "the step is tried twice and not for ever when the system refuses it")
check(toldRefused == true,
      "a chance that the system refuses twice is a refusal of the system")

// The entry that cannot be read: nothing is tried at all.
triedSteps = []
toldRefused = nil
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    steps: [.writeTheEntryOn],
    waitForTheProvider: { false },
    readTheEntry: { then in then(NSError(domain: "the test", code: 1), nil) },
    doTheStep: { step, _, then in
        triedSteps.append(step)
        then(true, nil)
    },
    done: { _, refused, _ in toldRefused = refused })
check(triedSteps.isEmpty,
      "an entry that cannot be read is not tried at all")
check(toldRefused == true,
      "an entry that cannot be read is a refusal of the system")

// ---------------------------------------------------------------- the copy that is written
//
// The round 90 caught the words of the system for a write that is refused:
// "configuration is stale [domain: NEDNSProxyErrorDomain, code: 3]". The copy
// of the entry that the app holds is not the current one: the system replaces
// its configuration when the network of the machine changes, and the copy
// that was read before that is stale for ever.
//
// So the entry is read again before every step, and the copy that is written
// is the one that was read just before that step. Both are checked here,
// without a machine.
var reads = 0
var writtenCopies: [String] = []
func aCopy(_ name: String) -> NEDNSProxyProviderProtocol {
    let p = NEDNSProxyProviderProtocol()
    p.serverAddress = name
    return p
}

// A chance that names one step reads the entry once, and writes the copy it
// read.
reads = 0
writtenCopies = []
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    steps: [.turnItOffAndOn],
    waitForTheProvider: { false },
    readTheEntry: { then in
        reads += 1
        then(nil, aCopy("the copy of the read \(reads)"))
    },
    doTheStep: { step, proto, then in
        writtenCopies.append(proto?.serverAddress ?? "none")
        then(true, nil)
    },
    done: { _, _, _ in })
check(reads == 1,
      "the entry is read once for a chance that names one step")
check(writtenCopies == ["the copy of the read 1"],
      "the copy that is written is the copy that was read")

// A chance with three steps reads the entry three times, and every step is
// done with the copy that was read just before it - not with the one that
// was read at the beginning.
reads = 0
writtenCopies = []
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    waitForTheProvider: { false },
    readTheEntry: { then in
        reads += 1
        then(nil, aCopy("the copy of the read \(reads)"))
    },
    doTheStep: { step, proto, then in
        writtenCopies.append(proto?.serverAddress ?? "none")
        then(true, nil)
    },
    done: { _, _, _ in })
check(reads == 3,
      "the entry is read again before every step")
check(writtenCopies == ["the copy of the read 1",
                         "the copy of the read 2",
                         "the copy of the read 3"],
      "every step is done with the copy that was read just before it")

// The protocol of the app is the one that is written when the app has one:
// the copy of the entry is the one to write when the app has nothing to say.
writtenCopies = []
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { aCopy("the protocol of the app") },
    steps: [.writeTheEntryOn],
    waitForTheProvider: { false },
    readTheEntry: { then in
        reads += 1
        then(nil, aCopy("the copy of the read \(reads)"))
    },
    doTheStep: { step, proto, then in
        writtenCopies.append(proto?.serverAddress ?? "none")
        then(true, nil)
    },
    done: { _, _, _ in })
check(writtenCopies == ["the protocol of the app"],
      "the protocol of the app is the one that is written when the app has one")

// ---------------------------------------------------------------- what the system said in the first half of a step
//
// The round 90 found that the refusal of the first half of a step was thrown
// away: the step was told to the caller as if the system had said nothing,
// and the caller said that the step worked. The words of the system are
// told to the caller now, whatever came of the step.
var toldWords: String?
toldRefused = nil
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    steps: [.writeTheEntryOn],
    waitForTheProvider: { false },
    readTheEntry: { then in then(nil, nil) },
    doTheStep: { step, _, then in
        then(true, "the system said something in the first half of the step")
    },
    done: { _, refused, words in
        toldRefused = refused
        toldWords = words
    })
check(toldRefused == false,
      "a step that worked is not a refusal of the system")
check(toldWords == "the system said something in the first half of the step",
      "the words of the system are told to the caller even when the step worked")

// And the refusal of the whole step is told as well.
toldWords = nil
toldRefused = nil
DNSProviderRevival.bringItBack(
    extensionIdentifier: "com.sdpong.proxiroute.extension",
    buildTheProtocol: { nil },
    steps: [.writeTheEntryOn],
    waitForTheProvider: { false },
    readTheEntry: { then in then(nil, nil) },
    doTheStep: { step, _, then in
        then(false, "configuration is stale [domain: NEDNSProxyErrorDomain, code: 3]")
    },
    done: { _, refused, words in
        toldRefused = refused
        toldWords = words
    })
check(toldRefused == true,
      "a step that the system refuses is a refusal of the system")
check(toldWords == "configuration is stale [domain: NEDNSProxyErrorDomain, code: 3]",
      "the words of the system are told to the caller when the system refuses")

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
let chanceSource = source("DNSProviderChance.swift")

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
check(didNotComeBack.contains("applyDNSProxy(from:"),
      "the entry is written off again when the provider does not come back")

// The wait grows with every chance that did not work.
//
// The counter is in the clock of the chance now (the round 98): the app
// tells the clock that the chance did not work, and the clock counts it.
// The words of this check did not change, and the thing it checks did not
// change either - only the place of the counter did.
check(viewModel.contains("providerChance.theChanceFailed()")
      && chanceSource.contains("mutating func theChanceFailed()")
      && chanceSource.contains("failures += 1"),
      "the app counts the chances that did not work")
check(viewModel.contains("providerChance.theProviderCameBack()")
      && chanceSource.contains("mutating func theProviderCameBack()")
      && chanceSource.contains("failures = 0"),
      "the count of the chances that did not work is forgotten when one works")

// A refusal by the system is not a failed chance: nothing was tried, the
// entry was not touched, and the chance comes again at the next look.
let theRefusal = between(viewModel, "if refused {", "self.providerChances += 1")
check(theRefusal.contains("providerChance.theChanceCouldNotBeTried()"),
      "a chance that the system refused comes again at the next look")
check(!theRefusal.contains("providerChance.theChanceFailed()"),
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
// The walk of the steps is over the steps that are given: that is the line
// that was wrong for two rounds.
check(revival.contains("nextStep(after: results, among: steps)"),
      "the walk of the steps is over the steps that are given")
check(!revival.contains("nextStep(after: results), steps.contains(step)"),
      "the walk of the steps does not start at the first step of the list of all of them")
// The entry is read again before every step, and the copy that is written is
// the one that was read: the copy that is not the current one is refused with
// "configuration is stale".
check(revival.contains("readTheEntry { error, copy in"),
      "the entry is read again before every step")
check(revival.contains("buildTheProtocol() ?? copy"),
      "the copy that is written is the copy that was read")
check(!revival.contains("let protocolToWrite = buildTheProtocol() ?? manager.providerProtocol"),
      "the copy of the entry is not read once and kept for all the steps")
// The words of the system in the first half of a step are not thrown away.
check(revival.contains("let offWords = error.map { whatTheSystemSaid($0) }"),
      "the words of the system are kept when the first half of a step is refused")
check(revival.contains("let outWords = error.map { whatTheSystemSaid($0) }"),
      "the words of the system are kept when the entry is taken out")

// ---------------------------------------------------------------- the words of the system

// What the system said, in its own words and with the numbers that go with
// them. "permission denied" alone does not say who refused.
let refusedByTheSystem = NSError(domain: NSPOSIXErrorDomain, code: 13, userInfo: [:])
let said = DNSProviderRevival.whatTheSystemSaid(refusedByTheSystem)
check(said.contains("Permission denied"),
      "the words of the system are said as the system said them")
check(said.contains("NSPOSIXErrorDomain") && said.contains("code: 13"),
      "the words of the system come with the numbers that go with them")
check(DNSProviderRevival.whatTheSystemSaid(nil).contains("did not say why"),
      "a system that did not say why is said so")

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
// The two halves of the comparison of the round 91: the copy that is held,
// and the copy that is read again.
check(cliArguments.contains("--dns-proxy-write-with-the-old-copy"),
      "the command line can write the entry with the copy that is held")
check(cliArguments.contains("--dns-proxy-write-with-a-fresh-copy"),
      "the command line can write the entry with a copy that is read again")
check(cliRunner.contains("writeTheDNSEntryAfter(seconds:"),
      "the command line does both of them")
check(cliArguments.contains("--dns-proxy-write-every"),
      "the command line can write at an interval that is not five seconds")
check(cliRunner.contains("every: options.writeEvery"),
      "the command line writes at the interval that is asked for")

// ---------------------------------------------------------------- the gap of the app
//
// The copy that is written is the one that was read a moment ago, and the
// gap between the read and the write is the number that says whether the
// copy that is written is still the one the system has. The app says that
// number out loud, so that it can be put against the window of the system.
let revivalSource = source("DNSProviderRevival.swift")
check(revivalSource.contains("let readAt = Date()"),
      "the app knows when the copy was read")
check(revivalSource.contains("was read and written in"),
      "the app says how long the copy was in flight")
check(revivalSource.contains("let gap = Date().timeIntervalSince(readAt)"),
      "the gap of the app is the time between the read and the write")
check(revivalSource.contains("tryStep(step, mayTryAgain: false, and: then)"),
      "the step is not tried for ever when the system refuses it")
check(revivalSource.contains("the entry is read again and the step is tried once more"),
      "the app says that it tries the step once more when the system refuses it")

print("dns provider revival tests: ok")
