import Foundation

// The rules of the preferences, in the shape the engine reads them.
//
// The list of the rules lives in the preferences as a list of dictionaries,
// and the engine reads a list of rules. The conversion is here and not in the
// window, because the window asks for the rules of the gateway and has to be
// able to tell a list that cannot be read from a list that is empty.
//
// A list that cannot be read is not a list of zero rules: a key that is not
// there and a key that holds something else are two things that are not a
// list, and an empty list is a list of zero rules. The three are told apart
// here, so that a question about the table of the gateway can say that the
// two cannot be compared instead of saying that the list is empty.
enum EngineRulesFromPreferences {

    // The rules of a list of the preferences, in the shape the engine needs.
    //
    // A rule that names a program is about the traffic of this machine and
    // not about the traffic of a client of the network: only the fact that it
    // names one is kept, and the name itself is not.
    static func rules(of dicts: [[String: Any]]) -> [EngineRule] {
        return dicts.map { dict in
            let programs = (dict["processNames"] as? String ?? "")
            let programNames = programs
                .components(separatedBy: listSeparators).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let hosts = entries(of: dict["targetHosts"] as? String ?? "",
                                separators: hostListSeparators)
            let ports = entries(of: dict["targetPorts"] as? String ?? "",
                                separators: listSeparators)
            return EngineRule(action: dict["action"] as? String ?? "DIRECT",
                              hosts: hosts, ports: ports,
                              hasProgram: namesOneProgram(written: programs, names: programNames),
                              enabled: dict["enabled"] as? Bool ?? true,
                              protocolMode: dict["protocol"] as? String ?? "BOTH",
                              clientMatch: RuleClientMatchCodec.match(from: dict["clientMatch"]),
                              outboundInterface: RuleInterface.name(dict["outboundInterface"] as? String))
        }
    }

    // The characters that separate the entries of a list of a rule.
    //
    // The extension cuts the program names and the ports with these two and
    // with the comma, and so do the engines of Linux and of Windows. A list
    // that is cut with only the semicolon reads "Safari,Chrome" as one name
    // instead of two, and reads "80,443" as one port instead of two, and the
    // two readers of one rule have to agree about it.
    //
    // The ports are the list where this matters most: the window writes the
    // ports of a rule as they are typed, so a person who writes "80,443" gets
    // a rule that the extension reads as two ports and that the engine read
    // as one piece that is not a port at all - and a rule that is about no
    // port at all holds nothing.
    //
    // The hosts are not cut this way: the extension cuts them with the
    // semicolon only, and the two readers of the hosts have to agree about
    // that too.
    private static let listSeparators: CharacterSet = CharacterSet(charactersIn: ";,")

    // The characters that separate the entries of the list of the hosts.
    //
    // The hosts are cut with the semicolon only, because that is what the
    // extension does with them, and a host name may hold a comma - the
    // ports and the program names may not.
    private static let hostListSeparators: CharacterSet = CharacterSet(charactersIn: ";")

    // The entries of a list that was written down.
    //
    // A list that was not written down at all is a list with no condition in
    // it: an empty list of the hosts is a rule about every host, and an empty
    // list of the ports is a rule about every port.
    //
    // A list that was written down and holds nothing but separators is a
    // different thing: the condition is there, and it holds nothing. The
    // extension reads it that way - a rule whose hosts are ";" matches no
    // host at all, and a rule whose ports are "," matches no port at all -
    // and so do the engines of Linux and of Windows.
    //
    // The engine used to read it the other way round: the empty pieces were
    // skipped and the list came out empty, and an empty list is a rule with
    // no condition in it. So the same rule was about every host on this side
    // and about no host on the other side, and a rule that was written to
    // hold nothing held everything on the network.
    //
    // The empty piece is kept as the one entry of the list in that case: a
    // list with one entry is a list with a condition in it, and an empty
    // entry matches no host and no port.
    //
    // The empty string is the only thing that means "no condition". A string
    // of spaces is a list that was written down and holds nothing, and the
    // extension does not trim it away either: it reads " " as a condition
    // that holds nothing, and so does the engine now.
    private static func entries(of written: String, separators: CharacterSet) -> [String] {
        let pieces = written.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !pieces.isEmpty { return pieces }
        // nothing was written down: no condition at all
        if written.isEmpty { return [] }
        // something was written down and it holds no entry: a condition that
        // holds nothing
        return [""]
    }

    // Whether a list of program names names one program.
    //
    // The empty list names no program: the rule is about every program, and so
    // it is about the traffic of the network too.
    //
    // A list that holds the star names no program either. The star is what the
    // window writes when the person does not narrow the rule down to a
    // program, and the extension has always read it that way: a rule with a
    // star in it is not about one program, and the traffic of the network goes
    // through it. The engines of Linux and of Windows read the star the same
    // way, and so does the list of the names: a star in the list of the
    // programs makes the whole rule about every program.
    //
    // A list that holds nothing but separators still names a program. The
    // empty pieces are skipped when the names are read, and a list that is
    // left empty that way is a filter that matches no program at all - which
    // is not the same thing as a rule that is about every program. The
    // extension says so too, and it says so because a list like "Safari;"
    // used to match every process, when the empty piece after the semicolon
    // was read as a wildcard.
    //
    // This used to be read the other way round here, and the two readers of
    // one rule then answered differently: the extension took the traffic of
    // the machine through the rule, and the gateway skipped the same rule as
    // one that is about a program, so the traffic of the network went out
    // directly instead. A rule that is written once has to mean one thing,
    // whichever door the traffic comes in through.
    private static func namesOneProgram(written: String, names: [String]) -> Bool {
        if written.isEmpty || written == "*" { return false }
        for name in names where !name.isEmpty {
            if name == "*" { return false }
        }
        return true
    }

    // The rules of the preferences of a store, or nil when the list of the
    // rules cannot be read at all.
    //
    // The key is asked for as the object it is and not as an array: a key that
    // is not there is nothing, and a key that holds something that is not a
    // list of dictionaries is nothing too, and the two are not the same thing
    // as a key that holds an empty list.
    static func theRules(in defaults: UserDefaults, key: String) -> [EngineRule]? {
        guard let dicts = defaults.object(forKey: key) as? [[String: Any]] else { return nil }
        return rules(of: dicts)
    }
}

// WP08: the client conditions of a rule in the shape of the preferences and
// of the message.
//
// The profile contract names the keys addresses, subnets and macs. A missing
// or empty object means that the rule is about every client. The same keys
// are read here and written back by the rules window and by the payload that
// goes to the extension, so that all three readers agree on the shape.
enum RuleClientMatchCodec {

    // The client conditions out of a dictionary, or nothing when there are
    // none. The entries of the three lists are kept as written; the matching
    // normalizes them.
    static func match(from raw: Any?) -> ProfileSchema.RuleClientMatch? {
        guard let dict = raw as? [String: Any] else { return nil }
        let addresses = list(dict["addresses"])
        let subnets = list(dict["subnets"])
        let macs = list(dict["macs"])
        let match = ProfileSchema.RuleClientMatch(addresses: addresses, subnets: subnets, macs: macs)
        return match.isEmpty ? nil : match
    }

    // The client conditions as a dictionary, or nothing when there are none.
    static func dictionary(_ match: ProfileSchema.RuleClientMatch?) -> [String: Any]? {
        guard let match, !match.isEmpty else { return nil }
        return ["addresses": match.addresses, "subnets": match.subnets, "macs": match.macs]
    }

    // The entries of a text field: separated by commas, semicolons or lines.
    static func parseList(_ text: String) -> [String] {
        return text.components(separatedBy: CharacterSet(charactersIn: ",;\n\r"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    // The text of a list of entries, one per line.
    static func text(_ values: [String]) -> String {
        return values.joined(separator: "\n")
    }

    private static func list(_ raw: Any?) -> [String] {
        if let strings = raw as? [String] {
            return strings.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if let items = raw as? [Any] {
            return items.compactMap { $0 as? String }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return []
    }
}
