import Foundation

// The identity of the table that the gateway is routing by.
//
// The table of the gateway lives in the memory of the app, and nothing could
// say what it holds: the helper only says whether the filter has the rules
// in place, and the rules of the preferences are another list - the table of
// the gateway may be the list of before, when a list was refused. A person
// who changes a rule and does not see the traffic of the terminals change
// has to be able to see which table is running.
//
// So the table is told as it is: how many rules it holds, and a number that
// says which table it is. The number is made out of the rules of the engine
// - the shape the gateway itself routes by - and both sides of a comparison
// make it the same way: the table of the gateway from the rules it holds,
// the list of the preferences through the same conversion the app makes
// before it hands a list over.
//
// It is not the identity of the list of the rules (that one is made out of
// the fields of the preferences, and the extension asks about that one):
// this one is about the table that is routing, and the two numbers are
// about two different things.
enum GatewayTableIdentity {

    /// The number of the table, out of the rules of the engine.
    static func identity(of rules: [EngineRule]) -> String {
        var text = ""
        for rule in rules {
            text += line(of: rule)
            text += "\n"
        }
        return number(of: text)
    }
    /// The one line a rule of the engine is written down as.
    ///
    /// Every piece is written with its length in front of it, and a list of
    /// pieces is written with how many there are before them: the hosts
    /// ["a;b"] and the hosts ["a", "b"] are two different rules, and they
    /// must not be written down as the same bytes.
    static func line(of rule: EngineRule) -> String {
        var pieces = [withItsLength(rule.action),
                      withItsLength(rule.protocolMode),
                      rule.hasProgram ? withItsLength("program") : withItsLength("no-program"),
                      rule.enabled ? withItsLength("on") : withItsLength("off"),
                      withItsLength(rule.hosts),
                      withItsLength(rule.ports)]
        // WP08: the client conditions are part of the table. A rule without
        // them writes the same line as before.
        if let match = rule.clientMatch, !match.isEmpty {
            pieces.append(withItsLength("client"))
            pieces.append(withItsLength(match.addresses))
            pieces.append(withItsLength(match.subnets))
            pieces.append(withItsLength(match.macs))
        }
        // WP13a: the outbound interface is part of the table when a rule
        // names one. A rule without one writes the same line as before.
        if let interface = rule.outboundInterface {
            pieces.append(withItsLength("interface"))
            pieces.append(withItsLength(interface))
        }
        return pieces.joined()
    }

    /// A piece of text with its length in front of it.
    ///
    /// The length is written in front of the text and the text follows it, so
    /// that the reader knows where the piece ends: two pieces that hold the
    /// separator of the others cannot be read as the same bytes.
    private static func withItsLength(_ piece: String) -> String {
        return "\(piece.utf8.count):\(piece)"
    }

    /// A list of pieces, with how many there are and the length of each.
    private static func withItsLength(_ pieces: [String]) -> String {
        var text = "\(pieces.count):"
        for piece in pieces {
            text += withItsLength(piece)
        }
        return text
    }

    /// The number the text is made into.
    ///
    /// It is the FNV-1a of the bytes of the text, the same one the identity
    /// of the list of the rules is made of.
    private static func number(of text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}
