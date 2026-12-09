import Foundation

// The mark of a tunnel that the person stopped by hand.
//
// The person stops the tunnel - the app is going away, or the switch was
// pressed - and the tunnel is not started again behind their back. The mark
// is what says that.
//
// The mark is asked in two places, and one of them is right before the start
// of the tunnel. So the asking and the starting have to be one thing: a stop
// that comes in between must not let the start go out.
//
// The stop is written from the thread of the person, and the start is asked
// about from the thread the system answered the preferences on. So the mark
// is under a lock, and the asking of it and the start are under that lock as
// well.
final class ManualStop {
    private let lock = NSRecursiveLock()
    private var stopped = false

    /// The tunnel was stopped by hand.
    ///
    /// This is what the person does: the switch was pressed, or the app is
    /// going away.
    func stoppedByHand() {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
    }

    /// The mark is taken away, because the tunnel is wanted again.
    ///
    /// A restart does not take it away: a restart that is on its way does not
    /// overrule the person who stopped the tunnel in the meantime.
    func wantedAgain(isARestart: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if !isARestart { stopped = false }
    }

    /// The tunnel was stopped by hand, and the mark says so.
    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    /// Runs the work only when the tunnel was not stopped by hand.
    ///
    /// The check and the work are under the same lock, so a stop that comes
    /// in between cannot let the start of the tunnel go out. The lock is
    /// recursive, because the work may ask about the mark again.
    func runIfNotStoppedByHand(_ work: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return false }
        work()
        return true
    }
}
