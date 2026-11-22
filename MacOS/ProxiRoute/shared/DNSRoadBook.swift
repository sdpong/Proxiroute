import Foundation

// The memory of the road of the resolvers that speak tls.
//
// The road is either open or closed, and a road that is closed stays closed
// for a while: every question that waits for it to be found closed all over
// again is a question that waits for nothing.
//
// The memory is a window of time. The road is closed until a moment, and the
// questions that come before that moment do not ask it. The window is set by
// the first failure of a closed period.
//
// The window is NOT pushed further by the failures that come while the road
// is already closed.
//
// That was the fault of the twenty second of November 2026, and it was found
// the way such things are found: a machine that was asleep was woken up, and
// the names of the machine were not answered for eleven minutes. The road had
// been found closed at the moment of the waking, when the network of the
// machine was not there yet, and every question that came after that pushed
// the window a little further. The road was never asked again, and the other
// road was closed too, so every name of the machine was left unanswered: the
// machine had no network, and the only way out was to switch the dns of the
// app off by hand.
//
// A waking machine asks for names all the time, and that is what made the
// window endless. The app did not have the fault, and it uses the same code:
// the app only asks when a client asks, and there is no stream of questions
// to keep the window open. That is what told the two apart.
//
// The rule of the other road is the same rule: a server that is already left
// alone is not left alone for longer.
struct DNSRoadBook {
    // how long a road that was found closed stays closed
    static let closedMemory: TimeInterval = 10

    // until when the road is believed to be closed
    private(set) var closedUntil: TimeInterval = 0
    // when the closed period began
    private(set) var closedSince: TimeInterval = 0
    // how long the road has been closed in all
    private(set) var closedSeconds: TimeInterval = 0

    // The road did not answer: it is closed, or it is broken.
    //
    // The window is set here and only here: a failure that comes while the
    // road is already closed says that the road is still closed, and that is
    // all it says. It does not push the moment of the end of the window
    // further, because a machine that keeps asking would then keep the road
    // closed for ever.
    mutating func noteClosed(now: TimeInterval) {
        settle(now: now)
        guard closedUntil <= now else {
            // the road is closed already: the window is not pushed further
            return
        }
        // it was open a moment ago: the closed time starts here
        closedSince = now
        closedUntil = now + DNSRoadBook.closedMemory
    }

    // The road answered: it is open.
    mutating func noteOpen(now: TimeInterval) {
        settle(now: now)
        if closedSince > 0 {
            closedSeconds += now - closedSince
            closedSince = 0
        }
        closedUntil = 0
    }

    // Whether the road is believed to be closed.
    mutating func isClosed(now: TimeInterval) -> Bool {
        settle(now: now)
        return closedUntil > now
    }

    // How long the road has been believed closed, in seconds.
    mutating func secondsClosed(now: TimeInterval) -> TimeInterval {
        settle(now: now)
        var total = closedSeconds
        if closedSince > 0, now < closedUntil {
            total += now - closedSince
        }
        return total
    }

    // The network of the machine is not the one it was: what is remembered
    // about the old one is of no use.
    //
    // The road is asked again at once, and the questions that come find it
    // open: the road of the old network was not closed, it was not there.
    mutating func forget() {
        closedUntil = 0
        closedSince = 0
    }

    // The closed period that is over is put in the book of the seconds.
    private mutating func settle(now: TimeInterval) {
        if closedSince > 0, now >= closedUntil {
            closedSeconds += closedUntil - closedSince
            closedSince = 0
        }
    }
}
