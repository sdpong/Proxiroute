// The staleness of the answer of the machine.
//
// The question of the machine goes out on a thread of its own and the answer
// comes back on the main thread, and the entry of the dns proxy can be
// written in between. An answer that comes back after such a write says what
// the entry was before that write, and it must not decide what the entry is
// now.
//
// The worst shape of it: the chance of the provider writes the entry on again,
// and a question that was asked before that write comes back and says that the
// machine has no name - and the entry is turned off again by an answer about
// an entry that is not there any more.
//
// The number of the writes of the entry of the dns proxy is the clock that
// the question and the answer share: the question carries the number it saw,
// and the answer is compared with the number that the book holds now.
//
// Compiled as main.swift by run.sh.

import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// The folder of the sources of the app: the tests read them, so that the
// shape of the program can be looked at.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
func source(_ name: String) -> String {
    let path = appDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
let viewModelSource = source("ProxiRouteViewModel.swift")
let answerSource = source("DNSTheAnswerOfTheMachine.swift")

// How many times a thing is said in a text.
func said(_ needle: String, in text: String) -> Int {
    var n = 0
    var rest = text
    while let r = rest.range(of: needle) {
        n += 1
        rest = String(rest[r.upperBound...])
    }
    return n
}

// MARK: - the rule of the stale answer

// A book of the entry of the dns proxy of this test: a book of its own, so
// that the test does not touch the book of the program.
let book = DNSEntryBook()

// The question that goes out now, with the number of the writes that the book
// holds at this moment.
let theQuestion = DNSTheAnswerOfTheMachine.theQuestionNow(book: book)
t("the question carries the number of the writes of the book",
  theQuestion.theNumberOfTheWrites == book.theNumberOfTheWrites)

// The answer comes back and nothing was written in between: it is good, and
// it is used as it was before.
t("an answer that comes back without a write is used",
  DNSTheAnswerOfTheMachine.theWorthOfTheAnswer(of: theQuestion, book: book) == .itIsUsed)

// The write of the entry lands while the question is on its way.
//
// This is the shape that has to be caught: the question was asked of the
// generation N, and the answer comes back in the generation N+1.
book.aWriteHasLanded(isOurs: true, isOn: true)
t("the number of the writes has gone up",
  book.theNumberOfTheWrites == theQuestion.theNumberOfTheWrites + 1)
t("the answer that comes back after the write is not used",
  DNSTheAnswerOfTheMachine.theWorthOfTheAnswer(of: theQuestion, book: book) == .itIsNotUsed)

// The question that goes out after the write is good again.
//
// The generations are what tells the two apart, and not the road and not the
// moment: the answer of a question that was asked in the generation of the
// book is used, whatever happened before it.
let theSecondQuestion = DNSTheAnswerOfTheMachine.theQuestionNow(book: book)
t("the question that goes out after the write is used",
  DNSTheAnswerOfTheMachine.theWorthOfTheAnswer(of: theSecondQuestion, book: book) == .itIsUsed)

// A write that lands and another write that lands: the answer is still not
// used, and the generation it was asked in is the one that is said.
book.aWriteHasLanded(isOurs: true, isOn: false)
t("the answer is not used after two writes as well",
  DNSTheAnswerOfTheMachine.theWorthOfTheAnswer(of: theQuestion, book: book) == .itIsNotUsed)
t("the generation of the question is the one it was asked in",
  theQuestion.theNumberOfTheWrites == 0)

// The log says the road and the two generations.
//
// The road is said because a dark that one road saw and another road did not
// is the whole trouble the row of the darks was made for, and the two numbers
// are said because they are the whole of the rule.
let theWords = DNSTheAnswerOfTheMachine.theWordsOfTheStaleAnswer(theQuestion, book: book,
                                                                   road: "the chance of the provider")
t("the words say the road that asked",
  theWords.contains("the road: the chance of the provider"))
t("the words say the generation of the question",
  theWords.contains("the question was of the generation \(theQuestion.theNumberOfTheWrites)"))
t("the words say the generation that is here now",
  theWords.contains("\(book.theNumberOfTheWrites) have landed now"))

// MARK: - the shape of the program

// The rule is in one place, and it is a file of its own: the question and the
// answer are compared in one place and nowhere else.
t("the rule of the stale answer is in a file of its own",
  said("enum DNSTheAnswerOfTheMachine", in: answerSource) == 1)
t("the rule of the stale answer is not in the view model",
  !viewModelSource.contains("enum DNSTheAnswerOfTheMachine"))

// Every road that asks the machine carries the generation with the question.
//
// There are four of them: the three that ask the machine themselves, and the
// one that the chance of the provider and the check of the way out come to.
t("every road that asks the machine carries the generation with the question",
  said("DNSTheAnswerOfTheMachine.theQuestionNow(book: self.theBookOfTheEntry)", in: viewModelSource) == 4)
t("every road that asks the machine looks at the generation when the answer comes back",
  said("self.theAnswerOfTheMachineIsStale(question, from:", in: viewModelSource) == 4)

// The body of a function: the lines between its name and the end of it.
func body(_ source: String, from start: String, to end: String) -> String {
    guard let a = source.range(of: start) else { return "" }
    guard let b = source.range(of: end, range: a.upperBound..<source.endIndex) else { return "" }
    return String(source[a.upperBound..<b.lowerBound])
}

// The places where the answer of the machine is used.
//
// These are the places a stale answer must not reach: the row of the darks,
// the book of the provider, the decision of the provider, and the road that
// asked.
let theUsesOfTheAnswer = [
    "noteHowTheMachineCameBack(",
    "noteWhatTheMachineSaid(",
    "providerBook.note(",
    "providerBook.noteTheEntryIsOff(",
    "applyTheProviderDecision(",
    "done(dark)",
]

// The stale answer is thrown away before it is used.
//
// The order matters: a check that comes after the uses is a check of nothing.
func theAnswerIsThrownAwayFirst(_ body: String) -> Bool {
    guard let check = body.range(of: "theAnswerOfTheMachineIsStale(") else { return false }
    for used in theUsesOfTheAnswer {
        guard let at = body.range(of: used) else { continue }
        if at.lowerBound < check.lowerBound { return false }
    }
    return true
}

// The question was asked, and that counts even when the answer is thrown
// away.
//
// The flag of the question is cleared before the answer is looked at, so that
// the next question is not held back by an answer that came late.
func theFlagIsClearedBeforeTheCheck(_ body: String) -> Bool {
    guard let cleared = body.range(of: "theMachineIsBeingAsked = false") else { return false }
    guard let check = body.range(of: "theAnswerOfTheMachineIsStale(") else { return false }
    return cleared.lowerBound < check.lowerBound
}

let theRoads = [
    ("the provider is not there", "private func theProviderIsNotThere()"),
    ("the provider was not asked", "private func theProviderWasNotAsked()"),
    ("the provider is there", "private func theProviderIsThere()"),
    ("the road that asks the machine", "private func askTheMachine(from road: TheRoadThatAsked"),
]

for (name, start) in theRoads {
    let theBody = body(viewModelSource, from: start, to: "\n    }")
    t("the body of \(name) is there", !theBody.isEmpty)
    t("the answer of \(name) is thrown away before it is used",
      theAnswerIsThrownAwayFirst(theBody))
    t("the flag of the question of \(name) is cleared before the answer is looked at",
      theFlagIsClearedBeforeTheCheck(theBody))
    // The clock of the questions moves when the question is asked, and not
    // when the answer comes back: an answer that came late must not push the
    // next question back.
    t("the answer of \(name) does not move the clock of the questions",
      !theBody.contains("lastTheMachineWasAskedAt ="))
}

// The clock of the questions still moves when the question is asked.
t("the clock of the questions moves when the question is asked",
  viewModelSource.contains("guard !self.theMachineIsBeingAsked else { return }\n            self.lastTheMachineWasAskedAt = Date()"))

// The rule of the stale answer is in one place only: the one that says
// whether an answer is used.
t("the one place that says whether an answer is used is the one of the rule",
  said("theWorthOfTheAnswer(of: question, book: book)", in: viewModelSource) == 1)

print("the staleness of the answer of the machine tests: ok")
if fails > 0 {
    print("the staleness of the answer of the machine tests: \(fails) FAILED")
    exit(1)
}
