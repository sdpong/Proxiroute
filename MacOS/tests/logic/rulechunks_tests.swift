import Foundation

// The pieces a list of rules is sent in, and the identity of a list.
//
// The channel to the extension does not take a message of any size: a list
// that is big enough does not arrive at all, and the app is told that the
// rules did not go in while they are, in fact, running. So a list that does
// not fit in one message is cut into pieces that each fit in one, and the
// extension puts the pieces together and swaps the table in one step.
//
// The identity is what tells two lists apart. The number of the rules cannot:
// two different lists can have the same number of rules, and the app would
// think that its list is running while it is not.
//
// What is checked here:
//   - a list that fits in one message is one piece
//   - a list that does not fit is cut into pieces that each fit in one message
//   - the pieces hold every rule of the list, in the order of the list
//   - the size of a piece is the size of the message that carries it
//   - the same list always has the same identity
//   - two different lists do not have the same identity
//   - the identity does not depend on the order of the keys of a rule
//   - the rules of the preferences and the rules of the message have the same
//     identity: they are the same list
//   - a list of no rules has an identity of its own, and it is not the
//     identity of a list with rules in it

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("rule chunks tests:")

func aRule(_ name: String, hosts: String = "") -> [String: Any] {
    return ["processNames": name, "targetHosts": hosts, "targetPorts": "",
            "protocol": "TCP", "action": "DIRECT", "enabled": true]
}

// The size of a message, the way it goes on the wire.
func sizeOfMessage(_ message: [String: Any]) -> Int {
    guard let data = try? JSONSerialization.data(withJSONObject: message) else { return 0 }
    return data.count
}

// ---------------------------------------------------------------- a list that fits in one message

let small = [aRule("one"), aRule("two")]
let smallBytes = RuleChunks.wholeListBytes(rules: small, requestID: "r1")
check(smallBytes > 0, "the size of a message is measured")
check(smallBytes < 4096, "the list of two rules fits in one message")

let onePiece = RuleChunks.pieces(of: small, requestID: "r1", maxMessageBytes: 4096)
check(onePiece.count == 1, "a list that fits in one message is one piece")
check(onePiece.first?.rules.count == 2, "the piece holds the whole list")
check(onePiece.first?.index == 0, "the first piece is the piece number zero")

// ---------------------------------------------------------------- a list that does not fit

let many = (0..<40).map { aRule("rule \($0)", hosts: String(repeating: "host", count: 40)) }
let manyBytes = RuleChunks.wholeListBytes(rules: many, requestID: "r1")
check(manyBytes > 4096, "the list of forty rules does not fit in one message")

let pieces = RuleChunks.pieces(of: many, requestID: "r1", maxMessageBytes: 4096)
check(pieces.count > 1, "a list that does not fit is cut into pieces")
check(pieces.allSatisfy { $0.bytes <= 4096 }, "every piece fits in a message")
check(pieces.map { $0.index } == Array(0..<pieces.count), "the pieces are numbered in order")

let allOfThem = pieces.flatMap { $0.rules }
check(allOfThem.count == many.count, "the pieces hold every rule of the list")
check(RuleListIdentity.identity(of: allOfThem) == RuleListIdentity.identity(of: many),
      "the pieces hold the rules in the order of the list")

// The size of a piece is the size of the message that carries it: the number
// that is measured is the number of bytes that go on the wire.
var everyPieceFits = true
for piece in pieces {
    let message: [String: Any] = [
        "action": "setRulesPart",
        "rules": piece.rules,
        "index": piece.index,
        "total": pieces.count,
        "requestId": "r1"
    ]
    let realSize = sizeOfMessage(message)
    if realSize > piece.bytes { everyPieceFits = false }
    if realSize > 4096 { everyPieceFits = false }
}
check(everyPieceFits, "the message of every piece fits in the limit, and the size of the piece is not smaller than it")

// A rule that is bigger than the whole limit goes in a piece of its own: it
// cannot be made smaller, and a list that cannot go in at all is worse.
let oneHugeRule = [aRule("huge", hosts: String(repeating: "host", count: 2000))]
let piecesOfAHugeRule = RuleChunks.pieces(of: oneHugeRule, requestID: "r1", maxMessageBytes: 4096)
check(piecesOfAHugeRule.count == 1, "a rule that is too big on its own is a piece of its own")
check(piecesOfAHugeRule.first?.rules.count == 1, "the piece holds the rule that is too big")

// A list of no rules has no pieces.
check(RuleChunks.pieces(of: [], requestID: "r1", maxMessageBytes: 4096).isEmpty,
      "a list of no rules has no pieces")

// ---------------------------------------------------------------- the identity of a list

check(RuleListIdentity.identity(of: small) == RuleListIdentity.identity(of: small),
      "the same list has the same identity")
check(RuleListIdentity.identity(of: small) != RuleListIdentity.identity(of: [aRule("one"), aRule("three")]),
      "two different lists do not have the same identity")
check(RuleListIdentity.identity(of: small) != RuleListIdentity.identity(of: []),
      "a list with rules in it and a list without are not the same list")

// The order of the keys of a rule does not change the identity: the two sides
// do not write the keys in the same order.
let oneRule = aRule("one")
let oneRuleInAnotherOrder: [String: Any] = ["enabled": true, "action": "DIRECT",
                                             "protocol": "TCP", "targetPorts": "",
                                             "targetHosts": "", "processNames": "one"]
check(RuleListIdentity.identity(of: [oneRule]) == RuleListIdentity.identity(of: [oneRuleInAnotherOrder]),
      "the identity does not depend on the order of the keys of a rule")

// The rules of the preferences and the rules of the message are the same list:
// they have the same identity, and the extension can say which list it is
// running.
let inThePreferences: [String: Any] = ["processNames": "one", "targetHosts": "",
                                        "targetPorts": "", "protocol": "TCP",
                                        "action": "DIRECT", "enabled": true]
let inTheMessage: [String: Any] = ["processNames": "one", "targetHosts": "",
                                   "targetPorts": "", "ruleProtocol": "TCP",
                                   "ruleAction": "DIRECT", "enabled": true]
check(RuleListIdentity.identity(of: [inThePreferences]) == RuleListIdentity.identity(of: [inTheMessage]),
      "the rules of the preferences and the rules of the message have the same identity")

// The identity is a name and not the number of the rules: two lists with the
// same number of rules are not the same list.
let firstOfTwo = [aRule("one"), aRule("two")]
let secondOfTwo = [aRule("three"), aRule("four")]
check(firstOfTwo.count == secondOfTwo.count, "the two lists have the same number of rules")
check(RuleListIdentity.identity(of: firstOfTwo) != RuleListIdentity.identity(of: secondOfTwo),
      "two lists with the same number of rules do not have the same identity")
