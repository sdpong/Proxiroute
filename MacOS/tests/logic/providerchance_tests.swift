import Foundation

// The clock of the chance that the provider of the dns proxy is given.
//
// The chance is the only way out of the hold of the book of the provider:
// while the hold is on the entry of the dns proxy is off, and the system
// does not call the provider then, so the provider cannot be found unless
// the entry is written on again. That write is the chance.
//
// The chance comes at the end of an interval, and the interval grows with
// the number of chances that did not bring the provider back: a machine
// whose provider is not coming back does not pay the price every five
// minutes for ever.
//
// The clock starts over when a new hold opens.
//
// It was measured on this machine on the twenty eighth of November 2026.
// The provider was taken away at 00:44:59 and the hold opened at 00:45:12.
// The chance came at 00:45:39, the provider was back at 00:45:52, and the
// hold was let go at 00:45:53. The provider was taken away again at
// 00:45:59 and the hold opened again - and the next chance came at
// 00:50:39, three hundred and two seconds after the chance of the first
// hold, because the clock of the first hold was the one that was still
// running. The names of the machine went out in plain text for all of
// that time, and the machine had a way out of the dark at 00:45:52 already.
//
// The rules that are checked here:
//   - a chance that was never given is due at once
//   - a chance that was given is due at the end of the interval
//   - the wait grows with the chances that did not bring the provider back
//   - the wait does not grow for ever
//   - the provider coming back puts the wait back to the first one
//   - a chance the system would not let be tried comes again at once
//   - a new hold starts the clock over, and the wait of the hold before it
//     is forgotten

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

let start = Date(timeIntervalSince1970: 1_700_000_000)

// ---------------------------------------------------------------- the clock of a chance

var clock = DNSProviderChance()
check(clock.isDue(now: start), "a chance that was never given is due at once")

clock.aChanceWasGiven(at: start)
check(!clock.isDue(now: start.addingTimeInterval(10)), "a chance that was just given is not due at once")
check(!clock.isDue(now: start.addingTimeInterval(299)), "the chance is not due before the wait is over")
check(clock.isDue(now: start.addingTimeInterval(300)), "the chance is due when the wait is over")
check(clock.isDue(now: start.addingTimeInterval(3600)), "the chance is still due later on")

// The wait grows with the chances that did not bring the provider back.
clock.theChanceFailed()
clock.aChanceWasGiven(at: start.addingTimeInterval(400))
check(!clock.isDue(now: start.addingTimeInterval(400 + 299)), "one failure in a row: the wait is the first one")
check(clock.isDue(now: start.addingTimeInterval(400 + 300)), "one failure in a row: the chance is due after the first wait")

clock.theChanceFailed()
clock.aChanceWasGiven(at: start.addingTimeInterval(800))
check(!clock.isDue(now: start.addingTimeInterval(800 + 599)), "two failures in a row: the wait has grown")
check(clock.isDue(now: start.addingTimeInterval(800 + 600)), "two failures in a row: the chance is due after the grown wait")

for _ in 0..<8 { clock.theChanceFailed() }
clock.aChanceWasGiven(at: start.addingTimeInterval(1200))
check(!clock.isDue(now: start.addingTimeInterval(1200 + 599)), "the wait does not grow for ever")
check(clock.isDue(now: start.addingTimeInterval(1200 + 600)), "the wait is at its maximum")

// The provider came back.
clock.theProviderCameBack()
clock.aChanceWasGiven(at: start.addingTimeInterval(1800))
check(clock.isDue(now: start.addingTimeInterval(1800 + 300)), "the provider came back: the wait is the first one again")
check(clock.isDue(now: start.addingTimeInterval(1800 + 299)) == false, "the provider came back: the chance is not due before the wait is over")

// The system would not let the chance be tried at all.
var refused = DNSProviderChance()
refused.aChanceWasGiven(at: start)
check(!refused.isDue(now: start.addingTimeInterval(299)), "a chance that was given is not due at once")
refused.theChanceCouldNotBeTried()
check(refused.isDue(now: start.addingTimeInterval(300)), "a chance that could not be tried comes again at once")

// ---------------------------------------------------------------- the new hold

var incident = DNSProviderChance()
incident.aChanceWasGiven(at: start)
check(!incident.isDue(now: start.addingTimeInterval(299)), "the first hold: the second try waits for the wait")
incident.theChanceFailed()
incident.aChanceWasGiven(at: start.addingTimeInterval(400))
check(!incident.isDue(now: start.addingTimeInterval(400 + 299)), "the first hold: one failure in a row keeps the first wait")
check(incident.isDue(now: start.addingTimeInterval(400 + 300)), "the first hold: one failure in a row, the chance is due after the first wait")
incident.theChanceFailed()
incident.aChanceWasGiven(at: start.addingTimeInterval(800))
check(!incident.isDue(now: start.addingTimeInterval(800 + 599)), "the first hold: two failures in a row, the wait has grown")

// And now the hold opens again: a new thing, and the chance of it has not
// been given yet.
incident.aNewHoldOpened()
check(incident.isDue(now: start.addingTimeInterval(400 + 1)), "a new hold: the chance is due at once")
check(incident.isDue(now: start.addingTimeInterval(400 + 2)), "a new hold: the chance is due at once and stays due")
check(incident.failures == 0, "a new hold: the failures of the hold before it are forgotten")
check(incident.lastChanceAt == nil, "a new hold: the time of the last chance is forgotten")

// The clock of the new hold runs on its own from there.
incident.aChanceWasGiven(at: start.addingTimeInterval(500))
check(!incident.isDue(now: start.addingTimeInterval(500 + 299)), "the new hold: its own wait is the first one")
check(incident.isDue(now: start.addingTimeInterval(500 + 300)), "the new hold: its own wait is over")

// A new hold that opens before the chance of the last one was given: the
// clock is the new one, and the wait of the old one is not running.
var quick = DNSProviderChance()
quick.aChanceWasGiven(at: start)
quick.aNewHoldOpened()
quick.aChanceWasGiven(at: start.addingTimeInterval(10))
quick.aNewHoldOpened()
check(quick.isDue(now: start.addingTimeInterval(11)), "a new hold: the chance of the new one is due at once")

// ---------------------------------------------------------------- the shapes of the app

// The sources of the app are read: the rule has to be in the file of the
// clock, and the app has to use it.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
func source(_ name: String) -> String {
    let path = appDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
let chanceSource = source("DNSProviderChance.swift")
let viewModel = source("ProxiRouteViewModel.swift")

check(!chanceSource.isEmpty, "the source of the clock of the chance is there to be looked at")
check(chanceSource.contains("mutating func aNewHoldOpened()"), "the clock has a door for a new hold")
check(chanceSource.contains("lastChanceAt = nil"), "a new hold takes the time of the last chance away")
check(chanceSource.contains("failures = 0"), "a new hold forgets the failures of the hold before it")
check(viewModel.contains("providerChance.aNewHoldOpened()"), "the app starts the clock of the chance over when a new hold opens")
check(viewModel.contains("guard providerChance.isDue(now: Date()) else { return }"), "the app asks the clock whether the chance is due")
check(viewModel.contains("providerChance.aChanceWasGiven(at: Date())"), "the app tells the clock that a chance was given")
check(viewModel.contains("providerChance.theChanceFailed()"), "the app tells the clock that the chance did not bring the provider back")
check(viewModel.contains("providerChance.theProviderCameBack()"), "the app tells the clock that the provider came back")
check(viewModel.contains("providerChance.theChanceCouldNotBeTried()"), "the app tells the clock that the chance could not be tried")
check(!viewModel.contains("lastProviderChanceAt"), "the app does not keep the clock of the chance in two places")
check(!viewModel.contains("providerChancesThatFailed"), "the app does not keep the failures of the chance in two places")

print("provider chance tests: ok")
