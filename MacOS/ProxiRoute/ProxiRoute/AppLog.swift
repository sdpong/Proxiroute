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

    /// Writes one line.
    ///
    /// The level is the one the log of the app uses: "INFO", "WARN" or
    /// "ERROR". It decides how the line is seen in the unified log: an error
    /// is red there, and the others are not.
    static func write(_ message: String, level: String = "INFO") {
        os_log("%{public}@", log: osLog, type: type(for: level),
               "[ProxiRoute] \(level): \(message)")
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
