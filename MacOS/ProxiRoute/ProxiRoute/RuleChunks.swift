import Foundation

// The pieces a list of rules is sent in.
//
// The channel to the extension does not take a message of any size: a list
// of rules that is big enough does not arrive at all - the extension never
// sees it, and the app is told that the rules did not go in while they are,
// in fact, running. The message that did not arrive also takes the channel
// with it: the small messages that come after it do not arrive either.
//
// So a list that does not fit in one message is cut into pieces that each
// fit in one, and the extension puts the pieces together and swaps the table
// in one step when the last one arrives. The table is never empty that way,
// and never half a list.
//
// The size of a piece is measured the way the message is built, so that the
// number here is the number of bytes that go on the wire - and not a guess
// about it.
enum RuleChunks {

    /// One piece of a list of rules.
    struct Piece {
        /// Its place in the list, starting at zero.
        let index: Int
        /// The rules in it.
        let rules: [[String: Any]]
        /// How many bytes the message that carries it is.
        let bytes: Int
    }

    /// The biggest a message to the extension may be.
    ///
    /// The number was measured, and not guessed: a message of fifteen
    /// kilobytes does not arrive, and the one before it takes the channel
    /// with it. The number is read from the preferences, so that it can be
    /// measured again with a new list of rules without building a new
    /// program - the measurement of the round 113 is in the report.
    static func maxMessageBytes() -> Int {
        let fromPreferences = UserDefaults.standard.integer(forKey: "proxyRuleMessageBytes")
        return fromPreferences > 0 ? fromPreferences : 4096
    }

    /// The size of the message that carries the whole list.
    ///
    /// - Parameters:
    ///   - rules: the list, in the shape the extension reads it.
    ///   - requestID: the number of the request, which goes into the message
    ///     and is therefore part of its size.
    static func wholeListBytes(rules: [[String: Any]], requestID: String) -> Int {
        let message: [String: Any] = [
            "action": "setRules",
            "rules": rules,
            "requestId": requestID
        ]
        return bytes(of: message)
    }

    /// The pieces the list is sent in.
    ///
    /// A rule that is bigger than the whole budget goes in a piece of its
    /// own: it cannot be made smaller, and a list that cannot go in at all
    /// is worse than a message that is too big.
    ///
    /// - Parameters:
    ///   - rules: the list, in the shape the extension reads it.
    ///   - requestID: the number of the request, which goes into every piece
    ///     and is therefore part of the size of every piece.
    ///   - maxMessageBytes: the biggest a message may be.
    static func pieces(of rules: [[String: Any]],
                       requestID: String,
                       maxMessageBytes: Int) -> [Piece] {
        guard !rules.isEmpty else { return [] }
        // The part of the message that is not the rules: the action, the
        // number of the request, the number of the piece and the number of
        // the pieces. The two numbers are not known before the list is cut,
        // so the room they take is reserved here - with numbers that are
        // longer than any of them can be. The message is therefore never
        // bigger than it is allowed to be.
        let overhead = wrapperBytes(requestID: requestID)
        let room = max(1, maxMessageBytes - overhead)
        var pieces: [Piece] = []
        var current: [[String: Any]] = []
        var currentBytes = 0
        for rule in rules {
            let ruleBytes = bytes(of: rule)
            // the rules of a list are written down with a comma between them
            let needed = current.isEmpty ? ruleBytes : currentBytes + 1 + ruleBytes
            if !current.isEmpty && needed > room {
                pieces.append(Piece(index: pieces.count, rules: current, bytes: overhead + currentBytes))
                current = []
                currentBytes = 0
            }
            if current.isEmpty {
                current = [rule]
                currentBytes = ruleBytes
            } else {
                current.append(rule)
                currentBytes += 1 + ruleBytes
            }
        }
        if !current.isEmpty {
            pieces.append(Piece(index: pieces.count, rules: current, bytes: overhead + currentBytes))
        }
        return pieces
    }

    /// The size of the message that carries a piece, without any rules in it.
    private static func wrapperBytes(requestID: String) -> Int {
        let empty: [String: Any] = [
            "action": "setRulesPart",
            "rules": [[String: Any]](),
            "total": 999999,
            "index": 999999,
            "requestId": requestID
        ]
        return bytes(of: empty)
    }

    /// The size of an object in bytes, the way it goes on the wire.
    private static func bytes(of object: Any) -> Int {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return 0 }
        return data.count
    }
}
