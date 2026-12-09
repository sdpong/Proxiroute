import Foundation

// What came of putting a list of rules into the extension.
//
// The message channel is the normal way to do it, and the system checks that
// channel against the signature of the app: a build that is not signed by a
// developer gets no answer at all. The rules are then not in the extension,
// and the person who changed a rule in the window sees a change that does
// nothing.
//
// The list goes with the start of the tunnel as well, and the system hands
// those over without the check. So when the answer does not come, the tunnel
// is restarted and the rules go in with it.
//
// An answer that comes and refuses is another thing: the extension read the
// rules and said no. A restart would have them refused again, so the tunnel is
// left alone and the person is told.

// The answer of one message to the extension.
enum RuleSyncAnswer: Equatable {
    /// The message went out and the extension did what it was told.
    case done
    /// The message went out and the extension refused it.
    case refused(reason: String?)
    /// The message went out and no answer came.
    case noAnswer
    /// The message was not sent: a newer change took over.
    ///
    /// It is not a failure of the transport and not a failure of the rules:
    /// the list is simply not the one that has to be running, and the newer
    /// change is the one that decides what happens with the tunnel.
    case leftBehind

    /// The answer of a message, as the app sees it.
    ///
    /// The three ways a message can fail look the same from the outside: the
    /// caller gets (false, nil) in every one of them. So a person who changes
    /// a rule and sees nothing happen cannot tell "the message was never sent"
    /// from "the message was sent and no answer came" from "the answer came
    /// and could not be read".
    ///
    /// The names tell them apart, and the difference matters: the first two
    /// are helped by a restart of the tunnel, because the rules go with the
    /// start of it. The third one is a refusal, and a restart would refuse
    /// them again.
    static func of(success: Bool, result: [String: Any]?) -> RuleSyncAnswer {
        if success { return .done }
        if result != nil { return .refused(reason: result?["message"] as? String) }
        return .noAnswer
    }
}

// What the extension says about the table that is running.
//
// The app is the one that sent the message, so its own word about the table
// is not a word at all. The extension is the one that has the table, and it
// is the one that says what is in it.
//
// The identity is the way of telling two lists apart. The number of the rules
// is not enough: two different lists can have the same number of rules, and
// the app would think that its list is running while it is not.
struct RuleTableReport: Equatable {
    /// The identity of the list that is in the table.
    let identity: String
    /// How many rules are in it.
    let count: Int
    /// Where it came from: a message of the app, or the start of the tunnel.
    let source: String
}

// What came of putting a list of rules into the extension.
enum RuleSyncOutcome: Equatable {
    /// The extension is running the list that was asked for.
    case theRulesAreIn(count: Int)
    /// The extension read the list and refused some of the rules.
    case theRulesWereRefused(count: Int, skipped: Int, reason: String?)
    /// The extension says that another list is running.
    ///
    /// It is a fact and not a guess: the extension was asked what is in its
    /// table, and it said. The list that was asked for is not the one that is
    /// running, so the tunnel is restarted and the list goes in with the
    /// start of it.
    case theTableRunsAnotherList
    /// Nobody could say what the extension is running.
    ///
    /// The message did not go through and the extension did not answer the
    /// question about its table either. So the app does not know, and it says
    /// that it does not know: saying "the rules of before are running" would
    /// be a guess, and a guess in the log is a thing that is read later as
    /// if it were true.
    ///
    /// The fact about the table comes from the extension itself, and it is
    /// said when it comes. This outcome says that the message said nothing,
    /// and it does not say anything about the table.
    case unconfirmed
    /// A newer change took over: this list was left behind and is not the
    /// list that is running.
    ///
    /// It is not a failure of the transport: the message went out and the
    /// extension may have taken it. The list is simply not the one that has to
    /// be running, and the newer change is the one that decides what happens
    /// with the tunnel. So it asks for nothing.
    case theRulesWereLeftBehind
}

// What the app does with the outcome.
enum RuleSyncAction: Equatable {
    /// Nothing: the rules are in the extension.
    case nothingToDo
    /// The extension refused the rules. A restart would refuse them again, so
    /// the tunnel is left alone and the person is told.
    case tellThePerson(reason: String?)
    /// The rules are not in the extension and the tunnel is restarted, so that
    /// they go in with the start of it.
    case restartTheTunnel
}

extension RuleSyncOutcome {

    /// The outcome of one list.
    ///
    /// The verdict is made of what the extension says, and not of what the
    /// app managed to hear: the app is the one that sent the message, and a
    /// message that did not go through says nothing at all about the table.
    ///
    /// - Parameters:
    ///   - answer: what the extension answered to the message that carried
    ///     the list.
    ///   - result: what came with the answer.
    ///   - identityAsked: the identity of the list that was asked for.
    ///   - asked: how many rules were asked for.
    ///   - report: what the extension says about the table that is running.
    ///     It is there when the message did not go through, and when the
    ///     extension did not say which list is in its table.
    static func of(answer: RuleSyncAnswer,
                   result: [String: Any]?,
                   identityAsked: String,
                   asked: Int,
                   report: RuleTableReport?) -> RuleSyncOutcome {
        switch answer {
        case .leftBehind:
            // A newer change took over while the list was on its way.
            return .theRulesWereLeftBehind
        case .refused(let reason):
            // The extension read the message and said no. The rules are not in
            // it, and a restart of the tunnel would have them refused again.
            return .theRulesWereRefused(count: 0, skipped: asked, reason: reason)
        case .noAnswer:
            // The message did not go through. That says nothing about the
            // table, so the extension is asked what is in it.
            guard let report = report else { return .unconfirmed }
            if report.identity == identityAsked {
                // The list that was asked for is running, even though the
                // message did not go through. This is the case the app used
                // to get wrong: it said the rules were not in while they
                // were.
                return .theRulesAreIn(count: report.count)
            }
            return .theTableRunsAnotherList
        case .done:
            let taken = result?["count"] as? Int ?? 0
            let skipped = result?["skipped"] as? Int ?? 0
            let reason = result?["message"] as? String
            if skipped > 0 {
                // The extension took some of the rules and turned others
                // away. A restart would turn them away again: the person is
                // told.
                return .theRulesWereRefused(count: taken, skipped: skipped, reason: reason)
            }
            // The extension says which list is in its table, and the app
            // compares that name with the name of the list it asked for. The
            // table is the list that was asked for when the two names are the
            // same, and it is not when they are not.
            if let identity = result?["identity"] as? String {
                return identity == identityAsked ? .theRulesAreIn(count: taken)
                                                 : .theTableRunsAnotherList
            }
            // The extension did not say which list is in its table. It is
            // asked, because the number of the rules cannot say it.
            guard let report = report else { return .unconfirmed }
            return report.identity == identityAsked ? .theRulesAreIn(count: report.count)
                                                    : .theTableRunsAnotherList
        }
    }

    /// What the app does with this outcome.
    var action: RuleSyncAction {
        switch self {
        case .theRulesAreIn:
            return .nothingToDo
        case .theRulesWereRefused(_, _, let reason):
            return .tellThePerson(reason: reason)
        case .theTableRunsAnotherList, .unconfirmed:
            // The list that was asked for is not the one that is running, or
            // nobody could say which one is running. Either way the list has
            // to go in, and the start of the tunnel is the way that works
            // when the message channel does not.
            return .restartTheTunnel
        case .theRulesWereLeftBehind:
            // A newer change took over: that one decides what happens with
            // the tunnel, so this one asks for nothing. A list that was left
            // behind is not a failure of the transport, and a restart of the
            // tunnel because of it would be a restart of the tunnel twice.
            return .nothingToDo
        }
    }

    /// How the line about it is written down.
    ///
    /// A list that is in is said out loud at the level of a note. A list
    /// that is not in is said at the level of an error, because the person
    /// has to know that the rules of the window are not the rules that are
    /// running.
    ///
    /// A message that did not go through is said at the level of a warning:
    /// it says that the transport said nothing, and the fact about the table
    /// is still to come from the extension itself.
    var theLevel: String {
        switch self {
        case .theRulesAreIn, .theRulesWereLeftBehind:
            return "INFO"
        case .theRulesWereRefused, .theTableRunsAnotherList:
            return "ERROR"
        case .unconfirmed:
            return "WARN"
        }
    }

    /// What came of it, in one line.
    ///
    /// The words are about the table of the extension and not about the
    /// message of the app: a message that did not go through says nothing
    /// about what is running.
    var theWords: String {
        switch self {
        case .theRulesAreIn(let count):
            return "the extension is running the list that was asked for (\(count) rule(s))"
        case .theRulesWereRefused(let count, let skipped, let reason):
            return "the extension refused \(skipped) rule(s) and took \(count)"
                + (reason.map { ": \($0)" } ?? "")
        case .theTableRunsAnotherList:
            return "the extension says that another list is running, and not the one that was asked for"
        case .unconfirmed:
            // The message did not go through and nobody could say what the
            // extension is running. The line is about the message: a message
            // that did not go through says nothing about the table, and the
            // fact about the table comes from the extension itself.
            return "the message did not go through, so it says nothing about the table of the extension"
        case .theRulesWereLeftBehind:
            return "a newer change took over, so this list was left behind"
        }
    }
}

// The gate of a change.
//
// It says whether this change is still the one that has to be running, and it
// says it while the message goes out: the check and the sending are one
// thing, under one lock. A change that begins in between must not let an
// older message go out, or an older list can be put on top of the newer one.
//
// The body is run at once, and only when the change is the one that has to be
// running. It hands the message over to the system, and that is the last
// moment at which the app can hold it back.
typealias RuleSyncGate = (_ body: () -> Void) -> Bool

// The book of the changes of the rules.
//
// A person who changes three rules in a row gets one restart, and the answer
// of the first change does not start a restart of its own: the list that has
// to be running is the last one.
//
// The book is also the place where the tunnel is said to be restarted once
// for one change: a tunnel that is restarted twice for one change is a tunnel
// that drops the open connections twice.
final class RuleSyncBook {
    // The book is asked from two places: the window is changed on the main
    // thread, and the answers of the extension come back on the thread of the
    // system. The number of the change is therefore read and written under a
    // lock, so that a change that is half seen is not possible.
    //
    // The lock can be taken again by the same thread: a message that is sent
    // under the lock can be answered at once when the system refuses it, and
    // the answer leads to the next message, which asks for the lock again.
    private let lock = NSRecursiveLock()
    private var generation = 0
    private var restartStarted = false
    private var theChangeIsTheRulesWindow = false

    /// The number of this change. The answers carry it, so that an answer of
    /// an older change can be told apart from the answer of this one.
    ///
    /// The change of the rules window is the one that owns the mark of the
    /// restart: it asks for the restart of the tunnel when its own answer does
    /// not come. A list that is not a change of its own borrows the number of
    /// the change that is running, and it must not take the mark away from the
    /// window.
    ///
    /// - Parameter ofTheRulesWindow: whether this change is the one of the
    ///   rules window.
    func beginChange(ofTheRulesWindow: Bool = false) -> Int {
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        restartStarted = false
        theChangeIsTheRulesWindow = ofTheRulesWindow
        return generation
    }

    /// Whether the change that is running is the one of the rules window.
    ///
    /// A list that is not a change of its own may not ask for a restart of the
    /// tunnel while this is true: the window asks for it in its own right, and
    /// it asks for it when its own answer does not come.
    var theRulesWindowIsRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return theChangeIsTheRulesWindow
    }

    /// The number of the change that is running.
    ///
    /// A list that is not a change of its own asks for this number instead of
    /// beginning a change. The list that goes with the start of the tunnel is
    /// such a list: it is the list of right now, and the person did not make
    /// a change of the rules when the tunnel came up.
    ///
    /// It must not begin a change of its own. A change begun here would take
    /// the place of the change of the rules window, and the answer of that one
    /// would be ignored - and with it the restart that the rules of the window
    /// need.
    ///
    /// The number is asked before the list is read, so that a change of the
    /// rules window that comes in between makes this list old before it is
    /// even sent. Then the gate stops it, and the table of the extension is
    /// not emptied behind the rules of the window.
    func currentChange() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    /// Whether this change is the one that has to be running.
    func isCurrent(_ number: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return number == generation
    }

    /// Runs the body only when this change is still the one that has to be
    /// running.
    ///
    /// The check and the body are under the same lock, so that a change that
    /// begins in between cannot let an older message go out. The body hands
    /// the message over to the system, and that is the last moment at which
    /// the app can hold it back: the check and the sending have to be one
    /// thing, or an older list can go out after a newer one has begun.
    func runIfCurrent(_ number: Int, _ body: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard number == generation else { return false }
        body()
        return true
    }

    /// Says that the tunnel is restarted for this change.
    ///
    /// Only the first time is said: the tunnel goes down once and comes up
    /// once, and the open connections are dropped once.
    func startRestart() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !restartStarted else { return false }
        restartStarted = true
        return true
    }

    /// Whether the tunnel was already restarted for the change that is running.
    var restartWasStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return restartStarted
    }
}
