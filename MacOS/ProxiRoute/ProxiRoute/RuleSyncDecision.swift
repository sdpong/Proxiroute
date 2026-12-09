import Foundation

// What the app does with the answer of a change.
//
// The decision is a plain function of two things: what came back from the
// extension, and whether this change is still the one that has to be running.
// It is kept away from the app and from the tunnel on purpose, so that it can
// be asked about without either of them.
//
// Three things are decided here.
//
// The answer of a change that is not the one that has to be running is not
// looked at: the list that has to be running is the last one, and the change
// that is running decides what happens with the tunnel. So an answer that
// comes late asks for nothing, and it does not take the mark of the restart
// away from the change that is running.
//
// The extension refusing the rules is not a failure of the transport: it read
// the rules and said no. A restart would have them refused again, so the
// tunnel is left alone and the person is told.
//
// The answer that does not come at all says nothing about the table of the
// extension: the extension is asked what is in it, and the verdict is made
// of that answer. When nobody can say, the app says that nobody can say -
// saying that the rules of before are running would be a guess - and the
// tunnel is restarted so that the rules go in with the start of it.

enum RuleSyncDecision: Equatable {
    /// This change is not the one that has to be running. Nothing is asked of
    /// it: the change that is running decides.
    case notTheChangeThatIsRunning
    /// A newer change took over and this list was left behind. Nothing is
    /// asked of it: the newer change decides.
    case theListWasLeftBehind
    /// The list is in the extension. Nothing is asked.
    case nothingToDo
    /// The extension refused the list. The person is told, and the tunnel is
    /// left alone: a restart would refuse the list again.
    case tellThePerson(reason: String?)
    /// The list is not in the extension. The tunnel is restarted, so that the
    /// list goes in with the start of it.
    case restartTheTunnel
}

enum RuleSyncDecider {

    /// The decision for one answer.
    ///
    /// - Parameters:
    ///   - outcome: what came back from the extension.
    ///   - isCurrent: whether this change is the one that has to be running.
    static func decide(outcome: RuleSyncOutcome, isCurrent: Bool) -> RuleSyncDecision {
        // A list that was left behind is not the one that is running, whatever
        // the generation says: a newer change took it over.
        if case .theRulesWereLeftBehind = outcome {
            return .theListWasLeftBehind
        }
        // The answer of an older change asks for nothing. The change that is
        // running decides, and it does not need this one to be quiet about
        // the tunnel.
        guard isCurrent else { return .notTheChangeThatIsRunning }
        switch outcome.action {
        case .nothingToDo:
            return .nothingToDo
        case .tellThePerson(let reason):
            return .tellThePerson(reason: reason)
        case .restartTheTunnel:
            return .restartTheTunnel
        }
    }
}
