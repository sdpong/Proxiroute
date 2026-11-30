// The fallback: the machine must not be left in the dark.
//
// The dns proxy of this app is the way out of the machine to the names of the
// network. It asks a resolver that speaks tls, and when that road is closed it
// asks a resolver on the other side of the world. When both roads are closed
// the extension can only say "the question was not answered", and the machine
// is left in the dark: no name is known, and nothing that uses a name can be
// reached.
//
// That is what happened on this machine after it woke up on the 22nd of
// November 2026, and the way out of it was to turn the dns proxy off by hand.
//
// So the app asks the machine whether it can get an answer, and turns the dns
// proxy off for a while when the answer says that it cannot. The switch of the
// person is not touched.
//
// Compiled as main.swift by run.sh.

import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// The folder of the sources of the app: the tests read them, so that the
// shape of the program can be looked at.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")

// MARK: - the book of the darkness

let start = Date(timeIntervalSince1970: 1_700_000_000)

// One dark answer is not enough.
//
// A road can be closed for a moment: it was measured on this machine on the
// 22nd of November 2026 that all six resolvers of the tls road did not answer
// in time at the same moment, and the question right after that one was
// answered again. A machine that is in the dark for one question is not a
// machine that is in the dark.
var book = DNSFallbackBook.Book()
t("one dark answer holds nothing", book.note(darksInARow: 1, now: start) == .none)
t("the book does not hold after one dark answer", !book.holding)
t("two dark answers in a row hold the dns proxy",
  book.note(darksInARow: 2, now: start.addingTimeInterval(30)) == .hold)
t("the book holds now", book.holding)

// A light answer in between puts the count back to zero.
var book2 = DNSFallbackBook.Book()
t("a dark answer followed by a light one holds nothing", book2.note(darksInARow: 1, now: start) == .none)
t("the light answer says nothing", book2.note(darksInARow: 0, now: start) == .none)
t("so the next dark answer is the first one again", book2.note(darksInARow: 1, now: start) == .none)
t("and the one after that holds", book2.note(darksInARow: 2, now: start) == .hold)

// While the dns proxy is held off the machine is asked through the resolver of
// the network, and that answer says nothing about the way out of this app.
var held = DNSFallbackBook.Book()
_ = held.note(darksInARow: 1, now: start)
_ = held.note(darksInARow: 2, now: start)
t("the hold is on", held.holding)
t("a note from the machine is of no use while it holds",
  held.note(darksInARow: 0, now: start) == .none)
t("the hold is still on", held.holding)

// The first try waits a minute: the road may open again in a moment.
t("the first try waits", !held.mayTry(now: start.addingTimeInterval(59)))
t("the try may be made after a minute", held.mayTry(now: start.addingTimeInterval(61)))

// A try that does not work waits longer, and longer again.
//
// The try is judged by the number of dark answers in a row, and the rule is
// the rule of the hold: two of them. One dark answer is not enough - it was
// measured on this machine on the 23rd of November 2026 that the address of
// the wi-fi takes about three seconds to come, and a try that asked once while
// the wi-fi was coming back left the machine in the dark for five more
// minutes.
t("a try that does not work holds again",
  held.noteTrial(darkAnswers: 2, now: start.addingTimeInterval(61)) == .hold)
t("and the next try waits longer than the first one",
  !held.mayTry(now: start.addingTimeInterval(61 + 299)))
t("and it may be made later", held.mayTry(now: start.addingTimeInterval(61 + 301)))
t("a second try that does not work waits longer still",
  held.noteTrial(darkAnswers: 2, now: start.addingTimeInterval(61 + 301)) == .hold)
t("and the wait does not grow for ever",
  !held.mayTry(now: start.addingTimeInterval(61 + 301 + 899)))
t("but it is still made", held.mayTry(now: start.addingTimeInterval(61 + 301 + 901)))

// A try that works lets the machine go.
t("a try that works releases the dns proxy",
  held.noteTrial(darkAnswers: 0, now: start.addingTimeInterval(2000)) == .release)
t("the book does not hold any more", !held.holding)

// One dark answer is not enough: the machine is let go.
var oneDark = DNSFallbackBook.Book()
_ = oneDark.note(darksInARow: 1, now: start)
_ = oneDark.note(darksInARow: 2, now: start)
t("the hold is on before the try", oneDark.holding)
t("one dark answer lets the machine go",
  oneDark.noteTrial(darkAnswers: 1, now: start.addingTimeInterval(61)) == .release)
t("and the book does not hold any more", !oneDark.holding)

// The wait starts again from the beginning after a try that worked.
var again = DNSFallbackBook.Book()
_ = again.note(darksInARow: 1, now: start)
_ = again.note(darksInARow: 2, now: start)
_ = again.noteTrial(darkAnswers: 2, now: start)
_ = again.noteTrial(darkAnswers: 0, now: start)
t("the machine is let go", !again.holding)
t("and the wait starts again", !again.mayTry(now: start.addingTimeInterval(2000 + 59)))

// The choice of the person is the choice of the person.
var forgotten = DNSFallbackBook.Book()
_ = forgotten.note(darksInARow: 1, now: start)
_ = forgotten.note(darksInARow: 2, now: start)
t("the book holds before it is forgotten", forgotten.holding)
forgotten.forget()
t("the book does not hold after it is forgotten", !forgotten.holding)
t("and it holds nothing behind the back of the person",
  forgotten.note(darksInARow: 0, now: start) == .none)

// MARK: - the reading of an answer

// A dns answer, built by hand: the code is in the last four bits of the
// fourth byte.
func answer(code: UInt8) -> [UInt8] {
    return [0x12, 0x34, 0x81, code, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
}

// The failure: the question was asked and nobody answered it.
t("the failure is dark", DNSProxyProbe.answerIsDark(answer(code: 2)))
// "no such name": the road answered, the name is not there.
t("no such name is not dark", !DNSProxyProbe.answerIsDark(answer(code: 3)))
// No error at all: the road answered.
t("no error is not dark", !DNSProxyProbe.answerIsDark(answer(code: 0)))
// A format error: somebody answered.
t("a format error is not dark", !DNSProxyProbe.answerIsDark(answer(code: 1)))
// Nothing at all: nobody answered, and the machine is in the dark.
t("nothing at all is dark", DNSProxyProbe.answerIsDark(nil))
t("too short to tell is dark", DNSProxyProbe.answerIsDark([0x81, 0x83]))
t("an empty answer is dark", DNSProxyProbe.answerIsDark([]))

// MARK: - the name that is asked

// The name of the road is a new one every time: the resolver of the machine
// keeps the answers it has, and a name that is asked again is answered from
// that memory - the road is not asked at all, and the answer says nothing
// about the road.
t("the name of the road is not the name of the probe",
  DNSProxyProbe.roadName() != DNSProxyProbe.probeName())
t("the name of the road is a new one every time",
  DNSProxyProbe.roadName() != DNSProxyProbe.roadName())
t("the name of the road is under the .test domain",
  DNSProxyProbe.roadName().hasSuffix(".proxiroute.test"))
t("every label of the name of the road is a name",
  DNSProxyProbe.roadName().split(separator: ".").allSatisfy {
      $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } && $0.count <= 63
  })

// MARK: - the try waits for the proxy to come back
//
// The entry of the dns proxy is written back before the road is tried, and the
// system needs a moment to bring the provider back: the write took eight and a
// half seconds on this machine on the 22nd of November 2026. A question that is
// asked before the provider is back is a question that nobody answers, and the
// try would say that the road is closed when it is open - that is what
// happened on this machine, four tries in a row, and the entry of the dns proxy
// was a door that could be shut but not opened.
//
// So the proxy is waited for first, and the road is asked after it.

var polls = 0
var roadAsked = 0
let lightAfterTheProxyAnswered = DNSProxyProbe.countTheDarks(
    timeout: 1,
    sleepOneStep: { },
    isAnswering: { polls += 1; return true },
    ask: { roadAsked += 1; return answer(code: 3) })
t("the road is asked once", roadAsked == 1)
t("a road that answers is not dark", lightAfterTheProxyAnswered == 0)
t("the proxy was asked", polls >= 1)

// The proxy that needs a moment: the road is asked only after it answered.
var latePolls = 0
var theProxyAnswered = false
var lateRoadAsked = 0
var askedWhileTheProxyWasAway = false
_ = DNSProxyProbe.countTheDarks(
    timeout: 5,
    sleepOneStep: { },
    isAnswering: {
        latePolls += 1
        if latePolls >= 3 { theProxyAnswered = true }
        return theProxyAnswered
    },
    ask: {
        lateRoadAsked += 1
        askedWhileTheProxyWasAway = !theProxyAnswered
        return answer(code: 3)
    })
t("the road is asked after the proxy answered", lateRoadAsked == 1 && !askedWhileTheProxyWasAway)
t("the proxy was asked until it answered", latePolls >= 3)

// The proxy that does not come back: the wait is given up, and the machine
// stays in the dark - which is the same place it was before the try.
var foreverPolls = 0
var foreverRoad = 0
let darkWithoutTheProxy = DNSProxyProbe.countTheDarks(
    timeout: 2.5,
    sleepOneStep: { },
    isAnswering: { foreverPolls += 1; return false },
    ask: { foreverRoad += 1; return nil })
t("a proxy that does not come back leaves the machine in the dark",
  darkWithoutTheProxy == DNSFallbackBook.Book.trialQuestions)
t("the road is asked even when the proxy did not come back",
  foreverRoad == DNSFallbackBook.Book.trialQuestions)
t("the wait is given up", foreverPolls >= 2)

// The reading of the road does not change: the failure is still dark.
t("the failure of the road is dark when the proxy answered",
  DNSProxyProbe.countTheDarks(timeout: 1, sleepOneStep: { },
                              isAnswering: { true }, ask: { answer(code: 2) })
  == DNSFallbackBook.Book.trialQuestions)
t("the road that says the name is not there is not dark",
  DNSProxyProbe.countTheDarks(timeout: 1, sleepOneStep: { },
                              isAnswering: { true }, ask: { answer(code: 3) }) == 0)

// The try asks the road more than once, and it waits between the questions.
//
// One question was the fault of the round 72: the try of 10:41:29 asked once
// while the wi-fi was coming back, and the machine was left in the dark for
// five more minutes.
var askedOnce = 0
var waits = 0
var answers = [false, true]
let oneDarkThenLight = DNSProxyProbe.countTheDarks(
    timeout: 1,
    sleepOneStep: { waits += 1 },
    isAnswering: { true },
    ask: { askedOnce += 1; return answer(code: answers[askedOnce - 1] ? 3 : 2) })
t("the road is asked twice when the first answer is dark", askedOnce == 2)
t("and there is a wait between the questions", waits == DNSProxyProbe.waitSteps)
t("one dark answer and one light answer is not a closed road", oneDarkThenLight == 0)

// The wait is cut short when the road of the extension opens.
//
// The machine is in the dark while the entry of the dns proxy is on and the
// road of the extension is not there, and the whole point of the try is to end
// that window as soon as it can be ended. The wait used to be one sleep of
// fifteen seconds, and the road of the extension was measured to wake up in
// two and a half seconds: the window was many times longer than the thing it
// was waiting for.
//
// So the wait is in steps of a second, and the road is looked at between the
// steps.
//
// The road that is asked about is the one that opened after the last question:
// a road that opened before it does not make the next question any more likely
// to be answered, and the try would ask the machine over and over without
// waiting for anything.
var shortWaits = 0
var openedAfterTheQuestion = Date()
_ = DNSProxyProbe.countTheDarks(
    timeout: 1,
    sleepOneStep: { shortWaits += 1 },
    isAnswering: { true },
    ask: {
        // the road opens a moment after the question was asked
        openedAfterTheQuestion = Date().addingTimeInterval(0.5)
        return answer(code: 2)
    },
    roadOpenedAt: { openedAfterTheQuestion })
t("a road that opened after the question cuts the wait short", shortWaits == 0)

// The road that opened before the question is not a reason to hurry: the
// question is asked again anyway, and the wait is the whole of it.
var longWaits = 0
_ = DNSProxyProbe.countTheDarks(
    timeout: 1,
    sleepOneStep: { longWaits += 1 },
    isAnswering: { true },
    ask: { answer(code: 2) },
    roadOpenedAt: { Date(timeIntervalSince1970: 1_700_000_000) })
t("a road that opened before the question does not cut the wait short",
  longWaits == (DNSFallbackBook.Book.trialQuestions - 1) * DNSProxyProbe.waitSteps)

// The reading of the moment, on its own.
let lastAskedAt = Date(timeIntervalSince1970: 1_700_000_100)
t("a road that has not opened at all does not cut the wait short",
  !DNSProxyProbe.theWaitIsCutShort(roadOpenedAt: nil, lastAskedAt: lastAskedAt))
t("a road that opened before the question does not cut the wait short",
  !DNSProxyProbe.theWaitIsCutShort(roadOpenedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                    lastAskedAt: lastAskedAt))
t("a road that opened after the question cuts the wait short",
  DNSProxyProbe.theWaitIsCutShort(roadOpenedAt: Date(timeIntervalSince1970: 1_700_000_200),
                                  lastAskedAt: lastAskedAt))
t("a road that opened at the moment of the question does not cut the wait short",
  !DNSProxyProbe.theWaitIsCutShort(roadOpenedAt: lastAskedAt, lastAskedAt: lastAskedAt))

// The row of the darks is the row at the end.
//
// The try asks five questions now, and a row that was ended by an answer is a
// row of nothing: the try of five questions that answered at the fourth is a
// try that worked, and it is not a try that failed because the first three
// questions were dark.
//
// The first version counted the darks that came before the answer and stopped
// there. With two questions that was the same thing, and with five questions
// it was not: a try that was dark three times and then answered would have
// been counted as three darks in a row, and the machine would have been left
// in the dark although the road had answered.
var rowAnswers = [false, false, true]
var rowAsked = 0
let darkTwiceThenLight = DNSProxyProbe.countTheDarks(
    timeout: 1,
    sleepOneStep: { },
    isAnswering: { true },
    ask: { rowAsked += 1; return answer(code: rowAnswers[rowAsked - 1] ? 3 : 2) })
t("the road is asked until it answers", rowAsked == 3)
t("a row that was ended by an answer is a row of nothing", darkTwiceThenLight == 0)

// The try has to outlast the road.
//
// It was measured on this machine on the 23rd of November 2026: the network
// was ready four seconds after the wi-fi came back - the tcp port of the
// resolver opened at once and the tls handshake with it took fifteen
// milliseconds - and the road of the app was still closed forty four seconds
// later. The try of 11:12:51 gave up twenty eight seconds after it began,
// sixteen seconds too early.
//
// So the try asks more than twice. The road of the extension was measured to
// wake up eighty one seconds after the network of the machine came back, and
// the questions are fifteen seconds apart.
t("the try asks more than twice", DNSFallbackBook.Book.trialQuestions >= 4)
t("the try asks enough questions to outlast the road",
  DNSFallbackBook.Book.trialQuestions * 15 >= 81)
t("the try can reach the number of darks that holds the dns proxy",
  DNSFallbackBook.Book.trialQuestions >= DNSFallbackBook.Book.darksToHold)

// The wait between the questions has to be longer than the memory of the road.
//
// The road that is found closed is remembered for a while, and the questions
// that come in that time are not asked of it at all. A second question that
// came before the memory is over would be asked against a road that is
// believed to be closed, and it would say nothing.
t("the memory of the road is ten seconds", DNSRoadBook.closedMemory == 10)
t("the wait between the questions of the try is longer than the memory of the road",
  15 > DNSRoadBook.closedMemory)
let probeSource = (try? String(contentsOf: appDir.appendingPathComponent("DNSProxyProbe.swift"),
                               encoding: .utf8)) ?? ""
t("the source of the probe is there", !probeSource.isEmpty)
t("the wait between the questions is a number that is written down",
  probeSource.contains("Thread.sleep(forTimeInterval: 1)")
  && probeSource.contains("static let waitSteps = 15"))
t("the wait is not a variable", !probeSource.contains("Thread.sleep(forTimeInterval: gap)"))

// MARK: - the shape of the app

let viewModelSource = (try? String(contentsOf: appDir.appendingPathComponent("ProxiRouteViewModel.swift"),
                                    encoding: .utf8)) ?? ""
// The rule that says what the entry of the dns proxy has to be is a type of
// its own since the round 93, and the checks of the rule look there.
let decisionSource = (try? String(contentsOf: appDir.appendingPathComponent("DNSEntryDecision.swift"),
                                   encoding: .utf8)) ?? ""

// The read must be the read of the file.
//
// A check that says "the app does not do this" passes on an empty file, and a
// file that cannot be read is a file that is not there. So the read is proved
// first: the file is there, and it is the file of the app.
t("the source of the app is there", !viewModelSource.isEmpty)
t("the source of the app is the source of the app",
  viewModelSource.contains("func toggleDNS()")
  && viewModelSource.contains("func applyDNSProxy(attempt: Int = 0,"))

// A line that calls it, and not a line that talks about it: the name of the
// function is in the source either way, and a line that is commented out
// still carries it.
func callsIt(_ source: String, _ call: String) -> Bool {
    for line in source.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        if trimmed.contains(call) { return true }
    }
    return false
}

// The app asks the machine whether it can get an answer for a name.
//
// The way it asks it changed in the round 103: the reading of the answer
// carries the reason in it now, and the app takes the verdict out of that
// reading. The question itself is the same question, and it is still asked
// of the machine - only the reading of the answer is a richer one.
t("the app asks the machine whether it can get an answer",
  callsIt(viewModelSource, "DNSProxyProbe.whatCameBackFromTheMachine()"))
// And the app does not ask it in the old way as well: two questions of the
// machine at once would say nothing about the road that one of them is
// about.
t("the app does not ask the machine in the old way",
  !callsIt(viewModelSource, "DNSProxyProbe.isDark()"))
// And it does something with the answer: the book says when the dns proxy is
// turned off and when it is turned on again.
t("the app gives the answer to the book of the darkness",
  callsIt(viewModelSource, "dnsFallback.note(darksInARow: darks"))
t("the app holds the dns proxy off when the book says so",
  callsIt(viewModelSource, "case .hold:"))
t("the app lets the dns proxy go when the book says so",
  callsIt(viewModelSource, "case .release:"))
// The entry of the dns proxy follows the hold.
// The hold of the fallback is one of the three things that say what the
// entry has to be.
//
// The rule moved into a type of its own in the round 93: the app gives the
// hold to the type, and the type turns it into an entry that goes off. Either
// shape is accepted - the rule has to be there, and not the line it is
// written in.
t("the entry of the dns proxy follows the hold",
  (viewModelSource.contains("let enable = isDNSEnabled && !dnsOnHold")
   || (viewModelSource.contains("dnsOnHold: self.dnsOnHold")
       && decisionSource.contains("!dnsOnHold"))))
// The check of the entry must not fight the hold: while the hold is on an
// entry that is off on purpose is left alone.
//
// The first version of the hold kept the whole entry away while it was on,
// and that was the same door from the other side - the hold could close the
// door and could not open it. What has to be kept is not that the entry is
// never touched while the hold is on, but that an entry that is off on
// purpose is left alone: an entry that is gone is written again.
t("the check of the entry leaves an entry that is off on purpose alone",
  viewModelSource.contains("case .leaveItOff:"))
t("the check of the entry writes an entry that is gone again",
  viewModelSource.contains("case .writeItOff:"))
// The choice of the person ends the hold.
t("the choice of the person ends the hold", callsIt(viewModelSource, "dnsFallback.forget()"))
// The machine is asked right away when the network changes: it was in the dark
// right after it woke up.
t("the machine is asked again when the network changes",
  callsIt(viewModelSource, "askTheMachineNow()"))

// The hold must not touch the switch of the person.
//
// The old rule was that the app never turned the dns proxy off by itself: the
// entry was written again when the system turned it off, and it was turned off
// when the person turned the switch. Now the program turns the entry off for a
// moment - and the switch of the person is still the switch of the person.
//
// The body of a function: the lines between its name and the end of it.
func body(_ source: String, from start: String, to end: String) -> String {
    guard let a = source.range(of: start) else { return "" }
    guard let b = source.range(of: end, range: a.upperBound..<source.endIndex) else { return "" }
    return String(source[a.upperBound..<b.lowerBound])
}

let holdBody = body(viewModelSource, from: "private func holdTheDNSProxy()", to: "\n    }")
t("the body of the hold is there", !holdBody.isEmpty)
t("the hold does not write the switch of the person", !holdBody.contains("dnsEnabled"))
t("the hold does not write anything into the settings of the machine",
  !holdBody.contains("UserDefaults"))

// The watch tries the way out again, and it writes the entry before it asks:
// the entry is off while the hold is on, and it has to be on again before the
// machine can be asked through it.
let watchBody = body(viewModelSource, from: "private func checkTheWayOutOfTheMachine()", to: "\n    }")
t("the body of the watch is there", !watchBody.isEmpty)
t("the watch tries the way out again", watchBody.contains("noteTrial"))
let letGoAt = watchBody.range(of: "dnsOnHold = false")?.lowerBound
let writeAt = watchBody.range(of: "applyDNSProxy(from:")?.lowerBound
t("the entry is written again before the machine is asked",
  letGoAt != nil && writeAt != nil && letGoAt! < writeAt!)

// A try that is on its way is left alone.
//
// The try asks the road for a minute and a half now, and the check of the
// machine comes every fifteen seconds. Without this the entry of the dns
// proxy would be written again under the try: the provider would be stopped
// and started while the try is asking the road, and the question that was on
// its way would be answered by nothing.
let busyGuardAt = watchBody.range(of: "guard !theMachineIsBeingAsked else { return }")?.lowerBound
t("the watch leaves a try that is on its way alone", busyGuardAt != nil)
t("and it says so before the entry is written again",
  busyGuardAt != nil && writeAt != nil && busyGuardAt! < writeAt!)

// The try waits for the proxy of this app to come back before the machine is
// asked. The system needs a moment to bring the provider back after the entry
// was written - eight and a half seconds on this machine on the 22nd of
// November 2026 - and a question that is asked before the provider is back is
// a question that nobody answers. That is how the try kept failing and the
// machine kept standing in the dark.
t("the try waits for the proxy before it asks the machine",
  watchBody.contains("askTheMachineAfterTheProxyIsBack"))
t("the wait for the proxy is there",
  viewModelSource.contains("func askTheMachineAfterTheProxyIsBack"))
t("the wait asks the machine through the proxy that has come back",
  viewModelSource.contains("countTheDarks"))

// The try is judged by the number of dark answers, not by one of them.
t("the try counts the dark answers",
  viewModelSource.contains("noteTrial(darkAnswers: darks"))
t("the number of the dark answers is said out loud",
  viewModelSource.contains("dark answer(s) in a row"))

// The time the system takes to answer about the entry is written down.
//
// The question of the round 73 was "when does the system not answer", and a
// question that is only guessed at cannot be answered.
t("the time of the read of the entry is written down",
  viewModelSource.contains("the dns proxy entry was read from"))
t("the time of the write of the entry is written down",
  viewModelSource.contains("the dns proxy entry was written \\(what) from \\(whereFrom)"))
t("the system is asked how long it took",
  viewModelSource.contains("the system answered in"))

// An answer that comes after the entry was written without asking does not
// write the entry blindly: it looks at the entry again, and it writes it
// again only when it is not what it should be.
//
// Writing it again when it is not needed would change the configuration of
// the proxy all over again: the provider would be stopped and started once
// more, and the machine would be without its way out to the names for those
// seconds.
// The two halves of that one write take the claim of the write: the half
// that does not wait for the answer of the system, and the half that waits.
// The one that gets the claim writes the entry, and the one that does not get
// it keeps its say: it looks at the entry again.
//
// The claim took the place of the two flags of the rounds before, and the
// check follows it. A check that says "the app does not do this" passes on
// a program that does not write the entry at all, so the two halves are
// looked at apart: the claim of one of them is not the claim of the other.
let theHalfThatWaits = body(viewModelSource,
                            from: "private func theAnswerAboutTheEntry(",
                            to: "private func theFallbackWritesTheEntry(")
let theHalfThatDoesNotWait = body(viewModelSource,
                                  from: "private func theFallbackWritesTheEntry(",
                                  to: "// What the entry of the dns proxy has to be")
t("the entry is written without asking when the system does not answer",
  theHalfThatDoesNotWait.contains("guard answered.claimTheWriteOfTheEntry() else {"))
t("the answer that comes late looks at the entry again",
  theHalfThatWaits.contains("let theClaimWasTaken = answered.claimTheWriteOfTheEntry()") &&
  theHalfThatWaits.contains("the entry is looked at again"))

// MARK: - the entry of the dns proxy: gone is not the same as off
//
// An entry that is off is the hold of the fallback: it is off on purpose, and
// nothing is written while the hold is on.
//
// An entry that is gone is a fault. The system takes the whole configuration
// away when the signature of the extension does not fit it any more, and the
// repair of the tunnel takes it out on purpose. An entry that is gone has to
// be written again even while the hold is on, and it stays off.
//
// The first version of the hold kept the entry away while it was on, and that
// was the same door from the other side: the hold could close the door and
// could not open it. That is what happened on the machine on the 22nd of
// November 2026, when the entry was taken away at 12:24:46 and the machine
// was in plain text until the app was started again by hand.
t("an entry that is gone is written again and turned on",
  DNSFallbackBook.decide(entryIsThere: false, entryIsOn: false, hold: false) == .writeItOn)
t("an entry that is gone is written again and stays off while the hold is on",
  DNSFallbackBook.decide(entryIsThere: false, entryIsOn: false, hold: true) == .writeItOff)
t("an entry that is gone stays off even when it says it is on",
  DNSFallbackBook.decide(entryIsThere: false, entryIsOn: true, hold: true) == .writeItOff)
t("an entry that is there and on is looked at, not written",
  DNSFallbackBook.decide(entryIsThere: true, entryIsOn: true, hold: false) == .checkTheProvider)
t("an entry that is there and on is looked at even while the hold is on",
  DNSFallbackBook.decide(entryIsThere: true, entryIsOn: true, hold: true) == .checkTheProvider)
t("an entry that is there and off is written again when the hold wants it on",
  DNSFallbackBook.decide(entryIsThere: true, entryIsOn: false, hold: false) == .writeItOn)
t("an entry that is there and off is left alone while the hold is on",
  DNSFallbackBook.decide(entryIsThere: true, entryIsOn: false, hold: true) == .leaveItOff)

// The door has to open as well as close.
//
// The entry is taken away while the hold is on: it is written again, and it
// stays off. The road comes back: the entry is written again and turned on,
// and the machine is let go. Nothing in this path needs the app to be
// restarted, and nothing needs the switch of the person.
var doorBook = DNSFallbackBook.Book()
t("the door starts open", !doorBook.holding)
t("one dark answer does not close the door", doorBook.note(darksInARow: 1, now: start) == .none)
t("two dark answers close the door",
  doorBook.note(darksInARow: 2, now: start.addingTimeInterval(30)) == .hold)
t("the door is closed now", doorBook.holding)
t("the entry that is gone while the door is closed is written again and stays off",
  DNSFallbackBook.decide(entryIsThere: false, entryIsOn: false, hold: doorBook.holding) == .writeItOff)
let backAt = start.addingTimeInterval(90)
t("the way out may be tried again", doorBook.mayTry(now: backAt))
t("the road is back and the door opens", doorBook.noteTrial(darkAnswers: 0, now: backAt) == .release)
t("the door is open now", !doorBook.holding)
t("the entry is written again and turned on after the road came back",
  DNSFallbackBook.decide(entryIsThere: false, entryIsOn: false, hold: doorBook.holding) == .writeItOn)

// One dark answer in the try does not close the door again.
//
// The door is judged by the same rule as the try: two dark answers in a row.
var doorAfterOneDark = DNSFallbackBook.Book()
_ = doorAfterOneDark.note(darksInARow: 1, now: start)
_ = doorAfterOneDark.note(darksInARow: 2, now: start)
t("the door is closed before the try", doorAfterOneDark.holding)
t("one dark answer in the try does not close it again",
  doorAfterOneDark.noteTrial(darkAnswers: 1, now: start.addingTimeInterval(90)) == .release)
t("and the door is open", !doorAfterOneDark.holding)

// The code has to do what the book says.
//
// The writer used to ask whether the entry was ours and to give up when it
// was not - and the entry is not there exactly when it has to be written.
t("the writer writes the entry again when it is gone",
  viewModelSource.contains("if enable || !ours"))
t("the writer does not give up when the entry is not there",
  !viewModelSource.contains("guard loadError == nil, ours, manager.isEnabled"))
t("the entry is looked at while the hold is on",
  !viewModelSource.contains("guard isDNSEnabled, !dnsOnHold else { return }"))
t("the decision about the entry is in the book",
  viewModelSource.contains("DNSFallbackBook.decide("))
t("the writer makes the protocol of the dns proxy in one place",
  viewModelSource.contains("func dnsProxyProtocol()"))
t("the watching of the entry does not stop while the hold is on",
  viewModelSource.contains("if isDNSEnabled {\n            startDNSCheckTimer()"))
t("the entry that is written again while the hold is on stays off",
  viewModelSource.contains("manager.isEnabled = enable"))

// The way to see what happens when the system takes the entry away.
//
// The command line takes the entry of the dns proxy out of the system and
// says so. It does not touch the tunnel, so the app may be running at the
// same time - that is what makes it a test of the fallback and not a repair
// of the machine.
//
// Without it the fault of the round 72 could not be made to happen on the
// machine: the system takes the entry away when the signature of the
// extension does not fit the configuration any more, and that cannot be
// asked for from the outside.
let cliSource = (try? String(contentsOf: appDir.appendingPathComponent("CLIRunner.swift"),
                             encoding: .utf8)) ?? ""
t("the source of the command line is there", !cliSource.isEmpty)
t("the command line takes the entry of the dns proxy away",
  cliSource.contains("removeFromPreferences"))
let takeAwayAt = cliSource.range(of: "if options.takeTheDNSEntryAway {")?.lowerBound
let guiCheckAt = cliSource.range(of: "if guiIsRunning() {")?.lowerBound
t("the entry is taken away before the app is asked to be closed",
  takeAwayAt != nil && guiCheckAt != nil && takeAwayAt! < guiCheckAt!)
t("only the entry of this app is taken away",
  cliSource.contains("providerBundleIdentifier == extensionIdentifier"))
// The system answers in its own time. The command line has to wait for the
// answer, or it leaves before it has done anything - which is what the first
// version of this option did, and the machine showed it: the option said
// nothing and the entry was still there.
//
// The wait has a limit, and the limit is a number that is written down: a
// wait that is for ever is not a wait that was thought of, and the check of
// the shape of the program says so. The first version of this option waited
// for ever, and the round 72 caught it there.
let branchStart = cliSource.range(of: "if options.takeTheDNSEntryAway {")?.lowerBound
let branchEnd = cliSource.range(of: "// the log view only reads")?.lowerBound
let branchText = (branchStart != nil && branchEnd != nil)
    ? String(cliSource[branchStart!..<branchEnd!]) : ""
t("the command line waits for the system before it leaves",
  branchText.contains("RunLoop.main.run(until:"))
t("the wait of the command line has a limit that is written down",
  branchText.contains("addingTimeInterval(10)"))
t("the command line says when the system did not answer",
  branchText.contains("did not answer about the DNS proxy entry"))

// The entry is written even when the system does not answer about it.
//
// Writing the entry does not need the answer of the system: the entry is
// written, and the system is told what it is. The read is only needed to know
// what is there, and when the system does not answer there is nothing to know
// - the entry has to be written all the same, because an entry that is not
// there is a machine without a way out to the names.
//
// That is not a theory. On the 23rd of November 2026 the entry was taken away
// and the system stopped answering about it: the entry was never written
// again, and the hold of the fallback kept the door closed from the outside.
let writeStart = viewModelSource.range(of: "private func writeTheDNSProxyEntry")?.lowerBound
let writeEnd = viewModelSource.range(of: "// The configuration that goes with the dns proxy")?.lowerBound
let writeSource = (writeStart != nil && writeEnd != nil)
    ? String(viewModelSource[writeStart!..<writeEnd!]) : ""
t("the writer does not ask the system before it writes",
  !writeSource.isEmpty && !writeSource.contains("loadFromPreferences"))
t("the writer of the entry is in one place",
  viewModelSource.contains("func writeTheDNSProxyEntry(manager:"))
t("the system is asked about the entry, and the answer is marked",
  viewModelSource.contains("answered.value = true"))
t("the entry is written when the system does not answer",
  viewModelSource.contains("guard !answered.value else { return }"))
t("the machine is told that the system did not answer",
  viewModelSource.contains("the system did not answer about the dns proxy entry"))

if fails == 0 {
    print("dns fallback tests: ALL PASS")
} else {
    print("dns fallback tests:", fails, "FAILED")
    exit(1)
}
