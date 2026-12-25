import Foundation

// WP13a: the outbound network interface of one rule.
//
// A rule may name the interface its traffic has to leave through, the way
// the routing options name one for the whole machine. The rule wins when it
// names one and the global option is the answer when it does not. The two
// readers of a rule - the app and the extension - have to agree about that
// order, so the order lives here, in one place, with nothing of either side
// in it.
//
// The interface is a name like "en0" or a kind like "wifi" when the module
// of the preference is given to this check. A name that is empty or only
// spaces means that the rule does not choose an interface at all.
enum RuleInterface {

    // The normalized name of an interface, or nil when there is none.
    // Spaces around the name are not part of it.
    static func name(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // The interface that is really asked for: the rule's when it has one,
    // the global option's when it does not, and nothing when neither names
    // one (the system picks the route).
    struct Choice: Equatable {
        // the interface to bind, or nil when the system decides
        let name: String?
        // true when the rule named the interface: a rule that names an
        // interface is not silently sent out another way when it is gone
        let fromRule: Bool
    }

    static func choice(rule: String?, global: String) -> Choice {
        if let fromRule = name(rule) {
            return Choice(name: fromRule, fromRule: true)
        }
        if let fromGlobal = name(global) {
            return Choice(name: fromGlobal, fromRule: false)
        }
        return Choice(name: nil, fromRule: false)
    }

    // The key of the one line that says a rule's interface is not there.
    //
    // A rule that names an interface the machine does not have is a rule
    // that cannot work, and the line about it is said once: the key is the
    // same for every flow that asked for that interface, so the book of the
    // lines that were said keeps it to one.
    static func missingKey(_ interface: String) -> String {
        let name = self.name(interface) ?? interface
        return "rule-interface:\(name)"
    }

    // The line about an interface of a rule that is not there. It carries
    // the name of the interface only: no address, no credential, and no
    // name of a proxy.
    static func missingMessage(_ interface: String) -> String {
        let name = self.name(interface) ?? interface
        return "The outbound interface \(name) named by the rule is not there, the connection is refused"
    }

    // A name that a person can type into the rule editor. The empty text is
    // the system route and is allowed; a real interface name is at most 15
    // characters (IFNAMSIZ without the ending zero) and has no spaces.
    static func isValidName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        guard trimmed.count <= 15 else { return false }
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return trimmed.allSatisfy { allowed.contains($0) }
    }
}
