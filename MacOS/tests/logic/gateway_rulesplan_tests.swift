import Foundation

// Which rules the helper puts back when the machine took them away.
//
// The helper remembers the rules the gateway was turned on with, and it puts
// them back when the machine takes them away. Those rules name the address
// this machine had at that moment: when the card has been given another
// address, putting them back sends the traffic of the clients to a place
// where nobody waits.
//
// These are the parts of it that can be checked without a filter and without
// a root.
//
// Compiled as main.swift by run.sh.

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

// The rules of the gateway, made for one address.
func facts(armedAddress: String = "192.168.2.39",
           armedSubnet: String = "192.168.2.0/24",
           cardAddresses: [String] = ["192.168.2.39"],
           cardSubnet: String = "192.168.2.0/24",
           appAddress: String? = "192.168.2.39") -> GatewayRulesPlan.Facts {
    return GatewayRulesPlan.Facts(armedAddress: armedAddress,
                                  armedSubnet: armedSubnet,
                                  cardAddresses: cardAddresses,
                                  cardSubnet: cardSubnet,
                                  appAddress: appAddress)
}

print("gateway rules plan tests:")

// ---------------------------------------------------------------------------
// Nothing changed: the rules are put back as they are.
// ---------------------------------------------------------------------------

check("the rules are put back as they are when nothing changed",
      GatewayRulesPlan.decide(facts()) == .theArmedRules)

// ---------------------------------------------------------------------------
// The card has another address: the rules are made again.
// ---------------------------------------------------------------------------

let moved = facts(armedAddress: "192.168.2.39",
                  armedSubnet: "192.168.2.0/24",
                  cardAddresses: ["192.168.254.205"],
                  cardSubnet: "192.168.254.0/24",
                  appAddress: "192.168.254.205")

check("the rules are made again for the address the app is waiting on",
      GatewayRulesPlan.decide(moved) == .rulesFor(address: "192.168.254.205",
                                                   subnet: "192.168.254.0/24"))

// the app has moved, and the rules point at the address it has moved to
let appMoved = facts(armedAddress: "192.168.2.39",
                     armedSubnet: "192.168.2.0/24",
                     cardAddresses: ["192.168.254.205"],
                     cardSubnet: "192.168.254.0/24",
                     appAddress: "192.168.254.205")
check("the rules follow the app, not the memory of the helper",
      GatewayRulesPlan.decide(appMoved) == .rulesFor(address: "192.168.254.205",
                                                     subnet: "192.168.254.0/24"))

// the app is waiting on an address of another card: the rules of this card
// must not point there
let otherCard = facts(armedAddress: "192.168.2.39",
                       armedSubnet: "192.168.2.0/24",
                       cardAddresses: ["192.168.254.205"],
                       cardSubnet: "192.168.254.0/24",
                       appAddress: "10.0.0.5")
if case .nothing = GatewayRulesPlan.decide(otherCard) {
    check("the rules do not point at an address of another card", true)
} else {
    check("the rules do not point at an address of another card", false)
}

// ---------------------------------------------------------------------------
// Nobody is waiting: nothing is put back.
// ---------------------------------------------------------------------------

let nobody = facts(armedAddress: "192.168.2.39",
                    armedSubnet: "192.168.2.0/24",
                    cardAddresses: ["192.168.254.205"],
                    cardSubnet: "192.168.254.0/24",
                    appAddress: nil)
if case .nothing(let reason) = GatewayRulesPlan.decide(nobody) {
    check("nothing is put back when nobody is waiting", true)
    check("the reason says what is wrong", !reason.isEmpty)
} else {
    check("nothing is put back when nobody is waiting", false)
    check("the reason says what is wrong", false)
}

// the app is still waiting on the address of the past: those rules point at
// a place where nobody waits any more, so they are not put back either
let stale = facts(armedAddress: "192.168.2.39",
                   armedSubnet: "192.168.2.0/24",
                   cardAddresses: ["192.168.254.205"],
                   cardSubnet: "192.168.254.0/24",
                   appAddress: "192.168.2.39")
if case .nothing = GatewayRulesPlan.decide(stale) {
    check("the rules of an address that is not there any more are not put back", true)
} else {
    check("the rules of an address that is not there any more are not put back", false)
}

// ---------------------------------------------------------------------------
// The network of the clients changed.
// ---------------------------------------------------------------------------

let newSubnet = facts(armedAddress: "192.168.2.39",
                       armedSubnet: "192.168.2.0/24",
                       cardAddresses: ["192.168.2.39"],
                       cardSubnet: "192.168.2.0/16",
                       appAddress: "192.168.2.39")
check("the rules are made again when the network of the clients changed",
      GatewayRulesPlan.decide(newSubnet) == .rulesFor(address: "192.168.2.39",
                                                       subnet: "192.168.2.0/16"))

// a card that cannot say which network it is on keeps the network of the
// rules that are in place: a rule with an empty network takes in nothing
let cannotSay = facts(armedAddress: "192.168.2.39",
                       armedSubnet: "192.168.2.0/24",
                       cardAddresses: ["192.168.2.39"],
                       cardSubnet: "",
                       appAddress: "192.168.2.39")
check("a card that cannot say keeps the network of the rules",
      GatewayRulesPlan.decide(cannotSay) == .theArmedRules)

// ---------------------------------------------------------------------------
// The helper really uses the plan.
// ---------------------------------------------------------------------------

// A line that calls something, and not a line that talks about it.
func callsIt(_ source: String, _ call: String) -> Bool {
    for line in source.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        if trimmed.contains(call) { return true }
    }
    return false
}

let helperDir = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
let helperSource = (try? String(contentsOfFile: helperDir + "/GatewayHelper.swift",
                                 encoding: .utf8)) ?? ""
let networkSource = (try? String(contentsOfFile: helperDir + "/GatewayNetwork.swift",
                                 encoding: .utf8)) ?? ""
check("the source of the helper is there", !helperSource.isEmpty)
check("the helper asks the plan which rules are put back",
      callsIt(helperSource, "GatewayRulesPlan.decide(facts)"))
check("the helper asks where the app is waiting",
      callsIt(helperSource, "whereTheAppIsWaiting(port: port"))
check("the helper reads the addresses the card has now",
      callsIt(helperSource, "GatewayNetwork.addresses(ofInterface: card)"))
check("the network knows the addresses of one interface",
      callsIt(networkSource, "static func addresses(ofInterface name: String)"))

if fails > 0 {
    print("gateway rules plan tests: \(fails) FAIL")
    exit(1)
}
print("gateway rules plan tests: all pass")
