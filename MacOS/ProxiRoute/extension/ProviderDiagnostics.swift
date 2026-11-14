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

    static func note(_ message: String, error: Bool = false) {
        os_log("%{public}@", log: osLog, type: error ? .error : .default, message)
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
    static func note(_ message: String, error: Bool = false, atMostEvery interval: TimeInterval, key: String) {
        guard shouldSay(key, every: interval) else { return }
        os_log("%{public}@", log: osLog, type: error ? .error : .default, message)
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
