import Foundation

// The marks of a tunnel of the app that is coming up.
//
// The app asks the system for the tunnel in more than one step: the
// preferences are loaded first, and only in the callback of that is the
// attempt begun and the tunnel asked for.  In the window between the asking
// of the start and the moment the attempt is begun, the tunnel is down and
// nothing says that a start is on its way.
//
// A person who clicks the item of the menu bar twice in that window asks for
// two starts of the tunnel, and macOS is the one that says what that is: a
// tunnel, a failure, or nothing.  The marks here are set before the asking of
// the start, so that the second click sees that the tunnel is coming up and
// does nothing.
//
// Two marks, because two questions are asked about them:
//
//   - a start is on its way: the app has asked the system for the tunnel and
//     the tunnel has not come up yet.  This is the question of a restart
//     itself: the tunnel is started again only when it is down and nobody is
//     asking the system for it.
//   - a restart is on its way: the person asked for a restart of the tunnel
//     and it has not finished.  This is the question of the person: a second
//     asking is answered with nothing to do, because the tunnel is coming up
//     already.
//
// The marks are taken away when the tunnel is up, when the start was given up
// on, and when the person stopped the tunnel by hand: in all three cases the
// tunnel of the app is not coming up any more.
//
// A mark that is left over would say that the tunnel is coming up when it is
// not, and the person could not ask for a restart.  So the marks have a limit
// of their own: a start that has not gone through in thirty seconds is given
// up on - the same limit that the watch of the attempt gives it up on - and
// the marks go with it.
final class TheTunnelThatIsComingUp {

    // The lock: the start is asked for on the main queue, but the answer of
    // the system comes on a thread of its own, and the marks are written from
    // both.  The same lock that the tokens of the starts carry.
    private let lock = NSLock()

    // A start of the tunnel has been asked for, and the tunnel has not come
    // up yet.
    private var aStartIsOnItsWay = false

    // The person asked for a restart of the tunnel, and it has not finished.
    private var aRestartIsOnItsWay = false

    // When the marks are taken away if the tunnel has not come up by then.
    private var theLimit: Date?

    /// How long a start of the tunnel may be on its way before it is given up
    /// on.  It is the same limit that the watch of the attempt gives it up on.
    static let theLimitOfTheStart: TimeInterval = 30

    /// Says that a start of the tunnel is on its way.
    ///
    /// The limit is the time the start has to go through in: the watch of the
    /// attempt gives the start up after that, and the mark goes with it.
    func aStartIsOnItsWayNow(until when: Date) {
        lock.lock()
        defer { lock.unlock() }
        aStartIsOnItsWay = true
        theLimit = when
    }

    /// Says that a restart of the tunnel is on its way.
    func aRestartIsOnItsWayNow(until when: Date) {
        lock.lock()
        defer { lock.unlock() }
        aRestartIsOnItsWay = true
        theLimit = when
    }

    /// Says that the tunnel of the app is not coming up any more: it is up, or
    /// the start was given up on, or the person stopped it by hand.
    func theTunnelIsNotComingUpAnyMore() {
        lock.lock()
        defer { lock.unlock() }
        aStartIsOnItsWay = false
        aRestartIsOnItsWay = false
        theLimit = nil
    }

    /// Says that the restart of the person is over.
    ///
    /// The tunnel may still be coming up because of another start, so the mark
    /// of the start is not touched.
    func theRestartIsOver() {
        lock.lock()
        defer { lock.unlock() }
        aRestartIsOnItsWay = false
    }

    /// Whether a start of the tunnel is on its way, at this moment.
    ///
    /// The limit is asked here and not only when the mark is set: a mark that
    /// was set a while ago must not say for ever that the tunnel is coming up.
    func isAStartOnItsWay(at now: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if theLimitIsPassed(at: now) { return false }
        return aStartIsOnItsWay
    }

    /// Whether the tunnel of the app is coming up, at this moment.
    ///
    /// Either a start of it is on its way, or a restart of it that the person
    /// asked for is on its way.  A person who asks again in that time asks for
    /// something that is already on its way.
    func isComingUp(at now: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if theLimitIsPassed(at: now) { return false }
        return aStartIsOnItsWay || aRestartIsOnItsWay
    }

    /// Whether the limit of the marks is passed, and takes them away if it is.
    private func theLimitIsPassed(at now: Date) -> Bool {
        guard let theLimit, now >= theLimit else { return false }
        aStartIsOnItsWay = false
        aRestartIsOnItsWay = false
        self.theLimit = nil
        return true
    }
}
