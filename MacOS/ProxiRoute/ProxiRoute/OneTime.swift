import Foundation

// A thing that is done once.
//
// The answer of the system and the answer of the clock can both come, and the
// tunnel has to go down once. The answer of the system can come twice as well:
// the extension can answer a message that was given to it more than once.
//
// It is used where a wait has two ends: the answer of the extension and the
// clock that says the answer is not coming.
final class OneTime {
    private let lock = NSLock()
    private var done = false

    /// Runs the work, if it did not run before.
    func run(_ work: () -> Void) {
        lock.lock()
        if done {
            lock.unlock()
            return
        }
        done = true
        lock.unlock()
        work()
    }

    /// Whether the work may still run: it has not run yet.
    ///
    /// It is asked before something is done that only makes sense while the
    /// work is still waiting: the answer of the system can come after the
    /// clock has said the answer is not coming, and the thing that is done
    /// with that answer is then not done any more.
    var mayRun: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !done
    }
}
