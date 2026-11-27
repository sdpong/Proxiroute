import Foundation

// The state of the entry of the dns proxy, and the number of the writes of it.
//
// The round 96 gave the write of the entry to one half of one write, and the
// half that comes late keeps its say: it looks at the entry again and it
// writes the entry again only when it is not what it should be.
//
// What it looked at was not always the newest state. The system has one
// object for the entry of the dns proxy - it was measured on the twenty
// seventh of November 2026 on this machine that two NEDNSProxyManager.shared()
// are one object, and that a NEDNSProxyManager() that the app makes itself
// is that same object too - and every read of the app fills that object with
// the state it found and every write of the app changes it. So the half that
// comes late saw the state of the last read or the last write that landed,
// and that state can be older than the write that was made without asking.
//
// The fix of this round: the state is taken out of the object at the moment
// the answer of the system lands, and it is given the number of the writes of
// the entry that had been made by then. The number is in one place only, and
// it tells the half that comes late whether the state it holds is old. When
// it is old, the state that the write produced is the one it decides from.
//
// What is checked here:
//   - a state that is read carries the number of the writes
//   - a write of the entry brings the number up, and a read does not
//   - the state of the half that holds it is old when the number of that
//     state is behind the number of the book
//   - the state that is not old is the state that is used, and the old one
//     is not
//   - the two edges of the number: the same number is not old, and a number
//     that is ahead of the book is not old either
//   - the number of the writes is in one place, and the state of the entry
//     is remembered in one place
//   - the sentence that said that the state of the late half is the state
//     after the write that was made without asking is gone
//   - the late way still takes the gate of the write

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("entry state tests:")

// ---------------------------------------------------------------- the state

// No write of the entry has landed yet.
let book = DNSEntryBook()
check(book.theNumberOfTheWrites == 0, "no write of the dns proxy entry has landed yet")

// A state that is read carries the number of the writes that had been made
// when it was taken.
let theFirstRead = book.theStateOfTheEntry(isOurs: true, isOn: false)
check(theFirstRead.theNumberOfTheWrites == book.theNumberOfTheWrites,
      "the state that is read carries the number of the writes")
check(theFirstRead.isOurs && !theFirstRead.isOn,
      "the state that is read says what the entry of the dns proxy is")

// A read of the entry does not bring the number of the writes up.
check(book.theNumberOfTheWrites == 0, "a read of the entry does not bring the number of the writes up")

// A write of the entry brings the number up.
book.aWriteHasLanded(isOurs: true, isOn: true)
check(book.theNumberOfTheWrites == 1, "a write of the dns proxy entry brings the number of the writes up")

// The state that was taken before the write is old: the entry is not what it
// says any more.
check(book.isOld(theFirstRead), "the state that was taken before the write is old")

// The state that the write produced is the state of the book.
let theStateOfTheWrite = book.theStateOfTheEntry(isOurs: true, isOn: true)
check(!book.isOld(theStateOfTheWrite), "the state that was taken after the write is not old")
check(book.theStateToDecideFrom(theStateThatIsHeld: theFirstRead) == theStateOfTheWrite,
      "the state that the write produced is the state that the late half uses")

// The state that the late half uses is never old.
let usedAfterTheWrite = book.theStateToDecideFrom(theStateThatIsHeld: theFirstRead)
check(!book.isOld(usedAfterTheWrite), "the state that the late half uses is not old")

// The state that is held and is not old is the state that is used.
check(book.theStateToDecideFrom(theStateThatIsHeld: theStateOfTheWrite) == theStateOfTheWrite,
      "a state that is not old is the state that is used")

// The two edges of the number: the same number as the book is not old, and a
// number that is ahead of the book is not old either.
check(!book.isOld(DNSEntryState(isOurs: true, isOn: true, theNumberOfTheWrites: book.theNumberOfTheWrites)),
      "a state with the number of the book is not old")
check(!book.isOld(DNSEntryState(isOurs: true, isOn: true, theNumberOfTheWrites: book.theNumberOfTheWrites + 1)),
      "a state with a number that is ahead of the book is not old")

// The second write of the entry: the number goes up again, and the state
// that was taken between the two writes is old.
let betweenTheWrites = book.theStateOfTheEntry(isOurs: true, isOn: false)
book.aWriteHasLanded(isOurs: true, isOn: true)
check(book.theNumberOfTheWrites == 2, "the second write of the dns proxy entry brings the number up again")
check(book.isOld(betweenTheWrites), "the state that was taken between the two writes is old")
check(book.theStateToDecideFrom(theStateThatIsHeld: betweenTheWrites).isOn,
      "the state of the second write is the state that the late half uses")

// The state of the book is never old: the write that brought the number up
// put its own state there with it.
let theNewest = book.theStateToDecideFrom(theStateThatIsHeld: betweenTheWrites)
check(!book.isOld(theNewest), "the state of the book is never old")

// One book, and not one per reader: what one reader puts in it, another
// reader sees.
let theBookOfTheApp = DNSEntryBook.shared
let theStateOfTheFirstReader = theBookOfTheApp.theStateOfTheEntry(isOurs: true, isOn: false)
theBookOfTheApp.aWriteHasLanded(isOurs: true, isOn: true)
let theStateOfTheSecondReader = theBookOfTheApp.theStateOfTheEntry(isOurs: true, isOn: true)
check(theBookOfTheApp.isOld(theStateOfTheFirstReader),
      "one book and not one per reader: what one reader puts in it, another reader sees")
check(theBookOfTheApp.theStateToDecideFrom(theStateThatIsHeld: theStateOfTheFirstReader) == theStateOfTheSecondReader,
      "the state of the second reader is the state that the first one is given")

// ---------------------------------------------------------------- the source

let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let viewModelURL = appDir.appendingPathComponent("ProxiRouteViewModel.swift")
let stateURL = appDir.appendingPathComponent("DNSEntryState.swift")
let answerURL = appDir.appendingPathComponent("DNSAnswer.swift")
let source = (try? String(contentsOf: viewModelURL, encoding: .utf8)) ?? ""
let theBook = (try? String(contentsOf: stateURL, encoding: .utf8)) ?? ""
let theAnswer = (try? String(contentsOf: answerURL, encoding: .utf8)) ?? ""

check(!source.isEmpty, "the source of the app is there to be looked at")
check(!theBook.isEmpty, "the book of the entry of the dns proxy is in a file of its own")
check(!theAnswer.isEmpty, "the answer of the system is in a file of its own")

if !theBook.isEmpty {
    // The number of the writes has one home, and the state of the entry is
    // remembered in one home. There is no second counter, and no second
    // place that says what the state of the entry is.
    check(theBook.components(separatedBy: "private var _theNumberOfTheWrites").count == 2,
          "the number of the writes of the entry is held in one place")
    check(theBook.components(separatedBy: "private var _theNewestState").count == 2,
          "the state of the entry is remembered in one place")
    check(theBook.contains("func isOld(_ state: DNSEntryState) -> Bool"),
          "the book says whether a state is old")
    check(theBook.contains("func theStateToDecideFrom(theStateThatIsHeld: DNSEntryState) -> DNSEntryState"),
          "the book says which state a decision is taken from")
}

if !source.isEmpty {
    // The app keeps no counter of its own, and it remembers no state of the
    // entry of its own: the book is the one place that has both.
    check(!source.contains("_theNumberOfTheWrites"),
          "the app keeps no counter of the writes of the entry of its own")
    check(!source.contains("_theNewestState"),
          "the app keeps no state of the entry of the dns proxy of its own")
    check(source.contains("private let theBookOfTheEntry = DNSEntryBook.shared"),
          "the app takes the book of the entry of the dns proxy")

    // The sentence that said that the state of the late half is the state of
    // the entry after the write that was made without asking is gone: it is
    // not always true, and that was the hole.
    check(!source.contains("the state it has read is the state of the entry after the write"),
          "the sentence that said that the state of the late half is the state after the blind write is gone")
    check(source.contains("But the state it has read is not always the state of the entry"),
          "the new protocol says that the state of the late half can be old")

    // The state is taken at the moment the answer of the system lands, and
    // not where the decision is taken: the instrument can hold the answer
    // back for six seconds, and a write of the entry can land in between.
    if let theRead = source.range(of: "manager.loadFromPreferences { [weak self] loadError in") {
        let theReadOfTheEntry = String(source[theRead.lowerBound...])
        let whereTheStateIsTaken = theReadOfTheEntry.range(of: "let theStateOfTheEntry = self.theBookOfTheEntry.theStateOfTheEntry(")
        let whereTheAnswerIsHeld = theReadOfTheEntry.range(of: "DNSAnswerInstrument.howLongTheAnswerIsHeld()")
        check(whereTheStateIsTaken != nil && whereTheAnswerIsHeld != nil
                && whereTheStateIsTaken!.lowerBound < whereTheAnswerIsHeld!.lowerBound,
              "the state of the entry is taken at the moment the answer of the system lands")
    } else {
        check(false, "the read of the entry of the dns proxy is there to be looked at")
    }

    // The state of the entry travels with the answer, and the decision is
    // taken from the state of the book and not out of the object of the
    // system.
    check(source.contains("readStartedAt: Date, theStateOfTheEntry: DNSEntryState)"),
          "the state of the entry travels with the answer of the system")
    check(source.contains("theStateToDecideFrom(theStateThatIsHeld: theStateOfTheEntry)"),
          "the decision asks the book which state to decide from")
    check(source.contains("let ours = theStateToUse.isOurs"),
          "the decision reads the state of the entry and not the object of the system")
    check(source.contains("guard loadError == nil, theStateToUse.isOn else {"),
          "the decision asks the state of the entry whether the entry is on")
    check(!source.contains("guard loadError == nil, manager.isEnabled else {"),
          "the decision does not read the entry out of the object of the system")

    // Every write of the entry that lands is written down in the book.
    check(source.contains("aWriteHasLanded(isOurs: true, isOn: enable)"),
          "the write of the entry of the dns proxy is written down in the book")
    check(source.contains("aWriteHasLanded(isOurs: true, isOn: false)"),
          "the write that turns the entry off is written down in the book")
    check(source.contains("aWriteHasLanded(isOurs: true, isOn: true)"),
          "the write of the chance of the provider is written down in the book")

    // The late way still takes the gate of the write, and the gate is still
    // let go only by the half that holds it.
    let takesTheGate = "guard theGateIsOurs || self.takeTheGateOfTheWrite(attempt: attempt) else { return }"
    var timesItTakesTheGate = 0
    var theRest = source
    while let theRange = theRest.range(of: takesTheGate) {
        timesItTakesTheGate += 1
        theRest = String(theRest[theRange.upperBound...])
    }
    check(timesItTakesTheGate == 2,
          "both writes of the late half take the gate again when the gate is not its own")
    check(source.contains("if theGateIsOurs {\n                self.theWriteOfTheEntryIsOver()\n            }"),
          "the gate is let go only by the half that holds it")

    // The claim of the write is not moved: it is still taken once, and the
    // two halves of one write still take it.
    check(source.contains("let theClaimWasTaken = answered.claimTheWriteOfTheEntry()"),
          "the claim of the write is still taken by the half that waits for the answer")
    check(source.contains("from: \"\\(whereFrom) after the answer came late\", theGateIsOurs: false,"),
          "the late decision is still taken on the main queue")
}

if !theAnswer.isEmpty {
    // The claim of the write is untouched: the round 96 protocol stands.
    check(theAnswer.contains("func claimTheWriteOfTheEntry() -> Bool"),
          "the claim of the write of the entry is still in the file of the answer")
    check(theAnswer.contains("if _written { return false }"),
          "the claim of the write is still given out once")
}
