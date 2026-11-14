import Foundation

// The lines of the activity log that the app writes itself, and the thread
// they go on.
//
// The proxy server and the gateway helper write their lines from their own
// threads: the server writes a line for every client that connects, and the
// helper writes one for every line the filter of the gateway produces.
//
// The window of the app is drawn on the main thread only. A line that is
// published from another thread is a line that SwiftUI complains about
// ("Publishing changes from background threads is not allowed"), and it is a
// line that draws the window again for every one of them.
//
// So the sink takes the line where it is written, keeps it, and hands it over
// on the main thread. The lines keep their order, and the window is drawn
// once for all of them.
final class ActivityLogSink {

    /// The line that goes on the screen.
    ///
    /// It is called on the main thread, whatever thread the line was written
    /// on. The level and the message are the ones the caller wrote.
    var onLine: ((String, String) -> Void)?

    // The lines that wait for the main thread.
    //
    // The lock is the one of the sink and not the one of the view model: the
    // lines come from threads that do not know about the window.
    private let lock = NSLock()
    private var pending: [(level: String, message: String)] = []

    /// Writes one line, from any thread.
    func write(_ level: String, _ message: String) {
        lock.lock()
        pending.append((level, message))
        lock.unlock()

        if Thread.isMainThread {
            // The main thread is the thread the lines are wanted on, so a line
            // that is written there goes out at once.
            flush()
            return
        }
        // The line was written on another thread. It waits there until the
        // main thread is free, and it goes out with the lines that are
        // waiting as well.
        DispatchQueue.main.async { [weak self] in
            self?.flush()
        }
    }

    /// Hands the waiting lines over. It is called on the main thread.
    func flush() {
        lock.lock()
        let lines = pending
        pending.removeAll(keepingCapacity: true)
        lock.unlock()

        guard !lines.isEmpty else { return }
        for line in lines {
            onLine?(line.level, line.message)
        }
    }

    /// Throws the waiting lines away.
    ///
    /// The person cleared the log of the window: the lines that were not on
    /// the screen yet are of no use to anybody.
    func clear() {
        lock.lock()
        pending.removeAll(keepingCapacity: true)
        lock.unlock()
    }
}
