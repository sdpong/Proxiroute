import Foundation

// The probe of the provider, when the entry of the dns proxy is off.
//
// The provider of the dns proxy is on the road of the machine only while the
// entry of the dns proxy is on. The system calls the provider when the entry
// is on, and it does not call it when the entry is off - so the answer of
// 127.0.0.1:53 is the answer of the resolver of the network, and the refusal
// of the provider does not come.
//
// A probe that asks the provider while the entry is off is therefore asking
// a thing that cannot answer by definition. Its silence says nothing about
// the provider, and a silence that says nothing must not be counted as a
// silence: counted, it becomes the reason why the entry is turned off, and
// the machine is left asking the resolver of the network for a provider that
// was never gone.
//
// But the machine is asked all the same. The question of the machine is a
// real one whether the entry is on or off - the machine has a name, or it has
// none - and the machine without a name is what opens the hold of the book
// of the provider. The hold is what gives the provider another chance, and
// the chance is the only way out of the dark. That was measured on this
// machine on the twenty seventh of November 2026: the entry was off because
// the provider was not there, the app gave the provider another chance, the
// provider came back, and the hold was let go.
//
// So the rules that are checked here:
//   - the entry is on: the old rules are the old rules
//   - the entry is off: the provider is not asked at all
//   - the entry is off: the silence of the provider is not counted
//   - the entry is off and the machine is in the dark: the hold is opened and
//     the chance still comes on it
//   - the entry is off: the hold is not moved by the answer of the provider
//   - the way back: the hold is let go by the provider answering and the
//     machine having a name
//   - the choice of the person forgets everything
//   - the shapes of the app: the new door of the book, the new finding of the
//     probe, and the app that tells the probe the state of the entry

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("probe off tests:")

// ---------------------------------------------------------------- the entry is on

// The old rules, while the entry is on: the provider is on the road of the
// machine, and what it says about itself is information about it.
var book = DNSProviderBook.Book()

check(book.note(providerAnswers: true, machineHasAName: true, darksInARow: 0) == .none,
      "the entry is on and the provider answers and the machine has a name: nothing is to be done")
check(!book.isHolding(), "the entry is not held")
check(book.silences == 0, "no silence was counted")

check(book.note(providerAnswers: true, machineHasAName: false, darksInARow: 1) == .none,
      "the entry is on and the provider answers while the machine is in the dark: nothing is to be done")
check(!book.isHolding(), "the entry is not held")

// A provider that is busy answers late: a silence on its own is not enough.
check(book.note(providerAnswers: false, machineHasAName: true, darksInARow: 0) == .none,
      "the entry is on and the provider does not answer and the machine has a name: nothing is to be done")
check(!book.isHolding(), "the entry is not held by one silence")
// The silence of a provider that is busy is not counted in the row of the
// silences.
//
// It was counted before the round 109, and it was counted wrong: the provider
// was busy a moment before the machine went into the dark, so the row was
// already at one when the dark began, and the first silence of the dark was
// the second one - and the entry went off on it. The row of the silences is
// a row of the silences of a machine that was in the dark.
check(book.silences == 0,
      "the silence of a provider that is busy is not counted in the row of the silences")

// The provider is gone and the machine is in the dark: the entry goes off.
//
// Two silences in a row are a provider that is gone, and not one.
check(book.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .none,
      "the entry is on and the provider does not answer and the machine has no name: one silence is not enough")
check(book.silences == 1, "the silence of the machine in the dark was counted")
check(book.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .turnItOff,
      "two silences in a row turn the entry off")
check(book.isHolding(), "the entry is held")

// ---------------------------------------------------------------- the entry is off

// The entry is off: the provider was not asked, and the machine has a name.
var off = DNSProviderBook.Book()

check(off.noteTheEntryIsOff(machineHasAName: true) == .none,
      "the entry is off and the machine has a name: nothing is to be done")
check(!off.isHolding(), "the entry is off and the machine has a name: the hold is not opened")

// The entry is off and the machine is in the dark: the hold is opened.
//
// This is the leg that must not be lost: the hold is what gives the provider
// another chance, and the chance is the only way out of the dark.
check(off.noteTheEntryIsOff(machineHasAName: false) == .turnItOff,
      "the entry is off and the machine has no name: the entry is turned off")
check(off.isHolding(),
      "the entry is off and the machine has no name: the hold is opened, and the chance of the provider comes on it")

// The silence of the provider is not a silence while the entry is off: it is
// what the provider does by definition, and it is not counted.
var counted = DNSProviderBook.Book()
_ = counted.note(providerAnswers: false, machineHasAName: true, darksInARow: 0)
check(counted.silences == 0,
      "the silence of a provider that is busy is not counted in the row of the silences")
_ = counted.noteTheEntryIsOff(machineHasAName: true)
check(counted.silences == 0,
      "the entry is off: the silence of the provider is not counted, and the row of the silences is not touched")
check(!counted.isHolding(), "the entry is off and the machine has a name: the hold is not opened")

// The entry that is off stays off: a second dark answer does not turn it off
// again.
check(off.noteTheEntryIsOff(machineHasAName: false) == .none,
      "the entry that is off is not turned off again")
check(off.isHolding(), "the entry is still held")

// ---------------------------------------------------------------- the way back

// The whole way back, with the entry off on the way in: the hold is opened
// while the entry is off, and it is let go by the provider answering and the
// machine having a name.
var wayBack = DNSProviderBook.Book()
check(wayBack.noteTheEntryIsOff(machineHasAName: false) == .turnItOff,
      "the entry is off and the machine has no name: the entry is turned off")
check(wayBack.isHolding(), "the entry is off and the machine has no name: the hold is opened")
check(wayBack.note(providerAnswers: true, machineHasAName: false, darksInARow: 1) == .none,
      "the provider answers while the machine is still in the dark: the entry is not turned on")
check(wayBack.isHolding(), "the provider answers while the machine is still in the dark: the hold is still there")
check(wayBack.note(providerAnswers: true, machineHasAName: true, darksInARow: 0) == .turnItOn,
      "the provider answers and the machine has a name again: the entry is turned on")
check(!wayBack.isHolding(), "the hold is let go")

// The entry being off does not let the hold go by itself: the machine has a
// name again, but the provider is not there, and the hold is let go only by
// the provider answering.
var heldByTheDark = DNSProviderBook.Book()
_ = heldByTheDark.noteTheEntryIsOff(machineHasAName: false)
check(heldByTheDark.noteTheEntryIsOff(machineHasAName: true) == .none,
      "the entry is off and the machine has a name again: the hold is not let go by the entry being off")
check(heldByTheDark.isHolding(), "the entry is off and the machine has a name again: the hold is still there")

// ---------------------------------------------------------------- the choice of the person

// The person turns the dns off and on: everything is forgotten, and the entry
// is not held behind their back.
var chosen = DNSProviderBook.Book()
_ = chosen.noteTheEntryIsOff(machineHasAName: false)
check(chosen.isHolding(), "the entry is held")
chosen.forget()
check(!chosen.isHolding(), "the choice of the person forgets the hold")
check(chosen.silences == 0, "the choice of the person forgets the silences")
check(chosen.note(providerAnswers: false, machineHasAName: true, darksInARow: 0) == .none,
      "after the forget, one silence is not enough")

// ---------------------------------------------------------------- the probe

// The probe asks the provider only while the entry is on.
var timesItAsked = 0
check(DNSProxyProbe.findOut(entryIsOn: true, ask: { timesItAsked += 1; return true }) == .theProviderAnswers,
      "the entry is on and the provider answers: the finding is that it answers")
check(timesItAsked == 1, "the entry is on: the provider was asked once")

timesItAsked = 0
check(DNSProxyProbe.findOut(entryIsOn: true, ask: { timesItAsked += 1; return false }) == .theProviderIsSilent,
      "the entry is on and the provider does not answer: the finding is the silence")
check(timesItAsked == 1, "the entry is on: the provider was asked once")

// The entry is off: the provider is not asked at all, and what it would have
// answered is of no use.
timesItAsked = 0
check(DNSProxyProbe.findOut(entryIsOn: false, ask: { timesItAsked += 1; return true }) == .theProviderWasNotAsked,
      "the entry is off: the provider is not asked, and the finding is that it was not asked")
check(timesItAsked == 0, "the entry is off: the provider was not asked at all")

timesItAsked = 0
check(DNSProxyProbe.findOut(entryIsOn: false, ask: { timesItAsked += 1; return false }) == .theProviderWasNotAsked,
      "the entry is off and the provider would not have answered: the finding is the same one")
check(timesItAsked == 0, "the entry is off and the provider would not have answered: the provider was not asked")

// The three findings are three things, and the app has to be able to tell
// them apart.
check(DNSProxyProbe.Finding.theProviderAnswers != DNSProxyProbe.Finding.theProviderIsSilent,
      "the provider answering and the provider being silent are two things")
check(DNSProxyProbe.Finding.theProviderIsSilent != DNSProxyProbe.Finding.theProviderWasNotAsked,
      "the provider being silent and the provider not being asked are two things")

// ---------------------------------------------------------------- the shapes of the app

// The sources of the app are read: the rule has to be in the book, and the
// app has to use it.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
func source(_ name: String) -> String {
    let path = appDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
let bookSource = source("DNSProviderBook.swift")
let probeSource = source("DNSProxyProbe.swift")
let viewModel = source("ProxiRouteViewModel.swift")

check(!bookSource.isEmpty, "the source of the book is there to be looked at")
check(!probeSource.isEmpty, "the source of the probe is there to be looked at")
check(!viewModel.isEmpty, "the source of the app is there to be looked at")

if !bookSource.isEmpty && !probeSource.isEmpty && !viewModel.isEmpty {
    // The book has two doors now, and the new one is for the entry being off.
    //
    // The door of the entry being on takes one thing more than it did: the
    // number of the answers of the provider at the moment the question of the
    // machine went out. A silence that comes back after an answer is not a
    // silence in a row, and the book has to know which silence it is.
    //
    // The words of this check are the same as they were: the door is still the
    // door of the entry being on, and it still takes the same three things and
    // gives a decision.
    check(bookSource.contains("mutating func note(providerAnswers: Bool, machineHasAName: Bool, darksInARow: Int,")
          && bookSource.contains("answersBeforeTheQuestion: Int? = nil) -> Decision"),
          "the book still has the door of the entry being on")
    check(bookSource.contains("mutating func noteTheEntryIsOff(machineHasAName: Bool) -> Decision"),
          "the book has a door of its own for the entry being off")

    // The shape of the rule: the door of the entry being off does not touch
    // the row of the silences. A silence of a provider that was not asked is
    // not a silence, and it is not counted as one.
    func body(of text: String, after marker: String) -> String {
        guard let start = text.range(of: marker) else { return "" }
        let rest = text[start.lowerBound...]
        guard let end = rest.range(of: "\n        }") else { return String(rest) }
        return String(rest[..<end.lowerBound])
    }
    let theDoorOfTheEntryBeingOff = body(of: bookSource, after: "mutating func noteTheEntryIsOff")
    check(!theDoorOfTheEntryBeingOff.isEmpty, "the door of the entry being off is there to be read")
    check(!theDoorOfTheEntryBeingOff.contains("silences"),
          "the door of the entry being off does not touch the row of the silences")
    check(theDoorOfTheEntryBeingOff.contains("machineHasAName"),
          "the door of the entry being off is asked about the machine")
    check(theDoorOfTheEntryBeingOff.contains("holding = true"),
          "the door of the entry being off opens the hold when the machine has no name")

    // The probe tells the three findings apart, and it does not ask the
    // provider while the entry is off.
    check(probeSource.contains("enum Finding: Equatable"), "the probe has a finding of its own")
    check(probeSource.contains("case theProviderAnswers")
          && probeSource.contains("case theProviderIsSilent")
          && probeSource.contains("case theProviderWasNotAsked"),
          "the probe tells the three findings apart")
    check(probeSource.contains("guard entryIsOn else { return .theProviderWasNotAsked }"),
          "the probe does not ask the provider while the entry is off")
    check(probeSource.contains("static func findOut(entryIsOn: Bool, ask: () -> Bool) -> Finding"),
          "the probe asks the provider only while the entry is on")

    // The app tells the probe the state of the entry, and it tells the book
    // that the provider was not asked.
    //
    // These three are about the part of the app that this round cannot write
    // by itself: they say it out loud when the change is not there yet.
    check(viewModel.contains("DNSProxyProbe.findOut(entryIsOn: entryIsOn"),
          "the app tells the probe whether the entry is on")
    check(viewModel.contains("theProviderWasNotAsked()"),
          "the app has a way of its own for the provider that was not asked")
    check(viewModel.contains("providerBook.noteTheEntryIsOff(machineHasAName:"),
          "the app tells the book that the provider was not asked")

    // The chance of the provider still comes on the hold of the book, and the
    // question of the provider is still asked every fifteen seconds.
    check(viewModel.contains("guard providerBook.isHolding() else { return }"),
          "the chance of the provider still comes on the hold of the book")
    check(viewModel.contains("self?.checkTheDNSProxyAnswers()"),
          "the provider is still asked every fifteen seconds")
    check(viewModel.contains("withTimeInterval: 15"),
          "the question is still asked every fifteen seconds")
}

print("probe off tests: ok")
