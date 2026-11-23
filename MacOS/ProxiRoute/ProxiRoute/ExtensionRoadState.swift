import Foundation

// When the road of the extension opened.
//
// The extension writes down the moment its road of the resolvers that speak
// tls opens, and the app reads it back from the unified log: the two of them
// are two processes in two different homes, and the unified log is the only
// channel between them that a build that is not signed by a developer has.
//
// The try of the way out needs it. While the entry of the dns proxy is on and
// the road is not there, the machine has no name at all - and the whole point
// of the try is to end that window as soon as it can be ended. The wait of
// the try used to be fifteen seconds of the dark for every question that did
// not answer, while the road of the extension was measured to wake up in two
// and a half seconds.
//
// The moment is kept, and not a flag: a road that opened before the last
// question does not make the next question any more likely to be answered,
// and the try would ask the machine over and over without waiting for
// anything.
final class ExtensionRoadState {

    private let lock = NSLock()
    private var openedAt: Date?

    // When the road opened the last time, or nil when it never did.
    var opened: Date? {
        lock.lock()
        defer { lock.unlock() }
        return openedAt
    }

    // The road opened at that moment.
    //
    // The moment is the one of the line of the log and not the moment of the
    // reading of it: the line was written when the road opened, and the app
    // may read it a moment later.
    func noteOpened(at date: Date) {
        lock.lock()
        openedAt = date
        lock.unlock()
    }

    // Everything is forgotten.
    //
    // It is said when the dns proxy is turned off: the road of the extension
    // is not there while the provider is stopped, and what it said about the
    // road is of no use any more.
    func forget() {
        lock.lock()
        openedAt = nil
        lock.unlock()
    }
}
