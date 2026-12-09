import Foundation

// What became of the list of the rules that was given to the gateway.
//
// It is the answer of the moment the list was given, and nothing rewrites it
// afterwards. The gateway may come up or go down later, and that says nothing
// about this list: a list that was refused while the gateway was on may go in
// when the whole configuration is loaded again. The window would otherwise
// keep telling a person that the gateway "is still routing by the old list"
// while it has come up again with another one.
//
// What is said here is about this one list, and about the moment it was
// given:
//
//   - whether the gateway said that it was on at that moment. A gateway that
//     says that it is off is not a proof that no traffic was flowing: the
//     port may be waited on while the filter of the machine is not in place.
//   - whether the plane that carries the traffic took the list. It goes in
//     whole or not at all.
//   - whether the snapshot for the next start accepted the list. It says
//     that and nothing more: the gateway asks the app for its configuration
//     again every time it is about to come up, so this does not say which
//     table the next start will route by.
//
// Nothing here says that the traffic of the terminals of the network went by
// the new order. That is what the traffic of the terminals says, and not this.

// What the gateway could not take of a list of rules.
struct GatewayRulesTake: Equatable {
    // The actions of the rules that need a proxy or a chain the gateway was
    // not given. They go in when the whole set goes in with the gateway.
    var missing: [String] = []
    // The actions of the rules that name something the list of the app does
    // not have either: the rule is the one that is broken.
    var unknown: [String] = []
    // Whether the whole list can go in.
    var all: Bool { missing.isEmpty && unknown.isEmpty }
}

struct GatewayRulesChange: Equatable {
    enum Kind: Equatable {
        // The gateway was on, and the table the plane routes by is this list.
        // The connections that are open keep the route they were given; the
        // connections that come next are decided by this list.
        case theGatewayWasOnAndTookIt
        // The gateway was on, and the plane kept the table it was routing by:
        // the list goes in whole or not at all.
        case theGatewayWasOnAndKeptItsList
        // The gateway was not on. The list is saved, and the snapshot for the
        // next start accepted it.
        case savedAndTheSnapshotTookIt
        // The gateway was not on. The list is saved, and the snapshot for the
        // next start did not accept it: a rule names something the app itself
        // does not have, and the configuration that was in force stayed.
        case savedAndTheSnapshotRefusedIt
    }

    let kind: Kind
    // how many rules the list had
    let ruleCount: Int
    // the names of the answer that decided the kind: the broken rules first
    let unknown: [String]
    let missing: [String]
    // whether the gateway mode was on when the list was given. A list that was
    // given while the mode was off is not told about in the window: this
    // machine was not meant to be the gateway of the network at that moment.
    let theModeWasOn: Bool

    // The answer of the plane that carries the traffic, the answer about the
    // snapshot for the next start, and whether the gateway said that it was
    // on at that moment.
    //
    // The answer that decides the kind is the one whose names are kept: while
    // the gateway is on it is the plane that decides what is routed, and
    // while it is not on it is the snapshot that says whether this list could
    // be kept for the next start.
    static func of(taken: GatewayRulesTake,
                   forTheNextStart: GatewayRulesTake,
                   theGatewayWasOn: Bool,
                   theModeWasOn: Bool,
                   ruleCount: Int) -> GatewayRulesChange {
        let deciding = theGatewayWasOn ? taken : forTheNextStart
        let kind: Kind
        if theGatewayWasOn {
            kind = taken.all ? .theGatewayWasOnAndTookIt : .theGatewayWasOnAndKeptItsList
        } else {
            kind = forTheNextStart.all ? .savedAndTheSnapshotTookIt : .savedAndTheSnapshotRefusedIt
        }
        return GatewayRulesChange(kind: kind,
                                  ruleCount: ruleCount,
                                  unknown: deciding.unknown,
                                  missing: deciding.missing,
                                  theModeWasOn: theModeWasOn)
    }
}
