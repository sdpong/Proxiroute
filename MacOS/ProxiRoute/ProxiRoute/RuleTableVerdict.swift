import Foundation

// What the app knows about the table of the extension.
//
// The app asks two ways what the extension is running: over the message
// channel, which the system checks against the signature of the app - a build
// that is not signed by a developer gets no answer at all - and by reading
// the line the extension writes in the unified log, which is always there.
//
// The two do not fight over the verdict.
//
// The line of the extension is a fact about the table. A fact that is older
// than the ask is about the table of before the ask, and it settles nothing:
// the ask wants to know about the table of now, and an old line can be about
// a list that is not the one that is asked for.
//
// The answer of a message that did not go through is not a fact about the
// table at all. It says that nobody could say, and it does not say that the
// table holds another list.
//
// So the verdict is settled by the first fact that comes after the ask and
// says that the list that was asked for is the one that is running. Nothing
// that comes after that can unsettle it: a message that fails later does not
// turn a table that is known into a table that is unknown.
//
// The book is asked from two places: the window is changed on the main
// thread, and the lines of the extension come on the thread of the tool that
// follows the log. The lock is therefore taken, for the same reason the book
// of the changes takes it.
final class RuleTableVerdict {

    /// What a fact of the extension did to the verdict.
    enum Reading: Equatable {
        /// The list that was asked for is the list that is running. The
        /// verdict is settled.
        case confirmed(count: Int, emptyMs: Int)
        /// Another list is running. The verdict is not settled: the list that
        /// was asked for can still go in, and the app waits for the line that
        /// says so.
        case anotherList(identity: String)
        /// The fact settles nothing: it is older than the ask, or the verdict
        /// is settled already.
        case nothing
    }

    private let lock = NSLock()
    private var wanted: String?
    private var askedAt: Date?
    private var confirmed: Fact?

    /// The fact that settled the verdict.
    private enum Fact {
        case theListThatWasAskedFor(count: Int, emptyMs: Int)
    }

    /// The identity of the list that has to be running.
    var theListThatHasToBeRunning: String? {
        lock.lock()
        defer { lock.unlock() }
        return wanted
    }

    /// Whether the verdict is settled: the extension has been seen running the
    /// list that was asked for.
    var isSettled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return confirmed != nil
    }

    /// The app asks for a list to be running.
    ///
    /// A new ask clears the fact of before: the list that is asked for now is
    /// another one, and a fact about the table of before says nothing about
    /// it.
    ///
    /// The same list asked for again is not a new ask: the list that has to
    /// be running is the same one, and the fact about it is still good. The
    /// moment of the ask is therefore left where it was, and the fact that
    /// settled the verdict is not taken away.
    ///
    /// It matters when the tunnel comes up: the extension writes the line
    /// about its table when it starts, and the app asks the same list again
    /// a moment later, when it pushes the configuration to the extension. That
    /// second ask must not push the moment past the line, or the line would
    /// look like a fact about the table of before the ask.
    func ask(identity: String, at: Date) {
        lock.lock()
        defer { lock.unlock() }
        guard wanted != identity else { return }
        wanted = identity
        askedAt = at
        confirmed = nil
    }

    /// A fact about the table came from the extension.
    ///
    /// - Parameters:
    ///   - identity: the identity of the list that is in the table.
    ///   - count: how many rules are in it.
    ///   - emptyMs: how long the table was empty before that list went in.
    ///   - at: the moment the extension wrote the line.
    /// - Returns: what the fact did to the verdict.
    @discardableResult
    func factArrived(identity: String, count: Int, emptyMs: Int, at: Date) -> Reading {
        lock.lock()
        defer { lock.unlock() }
        // A fact that comes after the verdict is settled says nothing: the
        // verdict is about the list that was asked for, and that list has been
        // seen.
        guard confirmed == nil else { return .nothing }
        guard let wanted = wanted, let askedAt = askedAt else { return .nothing }
        // A fact that is older than the ask is about the table of before the
        // ask. It settles nothing: the table may have been replaced in
        // between, and the lines of the log come in the order they were
        // written, so an old line can be read after a new one.
        guard at >= askedAt else { return .nothing }
        guard identity == wanted else { return .anotherList(identity: identity) }
        confirmed = .theListThatWasAskedFor(count: count, emptyMs: emptyMs)
        return .confirmed(count: count, emptyMs: emptyMs)
    }
}
