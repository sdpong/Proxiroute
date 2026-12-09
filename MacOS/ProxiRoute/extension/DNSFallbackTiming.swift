import Foundation

// When the machine may be answered with the answer of the machine itself.
//
// The fallback answers the machine with the answer of its own resolver, and
// that answer leaves the machine in plain text. So the moment the fallback
// starts is the moment the names of the machine start leaving.
//
// The two roads are remembered apart:
//
//   - the road of the resolvers that speak tls is believed to be closed for
//     ten seconds after one failure (the window of the book of the road)
//   - the road of the other side of the world is remembered for ten seconds
//     as well
//
// So the belief of a road is much longer than the road is really dark, and
// the fallback used to start on the belief. The belief is not the truth: a
// road that was being re-handshaked for a moment was believed to be closed,
// and the names of the machine left in plain text for the whole ten seconds
// of the belief.
//
// It was measured in the round 105 (report 30.98.6): the tls road was
// re-handshaked, the road was found closed, the fallback took over, and the
// names of the machine went out in plain text while the road was coming
// back.
//
// The rule here: the fallback starts when the roads have been dark **without
// an answer in between** for a while.
//
//   - the moment the roads are found dark is remembered, and it is not pushed
//     further by the failures that come after it
//   - a road that answers forgets it: the road that is coming back says that
//     it is there, and the count starts again
//   - when the moment is old enough, the machine may be answered
//
// How long is "a while": a road that is coming back answers within the time
// it is given (two seconds for the first resolver of the road), and the
// resolver of the network answers in about a hundred milliseconds. Three
// seconds is more than a road needs to say that it is there again, and it is
// short enough that a road that is really gone does not leave the machine
// without names for long.
//
// The price of the rule: when the roads are really gone, the machine has no
// name for three seconds longer than it had before. That is the price of not
// paying the other price - the names of the machine leaving in plain text
// while the roads are coming back.
final class DNSFallbackTiming {
    // How long the roads have to be dark, without an answer in between,
    // before the machine may be asked.
    static let grace: TimeInterval = 3

    private let lock = NSLock()
    // The moment the roads were found dark, and the moment of the last
    // answer is nil while they are dark.
    private var darkSince: TimeInterval?

    // The roads were found dark.
    //
    // The moment is not pushed further by the failures that come after it:
    // the road that is coming back answers, and that is what ends the
    // darkness. The same rule as the book of the road: a failure that comes
    // while the road is already dark does not push the window further.
    //
    // It says whether the moment started here: the moment of the darkness is
    // not pushed further by the failures that come after it, and the ones
    // that come after it say so.
    func noteDark(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if darkSince == nil { darkSince = now; return true }
        return false
    }

    // A road answered: the roads are not dark any more.
    //
    // The moment is forgotten, and the next darkness starts its own moment.
    func noteLight(now: TimeInterval = Date().timeIntervalSince1970) {
        lock.lock(); defer { lock.unlock() }
        darkSince = nil
    }

    // Whether the machine may be answered by the machine itself.
    //
    // It may not while the roads have just gone dark: a road that is coming
    // back answers, and until it has said so the machine is asked the
    // roads and not the resolver of the network.
    func mayAskTheMachine(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let since = darkSince else { return false }
        return now - since >= DNSFallbackTiming.grace
    }

    // When the roads were found dark, for the ones that want to say it.
    func darknessSince() -> TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        return darkSince
    }
}
