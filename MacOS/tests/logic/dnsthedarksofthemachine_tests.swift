// The book of the darks of the machine.
//
// One row of darks, and every road that asks the machine writes in it.
//
// It was not so before. Each road had a row of its own - the book of the
// fallback had one and the book of the provider had another - and a dark that
// one road saw the other road did not. It was measured on this machine on the
// thirtieth of November 2026: the provider was answering and the machine had
// no name from 21:34:25 to 21:35:05, and the two darks of that time were seen
// by two different roads, so that no book reached its two and the entry stayed
// on. The clients behind the gateway got an empty answer for the whole of that
// time: the extension counted 2524 questions and 8 answers between 21:34:25
// and 21:36:39.
//
// And there was a second hole in the same place: the question of the provider
// was asked with the state that the app wanted, and not with the state of the
// system. The chance of the provider writes the entry on again, and the app
// still believes that the entry is off - the hold of the provider is open -
// so it never asks the provider whether it answers, and it never learns that
// the provider is answering while the machine has no name.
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
let bookSource = source("DNSTheDarksOfTheMachine.swift")
let entrySource = source("DNSEntryState.swift")
let providerBookSource = source("DNSProviderBook.swift")
let fallbackBookSource = source("DNSFallbackBook.swift")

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

let start = Date(timeIntervalSince1970: 1_700_000_000)

// MARK: - the row of the darks

var row = DNSTheDarksOfTheMachine.Book()
t("the row is empty at first", row.darks == 0)
t("one dark answer is one dark answer", row.note(dark: true, now: start) == 1)
t("the row holds it", row.darks == 1)
t("a light answer ends the row", row.note(dark: false, now: start.addingTimeInterval(10)) == 0)
t("the row is empty again", row.darks == 0)
t("so the next dark answer is the first one again", row.note(dark: true, now: start) == 1)
t("and the one after that is two", row.note(dark: true, now: start.addingTimeInterval(30)) == 2)
t("the row starts over after two", row.darks == 0)

// The moment of the last dark is kept, and a light answer forgets it.
var when = DNSTheDarksOfTheMachine.Book()
_ = when.note(dark: true, now: start)
t("the moment of the dark is kept", when.lastDarkAt == start)
_ = when.note(dark: false, now: start.addingTimeInterval(5))
t("a light answer forgets the moment", when.lastDarkAt == nil)

// Everything is forgotten: the choice of the person is the choice of the
// person, and the row of the darks is not held behind their back.
var forgotten = DNSTheDarksOfTheMachine.Book()
_ = forgotten.note(dark: true, now: start)
forgotten.forget()
t("the row is forgotten", forgotten.darks == 0)

// The rule of the two darks is the rule that was there before.
t("two dark answers are needed",
  DNSTheDarksOfTheMachine.Book.darksToCallItDark == 2)

// MARK: - the shape of the program

// There is one place where the dark of the machine is written down, and every
// road that asks the machine comes to it.
t("there is one place where the dark is written down",
  said("private func noteWhatTheMachineSaid", in: viewModelSource) == 1)
t("the five roads come to it",
  said("self.noteWhatTheMachineSaid(", in: viewModelSource) == 5)

// The machine that is in the dark is asked more often, and that is written
// down in the same place and nowhere else.
t("the alarm of the machine is written down in that one place",
  said("self.lastTheMachineWasDark = dark", in: viewModelSource) == 1)

// The books are given the row of the machine, and not a row of their own.
//
// These checks read the two books themselves. The check before this one read
// the file of the row of the darks - the row of the machine - and it said
// something about the books that look at it: it could not fail whatever the
// books did, because the books are not in that file. It was read off the
// wrong file, and a check that cannot fail is not a check.
t("the row of the darks is in one file of its own",
  said("enum DNSTheDarksOfTheMachine", in: bookSource) == 1)
t("the book of the fallback is given the row",
  viewModelSource.contains("dnsFallback.note(darksInARow: darks"))
t("the book of the provider is given the row",
  viewModelSource.contains("darksInARow: darks"))
t("the book of the provider keeps no row of its own",
  !providerBookSource.contains("darksWhileTheProviderAnswers")
    && !providerBookSource.contains("var darks"))
t("the book of the fallback keeps no row of its own",
  !fallbackBookSource.contains("var darks"))

// The question of the provider is asked with the state of the system, and not
// with the state that the app wants.
t("the question of the provider is asked with the state of the system",
  viewModelSource.contains("checkTheDNSProxyAnswers(entryIsOnInTheSystem: manager.isEnabled)"))
t("the state of the question is the state of the system",
  viewModelSource.contains("let entryIsOn = entryIsOnInTheSystem"))
t("the app does not ask the provider with the state that it wants",
  !viewModelSource.contains("let entryIsOn = self.whatTheDNSEntryHasToBe()"))
t("the book of the entry knows the state of the system",
  entrySource.contains("var theEntryIsOnInTheSystem: Bool"))

// The try is not made while the hold of the provider is open: the write of
// the try cannot turn the entry on, and the questions of the try would go to
// a road that is not there.
t("the try is not made while the provider holds the entry off",
  viewModelSource.contains("guard !providerBook.isHolding() else { return }"))

// A question that is not asked does not move the clock of the questions: it
// would hold the next one back for a whole interval.
t("the clock of the questions moves only when the question is asked",
  viewModelSource.contains("guard !self.theMachineIsBeingAsked else { return }\n            self.lastTheMachineWasAskedAt = Date()"))

// The road that asked the machine is said out loud, so that a dark that one
// road saw and another road did not can be told apart in the log.
t("the road that asked is written down",
  viewModelSource.contains("(the road: \\(road.rawValue))"))

print("the darks of the machine tests: ok")
if fails > 0 {
    print("the darks of the machine tests: \(fails) FAILED")
    exit(1)
}
