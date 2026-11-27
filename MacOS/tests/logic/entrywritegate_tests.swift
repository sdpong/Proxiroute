import Foundation

// One write of the entry of the dns proxy at a time.
//
// The round 94 found the last of the collisions of the app with itself: the
// app writes the entry of the dns proxy from several places, and two of them
// can be on their way at the same time. The system lets the write that
// lands first win and refuses the other one with "configuration is stale" -
// the app is the one that makes its own copy stale.
//
// The gate is the rule that one write is on its way at a time. A request
// that comes while a write is on its way is not a second write: it is a note
// that somebody wants the entry written, and it is written after the one
// that is on its way.
//
// The rules that are checked here:
//   - nobody is writing: the write may go
//   - a write is on its way: the second one may not go, and the want is
//     written down
//   - a write is over: the want comes out with the attempt it was made with
//   - a write is over and nobody wanted one: there is nothing to write
//   - the attempt that is taken out is the one that has been tried the most:
//     a write that starts over every time would try for ever
//   - the timer that lets the gate go does not let go of a later write
//   - the app takes the gate before the reading of the entry, and lets it go
//     when the write is over

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("entry write gate tests:")

// ---------------------------------------------------------------- the rule

// Nobody is writing: the write may go.
var gate = EntryWriteGate()
check(gate.wants(attempt: 0), "the write may go when nobody is writing")
check(gate.aWriteIsOnItsWay, "the gate knows that a write is on its way")

// A write is on its way: the second one may not go, and the want is written
// down.
check(!gate.wants(attempt: 0), "the second write does not go while a write is on its way")
check(gate.aWriteIsWanted, "the gate knows that somebody wants the entry written")

// A write is over: the want comes out with the attempt it was made with.
let attempt = gate.theWriteIsOver()
check(attempt == 0, "the want comes out of the gate")
check(!gate.aWriteIsOnItsWay, "the gate is let go of it")
check(!gate.aWriteIsWanted, "the gate has nothing left to hand out")

// A write is over and nobody wanted one: there is nothing to write.
var quiet = EntryWriteGate()
_ = quiet.wants(attempt: 0)
check(quiet.theWriteIsOver() == nil, "there is nothing to write when nobody wanted a write")

// Two wants while a write is on its way: they are one write.
var twice = EntryWriteGate()
_ = twice.wants(attempt: 0)
_ = twice.wants(attempt: 3)
_ = twice.wants(attempt: 7)
check(twice.theWriteIsOver() == 7, "the attempt that has been tried the most is the one that goes next")
check(twice.theWriteIsOver() == nil, "the wants are one write, not three")

// A write that starts over every time would try for ever: the attempt that
// comes out is the biggest one, never a smaller one.
var again = EntryWriteGate()
_ = again.wants(attempt: 0)
_ = again.wants(attempt: 9)
_ = again.wants(attempt: 2)
check(again.theWriteIsOver() == 9, "the attempt does not go back to the beginning")

// The timer that lets the gate go: it must not let go of a write that came
// after the one it was set for.
var timed = EntryWriteGate()
_ = timed.wants(attempt: 0)
let theFirst = timed.theNumberOfTheWrite
check(timed.isStillOnItsWay(number: theFirst), "the write of that number is the one on its way")
_ = timed.theWriteIsOver()
_ = timed.wants(attempt: 0)
check(!timed.isStillOnItsWay(number: theFirst), "the timer of the earlier write does not let go of the later one")
check(timed.isStillOnItsWay(number: timed.theNumberOfTheWrite), "the timer of the later write lets go of the later one")

// The gate is let go of it when the write is over, and the want is handed
// out only once.
var handed = EntryWriteGate()
_ = handed.wants(attempt: 0)
_ = handed.wants(attempt: 4)
check(handed.theWriteIsOver() == 4, "the want is handed out once")
check(handed.theWriteIsOver() == nil, "the want is not handed out twice")
check(handed.wants(attempt: 0), "the next write may go after the gate was let go")

// ---------------------------------------------------------------- the place of the rule

// The place of the rule is in the source of the app, and not in this file:
// the app is too big to be compiled into a test.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let viewModelURL = appDir.appendingPathComponent("ProxiRouteViewModel.swift")
let source = (try? String(contentsOf: viewModelURL, encoding: .utf8)) ?? ""

check(!source.isEmpty, "the source of the app is there to be looked at")

if !source.isEmpty {
    // The app takes the gate before the reading of the entry: a request that
    // comes while a write is on its way does not even read the entry.
    let start = source.range(of: "func applyDNSProxy(")?.lowerBound
    let end = source.range(of: "private func whatTheDNSEntryHasToBe")?.lowerBound
    check(start != nil && end != nil, "the function that writes the entry is in the source")

    if let start = start, let end = end {
        let theFunction = String(source[start..<end])
        let theReading = theFunction.range(of: "manager.loadFromPreferences {")
        check(theReading != nil, "the reading of the entry is in the function")
        if let theReading = theReading {
            let beforeTheReading = String(theFunction[..<theReading.lowerBound])
            // The gate is taken before the reading: that is the whole point
            // of the rule - the read is the first half of a write, and the
            // second half of a write that is already on its way is a write
            // the system refuses.
            //
            // The gate is taken by a method of its own since the round 96,
            // so that a write that comes after the one that was made
            // without asking can take the gate again.
            check(beforeTheReading.contains("takeTheGateOfTheWrite(attempt:"),
                  "the gate is taken before the reading of the entry")
        }
    }

    // The app lets the gate go of it when the write is over.
    check(source.contains("private func theWriteOfTheEntryIsOver()"),
          "the app has a place where the write is over")
    check(source.contains("self.theGateOfTheWrite.theWriteIsOver()"),
          "the gate is let go of it when the write is over")

    // The timer that lets the gate go of it when the system does not answer:
    // it must not let go of a write that came later.
    check(source.contains("isStillOnItsWay(number:"),
          "the timer of the gate asks whether its write is still the one on its way")

    // The read says who asked for it: that is what the round 94 added to the
    // instrument.
    check(source.contains("noteTheTimeOfTheEntry(from: whereFrom"),
          "the reading of the entry says who asked for it")

    // The app writes down that a write is wanted while another one is on its
    // way, and it does not write the entry a second time.
    check(source.contains("the write that is wanted waits for it"),
          "the app writes down that the write that is wanted waits")

    // The write that was wanted goes after the one that was on its way, and
    // it goes with the decision of that moment.
    check(source.contains("from: \"the one that waited\""),
          "the write that was wanted goes after the one that was on its way")

    // The source is not the build without the gate: in that build the gate is
    // never asked for anything, and the writes of the entry can be on their
    // way at the same time.
    check(!source.contains("The gate is not asked for anything in this build"),
          "the source is not the build without the gate")

    // The chance of the provider writes the entry itself, outside of
    // applyDNSProxy, and it has to be under the same gate: the writing of the
    // entry is what the gate is about, whoever writes it.
    check(source.contains("the write of the dns proxy is on its way: the chance of the provider waits for it"),
          "the chance of the provider asks the gate before it writes the entry")
    check(source.contains("DNSProviderRevival.perform(step: step"),
          "the chance of the provider writes the entry under the gate")
}
