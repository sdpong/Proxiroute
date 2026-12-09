import Foundation

// The levels of the log.
//
// Five of them, and they are a line and not a number: the line says how
// much of the log is let through.
//
// error    something went wrong and the person has to know about it
// warning  something went wrong and was dealt with
// notice   something happened that changes the state of the program
// info     what the program is doing right now
// debug    everything, including the lines that are of use only to the
//          person who is looking for one thing
//
// The order is the order of the volume: a level lets through every level
// that is not quieter than itself. So debug lets through everything, and
// error lets through nothing but the errors.
//
// The two sides of the program use the same levels: the app chooses the
// level of the log and hands it to the extension, and the extension writes
// what is above it.
enum LogLevel: Int, Comparable, CaseIterable {
    case error = 0
    case warning = 1
    case notice = 2
    case info = 3
    case debug = 4

    static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        return lhs.rawValue < rhs.rawValue
    }

    // Is a line of this level written at this level of the log?
    //
    // The level of the log is the quietest line that is written, so a line
    // is written when it is not quieter than the level of the log.
    //
    // The debug level holds every level, the debug lines included: at debug
    // everything is written.
    func isWritten(at threshold: LogLevel) -> Bool {
        return self <= threshold
    }

    // The name of the level.
    //
    // It is the name that is written down and the name that is handed over
    // from the app to the extension, so it has to be the same on both sides
    // and it has to survive a trip through a file.
    var name: String {
        switch self {
        case .error: return "error"
        case .warning: return "warning"
        case .notice: return "notice"
        case .info: return "info"
        case .debug: return "debug"
        }
    }

    // The level of a name.
    //
    // nil when the name is not the name of a level: a level that is not
    // known is not used, and the caller decides what to do about it.
    static func level(named name: String) -> LogLevel? {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for level in LogLevel.allCases where level.name == lower { return level }
        return nil
    }

    // The level of a number, as it is written in a configuration.
    //
    // nil when the number is not the number of a level.
    static func level(raw: Int) -> LogLevel? {
        return LogLevel(rawValue: raw)
    }

    // The level of a line of the log of the app.
    //
    // The log of the app has three kinds of line and the levels of the log
    // have five: an error is an error, a warning is a warning, and the rest
    // is a line of info.
    //
    // It is in one place, because the app and the extension both write lines
    // with these three words, and two places that say the same thing in two
    // ways are two rules.
    static func level(of text: String) -> LogLevel {
        switch text {
        case "ERROR": return .error
        case "WARN": return .warning
        default: return .info
        }
    }
}
