// The verdict of the book of the provider has to be one rule.
//
// The round 106 changed the way the provider is asked: the app asks the
// provider whether it is answering, and it asks the machine whether it has a
// name, and it asks both together. That was the half of the verdict that was
// about the way the question goes out.
//
// The other half is the verdict itself, and the round 109 found that the two
// branches of it did not say the same thing:
//
//   - the branch where the provider answers needed two dark answers in a row
//     before it turned the entry of the dns proxy off;
//   - the branch where the provider does not answer turned it off on the first
//     silence.
//
// The head of the book of the provider said what the first branch did: "one
// silence is not enough, the queue of the provider was measured to stand for
// ninety two seconds on this machine, and a provider that is busy answers
// late: one silence is a provider that is slow, two silences in a row are a
// provider that is gone".
//
// The rules that are checked here:
//   - one silence does not turn the entry off any more
//   - two silences in a row turn it off
//   - a machine that has a name does not turn it off, however many silences
//   - the entry that is off stays off
//   - the way back is the same for both branches
//   - the two branches ask for the same number, and the head of the book says
//     so in the code and not only in a comment

import Foundation

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("the verdict of the book of the provider:")

// ---------------------------------------------------------------- one silence is not enough

// The provider does not answer and the machine has no name: the first silence
// is not enough, because the provider was measured to be busy for ninety two
// seconds on this machine.
var book = DNSProviderBook.Book()
check(book.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .none,
      "one silence does not turn the entry off")
check(!book.isHolding(), "the entry is not held by one silence")
check(book.silences == 1, "the silence was counted")

// the second silence in a row: the provider is gone, and the entry goes off
check(book.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .turnItOff,
      "two silences in a row turn the entry off")
check(book.isHolding(), "the entry is held")
check(book.silences == 0, "the silences are counted again after the entry went off")

// ---------------------------------------------------------------- a machine that has a name

// The provider does not answer, but the machine has a name: the machine is
// not in the dark, and the silence of the provider is a provider that is busy.
// The entry stays on however many silences there are.
var named = DNSProviderBook.Book()
for _ in 0..<5 {
    check(named.note(providerAnswers: false, machineHasAName: true, darksInARow: 0) == .none,
          "a machine that has a name does not turn the entry off")
}
check(!named.isHolding(), "the entry is not held while the machine has a name")
// The silence of a provider that is busy is not counted in the row of the
// silences: the row is a row of the silences of a machine that was in the
// dark, and a busy provider is not that.
check(named.silences == 0,
      "the silence of a provider that is busy is not counted in the row of the silences")

// ---------------------------------------------------------------- the entry that is off stays off

var held = DNSProviderBook.Book()
_ = held.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
_ = held.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
check(held.isHolding(), "the entry is held")
check(held.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .none,
      "the entry that is off is not turned off again")
check(held.isHolding(), "the entry is still held")

// ---------------------------------------------------------------- the way back

// The provider answers and the machine has a name: the entry goes on.
var back = DNSProviderBook.Book()
_ = back.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
_ = back.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
check(back.isHolding(), "the entry is held")
check(back.note(providerAnswers: true, machineHasAName: true, darksInARow: 0) == .turnItOn,
      "the provider answers and the machine has a name again: the entry goes on")
check(!back.isHolding(), "the entry is not held any more")
check(back.silences == 0, "the silences are forgotten")

// The provider answers but the machine is still in the dark: the entry stays
// off. The way back is not taken on the provider alone.
var still = DNSProviderBook.Book()
_ = still.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
_ = still.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
check(still.note(providerAnswers: true, machineHasAName: false, darksInARow: 1) == .none,
      "the provider answers while the machine is in the dark does not open the entry")
check(still.isHolding(), "the entry is still held")

// ---------------------------------------------------------------- a healthy silence and then the dark

// The provider does not answer but the machine has a name: the provider is
// busy, the machine is not in the dark, and the entry stays on.
//
// The silence is counted even here - the provider did not answer, and that is
// a silence of the provider whether the machine has a name or not. What the
// name decides is what is done about it, not whether it happened.
//
// This is the edge that the round 109 had to be careful about: a silence that
// is counted while the machine is healthy must not turn the entry off later,
// because the machine was not in the dark at that moment.
var healthySilence = DNSProviderBook.Book()
check(healthySilence.note(providerAnswers: false, machineHasAName: true, darksInARow: 0) == .none,
      "a provider that does not answer and a machine that has a name: nothing is to be done")
check(healthySilence.silences == 0,
      "the silence of a provider that is busy is not counted in the row of the silences")
check(!healthySilence.isHolding(), "the entry is not held by the silence of a busy provider")

// the machine goes into the dark: the silence of the busy provider is still
// the first silence of the dark, and one is not enough
check(healthySilence.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .none,
      "the first silence in the dark does not turn the entry off")
check(!healthySilence.isHolding(), "the entry is not held by the first silence in the dark")
check(healthySilence.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .turnItOff,
      "the second silence in the dark turns the entry off")

// The provider answers and the machine has a name: the entry goes on.
var mixed = DNSProviderBook.Book()
check(mixed.note(providerAnswers: true, machineHasAName: true, darksInARow: 0) == .none,
      "everything is well: nothing is to be done")
check(mixed.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .none,
      "the first silence after a healthy provider does not turn the entry off")
check(!mixed.isHolding(), "the entry is not held by the first silence")
check(mixed.note(providerAnswers: false, machineHasAName: false, darksInARow: 0) == .turnItOff,
      "the second silence turns the entry off")

// ---------------------------------------------------------------- the way back while the entry is held

// The provider comes back but the machine is still in the dark: the entry
// stays off. The way back is not taken on the provider alone.
var backWhileHeld = DNSProviderBook.Book()
_ = backWhileHeld.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
_ = backWhileHeld.note(providerAnswers: false, machineHasAName: false, darksInARow: 0)
check(backWhileHeld.isHolding(), "the entry is held")
check(backWhileHeld.note(providerAnswers: true, machineHasAName: false, darksInARow: 1) == .none,
      "the provider that comes back does not open the entry while the machine is in the dark")
check(backWhileHeld.isHolding(), "the entry is still held")
check(backWhileHeld.note(providerAnswers: true, machineHasAName: true, darksInARow: 0) == .turnItOn,
      "the provider that comes back with a name opens the entry")
check(!backWhileHeld.isHolding(), "the entry is not held any more")

// ---------------------------------------------------------------- the two branches ask for the same number

// This is the thing the round 109 changed: the two branches of the same rule
// asked for two and for one.
check(DNSProviderBook.Book.darksToTurnTheEntryOff == 2,
      "the branch of the darks asks for two")
check(DNSProviderBook.Book.silencesToTurnTheEntryOff == 2,
      "the branch of the silences asks for two as well")
check(DNSProviderBook.Book.darksToTurnTheEntryOff == DNSProviderBook.Book.silencesToTurnTheEntryOff,
      "the two branches of the verdict ask for the same number")

// ---------------------------------------------------------------- the rule is in the code

// The head of the book says what the rule is, and the code has to be the
// rule: a rule that is written down and not in the code is a wish.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
func source(_ name: String) -> String {
    let path = appDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
let providerBook = source("DNSProviderBook.swift")

check(providerBook.contains("static let silencesToTurnTheEntryOff = 2"),
      "the number of the silences is a thing of its own")
check(providerBook.contains("guard silences >= Book.silencesToTurnTheEntryOff"),
      "the code asks for the number of the silences")
// The guard has to come before the hold is taken, and not after it: a verdict
// that takes the hold and then asks is a verdict that always says yes.
//
// The file has two branches and each of them takes the hold, so the place
// that is looked at is the one of the branch of the silences: the first
// `holding = true` of the file belongs to the other branch.
let guardAt = providerBook.range(of: "guard silences >= Book.silencesToTurnTheEntryOff")
// the hold that belongs to the branch of the silences is the one that comes
// after the guard of that branch
let holdAt = guardAt.flatMap { guardRange in
    providerBook.range(of: "holding = true",
                        range: guardRange.upperBound..<providerBook.endIndex)
}
if let guardAt = guardAt, let holdAt = holdAt {
    check(guardAt.lowerBound < holdAt.lowerBound,
          "the number of the silences is asked before the hold is taken")
} else {
    check(false, "the number of the silences is asked before the hold is taken")
}
// The silence is counted before it is asked about, or the count would always
// be one less than the number of the silences that happened.
let countedAt = providerBook.range(of: "silences += 1")
if let guardAt = guardAt, let countedAt = countedAt {
    check(countedAt.lowerBound < guardAt.lowerBound,
          "the silence is counted before it is asked about")
} else {
    check(false, "the silence is counted before it is asked about")
}

print("the verdict of the book of the provider: ok")
