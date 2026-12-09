import Foundation

// The answer of the provider breaks the row of the silences.
//
// It was measured on this machine on the second of December 2026, while the
// "two silences in a row" rule was being looked at in the real world for the
// first time. The extension was put back in place at 16:12, and the provider
// was silent for a moment while the machine was in the dark: the silence went
// into the row of the silences, and it stayed there.
//
// The provider was stopped at 16:16:38 - it is on the machine, it just does
// not answer any more - and the entry of the dns proxy went off on that
// first silence of the stop. The rule of the book says two silences in a
// row, and it was one.
//
// The reason is in the shape of the app: the book of the provider is asked
// about the provider only while it holds the entry off, because the answer
// of the provider comes to the book through the question of the machine, and
// that question is only asked while the entry is off. A provider that
// answered while the entry was on never came to the book at all, and so
// nothing broke the row of the silences.
//
// An answer is what breaks the row. A provider that answers is not a provider
// that is gone, and the silence that came before the answer is not the
// silence that comes after it.
//
// The second half of the hole is the silence that comes back late. The
// question of the machine goes out on a thread of its own and the answer
// comes back on the main thread, and the provider can answer in between: the
// silence was heard, and then the provider was heard, and the silence that
// comes back is not a silence in a row with the one that follows it.
//
// The rules that are checked here:
//   - the answer of the provider starts the row of the silences over
//   - the silence that comes after an answer is the first of a new row
//   - two silences in a row still turn the entry off
//   - a silence that comes back after an answer is not counted
//   - a silence that comes back late does not turn the entry off
//   - the app says the answer to the book before it asks the book anything
//   - the app hands the number of the answers to the book with the silence

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("the answer of the provider and the row of the silences:")

// ------------------------------------------------------------------ the answer breaks the row

var book = DNSProviderBook.Book()
_ = book.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
check(book.silences == 1, "the silence was counted")
book.noteTheProviderAnswered()
check(book.silences == 0, "the answer of the provider starts the row of the silences over")
check(book.answers == 1, "the answer of the provider is counted")

// the silence that comes after the answer is the first one of a new row
check(book.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .none,
      "one silence after an answer does not turn the entry off")
check(!book.isHolding(), "the entry is not held by one silence after an answer")
check(book.silences == 1, "the silence after the answer is counted")
check(book.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .turnItOff,
      "two silences in a row turn the entry off")
check(book.isHolding(), "the entry is held")

// ------------------------------------------------------------------ the shape that was measured

// The silence of the deployment, the answer of the provider, and then the two
// silences of the stop.
//
// This is the shape of the second of December 2026, with the hole in it
// closed: the silence of the deployment is forgotten by the answer, and the
// stop needs two silences of its own.
var measured = DNSProviderBook.Book()
_ = measured.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
measured.noteTheProviderAnswered()
check(measured.silences == 0, "the silence of the deployment is forgotten when the provider answers")
check(measured.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .none,
      "the first silence of the stop does not turn the entry off")
check(!measured.isHolding(), "the entry stays on after the first silence of the stop")
check(measured.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .turnItOff,
      "the second silence of the stop turns the entry off")
check(measured.isHolding(), "the entry is held")

// ------------------------------------------------------------------ the silence that comes back late

// The question went out when the provider had given one answer, and the
// provider gave another one while the question was on its way.
var late = DNSProviderBook.Book()
let beforeTheQuestion = late.answers
late.noteTheProviderAnswered()
check(late.note(providerAnswers: false, machineHasAName: false, darksInARow: 0,
                answersBeforeTheQuestion: beforeTheQuestion) == .none,
      "a silence that comes back after an answer is not counted")
check(late.silences == 0, "the row of the silences is not touched by the silence that came back late")
check(!late.isHolding(), "a silence that comes back after an answer does not turn the entry off")

// The same, with a silence already in the row: the late silence would have
// been the second one, and the second one turns the entry off.
var lateSecond = DNSProviderBook.Book()
_ = lateSecond.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
let beforeTheSecondQuestion = lateSecond.answers
lateSecond.noteTheProviderAnswered()
check(lateSecond.note(providerAnswers: false, machineHasAName: false, darksInARow: 0,
                      answersBeforeTheQuestion: beforeTheSecondQuestion) == .none,
      "a silence that comes back late does not turn the entry off")
check(!lateSecond.isHolding(), "the entry is not held by a silence that came back late")
check(lateSecond.silences == 0, "the row of the silences is not touched by the silence that came back late")

// Without the number of the answers the silence is counted the old way: the
// number is what tells the two apart, and a book that is asked without it
// counts the silence.
var withoutTheNumber = DNSProviderBook.Book()
_ = withoutTheNumber.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
withoutTheNumber.noteTheProviderAnswered()
check(withoutTheNumber.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .none,
      "a silence that comes back without the number of the answers is counted")
check(withoutTheNumber.silences == 1, "the silence is counted when the number of the answers is not given")

// ------------------------------------------------------------------ the book has the doors

let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
func source(_ name: String) -> String {
    let path = appDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
let viewModel = source("ProxiRouteViewModel.swift")
let theBook = source("DNSProviderBook.swift")

check(theBook.contains("mutating func noteTheProviderAnswered()"),
      "the book has a door for the answer of the provider")
check(theBook.contains("answersBeforeTheQuestion: Int? = nil"),
      "the book takes the number of the answers with the silence")

// The door of the answer forgets the row of the silences.
var theBody = ""
if let door = theBook.range(of: "mutating func noteTheProviderAnswered()") {
    let rest = theBook[door.upperBound...]
    let end = rest.range(of: "\n        }")?.lowerBound ?? rest.endIndex
    theBody = String(rest[..<end])
}
check(theBody.contains("silences = 0"), "the answer of the provider forgets the row of the silences")
check(theBody.contains("answers += 1"), "the answer of the provider is counted in the book")

// The silence that came back late is not counted: the door has to be before
// the count, or the silence is counted and then thrown away.
let lateDoor = theBook.range(of: "guard answers == answersBeforeTheQuestion")
let counted = theBook.range(of: "silences += 1")
if let lateDoor = lateDoor, let counted = counted {
    check(lateDoor.lowerBound < counted.lowerBound,
          "the silence that comes back late is not counted")
} else {
    check(false, "the silence that comes back late is not counted")
}

// ------------------------------------------------------------------ the app says it

// The app says the answer to the book before it asks the book anything, and
// it says it whether the book is holding the entry off or not.
//
// The order is the whole of the fix: the answer was said after the question
// of the machine, and the question is only asked while the entry is off.
if let there = viewModel.range(of: "private func theProviderIsThere()") {
    let said = viewModel.range(of: "providerBook.noteTheProviderAnswered()",
                               range: there.upperBound..<viewModel.endIndex)
    let asked = viewModel.range(of: "guard providerBook.isHolding()",
                                range: there.upperBound..<viewModel.endIndex)
    if let said = said, let asked = asked {
        check(said.lowerBound < asked.lowerBound,
              "the app says the answer to the book before it asks the book whether it is holding")
    } else {
        check(false, "the app says the answer to the book before it asks the book whether it is holding")
    }
} else {
    check(false, "the app says the answer to the book before it asks the book whether it is holding")
}

// Both places that hear the provider say it: the check of the provider and
// the chance of the provider.
let saidTimes = viewModel.components(separatedBy: "providerBook.noteTheProviderAnswered()").count - 1
check(saidTimes == 2, "the app says the answer to the book in both places that hear it")

check(viewModel.contains("let answersBeforeTheQuestion = providerBook.answers"),
      "the app reads the number of the answers before the question goes out")
check(viewModel.contains("answersBeforeTheQuestion: answersBeforeTheQuestion"),
      "the app hands the number of the answers to the book with the silence")

print("the answer of the provider and the row of the silences: ok")
