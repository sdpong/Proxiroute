import Foundation
import NetworkExtension
import os.log

// Why the extension started or stopped, written where it can be found afterwards.
//
// The extension used to log nothing about its own life cycle, so when macOS started it and stopped it
// again within milliseconds (issue #282) there was no way to tell why. Every line goes to the unified
// log (Console.app, or `log show --predicate 'subsystem == "com.sdpong.proxiroute.extension"'`).
// Never put credentials, host names or other traffic details in a message here.
enum ProviderDiagnostics {
    private static let osLog = OSLog(subsystem: "com.sdpong.proxiroute.extension", category: "provider")

    // The level of the log: the quietest line that is written.
    //
    // The app chooses it and hands it over with the configuration of the
    // provider, so the level is the one the person chose and not the one the
    // build was made with.
    //
    // The level is written down where it can be found afterwards: a log that
    // says nothing about the level it was written at cannot be read.
    private static let levelLock = NSLock()
    private static var currentLevel = LogLevel.info

    // The level of the log right now.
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

    // Takes the level out of what the app handed over.
    //
    // The app chooses the level of the log and hands it over with the
    // configuration of the provider. It is not a message: a message does not
    // arrive at a build that is not signed by a developer, and the level of
    // the log has to work there as well.
    //
    // A configuration without a level, or with a level that is not known, is
    // left alone: the level that is in force stays the one that was there.
    static func takeLevel(from options: [String: Any]?) {
        guard let options,
              let name = options["logLevel"] as? String,
              let level = LogLevel.level(named: name) else { return }
        theLevel = level
    }

    // A line that the app reads.
    //
    // The state of the provider is how the extension and the app talk to
    // each other: the app reads it out of the log, because a build that is
    // not signed by a developer gets no message through to its own
    // extension.
    //
    // So it is not a line of the log and it is not held back by the level of
    // the log: the window of the dns proxy would be empty without it, and an
    // empty window says nothing about the state of the proxy.
    //
    // It is written as the default kind of the log of the system, because it
    // is a state and not a failure.
    static func noteTheState(_ message: String) {
        os_log("%{public}@", log: osLog, type: .default, message)
    }

    // The level that the log is written at.
    //
    // A log that says nothing about the level it was written at cannot be
    // read: the person has to know how much of it was left out to say that
    // the log is quiet.
    //
    // So this line does not go through the level of the log. At the level of
    // the error it is the only line that says what the level is, and a log
    // of errors that cannot say what it leaves out is a log that cannot be
    // read either.
    static func noteTheLevel() {
        let message = "the level of the log: \(theLevel.name)"
        os_log("%{public}@", log: osLog, type: .default, message)
    }

    // A line, its level, and the name it is about.
    //
    // The level is not a default and not an option: every line says what it
    // is. A line that does not say what it is is a line that nobody can
    // leave out when the log is too loud.
    //
    // The name is the name of the app's own question. The app asks the proxy
    // questions about itself, to find out whether the proxy is there: a name
    // that is new every time, under a domain that never resolves. Those
    // questions are answered - the app is measuring the proxy with them - and
    // every one of them was written in the log. Measured on this machine on
    // the second of December 2026: forty two thousand five hundred and forty
    // nine lines in twenty four hours, and almost every one of them the same
    // sentence about a name that only the app knows the meaning of.
    //
    // So a line about such a name is not written. The name is given to the
    // line and is not looked for in it: the name is written in many ways,
    // and a line that is not about a name of ours must not be lost because
    // the name happens to be somewhere in it.
    //
    // The whole line goes and not only the name: a line that says "a name
    // of our own was answered" says nothing about the machine either, and
    // there is one of them for every question the app asks.
    //
    // The gates are in this order: the level first, then the name, then the
    // table of the lines that were said. A line that is not to be written
    // does not take a place in the table either.
    static func note(_ message: @autoclosure () -> String, level: LogLevel, about name: String? = nil) {
        guard level.isWritten(at: ProviderDiagnostics.theLevel) else { return }
        guard !OwnQuestions.isOurs(name) else { return }
        os_log("%{public}@", log: osLog, type: type(of: level), message())
    }

    // A line that is not written every time.
    //
    // Some of the things the extension says happen over and over: the names
    // that no resolver answers are asked again and again, because the
    // responder of the local network asks for the names of the network every
    // few seconds, and a resolver outside never answers them. A line for
    // every attempt fills the log with the same sentence.
    //
    // Writing to the log is not free. It costs the extension a part of its
    // time, and it costs the app a part of its own, because the app follows
    // the log and reads every line of it.
    //
    // So a line that says the same thing over and over is only written once
    // in a while. The keys of the lines that were said are kept, and there
    // are not many of them: the old ones are dropped when the table is full.
    //
    // The gates are in this order: the level first, then the name, then the
    // table of the lines that were said. A line that is not to be written
    // does not take a place in the table either.
    static func note(_ message: @autoclosure () -> String, level: LogLevel, about name: String? = nil,
                     atMostEvery interval: TimeInterval, key: String) {
        guard level.isWritten(at: ProviderDiagnostics.theLevel) else { return }
        guard !OwnQuestions.isOurs(name) else { return }
        guard shouldSay(key, every: interval) else { return }
        os_log("%{public}@", log: osLog, type: type(of: level), message())
    }

    // The kind of the line in the log of the system.
    //
    // The log of the system has four kinds and not five: an error, a fault,
    // a default and a debug.
    //
    // A warning is written as a fault, because a warning that cannot be seen
    // is a warning that is not there. A notice and a line of info are both
    // written as the default kind: the kind of the system says how a line is
    // seen, and the level of the program says how much of the log is written
    // down at all.
    private static func type(of level: LogLevel) -> OSLogType {
        switch level {
        case .error: return .error
        case .warning: return .fault
        case .notice: return .default
        case .info: return .default
        case .debug: return .debug
        }
    }

    private static let rateLock = NSLock()
    private static var lastSaid: [String: TimeInterval] = [:]
    private static let maxSaidKeys = 64

    private static func shouldSay(_ key: String, every interval: TimeInterval) -> Bool {
        rateLock.lock()
        defer { rateLock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastSaid[key], now - last < interval { return false }
        if lastSaid.count >= maxSaidKeys {
            // the keys that are old enough are of no use any more
            lastSaid = lastSaid.filter { now - $0.value < interval }
            if lastSaid.count >= maxSaidKeys { lastSaid.removeAll(keepingCapacity: true) }
        }
        lastSaid[key] = now
        return true
    }

    // NEProviderStopReason, spelled out. The raw values are used so a reason newer than this build
    // still prints its number.
    private static let reasons: [Int: String] = [
        0: "none",
        1: "stopped by the user",
        2: "the provider failed",
        3: "no network available",
        4: "the network changed and could not be recovered",
        5: "the provider was disabled",
        6: "authentication was cancelled",
        7: "the configuration failed",
        8: "idle timeout",
        9: "the configuration was disabled",
        10: "the configuration was removed",
        11: "replaced by another configuration",
        12: "the user logged out",
        13: "the user was switched",
        14: "the connection failed",
        15: "the Mac went to sleep",
        16: "the app was updated",
        17: "internal error",
    ]

    static func text(for reason: NEProviderStopReason) -> String {
        let raw = reason.rawValue
        return "\(reasons[raw] ?? "unknown reason") (\(raw))"
    }
}
