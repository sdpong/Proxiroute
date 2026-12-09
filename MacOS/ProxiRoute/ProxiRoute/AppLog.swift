import Foundation
import os

// Where the app writes its own lines.
//
// The extension writes every decision it makes to the unified log, under its
// own subsystem, and the app reads those lines back with the tool macOS
// ships for it. The lines of the app itself have to be written the same way.
//
// NSLog is not that way. NSLog writes to the error output of the process, and
// the error output of a program that was started by the window system is
// thrown away: the app is started by the login item or by the person who
// opened it, and neither of them reads the error output. So the lines of the
// app - the ones of the proxy server, of the gateway helper and of the
// tunnel - were gone as soon as the app was closed, and they could not be
// read while it was running either: nothing in the app wrote them anywhere.
//
// The unified log is where they belong: it keeps them, it can be read by
// anybody who has the machine, and the person who wants to know why the
// proxy server did not start can ask for them without the window being open.
//
// The subsystem is the app's own, and not the extension's: the lines of the
// extension are read back into the window of the app, and the lines of the
// app are not, or every line would be in the window twice.
enum AppLog {

    /// The subsystem the lines of the app are written under.
    static let subsystem = "com.sdpong.proxiroute.app"

    /// The category the lines of the app are written under.
    static let category = "app"

    private static let osLog = OSLog(subsystem: subsystem, category: category)

    /// The level of the log of the app.
    ///
    /// It is the level the person chose for the log of the extension, and the
    /// app holds the same one: the two logs are one log for the person who
    /// reads them, and a level that holds back the lines of the extension and
    /// not the lines of the app would be two levels in one.
    ///
    /// It is read from every thread that writes a line and it is written when
    /// the person chooses another one, so it is behind a lock: the extension
    /// holds its level the same way.
    static var theLevel: LogLevel {
        get {
            levelLock.lock()
            defer { levelLock.unlock() }
            return currentLevel
        }
        set {
            levelLock.lock()
            currentLevel = newValue
            levelLock.unlock()
        }
    }

    private static let levelLock = NSLock()
    private static var currentLevel = LogLevel.info

    /// Writes one line.
    ///
    /// The level is the one the log of the app uses: "INFO", "WARN" or
    /// "ERROR". It decides how the line is seen in the unified log: an error
    /// is red there, and the others are not.
    ///
    /// And it decides whether the line is written at all: a line that is
    /// quieter than the level of the log is not written, the same way it is
    /// not written in the log of the extension.
    static func write(_ message: String, level: String = "INFO") {
        guard AppLog.level(of: level).isWritten(at: AppLog.theLevel) else { return }
        os_log("%{public}@", log: osLog, type: type(for: level),
               "[ProxiRoute] \(level): \(message)")
    }

    /// The level of a line of the log of the app.
    ///
    /// The log of the app has three kinds of line and the levels of the log
    /// have five: an error is an error, a warning is a warning, and the rest
    /// is a line of info.
    static func level(of level: String) -> LogLevel {
        return LogLevel.level(of: level)
    }

    // The clock of the machine, and not the clock of the calendar.
    //
    // The wall clock can jump: the machine is put to sleep, the time of the
    // day is set by hand, the time of the day is taken from the network. A
    // measurement that is made with it can be wrong by the amount it jumped,
    // and a measurement that is wrong cannot be looked at afterwards.
    //
    // The time that only goes forward is the one that says how long
    // something took. It is the time of the machine since it was started,
    // and nothing can move it.
    enum MonotonicClock {

        /// The reading of the clock, in nanoseconds.
        static func now() -> UInt64 {
            return DispatchTime.now().uptimeNanoseconds
        }

        /// How many milliseconds have passed since a reading of the clock.
        static func milliseconds(since start: UInt64) -> Int {
            return MonotonicClock.milliseconds(from: start, to: MonotonicClock.now())
        }

        /// How many milliseconds are between two readings of the clock.
        ///
        /// The clock only goes forward, so the second reading is never before
        /// the first one. A reading that is before the other one is a pair of
        /// readings that were taken in the wrong order, and it is said as
        /// zero: a number that cannot be right is not a number.
        static func milliseconds(from start: UInt64, to end: UInt64) -> Int {
            guard end >= start else { return 0 }
            return Int((end - start) / 1_000_000)
        }
    }

    // The four moments of one write, and the times between them.
    //
    // The time of a write is two times and not one. The time of the system is
    // the time from the moment the write was handed over to the moment its
    // answer came in, and the time of the app is the time from the moment the
    // answer was given to the main queue to the moment the main queue came
    // round to it. The number that was written down before this one - the
    // time of the write - is the sum of them, and a sum cannot be told
    // apart.
    //
    // It was measured on the twenty sixth of November 2026 on this machine:
    // a refusal of the system was written down as twelve thousand and twenty
    // nine milliseconds, and there was nothing in the log that said how much
    // of it was the system and how much of it was the app.
    //
    // The four moments are read with the clock that only goes forward: the
    // clock of the calendar can jump, and a measurement that is made with it
    // can be wrong by the amount it jumped.
    struct WriteTiming {

        /// The write was handed over to the system.
        var handedOverAt: UInt64

        /// The answer of the system came in.
        var answeredAt: UInt64

        /// The answer was given to the main queue.
        var dispatchedAt: UInt64

        /// The main queue came round to the answer.
        var inTheMainBlockAt: UInt64

        /// Whether the answer of the system came on the main thread.
        ///
        /// It can come on any thread, and the app says which one it was: a
        /// reader of the log has to know whether the answer was waiting for
        /// the main queue or not.
        var theCallbackWasOnTheMainThread: Bool

        init(handedOverAt: UInt64, answeredAt: UInt64, dispatchedAt: UInt64,
             inTheMainBlockAt: UInt64, theCallbackWasOnTheMainThread: Bool) {
            self.handedOverAt = handedOverAt
            self.answeredAt = answeredAt
            self.dispatchedAt = dispatchedAt
            self.inTheMainBlockAt = inTheMainBlockAt
            self.theCallbackWasOnTheMainThread = theCallbackWasOnTheMainThread
        }

        /// The time of the system: from the handover of the write to the
        /// answer of the system.
        ///
        /// It is the time of the api of the system, and it can hold the
        /// scheduling of the framework as well: the system can answer in
        /// time and the answer can wait for the thread of the framework
        /// before it is given to the app. That is why it is not called the
        /// time of the daemon of the system.
        func ofTheSystem() -> Int {
            return MonotonicClock.milliseconds(from: handedOverAt, to: answeredAt)
        }

        /// The time of the app: from the moment the answer was given to the
        /// main queue to the moment the main queue came round to it.
        ///
        /// It is the time the main queue was busy, and it is the part of the
        /// time of the write that the app is answerable for.
        func ofTheApp() -> Int {
            return MonotonicClock.milliseconds(from: dispatchedAt, to: inTheMainBlockAt)
        }

        /// The time between the answer of the system and the moment the
        /// answer was given to the main queue.
        func ofTheHandover() -> Int {
            return MonotonicClock.milliseconds(from: answeredAt, to: dispatchedAt)
        }

        /// The whole time: from the handover of the write to the moment the
        /// app wrote it down. It is the sum of the three times above.
        func ofTheWhole() -> Int {
            return MonotonicClock.milliseconds(from: handedOverAt, to: inTheMainBlockAt)
        }

        /// The line that is written down.
        ///
        /// The error is said with the domain and the code of it: "permission
        /// denied" on its own does not say who refused and why, and every
        /// refusal of the system of the network extensions says that.
        func theLine(of what: String, from whereFrom: String, theError: String?) -> String {
            var line = "the write of the entry of the dns proxy \(what) from \(whereFrom): "
            line += "the system took \(ofTheSystem()) ms to answer and the app came round to it \(ofTheApp()) ms later"
            line += " (the answer waited \(ofTheHandover()) ms for the main queue, and it came on the main thread: \(theCallbackWasOnTheMainThread ? "yes" : "no"))"
            if let theError {
                line += " [\(theError)]"
            }
            return line
        }
    }

    // The domain and the code of an error of the system.
    //
    // "permission denied" on its own does not say who refused and why: every
    // refusal of the system of the network extensions says that. The domain
    // and the code say which refusal it was, and the error that is under it
    // says what the system was doing when it refused.
    //
    // It was measured on the twenty sixth of November 2026 on this machine:
    // the system refused the write of the entry of the dns proxy with
    // "permission denied", eleven times in a row, and the log of the app said
    // the words and the number of milliseconds and nothing else. The pair of
    // the domain and the code was the one thing that said which refusal it
    // was, and it was not there.
    static func theDomainAndTheCode(of error: Error?) -> String {
        guard let error else { return "" }
        let ns = error as NSError
        var text = "domain: \(ns.domain), code: \(ns.code)"
        if let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += ", under: \(under.domain) \(under.code) \"\(under.localizedDescription)\""
        }
        return text
    }

    // The type of the line in the unified log.
    //
    // The level of the app is a word, and the log wants a number. A word that
    // is not one of the three the app uses is an ordinary line.
    private static func type(for level: String) -> OSLogType {
        switch level.uppercased() {
        case "ERROR": return .error
        case "FAULT": return .fault
        case "DEBUG": return .debug
        default: return .default
        }
    }
}
