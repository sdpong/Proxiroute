import Foundation

// The book of the provider that is not there.
//
// The round 87 found the state that the round 86 did not cover: the app was
// there, the entry said "on", and the provider was gone. The machine asked
// for a name and nobody answered it - the question did not come back in
// eight seconds and not one packet left the machine.
//
// This book is the answer of the app to that state: the entry goes off, so
// that the machine asks the resolver of the network again.
//
// The rules that are checked here:
//   - a provider that answers and a machine that has a name: nothing to do
//   - a provider that does not answer and a machine that has a name: nothing
//     to do either - the machine is not in the dark, and the silence of the
//     provider is a provider that is busy
//   - a provider that does not answer and a machine without a name: the entry
//     goes off
//   - the way back: the provider answers and the machine has a name again -
//     the entry goes on
//   - the way back is not taken on the provider alone: a provider that
//     answers while the machine is still in the dark does not open the entry
//   - the entry that is off stays off: a second silence does not turn it off
//     again, and the silence is counted
//   - the choice of the person forgets everything

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("dns provider book tests:")

// ---------------------------------------------------------------- the silence of a healthy provider

var book = DNSProviderBook.Book()

check(book.note(providerAnswers: true, machineHasAName: true, darksInARow: 0) == .none,
      "a provider that answers and a machine with a name: nothing is to be done")
check(book.note(providerAnswers: true, machineHasAName: false, darksInARow: 1) == .none,
      "a provider that answers and a machine without a name: nothing is to be done")
check(!book.isHolding(), "the entry is not held")
check(book.silences == 0, "no silence was counted")

// ---------------------------------------------------------------- the silence of a busy provider

// The queue of the provider was measured to stand for ninety two seconds: a
// provider that is busy answers late, and a silence on its own is not enough.
check(book.note(providerAnswers: false, machineHasAName: true, darksInARow: 0) == .none,
      "a provider that does not answer and a machine with a name: nothing is to be done")
check(!book.isHolding(), "the entry is not held by one silence")
// The silence of a provider that is busy is not counted in the row of the
// silences: the row is a row of the silences of a machine that was in the
// dark. It was counted before the round 109, and it was counted wrong - the
// provider was busy a moment before the machine went into the dark, so the
// first silence of the dark was the second one and the entry went off on it.
check(book.silences == 0,
      "the silence of a provider that is busy is not counted in the row of the silences")

// ---------------------------------------------------------------- the provider that is gone

// Two silences in a row turn the entry off, and not one.
//
// It was one before the round 109: the branch of the provider that does not
// answer turned the entry off on the first silence, while the branch of the
// provider that answers needed two dark answers in a row. The head of the
// book of the provider said two silences and that branch did one. The rule
// is one rule now, and the two branches ask for the same number.
//
// A book of its own: the one above has a silence in it already, and the
// silences are counted in a row.
var gone = DNSProviderBook.Book()
check(gone.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .none,
      "one silence does not turn the entry off")
check(!gone.isHolding(), "the entry is not held by one silence")
check(gone.silences == 1, "the silence was counted")
check(gone.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .turnItOff,
      "two silences in a row turn the entry off")
check(gone.isHolding(), "the entry is held")
check(gone.silences == 0, "the silences are counted again after the entry went off")

// the entry that is off stays off: a third silence does not turn it off again
check(gone.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .none,
      "the entry that is off is not turned off again")
check(gone.isHolding(), "the entry is still held")

// ---------------------------------------------------------------- the way back

// the provider is there but cannot answer a real name yet: the entry stays
// off, because a machine that is in the dark is what is being prevented
//
// The book that is held is the one of the provider that is gone: the entry
// went off because of two silences in a row, and it is that entry that has
// to stay off while the machine is still in the dark.
check(gone.note(providerAnswers: true, machineHasAName: false, darksInARow: 1) == .none,
      "a provider that answers while the machine is in the dark does not open the entry")
check(gone.isHolding(), "the entry is still held")

// the provider is there and the machine has a name: the entry goes on
check(gone.note(providerAnswers: true, machineHasAName: true, darksInARow: 0) == .turnItOn,
      "a provider that answers and a machine with a name again: the entry goes on")
check(!gone.isHolding(), "the entry is not held any more")
check(gone.silences == 0, "the silences are forgotten")

// the entry is on and everything is well: nothing is to be done
check(gone.note(providerAnswers: true, machineHasAName: true, darksInARow: 0) == .none,
      "everything is well: nothing is to be done")

// ---------------------------------------------------------------- the provider that answers and the machine is in the dark

// The provider is there and it answers, and what it answers is a failure: the
// machine has no name for anything. The entry is on, and every client behind
// the gateway gets an empty answer.
//
// One dark answer is not enough: the entry is not turned off on one of them.
//
// It was measured on this machine on the thirtieth of November 2026: the
// entry was on from 21:34:25 to 21:36:39 while the provider was answering and
// the machine had no name, and the extension counted 2524 questions and 8
// answers in that time.
var third = DNSProviderBook.Book()
check(third.note(providerAnswers: true, machineHasAName: false, darksInARow: 1) == .none,
      "a provider that answers and a machine without a name: nothing is to be done on the first dark answer")
check(!third.isHolding(),
      "one dark answer does not hold the entry off")
check(third.note(providerAnswers: true, machineHasAName: false, darksInARow: 1) == .none,
      "one dark answer is one dark answer, whichever road saw it")
check(third.note(providerAnswers: true, machineHasAName: false, darksInARow: 2) == .turnItOffWhileTheProviderAnswers,
      "two dark answers in a row while the provider answers: the entry goes off")
check(third.isHolding(),
      "the entry is held off")

// the way back: the provider answers and the machine has a name
check(third.note(providerAnswers: true, machineHasAName: true, darksInARow: 0) == .turnItOn,
      "a provider that answers and a machine with a name: the entry goes on")
check(!third.isHolding(),
      "the entry is not held off any more")

// a dark answer and then a machine with a name: the row of the darks ends
var fourth = DNSProviderBook.Book()
_ = fourth.note(providerAnswers: true, machineHasAName: false, darksInARow: 1)
check(fourth.note(providerAnswers: true, machineHasAName: true, darksInARow: 0) == .none,
      "the machine has a name: nothing is to be done")
check(fourth.note(providerAnswers: true, machineHasAName: false, darksInARow: 1) == .none,
      "the darks start over: one dark answer is not enough")
check(fourth.note(providerAnswers: true, machineHasAName: false, darksInARow: 2) == .turnItOffWhileTheProviderAnswers,
      "two dark answers in a row while the provider answers: the entry goes off again")

// ---------------------------------------------------------------- the row of the machine

// The row of the darks comes from the machine now, and not from this book.
// Two branches came with it, and they could not be reached before.
//
// The row can say two while the machine has a name. The row is one row for
// every road, and a road that saw the light did not reset the row of a road
// that did not. A full row must not turn the entry off when the machine has
// a name: the name is what the machine says about itself, and it is the last
// word.
var sixth = DNSProviderBook.Book()
check(sixth.note(providerAnswers: true, machineHasAName: true, darksInARow: 2) == .none,
      "a full row of darks does not turn the entry off when the machine has a name")
check(!sixth.isHolding(),
      "the entry is not held off by a full row of darks")

// The provider that does not answer and a machine without a name: the way out
// is the way out of the provider being gone, and not the way out of the
// provider that answers. The row of the darks does not change this one: the
// provider is not there, and the chance of the provider comes at once.
//
// The row of the silences is read the same way the row of the darks is read:
// two in a row, and not one. A full row of darks does not make the silence
// count by itself, and one silence does not turn the entry off even when the
// darks are many.
var seventh = DNSProviderBook.Book()
check(seventh.note(providerAnswers: false, machineHasAName: false, darksInARow: 2) == .none,
      "a full row of darks does not turn the entry off by itself")
check(seventh.note(providerAnswers: false, machineHasAName: false, darksInARow: 2) == .turnItOff,
      "two silences in a row turn the entry off by the silence")
check(seventh.isHolding(),
      "the entry is held off by the silence of the provider")

// the choice of the person forgets the darks as well
var fifth = DNSProviderBook.Book()
_ = fifth.note(providerAnswers: true, machineHasAName: false, darksInARow: 1)
fifth.forget()
check(!fifth.isHolding(),
      "the choice of the person forgets the hold")

// ---------------------------------------------------------------- the choice of the person

// the person turns the dns off and on: everything is forgotten, and the entry
// is not held behind their back
var second = DNSProviderBook.Book()
// Two silences in a row, and not one: the rule of the two branches is one
// rule now.
_ = second.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
_ = second.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
check(second.isHolding(), "the entry is held")
second.forget()
check(!second.isHolding(), "the choice of the person forgets the hold")
check(second.silences == 0, "the choice of the person forgets the silences")
check(second.note(providerAnswers: false, machineHasAName: true, darksInARow: 0) == .none,
      "after the forget, one silence is not enough")

// ---------------------------------------------------------------- the decision is a value

// the decisions have to be told apart by the program that acts on them
check(DNSProviderBook.Decision.none != DNSProviderBook.Decision.turnItOff,
      "nothing and turning it off are two things")
check(DNSProviderBook.Decision.turnItOff != DNSProviderBook.Decision.turnItOn,
      "turning it off and turning it on are two things")

// ---------------------------------------------------------------- the book is in the app

// A book that nobody asks is a book that does nothing.
//
// The shapes of the app are read from the sources: the book has to be asked
// in the two places it has to be asked, the entry has to be held when the
// book says so, the window has to tell the four states apart, and the app
// has to say that macOS must not take it away.
//
// The sources are found through the place the test was run from.
print("the book is in the app:")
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
let viewModel = source("ProxiRouteViewModel.swift")
let gui = source("ProxiRouteGUI.swift")
let settings = source("DNSSettingsView.swift")
let owner = source("NetworkConfigOwner.swift")
// The rule that says what the entry of the dns proxy has to be is a type of
// its own since the round 93, and the check of it looks there.
let decision = source("DNSEntryDecision.swift")

check(viewModel.contains("providerBook.note(providerAnswers: false"),
      "the app asks the book when the provider does not answer")
check(viewModel.contains("providerBook.note(providerAnswers: true"),
      "the app asks the book when the provider answers")
// The book of the provider holds the entry off while the provider is not
// there.
//
// The rule moved into a type of its own in the round 93: the app gives the
// book of the provider to the type, and the type turns the hold into an
// entry that goes off. Either shape is accepted - the rule has to be there.
check((viewModel.contains("!providerBook.isHolding()")
       || (viewModel.contains("providerIsHolding: self.providerBook.isHolding()")
           && decision.contains("!providerIsHolding"))),
      "the entry is not written while the book holds it off")
check(viewModel.contains("self?.checkTheDNSProxyAnswers()"),
      "the provider is asked even when the entry is off")
check(viewModel.contains("case .turnItOffWhileTheProviderAnswers"),
      "the app knows what to do when the provider answers and the machine has no name")
check(gui.contains("processInfo.disableAutomaticTermination("),
      "the app says that macOS must not take it away on its own")
check(settings.contains("case .absent") && settings.contains("case .silent")
      && settings.contains("case .on") && settings.contains("case .off"),
      "the window tells the four states of the entry apart")
check(owner.contains("enum DNSProxyEntryState"),
      "the four states of the entry are a thing of their own")

print("dns provider book tests: ok")
