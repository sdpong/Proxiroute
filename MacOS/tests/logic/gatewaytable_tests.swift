import Foundation

// The table of the gateway, and the list of the preferences.
//
// The table of the gateway lives in the memory of the app, and nothing of the
// protocol can say what it holds: the helper only says whether the filter
// has the rules in place, and the rules of the preferences are another list.
// The table of the gateway may be the list of before, when a list was
// refused. A person who changes a rule and does not see the traffic of the
// terminals change has to be able to see which table is running.
//
// So the app asks the plane for the table it holds, and the person asks the
// app. What is tested here:
//
//   1. the number of a table: the same rules give the same number, the same
//      rules in another order do not, and the hosts that are written in one
//      piece are not the hosts that are written in two.
//   2. the reading of the two tables: a plane that was never given its whole
//      configuration, a gateway that is recorded as running and one that is
//      recorded as not running, a list that cannot be read and a list that is
//      empty.
//   3. the preferences are read the way the question reads them: a key that
//      is not there and a key that holds something else are not a list, and
//      an empty list is a list of zero rules. The preferences of the machine
//      are not touched: the test has a store of its own.
//   4. the table is read out of the plane after a real write: a list that is
//      refused keeps the table of before, and the same list goes in when the
//      whole set goes in.
//
// Compiled as main.swift by run.sh.

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)
print("gateway table tests:")

// ---------------------------------------------------------------- the number of a table

print("the number of a table:")

let ruleOne = EngineRule(action: "108", hosts: ["example.com"], ports: ["443"])
let ruleTwo = EngineRule(action: "DIRECT", hosts: [], ports: [])

check(GatewayTableIdentity.identity(of: [ruleOne, ruleTwo]) == GatewayTableIdentity.identity(of: [ruleOne, ruleTwo]),
      "the same rules give the same number")
check(GatewayTableIdentity.identity(of: [ruleOne, ruleTwo]) != GatewayTableIdentity.identity(of: [ruleTwo, ruleOne]),
      "the same rules in another order are another table")
check(GatewayTableIdentity.identity(of: [ruleOne]) != GatewayTableIdentity.identity(of: [ruleOne, ruleTwo]),
      "another rule is another table")
check(!GatewayTableIdentity.identity(of: []).isEmpty,
      "a table of no rules has a number as well")
check(GatewayTableIdentity.identity(of: []) != GatewayTableIdentity.identity(of: [ruleOne]),
      "a table of no rules is not a table of one rule")

// The hosts of one piece and the hosts of two pieces are two different rules,
// and they must not be written down as the same bytes.
let hostsInOnePiece = EngineRule(action: "108", hosts: ["a;b"], ports: [])
let hostsInTwoPieces = EngineRule(action: "108", hosts: ["a", "b"], ports: [])
check(GatewayTableIdentity.identity(of: [hostsInOnePiece]) != GatewayTableIdentity.identity(of: [hostsInTwoPieces]),
      "the hosts of one piece are not the hosts of two pieces")

// The order of the hosts is part of the rule: the engine reads them in the
// order they are written in.
let hostsOneWay = EngineRule(action: "108", hosts: ["a", "b"], ports: [])
let hostsTheOtherWay = EngineRule(action: "108", hosts: ["b", "a"], ports: [])
check(GatewayTableIdentity.identity(of: [hostsOneWay]) != GatewayTableIdentity.identity(of: [hostsTheOtherWay]),
      "the order of the hosts is part of the rule")

// A rule that names a program is about the traffic of this machine and not
// about the traffic of a client: the name itself is not kept, only the fact
// that there is one.
//
// The two rules are the same rule but for that one thing, so that the check
// is about the program and not about something else.
let withProgram = EngineRule(action: "108", hosts: [], ports: [], hasProgram: true)
let withoutProgram = EngineRule(action: "108", hosts: [], ports: [], hasProgram: false)
check(GatewayTableIdentity.identity(of: [withProgram]) != GatewayTableIdentity.identity(of: [withoutProgram]),
      "a rule that names a program is not a rule that does not")

// Every field of the rule is part of the number of the table: one rule and
// the same rule with one field changed are two tables.
//
// Each pair below differs in one field and in nothing else, so that a field
// that is left out of the number would make the two the same.
let theRule = EngineRule(action: "108", hosts: ["example.com"], ports: ["443"],
                          hasProgram: false, enabled: true, protocolMode: "TCP")
let otherAction = EngineRule(action: "117", hosts: ["example.com"], ports: ["443"],
                              hasProgram: false, enabled: true, protocolMode: "TCP")
let otherHosts = EngineRule(action: "108", hosts: ["example.org"], ports: ["443"],
                             hasProgram: false, enabled: true, protocolMode: "TCP")
let otherPorts = EngineRule(action: "108", hosts: ["example.com"], ports: ["8443"],
                             hasProgram: false, enabled: true, protocolMode: "TCP")
let otherEnabled = EngineRule(action: "108", hosts: ["example.com"], ports: ["443"],
                               hasProgram: false, enabled: false, protocolMode: "TCP")
let otherProtocol = EngineRule(action: "108", hosts: ["example.com"], ports: ["443"],
                                hasProgram: false, enabled: true, protocolMode: "UDP")
for (name, other) in [("the action", otherAction), ("the hosts", otherHosts),
                       ("the ports", otherPorts), ("the switch of the rule", otherEnabled),
                       ("the protocol", otherProtocol)] {
    check(GatewayTableIdentity.identity(of: [theRule]) != GatewayTableIdentity.identity(of: [other]),
          "\(name) is part of the number of the table")
}

// ---------------------------------------------------------------- the reading of the two tables

print("the reading of the two tables:")

func parts(isConfigured: Bool,
           isRunning: Bool,
           table: [EngineRule],
           preferences: [EngineRule]?) -> [GatewayTableReading.Part] {
    return GatewayTableReading.theParts(isConfigured: isConfigured,
                                        isRunning: isRunning,
                                        tableCount: table.count,
                                        tableIdentity: GatewayTableIdentity.identity(of: table),
                                        theRulesOfThePreferences: preferences)
}

// Whether the reading holds a list of the preferences at all.
func holdsTheList(_ parts: [GatewayTableReading.Part]) -> Bool {
    for part in parts {
        if case .theList = part { return true }
    }
    return false
}

// A plane that was never given its whole configuration is not said to be
// running, even when the controller says the gateway is running. The snapshot
// of the plane is told anyway, and nothing is compared.
let notConfigured = parts(isConfigured: false, isRunning: true,
                           table: [ruleOne, ruleTwo], preferences: [ruleOne, ruleTwo])
check(notConfigured.first == .state(.notConfigured),
      "a plane that was never configured is not said to be running")
check(notConfigured.contains(.theTable(GatewayTableReading.Table(count: 2,
                                                                   identity: GatewayTableIdentity.identity(of: [ruleOne, ruleTwo])))),
      "the table of a plane that was never configured is told as it is")
check(!notConfigured.contains(.theSameCountAndIdentity) && !notConfigured.contains(.anotherCountOrIdentity),
      "a plane that was never configured is not compared with the list")

// A gateway that is recorded as not running is told as such.
let notRunning = parts(isConfigured: true, isRunning: false,
                        table: [ruleOne, ruleTwo], preferences: [ruleOne, ruleTwo])
check(notRunning.first == .state(.notRunning),
      "a gateway that is recorded as not running is told as such")
check(!notRunning.contains(.theSameCountAndIdentity) && !notRunning.contains(.anotherCountOrIdentity),
      "a gateway that is recorded as not running is not compared with the list")

// A gateway that is recorded as running is compared with the list.
let same = parts(isConfigured: true, isRunning: true,
                 table: [ruleOne, ruleTwo], preferences: [ruleOne, ruleTwo])
check(same.first == .state(.running),
      "a gateway that is recorded as running is told as such")
check(same.contains(.theSameCountAndIdentity),
      "the same number of rules and the same number of the table are the same")
check(same.contains(.theList(GatewayTableReading.Table(count: 2,
                                                        identity: GatewayTableIdentity.identity(of: [ruleOne, ruleTwo])))),
      "the list of the preferences is told with its number and its number of the table")

// Another list is another list.
let another = parts(isConfigured: true, isRunning: true,
                    table: [ruleOne], preferences: [ruleOne, ruleTwo])
check(another.contains(.anotherCountOrIdentity),
      "another number of rules is another table")
check(!another.contains(.theSameCountAndIdentity),
      "two tables of another count are not the same")

// The same number of rules in another order is another table.
let anotherOrder = parts(isConfigured: true, isRunning: true,
                         table: [ruleOne, ruleTwo], preferences: [ruleTwo, ruleOne])
check(anotherOrder.contains(.anotherCountOrIdentity),
      "the same rules in another order are another table")

// The number of the table alone does not make two tables the same: the count
// of the rules is part of the answer as well.
let sameIdentityOtherCount = GatewayTableReading.theParts(isConfigured: true, isRunning: true,
                                                           tableCount: 3,
                                                           tableIdentity: GatewayTableIdentity.identity(of: [ruleOne]),
                                                           theRulesOfThePreferences: [ruleOne])
check(sameIdentityOtherCount.contains(.anotherCountOrIdentity),
      "the same number of the table and another count of rules are not the same")

// A list that cannot be read is not a list of zero rules.
let unreadable = parts(isConfigured: true, isRunning: true,
                        table: [ruleOne, ruleTwo], preferences: nil)
check(unreadable.contains(.theListCannotBeRead),
      "a list that cannot be read is told as such")
check(!holdsTheList(unreadable),
      "a list that cannot be read is not a list of zero rules")
check(!unreadable.contains(.theSameCountAndIdentity) && !unreadable.contains(.anotherCountOrIdentity),
      "a list that cannot be read is not compared with the table")

// A list of zero rules is a list of zero rules.
let empty = parts(isConfigured: true, isRunning: true, table: [], preferences: [])
check(empty.contains(.theList(GatewayTableReading.Table(count: 0,
                                                        identity: GatewayTableIdentity.identity(of: [])))),
      "a list of zero rules is a list of zero rules")
check(!empty.contains(.theListCannotBeRead),
      "a list of zero rules is not a list that cannot be read")

// ---------------------------------------------------------------- the preferences of the test

print("the preferences of the test:")

// The store of the test is its own: the preferences of the machine are not
// touched, and the rules of the person who runs the test are not read.
let suiteName = "proxiroute-gateway-table-tests-\(ProcessInfo.processInfo.processIdentifier)"
guard let store = UserDefaults(suiteName: suiteName) else {
    print("  FAIL the store of the test could not be made")
    exit(1)
}
defer { store.removePersistentDomain(forName: suiteName) }

// The reading of the two tables, with the list of the preferences read the
// way the question reads it.
func partsThroughThePreferences(isConfigured: Bool,
                                isRunning: Bool,
                                table: [EngineRule]) -> [GatewayTableReading.Part] {
    let preferences = EngineRulesFromPreferences.theRules(in: store, key: "proxyRules")
    return GatewayTableReading.theParts(isConfigured: isConfigured,
                                        isRunning: isRunning,
                                        tableCount: table.count,
                                        tableIdentity: GatewayTableIdentity.identity(of: table),
                                        theRulesOfThePreferences: preferences)
}

// A key that is not there is not a list.
check(EngineRulesFromPreferences.theRules(in: store, key: "proxyRules") == nil,
      "a key that is not there cannot be read")
let withoutTheKey = partsThroughThePreferences(isConfigured: true, isRunning: true, table: [ruleOne])
check(withoutTheKey.contains(.theListCannotBeRead),
      "a key that is not there is told as a list that cannot be read")
check(!holdsTheList(withoutTheKey),
      "a key that is not there is not a list of zero rules")

// A key that holds something else is not a list.
store.set("this is not a list of rules", forKey: "proxyRules")
check(EngineRulesFromPreferences.theRules(in: store, key: "proxyRules") == nil,
      "a key that holds something else cannot be read")
let withSomethingElse = partsThroughThePreferences(isConfigured: true, isRunning: true, table: [ruleOne])
check(withSomethingElse.contains(.theListCannotBeRead),
      "a key that holds something else is told as a list that cannot be read")
check(!holdsTheList(withSomethingElse),
      "a key that holds something else is not a list of zero rules")

// A key that holds an empty list is a list of zero rules.
store.set([[String: Any]](), forKey: "proxyRules")
let emptyRules = EngineRulesFromPreferences.theRules(in: store, key: "proxyRules")
check(emptyRules != nil && (emptyRules?.isEmpty ?? false),
      "a key that holds an empty list is a list of zero rules")
let withAnEmptyList = partsThroughThePreferences(isConfigured: true, isRunning: true, table: [])
check(withAnEmptyList.contains(.theList(GatewayTableReading.Table(count: 0,
                                                                   identity: GatewayTableIdentity.identity(of: [])))),
      "a key that holds an empty list is told as a list of zero rules")
check(!withAnEmptyList.contains(.theListCannotBeRead),
      "a key that holds an empty list is not a list that cannot be read")

// A key that holds a list is that list, in the shape the engine reads.
store.set([["action": "108",
            "targetHosts": "example.com;example.org",
            "targetPorts": "443",
            "processNames": "",
            "enabled": true,
            "protocol": "TCP"]] as [[String: Any]], forKey: "proxyRules")
let theRules = EngineRulesFromPreferences.theRules(in: store, key: "proxyRules")
check(theRules?.count == 1, "the list of the preferences is read")
check(theRules?.first?.action == "108", "the action of the rule is read")
check(theRules?.first?.hosts == ["example.com", "example.org"], "the hosts of the rule are read")
check(theRules?.first?.ports == ["443"], "the ports of the rule are read")
check(theRules?.first?.hasProgram == false, "a rule that names no program says so")
check(theRules?.first?.enabled == true, "a rule that is on says so")
check(theRules?.first?.protocolMode == "TCP", "the protocol of the rule is read")

// A rule that names a program says that it names one, and the name itself is
// not kept.
store.set([["action": "108", "targetHosts": "", "targetPorts": "",
            "processNames": "Safari;Chrome", "enabled": true, "protocol": "BOTH"]] as [[String: Any]],
          forKey: "proxyRules")
let withAProgram = EngineRulesFromPreferences.theRules(in: store, key: "proxyRules")
check(withAProgram?.first?.hasProgram == true, "a rule that names a program says so")

// ---------------------------------------------------------------- the table of the plane

print("the table of the plane:")

let proxy = ProxyEndpoint(id: "108", name: "Local socks5", type: "socks5",
                           host: "127.0.0.1", port: 9991,
                           username: nil, password: nil)
let otherProxy = ProxyEndpoint(id: "117", name: "Other socks5", type: "socks5",
                                host: "127.0.0.1", port: 7991,
                                username: nil, password: nil)

// A plane that was made and not given anything holds no rules.
let freshPlane = GatewayDataPlane()
let freshTable = freshPlane.theTableInThePlane()
check(!freshTable.isConfigured && freshTable.count == 0,
      "a plane that was made holds no rules")

// A hot write into a plane that was never given its whole configuration puts
// rules in the memory of the plane and does not give it the configuration:
// the snapshot is told, and nothing is compared.
let hotWrite = freshPlane.updateRulesIfTheyCanBeTaken([EngineRule(action: "DIRECT", hosts: ["example.com"])],
                                                       currentProxies: [],
                                                       currentChains: [:])
check(hotWrite.all, "a rule that needs nothing is taken")
let hotTable = freshPlane.theTableInThePlane()
check(!hotTable.isConfigured, "the plane was not given its whole configuration")
check(hotTable.count == 1, "the plane holds the rule that went in")
check(hotTable.identity == GatewayTableIdentity.identity(of: [EngineRule(action: "DIRECT", hosts: ["example.com"])]),
      "the table of the plane is the table that went in")
// The snapshot that was read back is what is told: the reading is made of the
// numbers of the plane, not of a guess about them.
let hotParts = GatewayTableReading.theParts(isConfigured: hotTable.isConfigured,
                                            isRunning: true,
                                            tableCount: hotTable.count,
                                            tableIdentity: hotTable.identity,
                                            theRulesOfThePreferences: [EngineRule(action: "DIRECT", hosts: ["example.com"])])
check(hotParts.contains(.state(.notConfigured)),
      "a plane that was never configured is not said to be running")
check(hotParts.contains(.theTable(GatewayTableReading.Table(count: hotTable.count,
                                                              identity: hotTable.identity))),
      "the table of a plane that was never configured is told as it is")
check(!hotParts.contains(.theSameCountAndIdentity) && !hotParts.contains(.anotherCountOrIdentity),
      "a plane that was never configured is not compared with the list")

// The whole set goes in, and the table is read back as it was put in.
let plane = GatewayDataPlane()
plane.update(rules: [ruleOne, ruleTwo], proxies: [proxy], chains: [:])
let afterTheUpdate = plane.theTableInThePlane()
check(afterTheUpdate.isConfigured, "the plane is configured after the whole set went in")
check(afterTheUpdate.count == 2, "the table holds the rules that went in")
check(afterTheUpdate.identity == GatewayTableIdentity.identity(of: [ruleOne, ruleTwo]),
      "the table of the plane is the table that went in")

// A list that names a proxy the plane does not have yet is refused, and the
// table of before is still the table of the plane.
let ruleOfTheOtherProxy = EngineRule(action: "117", hosts: ["example.com"], ports: ["443"])
let refused = plane.updateRulesIfTheyCanBeTaken([ruleOfTheOtherProxy],
                                                 currentProxies: [proxy, otherProxy],
                                                 currentChains: [:])
check(!refused.all, "a list that names a proxy the plane does not have is refused")
let afterTheRefusal = plane.theTableInThePlane()
check(afterTheRefusal.count == 2, "the table of before is still the table of the plane")
check(afterTheRefusal.identity == GatewayTableIdentity.identity(of: [ruleOne, ruleTwo]),
      "the table of before is still the table of the plane")

// The same list goes in when the whole set goes in: that is the way the
// gateway mode is turned on, and the table of the plane is the table of that
// set.
let notTaken = plane.commit(rules: [ruleOfTheOtherProxy],
                             proxies: [proxy, otherProxy],
                             chains: [:])
check(notTaken.isEmpty, "the whole set goes in")
let afterTheCommit = plane.theTableInThePlane()
check(afterTheCommit.count == 1, "the table of the plane is the table that went in")
check(afterTheCommit.identity == GatewayTableIdentity.identity(of: [ruleOfTheOtherProxy]),
      "the table of the plane is the table that went in")

print("gateway table tests: ok")
