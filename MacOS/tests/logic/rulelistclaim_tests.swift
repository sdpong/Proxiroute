import Foundation
import Dispatch

// The generations of the list of the rules, whether a change that began in one
// of them may still be written, and what became of a list that was given to
// the gateway.
//
// What is checked here is the part that is easy to get wrong: a list that
// reads the same in another generation (a profile that was switched and
// switched back), a list that another program wrote, and an answer about the
// gateway that is the answer of the moment the list was given.
//
// The wiring of the window and of the view model is looked at in the sources,
// which are found through the place the tests were run from.
//
// Compiled as main.swift by run.sh.

setvbuf(stdout, nil, _IONBF, 0)

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

print("rule list claim tests:")

// ---------------------------------------------------------------- the generations

let generations = RuleListGenerations()
check("a book of generations that is new starts at zero", generations.now == 0)
check("a list that was taken in begins the next generation", generations.aListWasTakenIn() == 1)
check("the generation of now is the one that was handed out", generations.now == 1)
check("the next list begins the generation after it", generations.aListWasTakenIn() == 2)
check("two lists are two generations", generations.now == 2)

// The count is taken and read from more than one thread: a count that is torn
// in two would let a window write over a list it did not read.
let many = RuleListGenerations()
DispatchQueue.concurrentPerform(iterations: 500) { _ in many.aListWasTakenIn() }
check("a count that is taken from many threads is whole", many.now == 500)

// ---------------------------------------------------------------- the claim

func rule(_ id: String, _ name: String) -> [String: Any] {
    return ["localId": id, "name": name, "action": "DIRECT", "enabled": true]
}

let one = rule("1", "one")
let two = rule("2", "two")
let listA = [one, two]
let listB = [one, rule("2", "two that was renamed")]
let listAInAnotherOrder = [two, one]

check("a change that began in the list of now may be written",
      RuleListClaim.mayBeWritten(generationWhenItBegan: 3,
                                 generationTheWindowRead: 3,
                                 generationNow: 3,
                                 listWhenItBegan: listA,
                                 listTheWindowRead: listA,
                                 listNow: listA))

// The list reads the same, and it is another generation: a profile that was
// switched and switched back. Comparing the lists alone would let this be
// written.
check("a list that reads the same in another generation is not written",
      !RuleListClaim.mayBeWritten(generationWhenItBegan: 3,
                                  generationTheWindowRead: 3,
                                  generationNow: 4,
                                  listWhenItBegan: listA,
                                  listTheWindowRead: listA,
                                  listNow: listA))
check("a list that reads the same two generations later is not written either",
      !RuleListClaim.mayBeWritten(generationWhenItBegan: 3,
                                  generationTheWindowRead: 3,
                                  generationNow: 5,
                                  listWhenItBegan: listA,
                                  listTheWindowRead: listA,
                                  listNow: listA))

check("a list that another program wrote is not written over",
      !RuleListClaim.mayBeWritten(generationWhenItBegan: 3,
                                  generationTheWindowRead: 3,
                                  generationNow: 3,
                                  listWhenItBegan: listA,
                                  listTheWindowRead: listA,
                                  listNow: listB))
check("a list that came back the same after another one is not written over",
      !RuleListClaim.mayBeWritten(generationWhenItBegan: 3,
                                  generationTheWindowRead: 3,
                                  generationNow: 4,
                                  listWhenItBegan: listA,
                                  listTheWindowRead: listA,
                                  listNow: listA))
check("a window that read another list writes nothing",
      !RuleListClaim.mayBeWritten(generationWhenItBegan: 3,
                                  generationTheWindowRead: 2,
                                  generationNow: 3,
                                  listWhenItBegan: listA,
                                  listTheWindowRead: listA,
                                  listNow: listA))
check("a change that began in another list is not written into this one",
      !RuleListClaim.mayBeWritten(generationWhenItBegan: 3,
                                  generationTheWindowRead: 3,
                                  generationNow: 3,
                                  listWhenItBegan: listB,
                                  listTheWindowRead: listB,
                                  listNow: listA))
check("a change that began in nothing is not written",
      !RuleListClaim.mayBeWritten(generationWhenItBegan: 3,
                                  generationTheWindowRead: 3,
                                  generationNow: 3,
                                  listWhenItBegan: nil,
                                  listTheWindowRead: listA,
                                  listNow: listA))

check("two lists that are equal are the same list", RuleListClaim.theSameList(listA, [one, two]))
check("the name of a rule is part of the list", !RuleListClaim.theSameList(listA, listB))
check("the order of the rules is part of the list", !RuleListClaim.theSameList(listA, listAInAnotherOrder))
check("the id of a rule is part of the list", !RuleListClaim.theSameList(listA, [rule("3", "one"), two]))
check("an empty list is the same as an empty list", RuleListClaim.theSameList([], []))
check("a list is not the same as an empty list", !RuleListClaim.theSameList(listA, []))

// ---------------------------------------------------------------- the answer of the gateway

let nothingWasMissing = GatewayRulesTake()
let thePlaneRefused = GatewayRulesTake(missing: ["proxy-b"], unknown: ["chain-a"])
let theSnapshotRefused = GatewayRulesTake(unknown: ["chain-a"])

let tookIt = GatewayRulesChange.of(taken: nothingWasMissing,
                                   forTheNextStart: nothingWasMissing,
                                   theGatewayWasOn: true,
                                   theModeWasOn: true,
                                   ruleCount: 26)
check("a gateway that was on and took the list says so", tookIt.kind == .theGatewayWasOnAndTookIt)
check("the answer says how many rules the list had", tookIt.ruleCount == 26)
check("the answer of a list that went in names nothing", tookIt.unknown.isEmpty && tookIt.missing.isEmpty)

let keptItsList = GatewayRulesChange.of(taken: thePlaneRefused,
                                         forTheNextStart: nothingWasMissing,
                                         theGatewayWasOn: true,
                                         theModeWasOn: true,
                                         ruleCount: 26)
check("a gateway that was on and did not take the list says so",
      keptItsList.kind == .theGatewayWasOnAndKeptItsList)
check("the names of the answer are the ones of the plane",
      keptItsList.unknown == ["chain-a"] && keptItsList.missing == ["proxy-b"])

let waits = GatewayRulesChange.of(taken: thePlaneRefused,
                                  forTheNextStart: nothingWasMissing,
                                  theGatewayWasOn: false,
                                  theModeWasOn: true,
                                  ruleCount: 26)
check("a list that was saved while the gateway was not on waits",
      waits.kind == .savedAndTheSnapshotTookIt)
check("the names of a waiting list are the ones of the snapshot",
      waits.unknown.isEmpty && waits.missing.isEmpty)

let snapshotRefused = GatewayRulesChange.of(taken: nothingWasMissing,
                                            forTheNextStart: theSnapshotRefused,
                                            theGatewayWasOn: false,
                                            theModeWasOn: true,
                                            ruleCount: 26)
check("a list that the snapshot did not take is told apart",
      snapshotRefused.kind == .savedAndTheSnapshotRefusedIt)
check("the names of the snapshot are kept", snapshotRefused.unknown == ["chain-a"])

// The answer of the plane is not the answer that decides while the gateway is
// not on: a plane that could not take the list says nothing about a snapshot
// that could.
check("the answer of the plane does not decide while the gateway is not on",
      waits.kind != .theGatewayWasOnAndKeptItsList)
check("the answer of the snapshot does not decide while the gateway is on",
      keptItsList.kind != .savedAndTheSnapshotRefusedIt)

let modeOff = GatewayRulesChange.of(taken: nothingWasMissing,
                                    forTheNextStart: nothingWasMissing,
                                    theGatewayWasOn: false,
                                    theModeWasOn: false,
                                    ruleCount: 26)
check("a list that was given while the mode was off is marked", modeOff.theModeWasOn == false)

// The answer is not rewritten by anything: it is a value, and the same
// answers give the same answer.
check("the same answers give the same answer",
      GatewayRulesChange.of(taken: nothingWasMissing, forTheNextStart: nothingWasMissing,
                            theGatewayWasOn: true, theModeWasOn: true, ruleCount: 26) == tookIt)

// ---------------------------------------------------------------- the wiring, in the sources

// The sources are found through the place the tests were run from: the test
// itself is copied into a temporary folder before it is compiled.
let appDirectory = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
let windowSource = (try? String(contentsOf: URL(fileURLWithPath: appDirectory)
                                    .appendingPathComponent("ProxyRulesView.swift"),
                                encoding: .utf8)) ?? ""
let viewModelSource = (try? String(contentsOf: URL(fileURLWithPath: appDirectory)
                                        .appendingPathComponent("ProxiRouteViewModel.swift"),
                                    encoding: .utf8)) ?? ""
check("the source of the rules window is there", !windowSource.isEmpty)
check("the source of the view model is there", !viewModelSource.isEmpty)

func times(_ text: String, in source: String) -> Int {
    return source.components(separatedBy: text).count - 1
}

// The window remembers the generation it read its list in, and it takes the
// new one when it wrote the list itself.
check("the window reads the generation when it loads the list",
      windowSource.contains("generationTheWindowRead = viewModel.theGenerationsOfTheRules.now"))
check("the window reads the generation twice: when it loads and when it writes",
      times("generationTheWindowRead = viewModel.theGenerationsOfTheRules.now", in: windowSource) == 2)
check("the window asks the claim before it writes",
      windowSource.contains("RuleListClaim.mayBeWritten(generationWhenItBegan: began.generation,"))
check("every change of the window begins in a list and a generation",
      times("= theListItBeginsIn()", in: windowSource) == 4)

// The save carries the list it wrote.
check("the window hands the list it wrote to the app",
      windowSource.contains("viewModel.rulesWereChangedInTheWindow(theListThatWasWritten: written)"))
check("the window says what became of a save that was written over",
      windowSource.contains("case .replacedBeforeTheGateway:") && windowSource.contains("case .replacedAfterTheGateway:"))

// The answer about the gateway is shown only while it is about the list of
// the window and the list in the preferences, and only when the mode was on.
check("the answer is shown only when the mode was on",
      windowSource.contains("answer.change.theModeWasOn,"))
check("the answer is shown only while it is about the list of the window",
      windowSource.contains("RuleListClaim.theSameList(answer.theListItIsAbout, preferencesSnapshot)"))
check("the answer is shown only while it is about the list in the preferences",
      windowSource.contains("RuleListClaim.theSameList(answer.theListItIsAbout, theListInThePreferences())"))

// The app counts the generations at the places that take a list in.
check("the app counts a generation at every place that takes a list in",
      times("theGenerationsOfTheRules.aListWasTakenIn()", in: viewModelSource) == 5)
check("a profile that is switched takes a list in",
      viewModelSource.contains("func switchProfile(to name: String) {")
        && viewModelSource.components(separatedBy: "func switchProfile(to name: String) {")[1]
            .prefix(1200).contains("theGenerationsOfTheRules.aListWasTakenIn()"))

// A restart that a save asked for is not carried out for another list.
check("a restart of the save carries the list of the save",
      times("scheduleTunnelRestart(onlyIfChange: change, theListOfTheSave: theListThatWasWritten)", in: viewModelSource) == 4)
check("the restart looks at the preferences again before it stops the tunnel",
      viewModelSource.contains("!RuleListClaim.theSameList(theListOfTheSave, self.theListOfThePreferences())"))

print(fails == 0 ? "rule list claim tests: all pass" : "rule list claim tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
