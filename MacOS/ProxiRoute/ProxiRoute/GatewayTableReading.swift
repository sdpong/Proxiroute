import Foundation

// The rule table of the gateway, and the list of the preferences.
//
// The table of the gateway lives in the memory of the app, and nothing of
// the protocol can say what it holds: the helper only says whether the
// filter has the rules in place, and the rules of the preferences are
// another list - the table of the gateway may be the list of before, when a
// list was refused. A person who changes a rule and does not see the traffic
// of the terminals change has to be able to see which table is there.
//
// So the two are told here, in the shape they can be compared in: the number
// of the rules and the number of the table. The number of the table is made
// out of the rules of the engine - the shape the gateway itself routes by -
// and both sides of a comparison make it the same way.
//
// The state of the gateway and the list of the preferences are two different
// things, and they are told apart here: a list of the preferences that
// cannot be read says nothing about the gateway, and a gateway that was
// never given its whole configuration says nothing about the list of the
// preferences.
//
// The state that is told is the state the controller records. It is written
// down when the helper answers, and it is not asked again by a reading of
// the table: so the words of the state say what is recorded, and not that
// the gateway is running now.
//
// The reading is made of parts and not of sentences, and the sentences are
// made of the parts elsewhere: the parts say what was found, and the words
// that say it are a thing of the window.
enum GatewayTableReading {

    // What the controller records about the gateway.
    enum State: String {
        // the plane was never given its whole configuration
        case notConfigured
        // the plane holds a configuration and the controller records the
        // gateway as not running
        case notRunning
        // the controller records the gateway as running
        case running
    }

    // The number of a table of rules: how many rules there are, and which
    // table it is.
    struct Table: Hashable {
        let count: Int
        let identity: String
    }

    // One thing that was found.
    enum Part: Hashable {
        // the state the controller records
        case state(State)
        // the table the plane holds
        case theTable(Table)
        // the list of the preferences
        case theList(Table)
        // the list of the preferences cannot be read
        case theListCannotBeRead
        // the two have the same number of rules and the same table number
        case theSameCountAndIdentity
        // the two do not have the same number of rules and the same table
        // number
        case anotherCountOrIdentity
    }

    // The reading of the two tables.
    //
    // The state comes from the controller alone and the list of the
    // preferences comes from the preferences alone: a list that cannot be
    // read does not make the gateway unconfigured, and a gateway that was
    // never configured does not make the list unreadable.
    //
    // The rules of the preferences are given as they are, in the shape of the
    // engine, and nil when they cannot be read at all. An empty list is not
    // a list that cannot be read: the two are told apart, or a list that is
    // not there would look like a list that is empty and would match a table
    // that is empty.
    //
    // The two tables are compared only when the controller records the
    // gateway as running. A table of a gateway that is recorded as not
    // running is not compared: a comparison said about it would be said
    // about a table that is not the one the terminals go by.
    static func theParts(isConfigured: Bool,
                          isRunning: Bool,
                          tableCount: Int,
                          tableIdentity: String,
                          theRulesOfThePreferences: [EngineRule]?) -> [Part] {
        // The configuration comes first: a plane that was never given its
        // whole configuration is not said to be waiting for a gateway, and
        // the state of the gateway is not said to be running either.
        let state: State = !isConfigured ? .notConfigured : (isRunning ? .running : .notRunning)
        let theTable = Table(count: tableCount, identity: tableIdentity)
        var parts: [Part] = [.state(state), .theTable(theTable)]
        guard let theRules = theRulesOfThePreferences else {
            parts.append(.theListCannotBeRead)
            return parts
        }
        let theList = Table(count: theRules.count, identity: GatewayTableIdentity.identity(of: theRules))
        parts.append(.theList(theList))
        if state == .running {
            parts.append(theList == theTable ? .theSameCountAndIdentity : .anotherCountOrIdentity)
        }
        return parts
    }

    // The sentence of one part, in the language of the app.
    static func theText(of part: Part) -> String {
        switch part {
        case .state(.notConfigured):
            return L10n.t("The plane of the gateway has not been given its whole configuration yet, so the table it will route by is not known.")
        case .state(.notRunning):
            return L10n.t("At the time of the query, the state the controller records for the gateway is: not running.")
        case .state(.running):
            return L10n.t("At the time of the query, the state the controller records for the gateway is: running. It is a recorded state, and this query did not ask the helper again.")
        case .theTable(let table):
            return L10n.f("The table of the plane holds %@ rule(s) (the table is %@).", "\(table.count)", table.identity)
        case .theList(let list):
            return L10n.f("The list of the preferences holds %@ rule(s) (the list is %@).", "\(list.count)", list.identity)
        case .theListCannotBeRead:
            return L10n.t("The list of the rules in the preferences cannot be read, so the two cannot be compared. The state of the gateway and the table of the plane are told above.")
        case .theSameCountAndIdentity:
            return L10n.t("The table of the plane and the list of the preferences have the same number of rules and the same table number, in the shape of the engine rules. It does not say that the traffic of a terminal went by them.")
        case .anotherCountOrIdentity:
            return L10n.t("The table of the plane and the list of the preferences do not have the same number of rules and the same table number, in the shape of the engine rules.")
        }
    }
}
