import Foundation

// The identity of a list of rules.
//
// The app and the extension have to be able to say the same thing about the
// table that is running: the app asks for a list, and the extension has one.
// The number of the rules is not enough to tell two lists apart - two
// different lists can have the same number of rules, and the app would think
// that its list is the one that is running while it is not.
//
// So the list is written down in one way that both of them make the same,
// and a number is made out of it. The same list always has the same number,
// and two different lists do not have the same one.
//
// The number is not a secret and it does not hide anything: it says "this is
// the same list", and the rules themselves are not in it.
//
// It is here, in the folder of the sources that both of them have, because
// the two sides have to make the same number out of the same list. A copy of
// this file on each side would drift, and the day it drifted the app would
// say that its list is not the one that is running while it is.
enum RuleListIdentity {

    /// The identity of a list of rules.
    ///
    /// The list is the one in the shape the extension reads it, so that both
    /// sides make the number out of the same thing.
    static func identity(of rules: [[String: Any]]) -> String {
        var text = ""
        for rule in rules {
            text += line(of: rule)
            text += "\n"
        }
        return number(of: text)
    }

    /// The one line that a rule is written down as.
    ///
    /// The fields are read in the same order on both sides, and a field that
    /// is not there is the same as a field that is empty: two sides that
    /// disagree about a missing field would make two different numbers out of
    /// the same rule.
    ///
    /// The field of the protocol and the field of the action are read under
    /// both of their names, because the rules of the preferences and the
    /// rules of the message do not use the same one.
    static func line(of rule: [String: Any]) -> String {
        let processNames = rule["processNames"] as? String ?? ""
        let targetHosts = rule["targetHosts"] as? String ?? ""
        let targetPorts = rule["targetPorts"] as? String ?? ""
        let ruleProtocol = rule["protocol"] as? String ?? (rule["ruleProtocol"] as? String ?? "BOTH")
        let action = rule["action"] as? String ?? (rule["ruleAction"] as? String ?? "DIRECT")
        let enabled = rule["enabled"] as? Bool ?? true
        var pieces = [processNames, targetHosts, targetPorts, ruleProtocol, action,
                      enabled ? "on" : "off"]
        // WP08: the client conditions of a rule are part of the rule. A rule
        // without them writes the same line as before.
        if let clientMatch = clientMatch(of: rule["clientMatch"]) {
            pieces.append(clientMatch)
        }
        // WP13a: the outbound interface of a rule is part of it the same way.
        // A rule without one writes the same line as before.
        if let outboundInterface = RuleInterface.name(rule["outboundInterface"] as? String) {
            pieces.append("i:" + outboundInterface)
        }
        return pieces.joined(separator: "\u{1}")
    }

    /// The client conditions of a rule in one piece, or nothing when the rule
    /// has none. The keys of the object do not matter; the order of the
    /// entries does, the same as the order of the hosts of a rule.
    private static func clientMatch(of value: Any?) -> String? {
        guard let dict = value as? [String: Any] else { return nil }
        func list(_ any: Any?) -> [String] {
            if let strings = any as? [String] { return strings }
            if let items = any as? [Any] { return items.compactMap { $0 as? String } }
            return []
        }
        let addresses = list(dict["addresses"])
        let subnets = list(dict["subnets"])
        let macs = list(dict["macs"])
        if addresses.isEmpty && subnets.isEmpty && macs.isEmpty { return nil }
        return "m:" + [addresses.joined(separator: ","),
                       subnets.joined(separator: ","),
                       macs.joined(separator: ",")].joined(separator: "|")
    }

    /// The number that the text is made into.
    ///
    /// It is the FNV-1a of the bytes of the text. Two different lists make
    /// two different numbers with it, and the chance that two different lists
    /// make the same number is about one in eighteen thousand million - which
    /// is small enough for the question it is asked here: "is the table that
    /// is running the list that was asked for".
    private static func number(of text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}
