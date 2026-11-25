// The first answer after the entry of the dns proxy was written.
//
// The entry of the dns proxy is the way out of the machine to the names of
// the network, and it is turned on the moment it is written. From that moment
// on the machine has no name unless the provider of this app gives it one.
//
// It was measured on this machine on the twenty fifth of November 2026: the
// app wrote the entry at 14:43:32 and the tunnel was up at 14:44:11 - thirty
// eight seconds - and the machine had no name for all of it. The old way out
// was slower still: the try asked six questions fifteen seconds apart, and the
// machine was in the dark for a minute and three quarters after every write.
//
// So the write is followed by a short question: is the provider there, and can
// the machine get a name? When the answer is no, the entry goes off and the
// machine is asked through the resolver of the network again.
//
// Compiled as main.swift by run.sh.

import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// The body of a function of the program, as it is written down.
//
// A check that says "the app does not do this" passes on an empty text, so
// the text has to be the text of the function.
func body(_ source: String, from start: String, to end: String) -> String {
    guard let a = source.range(of: start) else { return "" }
    guard let b = source.range(of: end, range: a.upperBound..<source.endIndex) else { return "" }
    return String(source[a.upperBound..<b.lowerBound])
}

// The folder of the sources of the app: the tests read them, so that the
// shape of the program can be looked at.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")

// MARK: - the watch itself

let start = Date(timeIntervalSince1970: 1_700_000_000)

// The machine has its name and the provider is there: nothing is to be done.
t("the machine has its name: the entry is left on",
  DNSFirstAnswerWatch.decide(providerIsThere: true, theMachineAnswered: true) == .none)

// The provider is there and the machine has no name: this is the case the
// watch is for. The entry goes off, and the machine is asked through the
// resolver of the network until the way out works.
t("the provider is there and the machine has no name: the entry goes off",
  DNSFirstAnswerWatch.decide(providerIsThere: true, theMachineAnswered: false) == .hold)

// The provider is not there: the machine has no name either, and the entry
// goes off.
t("the provider is not there: the entry goes off",
  DNSFirstAnswerWatch.decide(providerIsThere: false, theMachineAnswered: false) == .hold)

// The machine answered although the provider is not there: the names came
// from somewhere else, and the entry goes off all the same - the machine
// keeps its names through the resolver of the network, and the provider that
// is not there is not a way out.
t("the provider is not there and the machine answered: the entry goes off",
  DNSFirstAnswerWatch.decide(providerIsThere: false, theMachineAnswered: true) == .hold)

// How long the provider is given to come back.
//
// The provider starts because the entry was written, and the system needs a
// moment to bring it back: it was measured to take twenty two seconds on this
// machine on the twenty second of November 2026.
t("the provider is given thirty seconds to come back",
  DNSFirstAnswerWatch.providerWait == 30)

// How long the machine is given to answer, once the provider is there.
//
// Four seconds, and not two: the road of the other side of the world was
// measured at three thousand milliseconds in the middle on this machine on the
// twenty fifth of November 2026, and a question that is given two seconds
// would call a road that is working a dark one.
t("the machine is given four seconds to answer", DNSFirstAnswerWatch.answerWait == 4)
t("the wait of the machine is longer than the road of the other side of the world",
  DNSFirstAnswerWatch.answerWait > 3)
t("the wait of the machine is not longer than the wait of the provider",
  DNSFirstAnswerWatch.answerWait <= DNSFirstAnswerWatch.providerWait)

// MARK: - the book of the darkness, and the write

// The machine had no name right after the entry was written.
//
// This is the same as two dark answers in a row, and it is said in one go
// because the question and the write belong together.
var book = DNSFallbackBook.Book()
t("the write that left the machine in the dark holds the dns proxy",
  book.noteTheWriteLeftTheMachineInTheDark(now: start) == .hold)
t("the book holds now", book.holding)
t("the next try is in a minute", book.mayTry(now: start) == false)
t("the next try is in a minute and it is there a minute later",
  book.mayTry(now: start.addingTimeInterval(60)))
t("the way out is not tried again at once",
  book.mayTry(now: start.addingTimeInterval(30)) == false)

// The count of the dark answers starts at zero again: the question that was
// asked was one question, and the next one is the first one again.
var book2 = DNSFallbackBook.Book()
_ = book2.note(dark: true, now: start)
_ = book2.noteTheWriteLeftTheMachineInTheDark(now: start)
t("the count of the dark answers is back to zero", book2.darks == 0)
t("the hold is still on", book2.holding)
t("a dark answer while it holds changes nothing",
  book2.note(dark: true, now: start) == .none)

// The hold of the book is the same hold: the machine is asked through the
// resolver of the network while it is on.
var book3 = DNSFallbackBook.Book()
_ = book3.noteTheWriteLeftTheMachineInTheDark(now: start)
t("a note from the machine is of no use while it holds",
  book3.note(dark: false, now: start) == .none)

// MARK: - the wait for the provider

// The provider is there at once.
var steps = 0
t("the provider is there at once",
  DNSProxyProbe.waitForTheProvider(timeout: 30,
                                    sleepOneStep: { steps += 1 },
                                    isAnswering: { true }))
t("and nothing was waited for", steps == 0)

// The provider comes back on the third step.
var steps2 = 0
t("the provider comes back on the third step",
  DNSProxyProbe.waitForTheProvider(timeout: 30,
                                    sleepOneStep: { steps2 += 1 },
                                    isAnswering: { steps2 >= 3 }))
t("and three steps were waited for", steps2 == 3)

// The provider does not come back.
var steps3 = 0
t("the provider that does not come back is not waited for for ever",
  DNSProxyProbe.waitForTheProvider(timeout: 3,
                                    sleepOneStep: { steps3 += 1 },
                                    isAnswering: { false }) == false)
t("and the wait was given up", steps3 >= 3)

// MARK: - the shape of the program

let viewModelSource = (try? String(contentsOf: appDir.appendingPathComponent("ProxiRouteViewModel.swift"),
                                    encoding: .utf8)) ?? ""
let probeSource = (try? String(contentsOf: appDir.appendingPathComponent("DNSProxyProbe.swift"),
                               encoding: .utf8)) ?? ""
let watchSource = (try? String(contentsOf: appDir.appendingPathComponent("DNSFirstAnswerWatch.swift"),
                               encoding: .utf8)) ?? ""
let bookSource = (try? String(contentsOf: appDir.appendingPathComponent("DNSFallbackBook.swift"),
                               encoding: .utf8)) ?? ""

// The read must be the read of the file.
t("the source of the app is there", !viewModelSource.isEmpty)
t("the source of the probe is there", !probeSource.isEmpty)
t("the source of the watch is there", !watchSource.isEmpty)
t("the source of the book is there", !bookSource.isEmpty)

// The write is followed by the watch.
t("the write of the entry starts the watch of the first answer",
  viewModelSource.contains("self.watchTheFirstAnswer()"))
t("the watch is started only when the entry is turned on",
  viewModelSource.contains("if enable {")
  && viewModelSource.contains("self.watchTheFirstAnswer()"))

// The watch waits for the provider before it asks the machine.
let watchBody = body(viewModelSource, from: "private func watchTheFirstAnswer()", to: "\n    }")
t("the body of the watch is there", !watchBody.isEmpty)
t("the watch waits for the provider",
  watchBody.contains("DNSProxyProbe.waitForTheProvider("))
t("the wait of the provider is the one of the watch",
  watchBody.contains("timeout: DNSFirstAnswerWatch.providerWait"))
t("the machine is asked with the wait of the watch",
  watchBody.contains("DNSProxyProbe.isDark(timeout: DNSFirstAnswerWatch.answerWait)"))
t("the machine is not asked when the provider is not there",
  watchBody.contains("providerIsThere") && watchBody.contains(": false"))
t("the watch turns the entry off through the book",
  watchBody.contains("noteTheWriteLeftTheMachineInTheDark(now: Date())"))
t("the watch turns the entry off",
  watchBody.contains("case .hold:"))
t("the machine is asked only once by the watch",
  watchBody.components(separatedBy: "DNSProxyProbe.isDark(").count == 2)

// One watch at a time.
t("there is one watch at a time",
  viewModelSource.contains("theFirstAnswerIsBeingWatched")
  && watchBody.contains("guard !theFirstAnswerIsBeingWatched else { return }"))

// The book says what the watch needs it to say.
t("the book holds the dns proxy when the write left the machine in the dark",
  bookSource.contains("func noteTheWriteLeftTheMachineInTheDark(now: Date) -> Decision"))
t("the book waits a minute before it tries the way out again",
  bookSource.contains("nextTryAt = now.addingTimeInterval(trialWait)"))

// The wait of the provider is a wait of one second at a time.
t("the wait of the provider is a second at a time",
  probeSource.contains("Thread.sleep(forTimeInterval: 1)"))
t("the wait of the provider is not a variable",
  !probeSource.contains("Thread.sleep(forTimeInterval: gap)"))

if fails == 0 {
    print("dns first answer tests: ALL PASS")
} else {
    print("dns first answer tests:", fails, "FAILED")
    exit(1)
}
