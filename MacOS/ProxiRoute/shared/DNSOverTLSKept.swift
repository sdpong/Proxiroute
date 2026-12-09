import Foundation

// What happens to a question that was put on a connection that was kept open.
//
// The decision is a value of its own, so that it can be proved on its own.
//
// A connection that was kept open may be dead without saying so: the other
// side closed it and this machine did not hear it. A question that is put on
// it and never answered is a question that is lost, while the resolver
// itself may be answering everybody else.
//
// So the question gets only the first part of its time on the old connection,
// and the rest of the time is for a new connection. The question is not lost
// when the old connection stays silent.
//
// The account of this is the round 67 (report 30.67.11): "the pool:
// `poolSize = 2`, and the old connection that timed out is not asked again on
// a new connection".
enum DNSOverTLSKept {
    // How long a question may wait on a connection that was kept open.
    //
    // The half is what is left for a new connection when the old one stays
    // silent. The floor keeps the share from being too small to be worth
    // anything: a question that waits less than a fifth of a second is not
    // waiting at all.
    static func firstShare(ofBudget budget: TimeInterval) -> TimeInterval {
        guard budget > 0 else { return 0 }
        return min(budget, max(0.2, budget / 2))
    }

    // What the question does after the connection it was on stayed silent.
    enum Next {
        // the question goes on a new connection, and this much time is left
        case askOnNewConnection(remaining: TimeInterval)
        // there is no time left: the question is lost
        case giveUp
    }

    // The time that is left has to be worth a connection.
    //
    // A tenth of a second is not enough to open a connection to a resolver
    // and to be answered, so a question that has less than that left is
    // lost - and it is said so, instead of being tried and timed out again.
    static let smallestTimeLeft: TimeInterval = 0.1

    // The margin of that tenth.
    //
    // A tenth of a second is a number that two decimals do not make exactly:
    // two seconds minus one and nine tenths is a hair more than a tenth.
    // The question must not depend on the last bit of a floating point
    // number, so the comparison is made with a margin.
    static let margin: TimeInterval = 0.001

    // What the question does after the old connection stayed silent.
    //
    // The budget is the time the question had in all, and the waited is how
    // much of it the old connection took.
    static func nextAfterSilence(budget: TimeInterval, waited: TimeInterval) -> Next {
        let left = budget - waited
        guard left > smallestTimeLeft + margin else { return .giveUp }
        return .askOnNewConnection(remaining: left)
    }
}
