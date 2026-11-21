// ActivityLogSink: the lines of the activity log that the app writes itself,
// and the thread they go on.
//
// The proxy server and the gateway helper write their lines from their own
// threads. The window of the app is drawn on the main thread only, so the
// sink has to hand every line over there.
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// The line that came out, and the thread it came out on.
final class Collector {
    var lines: [(level: String, message: String)] = []
    var threads: [Bool] = []          // true when the line was handed over on the main thread
    let lock = NSLock()

    func take(_ level: String, _ message: String) {
        lock.lock()
        lines.append((level, message))
        threads.append(Thread.isMainThread)
        lock.unlock()
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return lines.count }
    var onMain: Bool { lock.lock(); defer { lock.unlock() }; return threads.allSatisfy { $0 } }
    var messages: [String] { lock.lock(); defer { lock.unlock() }; return lines.map { $0.message } }
}

// A line written on the main thread goes out at once.
do {
    let sink = ActivityLogSink()
    let collector = Collector()
    sink.onLine = { collector.take($0, $1) }
    sink.write("INFO", "on the main thread")
    t("a line written on the main thread goes out at once", collector.count == 1)
    t("a line written on the main thread is handed over on the main thread", collector.onMain)
}

// A line written on another thread does not go out there, and goes out on the
// main thread when the main thread is free.
do {
    let sink = ActivityLogSink()
    let collector = Collector()
    sink.onLine = { collector.take($0, $1) }

    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        sink.write("INFO", "from another thread")
        // the line must not be handed over on this thread
        done.signal()
    }
    _ = done.wait(timeout: .now() + 5)

    // the line may already be on its way to the main thread, but it cannot
    // have been handed over on the thread that wrote it
    let onTheWriter = collector.threads.contains(false)
    t("a line written on another thread is not handed over on that thread", !onTheWriter)

    // wait for the main thread to pick the line up
    let deadline = Date().addingTimeInterval(5)
    while collector.count == 0 && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    t("a line written on another thread goes out", collector.count == 1)
    t("a line written on another thread is handed over on the main thread", collector.onMain)
}

// Many lines written on other threads keep their order and all come out.
do {
    let sink = ActivityLogSink()
    let collector = Collector()
    sink.onLine = { collector.take($0, $1) }

    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        for index in 0..<50 {
            sink.write("INFO", "line \(index)")
        }
        done.signal()
    }
    _ = done.wait(timeout: .now() + 5)

    let deadline = Date().addingTimeInterval(5)
    while collector.count < 50 && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    t("every line comes out", collector.count == 50)
    t("every line is handed over on the main thread", collector.onMain)
    t("the lines keep their order", collector.messages.first == "line 0"
        && collector.messages.last == "line 49")
}

// The level of the line is the one the caller wrote.
do {
    let sink = ActivityLogSink()
    let collector = Collector()
    sink.onLine = { collector.take($0, $1) }
    sink.write("ERROR", "something went wrong")
    sink.write("WARN", "something is odd")
    t("the level of the line is kept", collector.lines.map { $0.level } == ["ERROR", "WARN"])
}

// The lines that were cleared are of no use to anybody.
do {
    let sink = ActivityLogSink()
    let collector = Collector()
    sink.onLine = { collector.take($0, $1) }

    // the line is written on another thread, so that it is still waiting when
    // the log is cleared
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        sink.write("INFO", "before the clear")
        done.signal()
    }
    _ = done.wait(timeout: .now() + 5)
    sink.clear()
    // let the main thread pick the waiting lines up: there are none left
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    t("a line that was cleared does not come out", collector.count == 0)
}

if fails == 0 { print("activity log sink tests: ALL PASS") } else { print("activity log sink tests: \(fails) FAIL") }
exit(fails == 0 ? 0 : 1)
