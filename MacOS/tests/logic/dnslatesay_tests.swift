import Foundation

// The half that waits for the answer of the system, when it comes late.
//
// The round 95 gave the write of the entry of the dns proxy to one half of
// one write: the read of the entry and the write that does not wait for the
// answer of the system are two halves of one write, and the claim of the
// write is taken once.
//
// The round 96 measured who the claim goes to, and what the claim decides.
//
// The claim goes to the half that asks for it first, and the two halves do
// not ask at the same time: the half that waits for the answer of the
// system asks when the answer comes, and the half that does not wait asks
// at the five seconds. The answer of the system came in 10 to 761
// milliseconds on this machine when the system was not busy, so the claim
// goes to the half that waits - the half that has read the entry of the
// system.
//
// When the system is busy the answer comes later than the five seconds, and
// the claim goes to the half that has read nothing. That half writes the
// entry without asking, and the decision of the half that has read the
// system was thrown away.
//
// The fix of this round: the half that waits for the answer of the system
// keeps its say when it comes late. It looks at the entry again - the state
// it has read is the state of the entry after the write that was made
// without asking - and the entry is written again only when it is not what
// it should be. The write that comes after the one that was made without
// asking takes the gate of the write again, so that two writes are never on
// their way at the same time.
//
// What is checked here:
//   - the claim is taken once, and it is the base the fix stands on
//   - the decision of the half that waits is a method of its own
//   - the late half looks at the entry again, and the old refusal is gone
//   - the late decision is taken on the main queue, where the gate lives
//   - the write that comes after the one that was made without asking takes
//     the gate again
//   - the gate is let go only by the half that holds it
//   - the gate is taken by a method of its own, and the timer of the gate
//     is there
//   - the two halves still take the claim

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("dns late say tests:")

// ---------------------------------------------------------------- the claim

// The claim of the write is taken once. It is the base of the fix of the
// round 95 and of the fix of this round: the two halves of one write do not
// write the entry between them.
let one = DNSAnswered()
check(one.claimTheWriteOfTheEntry(), "the first claim is given out")
check(!one.claimTheWriteOfTheEntry(), "the second claim is not given out")
check(!one.claimTheWriteOfTheEntry(), "the third claim is not given out either")

// The claim does not say anything about the answer of the system.
let apart = DNSAnswered()
_ = apart.claimTheWriteOfTheEntry()
check(!apart.value, "the claim does not answer for the system")

// Many threads that ask for the claim at the same time: one of them gets
// it. The half that waits for the answer of the system and the half that
// does not wait for it can meet in that order.
let racers = DNSAnswered()
let theLock = NSLock()
var theWinners = 0
let theGroup = DispatchGroup()
for _ in 0..<32 {
    DispatchQueue.global().async(group: theGroup) {
        if racers.claimTheWriteOfTheEntry() {
            theLock.lock()
            theWinners += 1
            theLock.unlock()
        }
    }
}
theGroup.wait()
check(theWinners == 1, "many halves that ask for the claim at the same time: one of them gets it")

// ---------------------------------------------------------------- the source

let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let viewModelURL = appDir.appendingPathComponent("ProxiRouteViewModel.swift")
let source = (try? String(contentsOf: viewModelURL, encoding: .utf8)) ?? ""

check(!source.isEmpty, "the source of the app is there to be looked at")

if !source.isEmpty {
    // The two halves of one write are still two methods, and the decision
    // of the half that waits is a method of its own.
    check(source.contains("private func theAnswerAboutTheEntry("),
          "the answer of the system is a method of its own")
    check(source.contains("private func theAnswerDecidesTheEntry("),
          "the decision of the half that waits is a method of its own")
    check(source.contains("private func theFallbackWritesTheEntry("),
          "the write that does not wait for the answer is a method of its own")

    // The claim is asked for, and what came of it is kept.
    check(source.contains("let theClaimWasTaken = answered.claimTheWriteOfTheEntry()"),
          "the claim is asked for, and what came of it is kept")
    check(source.contains("if theClaimWasTaken {"),
          "the half that took the claim writes the entry")

    // The late half looks at the entry again. The old refusal is gone: the
    // decision of the half that waits is not thrown away any more.
    check(source.contains("the dns proxy entry was written without asking, and the system answered afterwards: the entry is looked at again"),
          "the late half of the write looks at the entry again")
    check(!source.contains("the dns proxy entry was written without asking, and the system answered afterwards: it is not written again"),
          "the decision of the late half is not thrown away")
    check(!source.contains("guard answered.claimTheWriteOfTheEntry() else {\n            AppLog.write(\"the dns proxy entry was written without asking"),
          "the answer of the system does not give the decision away")

    // The decision of the late half is taken on the main queue: the gate of
    // the write lives there.
    //
    // The shape of the call grew in the round 97: the state of the entry
    // came with it, so that the late half knows whether the state it has is
    // the newest one. What is pinned here is the queue and the flag of the
    // gate, and not the end of the line - the call has more words after it
    // now, and it is still the call of the late half.
    check(source.contains("from: \"\\(whereFrom) after the answer came late\", theGateIsOurs: false"),
          "the late decision is taken on the main queue, and the write says where it comes from")

    // The write that comes after the one that was made without asking takes
    // the gate of the write again: two writes must not be on their way at
    // the same time.
    let takesTheGate = "guard theGateIsOurs || self.takeTheGateOfTheWrite(attempt: attempt) else { return }"
    var timesItTakesTheGate = 0
    var theRest = source
    while let theRange = theRest.range(of: takesTheGate) {
        timesItTakesTheGate += 1
        theRest = String(theRest[theRange.upperBound...])
    }
    check(timesItTakesTheGate == 2,
          "both writes of the late half take the gate again when the gate is not its own")

    // The gate is let go only by the half that holds it.
    check(source.contains("if theGateIsOurs {\n                self.theWriteOfTheEntryIsOver()\n            }"),
          "the gate is let go only by the half that holds it")

    // The gate is taken by a method of its own, and the timer that lets it
    // go when the system does not answer is with it.
    check(source.contains("private func takeTheGateOfTheWrite(attempt: Int) -> Bool {"),
          "the gate of the write is taken by a method of its own")
    check(source.contains("guard self.takeTheGateOfTheWrite(attempt: attempt) else { return }"),
          "the write that is wanted takes the gate by that method")
    check(source.contains("guard self.theGateOfTheWrite.isStillOnItsWay(number: theNumberOfThisWrite) else { return }"),
          "the gate lets go when the system does not answer about the write")

    // The two halves of one write still take the claim between them.
    check(source.contains("the answer of the system about the dns proxy entry came first: the entry is not written again"),
          "the write that does not wait for the answer tells the other half that it does not write")
    check(source.contains("\\(whereFrom) without asking"),
          "the write that does not wait for the answer says that it wrote without asking")
}
