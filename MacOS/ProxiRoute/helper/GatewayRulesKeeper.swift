import Foundation

// The keeper of the rules of the gateway.
//
// The rules of the filter belong to the machine, and the machine takes its own
// rules back when the network comes and goes: macOS reads /etc/pf.conf again
// when the network changes, and the rules of the gateway go with them. The
// helper still remembers that it put them there, the app still remembers that
// the helper said the gateway is on, and the filter is still on and the
// forwarding is still on - but the traffic of the clients is not redirected any
// more, and it goes straight to the router of the network.
//
// The helper is a program of root that is always there, and it can ask the
// filter what is really in it. This is the part that decides what to do with
// that answer.
//
// The question is not believed on the spot:
//
//   - it has to say that the rules are gone twice in a row, so that a moment
//     where the filter is busy does not put the rules back;
//   - the rules are not put back more than once in half a minute, because
//     putting them back reads the rules of the filter again, and the filter
//     forgets the connections that are open when it does;
//   - and when the rules have been put back and the question still says they
//     are gone, the question is not believed for a while. A question that lies
//     in that way would otherwise put the rules back over and over, and every
//     time the connections that are open are dropped.
//
// The whole thing is a value with no door to the machine in it, so that it can
// be looked at and tried without a filter and without a root.
struct RulesKeeper {

    // What the keeper says at a moment.
    enum Decision: Equatable {
        // The rules are there, or the gateway is off: nothing is to be done.
        case nothing
        // The rules are gone and they are to be put back.
        case putBack
        // The question was asked, and the answer is not acted on yet.
        case wait
        // The question is not to be believed for now.
        case doNotBelieve
    }

    // How many times in a row the question may say that the rules are gone
    // before they are put back.
    static let missesAllowed = 2

    // How often the rules may be put back at most.
    //
    // Putting them back reads the rules of the filter again, and the filter
    // forgets the connections that are open when it reads them. The rules are
    // only put back when they are really gone, and then the connections that
    // were open have already been dropped by the machine that took them.
    static let attemptInterval: TimeInterval = 30

    // How long the question is not believed after it has lied.
    //
    // The question is asked again after this time, because the rules may
    // really be gone by then - but a question that lies is not asked again
    // every few seconds, because putting the rules back reads the rules of
    // the filter again, and the filter forgets the connections that are open
    // when it does.
    static let distrustFor: TimeInterval = 1800

    // How many times the question has said that the rules are gone, in a row.
    private(set) var misses = 0

    // When the rules were put back the last time.
    private(set) var lastAttempt: Date?

    // Until when the question is not believed.
    private(set) var distrustedUntil: Date?

    // What is to be done now, and what has been learned on the way.
    //
    // The question is asked with the answer of the filter: `rulesInPlace` says
    // that the rules of the gateway are really in it.
    mutating func decide(rulesInPlace: Bool, now: Date) -> Decision {
        // the rules are there: the count of the misses starts at zero again,
        // so that the next time they are gone they have to be asked about
        // twice as well
        if rulesInPlace {
            misses = 0
            return .nothing
        }
        // the question is not believed for now
        if let until = distrustedUntil, now < until {
            return .doNotBelieve
        }
        misses += 1
        if misses < RulesKeeper.missesAllowed {
            return .wait
        }
        // the rules were put back a moment ago: the filter is not read again
        // straight away
        if let last = lastAttempt, now.timeIntervalSince(last) < RulesKeeper.attemptInterval {
            return .wait
        }
        lastAttempt = now
        misses = 0
        return .putBack
    }

    // The rules were put back, and the question is asked again at once.
    //
    // When the question says that the rules are there now, it was right, and
    // it is believed again. When it still says that they are gone, the question
    // is the one that is wrong - the rules have just been put in place by
    // this very helper - and it is not believed for a while.
    mutating func noteTheRulesWerePutBack(rulesInPlaceAfterwards: Bool, now: Date) {
        if rulesInPlaceAfterwards {
            distrustedUntil = nil
        } else {
            distrustedUntil = now.addingTimeInterval(RulesKeeper.distrustFor)
        }
    }
}
