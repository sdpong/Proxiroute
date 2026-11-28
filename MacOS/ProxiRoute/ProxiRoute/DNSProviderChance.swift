import Foundation

// The clock of the chance that the provider of the dns proxy is given.
//
// The chance is the only way out of the hold of the book of the provider.
//
// While the hold is on the entry of the dns proxy is off, and the system
// does not call the provider then: the questions of the machine go to the
// resolver of the network. So the provider cannot be found while the hold
// is on, and the only way to find it is to write the entry on again and let
// the system call it. That write is the chance.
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
// running.
//
// A new hold is a new thing: the provider was asked, it did not answer, and
// the chance of that moment has not been given yet. The names of the machine
// went out in plain text for all of those three hundred and two seconds,
// and the machine had a way out of the dark at 00:45:52 already.
//
// The interval governs the tries inside one hold. Every hold gets its first
// try at once.
struct DNSProviderChance {

    // When the last chance was given.
    private(set) var lastChanceAt: Date?

    // How many chances in a row did not bring the provider back.
    //
    // The wait between two chances grows with it, so that a machine whose
    // provider is not coming back does not pay the price every five minutes
    // for ever.
    private(set) var failures: Int

    init(lastChanceAt: Date? = nil, failures: Int = 0) {
        self.lastChanceAt = lastChanceAt
        self.failures = failures
    }

    // A chance was given.
    mutating func aChanceWasGiven(at now: Date) {
        lastChanceAt = now
    }

    // The chance did not bring the provider back.
    mutating func theChanceFailed() {
        failures += 1
    }

    // The provider came back: the wait between two chances goes back to the
    // first one.
    mutating func theProviderCameBack() {
        failures = 0
    }

    // The system would not let the chance be tried at all.
    //
    // The chance comes again at the next look, and nothing was waited for,
    // so nothing is owed: the clock starts over.
    mutating func theChanceCouldNotBeTried() {
        lastChanceAt = nil
    }

    // The tunnel came back.
    //
    // The chance is the writing of the entry on again, and the provider
    // could not answer while the tunnel was down: its way out is the
    // tunnel. So the clock of the chance starts over here.
    //
    // The tunnel coming back is a new thing, and the chance of it has not
    // been given yet: the first chance after the tunnel comes back is due at
    // once, and not in the time that was left of the interval of the last
    // chance. It is the same rule as the one of a new hold.
    //
    // The failures are not forgotten. They were real failures, and the wait
    // between two chances still grows with them.
    mutating func theTunnelCameBack() {
        lastChanceAt = nil
    }

    // A new hold opened: the clock starts over.
    //
    // The hold is a new thing, and the chance of the new hold has not been
    // given yet. The clock of the chance of the old hold must not be the one
    // that is running: the provider was asked and it did not answer, and the
    // app has to give it another chance now - not in the time that was left
    // of the interval of the last chance.
    mutating func aNewHoldOpened() {
        lastChanceAt = nil
        failures = 0
    }

    // Is the chance due?
    //
    // The interval is the one of the number of chances that did not bring
    // the provider back, and a chance that was never given is due at once.
    func isDue(now: Date) -> Bool {
        let interval = DNSProviderRevival.interval(afterFailures: failures)
        return DNSProviderRevival.isDue(lastAttempt: lastChanceAt, now: now, interval: interval)
    }
}
