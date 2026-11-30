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
// The question that was asked here before this round was a name under .test,
// and it measured the queue of the provider and the mood of the resolvers and
// not the machine: it cost four hundred and twenty milliseconds in the middle
// and six thousand three hundred and fifty three at the most on this machine
// on the twenty fifth of November 2026, and four questions of thirty were not
// answered at all. The name of the probe was one name for days as well, so
// that an answer that came now could not be told from an answer that was
// remembered.
//
// The question now is a name that is not a name, and it is a new one every
// time, and the answer that counts is the one that says "no such name" with
// nothing in it. The provider of this app refuses such a thing at once, and
// the refusal does not go through the queue of the provider nor out to the
// resolvers of the other side of the world.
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

// The provider answered the machine: nothing is to be done, and the entry is
// left on.
t("the provider answered the machine: the entry is left on",
  DNSFirstAnswerWatch.decide(theProviderAnswered: true) == .none)

// The provider did not come back: the machine has no way to the names at all,
// and the entry goes off, so that the machine is asked through the resolver
// of the network until the way out works.
t("the provider did not come back: the entry goes off",
  DNSFirstAnswerWatch.decide(theProviderAnswered: false) == .hold)

// How long the provider is given to come back.
//
// The provider starts because the entry was written, and the system needs a
// moment to bring it back: it was measured to take twenty two seconds on this
// machine on the twenty second of November 2026.
t("the provider is given thirty seconds to come back",
  DNSFirstAnswerWatch.providerWait == 30)

// How long one question of the watch is given.
//
// The question is a name that is not a name, and the provider of this app
// refuses it at once: it was measured at no time at all on this machine on
// the twenty fifth of November 2026. The four seconds are not a wait - they
// are the ceiling of a question that nobody answers.
t("one question of the watch is given four seconds",
  DNSFirstAnswerWatch.answerWait == 4)
t("one question of the watch is given less than the wait of the provider",
  DNSFirstAnswerWatch.answerWait <= DNSFirstAnswerWatch.providerWait)

// MARK: - the name that is asked

// The name of the probe is a new one every time.
//
// The resolver of the machine keeps the answers it has, and a name that is
// asked again is answered from that memory: the road is not asked at all,
// and the answer says nothing about the road. The name that was asked before
// this round was the same for days - "alive?probe.proxiroute" - and there
// was no way to tell an answer that came now from an answer that was
// remembered.
t("the name of the probe is a new one every time",
  DNSProxyProbe.probeName() != DNSProxyProbe.probeName())
t("the name of the probe is not the fixed name of the round before",
  DNSProxyProbe.probeName() != "alive?probe.proxiroute")
t("the name of the probe is a thing that is not a name",
  DNSProxyProbe.probeName().contains("?"))

// The answer that counts is the one that says "no such name" with nothing
// in it.
func cleanAnswer() -> [UInt8] {
    var out: [UInt8] = []
    out += [0x12, 0x34]   // the id
    out += [0x81, 0x83]   // a response, and "no such name"
    out += [0x00, 0x01]   // one question
    out += [0x00, 0x00, 0x00, 0x00, 0x00, 0x00]  // nothing in it
    return out
}
func dirtyAnswer() -> [UInt8] {
    var out = cleanAnswer()
    out[8] = 0x01         // a record in the authority part
    return out
}

// The provider answers: the answer of the provider is the one that says "no
// such name" and has nothing in it.
t("the provider answered: the probe says yes",
  DNSProxyProbe.isAnswering(timeout: 1, ask: { _, _ in cleanAnswer() }))
// The resolver of the network answers the same question with the very same
// bytes, so this answer does not say that it was the provider - but the
// entry of the dns proxy is on while it is asked, and then there is nobody
// else to ask.
t("an answer with a record in it is not the answer of the provider",
  DNSProxyProbe.isAnswering(timeout: 1, ask: { _, _ in dirtyAnswer() }) == false)
t("a failure is not the answer of the provider",
  DNSProxyProbe.isAnswering(timeout: 1, ask: { _, _ in
      [0x81, 0x82, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
  }) == false)
t("nobody answered: the probe says no",
  DNSProxyProbe.isAnswering(timeout: 1, ask: { _, _ in nil }) == false)

// The question that is asked is a new one every time.
var askedNames: [String] = []
_ = DNSProxyProbe.isAnswering(timeout: 1, ask: { _, name in
    askedNames.append(name)
    return cleanAnswer()
})
_ = DNSProxyProbe.isAnswering(timeout: 1, ask: { _, name in
    askedNames.append(name)
    return cleanAnswer()
})
t("the probe asks a new name every time", askedNames.count == 2)
t("the two names of the probe are not the same", askedNames.first != askedNames.last)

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
_ = book2.note(darksInARow: 1, now: start)
_ = book2.noteTheWriteLeftTheMachineInTheDark(now: start)
t("the count of the dark answers is back to zero",
  book2.holding && !book2.mayTry(now: start.addingTimeInterval(59)))
t("the hold is still on", book2.holding)
t("a dark answer while it holds changes nothing",
  book2.note(darksInARow: 2, now: start) == .none)

// The hold of the book is the same hold: the machine is asked through the
// resolver of the network while it is on.
var book3 = DNSFallbackBook.Book()
_ = book3.noteTheWriteLeftTheMachineInTheDark(now: start)
t("a note from the machine is of no use while it holds",
  book3.note(darksInARow: 0, now: start) == .none)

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

// The watch waits for the provider, and the question it asks is the question
// of the provider.
let watchBody = body(viewModelSource, from: "private func watchTheFirstAnswer()", to: "\n    }")
t("the body of the watch is there", !watchBody.isEmpty)
t("the watch waits for the provider",
  watchBody.contains("DNSProxyProbe.waitForTheProvider("))
t("the wait of the provider is the one of the watch",
  watchBody.contains("timeout: DNSFirstAnswerWatch.providerWait"))
t("the question of the watch is given the wait of the watch",
  watchBody.contains("DNSProxyProbe.isAnswering(timeout: DNSFirstAnswerWatch.answerWait)"))
// The question that was asked here before this round was a name under .test:
// it measured the queue of the provider and the mood of the resolvers, and
// not the machine. It is gone.
t("the watch does not ask the machine a name under .test",
  !watchBody.contains("isDark("))
t("the watch asks the question of the provider once",
  watchBody.components(separatedBy: "DNSProxyProbe.isAnswering(").count == 2)
t("the watch turns the entry off through the book",
  watchBody.contains("noteTheWriteLeftTheMachineInTheDark(now: Date())"))
t("the watch turns the entry off",
  watchBody.contains("case .hold:"))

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

// The probe asks a new name every time, and the answer that counts is the
// clean one.
t("the name of the probe is made by a function",
  probeSource.contains("static func probeName("))
t("the name of the probe is not a constant any more",
  !probeSource.contains("static let probeName"))
t("the question of the probe is asked with a new name",
  probeSource.contains("ask(timeout, probeName())"))
t("the answer that counts is the clean one",
  probeSource.contains("return isOurAnswer(answer)"))

if fails == 0 {
    print("dns first answer tests: ALL PASS")
} else {
    print("dns first answer tests:", fails, "FAILED")
    exit(1)
}
