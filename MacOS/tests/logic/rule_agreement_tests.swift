import Foundation

// One rule, two readers.
//
// The traffic of this machine is decided by the extension of the app, the
// traffic of the network is decided by the rule engine of the gateway. Both
// read the same rules, so both have to answer the same way: a rule that is
// written once must mean one thing, no matter which door the traffic comes
// in through.
//
// This test says what the two readers answer about the same name, so that a
// difference between them is caught here and not on the network.
//
// Compiled as main.swift by run.sh.

setvbuf(stdout, nil, _IONBF, 0)

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

// MARK: - the two readers

// What the extension of the app says about a name.
func extensionSays(pattern: String, host: String) -> Bool {
    let rule = ProxyRule(ruleId: 1, processNames: "", targetHosts: pattern,
                         targetPorts: "", ruleProtocol: .both, action: "DIRECT", enabled: true)
    let matcher = ProxyRule.Matcher(rule)
    return matcher.matchesHost(ip: "203.0.113.9", domains: [(name: host, chars: Array(host))])
}

// What the rule engine of the gateway says about a name.
func engineSays(pattern: String, host: String) -> Bool {
    return EngineRule.host(pattern, matches: host)
}

// MARK: - the trees of names

// "*.example.com" is how the rules of the other programs are written: the
// whole tree of example.com, the top domain included. Both readers have to
// catch the top domain, or the rule is a rule that only works half of the
// time - and the half that fails is the half that decides where the traffic
// of the network goes.
let trees: [(pattern: String, host: String)] = [
    ("*.example.com", "example.com"),
    ("*.example.com", "www.example.com"),
    ("*.example.com", "deep.sub.example.com"),
    ("*.example.com", "notexample.com"),
    ("*.example.com", "example.company"),
    ("*.a.example.com", "a.example.com"),
    ("*.a.example.com", "b.a.example.com"),
    ("example.com", "example.com"),
    ("example.com", "www.example.com"),
]

for tree in trees {
    let byExtension = extensionSays(pattern: tree.pattern, host: tree.host)
    let byEngine = engineSays(pattern: tree.pattern, host: tree.host)
    check("the two readers agree about \(tree.pattern) and \(tree.host)",
          byExtension == byEngine)
}

check("the extension catches the top domain of a tree",
      extensionSays(pattern: "*.example.com", host: "example.com"))
check("the engine catches the top domain of a tree too",
      engineSays(pattern: "*.example.com", host: "example.com"))

// MARK: - the names that only look like the top domain

check("the extension does not catch a name that only looks like the top domain",
      !extensionSays(pattern: "*.example.com", host: "notexample.com"))
check("the engine does not catch a name that only looks like the top domain either",
      !engineSays(pattern: "*.example.com", host: "notexample.com"))

// MARK: - the program a rule is about

// The traffic of this machine is decided by the extension, the traffic of the
// network is decided by the engine of the gateway. A rule that is about every
// program is about the traffic of the network too, and a rule that is about
// one program is not: the traffic of a client has no program behind it.
//
// So the two readers have to answer the same way about the program list of a
// rule. The star is what the window writes when the person does not narrow
// the rule down to a program, and the list of programs is cut with the comma
// as well as with the semicolon - the extension has always read both that way,
// and so do the engines of Linux and of Windows.
//
// The engine is asked through the production entry: the list of the
// preferences is read as it is read when the rules go to the gateway.
func engineSaysAboutProgram(processNames: String) -> Bool {
    let dicts: [[String: Any]] = [["action": "108", "targetHosts": "", "targetPorts": "",
                                   "processNames": processNames, "enabled": true,
                                   "protocol": "TCP"]]
    return EngineRulesFromPreferences.rules(of: dicts).first?.hasProgram ?? false
}

func extensionSaysAboutProgram(processNames: String) -> Bool {
    let rule = ProxyRule(ruleId: 1, processNames: processNames, targetHosts: "",
                         targetPorts: "", ruleProtocol: .both, action: "108", enabled: true)
    return ProxyRule.Matcher(rule).hasProcessFilter
}

// The lists of programs and what the two readers say about them.
//
// The empty list and the star are about every program. A list that holds the
// star among other names is about every program too. A list of plain names is
// about one program, and so is a list that holds nothing but separators: the
// names of a program can hold spaces, so the empty pieces are skipped and the
// rule still is about one program.
let programLists: [(written: String, names: Bool)] = [
    ("", false),
    ("*", false),
    ("Safari", true),
    ("Safari;Chrome", true),
    ("Safari,Chrome", true),
    ("Safari; *", false),
    ("Safari,*", false),
    (";", true),
]

for list in programLists {
    let byExtension = extensionSaysAboutProgram(processNames: list.written)
    let byEngine = engineSaysAboutProgram(processNames: list.written)
    check("the two readers agree about the program list '\(list.written)'",
          byExtension == byEngine)
    check("the engine reads the program list '\(list.written)' the way the extension does",
          byEngine == list.names)
}

// The rule that the star writes is about every program, and so the traffic of
// the network goes through it: the engine must not skip it.
check("a rule with a star in the program list is not about one program",
      !engineSaysAboutProgram(processNames: "*"))
check("a rule with no program at all is not about one program",
      !engineSaysAboutProgram(processNames: ""))

// MARK: - the ports a rule is about

// The traffic of this machine is decided by the extension, the traffic of the
// network is decided by the engine of the gateway. The ports of a rule are
// cut with the comma as well as with the semicolon: the extension has always
// cut them that way, and so do the engines of Linux and of Windows.
//
// The window writes the ports of a rule as they are typed - there is no
// validator for that field and the list is stored as it is - so a person who
// writes "80,443" gets a rule that the extension reads as two ports. The
// engine of the gateway has to read it the same way, or the rule is a rule
// that holds for this machine and holds for nothing else.
//
// The engine is asked through the production entry: the list of the
// preferences is read as it is read when the rules go to the gateway.
func engineSaysAboutPort(targetPorts: String, port: Int) -> Bool {
    let dicts: [[String: Any]] = [["action": "108", "targetHosts": "", "targetPorts": targetPorts,
                                   "processNames": "", "enabled": true, "protocol": "TCP"]]
    return EngineRulesFromPreferences.rules(of: dicts).first?.speaksAbout(port: port) ?? false
}

func extensionSaysAboutPort(targetPorts: String, port: Int) -> Bool {
    let rule = ProxyRule(ruleId: 1, processNames: "", targetHosts: "",
                         targetPorts: targetPorts, ruleProtocol: .both, action: "108", enabled: true)
    return ProxyRule.Matcher(rule).matchesPort(UInt16(port))
}

// The lists of ports and what the two readers say about them.
//
// An empty list and the star are about every port. A list of plain ports is
// about those ports and about nothing else, and a range is about the ports
// between its two ends. A piece that is not a port at all is skipped by the
// extension, and the engine has to skip it too: a rule that has one bad piece
// in it still has to hold the good ones.
let portLists: [(written: String, port: Int, covered: Bool)] = [
    ("", 443, true),
    ("*", 443, true),
    ("80", 80, true),
    ("80", 443, false),
    ("80;443", 443, true),
    ("80,443", 443, true),
    ("80, 443", 443, true),
    ("8000-9000", 8500, true),
    ("8000-9000", 80, false),
    ("80,garbage", 80, true),
    ("garbage", 80, false),
]

for list in portLists {
    let byExtension = extensionSaysAboutPort(targetPorts: list.written, port: list.port)
    let byEngine = engineSaysAboutPort(targetPorts: list.written, port: list.port)
    check("the two readers agree about the port list '\(list.written)' and the port \(list.port)",
          byExtension == byEngine)
    check("the engine reads the port list '\(list.written)' the way the extension does",
          byEngine == list.covered)
}

// The list of ports that the window writes when the person does not narrow the
// rule down to a port is the star, and the rule is then about every port.
check("a rule with a star in the port list is about every port",
      engineSaysAboutPort(targetPorts: "*", port: 443))
check("a rule with no port at all is about every port",
      engineSaysAboutPort(targetPorts: "", port: 443))

// MARK: - the lists that hold nothing

// A list that was written down and holds nothing but separators is a
// condition that holds nothing: the rule is not about every port and not
// about every host, it is about no port and no host at all.
//
// The engine used to read it the other way round: the empty pieces were
// skipped and the list came out empty, and an empty list means "no
// condition" - so the rule was about every port on the gateway and about no
// port on this machine, and a rule that was written to hold nothing held
// everything on the network.
//
// The extension has always read it this way, and so do the engines of Linux
// and of Windows: the condition is there, and it holds nothing.
func engineSaysAboutPortList(targetPorts: String, port: Int) -> Bool {
    let dicts: [[String: Any]] = [["action": "108", "targetHosts": "", "targetPorts": targetPorts,
                                   "processNames": "", "enabled": true, "protocol": "TCP"]]
    return EngineRulesFromPreferences.rules(of: dicts).first?.speaksAbout(port: port) ?? false
}

func engineSaysAboutHostList(targetHosts: String, host: String) -> Bool {
    let dicts: [[String: Any]] = [["action": "108", "targetHosts": targetHosts, "targetPorts": "",
                                   "processNames": "", "enabled": true, "protocol": "TCP"]]
    return EngineRulesFromPreferences.rules(of: dicts).first?.speaksAbout(host: host) ?? false
}

func extensionSaysAboutHostList(targetHosts: String, host: String) -> Bool {
    let rule = ProxyRule(ruleId: 1, processNames: "", targetHosts: targetHosts,
                         targetPorts: "", ruleProtocol: .both, action: "108", enabled: true)
    return ProxyRule.Matcher(rule).matchesHost(ip: "203.0.113.9",
                                               domains: [(name: host, chars: Array(host))])
}

// The port lists that hold nothing.
let emptyPortLists: [(written: String, port: Int)] = [
    (",", 443),
    (";", 443),
    (";;", 443),
    (" ", 443),
    (",", 80),
    ("80,", 443),
    (",80", 443),
]

for list in emptyPortLists {
    let byExtension = extensionSaysAboutPort(targetPorts: list.written, port: list.port)
    let byEngine = engineSaysAboutPortList(targetPorts: list.written, port: list.port)
    check("the two readers agree about the port list '\(list.written)' and the port \(list.port)",
          byExtension == byEngine)
    check("the engine reads the port list '\(list.written)' as a condition that holds nothing",
          !byEngine)
}

// The host lists that hold nothing.
let emptyHostLists: [(written: String, host: String)] = [
    (";", "a.com"),
    (";;", "a.com"),
    (" ", "a.com"),
    (",", "a.com"),
    ("a.com,", "a.com"),
    (",a.com", "a.com"),
]

for list in emptyHostLists {
    let byExtension = extensionSaysAboutHostList(targetHosts: list.written, host: list.host)
    let byEngine = engineSaysAboutHostList(targetHosts: list.written, host: list.host)
    check("the two readers agree about the host list '\(list.written)' and the host \(list.host)",
          byExtension == byEngine)
    check("the engine reads the host list '\(list.written)' as a condition that holds nothing",
          !byEngine)
}

// The list that was not written down at all is the other thing: it is no
// condition at all, and the rule is about every host and about every port.
check("a rule with an empty port list is about every port",
      engineSaysAboutPortList(targetPorts: "", port: 443))
check("a rule with an empty host list is about every host",
      engineSaysAboutHostList(targetHosts: "", host: "a.com"))
check("the extension reads an empty port list as every port too",
      extensionSaysAboutPort(targetPorts: "", port: 443))
check("the extension reads an empty host list as every host too",
      extensionSaysAboutHostList(targetHosts: "", host: "a.com"))

// A condition that holds nothing holds nothing at all: not even the text
// that was written down. The text of the list is not a name, and the list
// that holds nothing must not become the list that holds the name it was
// written with.
check("a condition that holds nothing does not match the text that was written down",
      !engineSaysAboutHostList(targetHosts: ";", host: ";"))
check("the extension does not match the text that was written down either",
      !extensionSaysAboutHostList(targetHosts: ";", host: ";"))

// The star is the list that is about every port and about every host, and
// the two readers have to read it the same way.
check("a rule with a star in the port list is about every port on both sides",
      engineSaysAboutPortList(targetPorts: "*", port: 443)
      == extensionSaysAboutPort(targetPorts: "*", port: 443))
check("a rule with a star in the host list is about every host on both sides",
      engineSaysAboutHostList(targetHosts: "*", host: "a.com")
      == extensionSaysAboutHostList(targetHosts: "*", host: "a.com"))

// The hosts are cut with the semicolon only: a comma in the list of the
// hosts is a part of the name, and not a separator. The ports and the
// program names are cut with the comma as well, and a comma in the list of
// the hosts is one name that no host has.
check("the two readers agree about the host list 'a.com,b.com' and the host a.com",
      extensionSaysAboutHostList(targetHosts: "a.com,b.com", host: "a.com")
      == engineSaysAboutHostList(targetHosts: "a.com,b.com", host: "a.com"))
check("a comma in the list of the hosts is a part of the name, and no host has it",
      !engineSaysAboutHostList(targetHosts: "a.com,b.com", host: "a.com"))
check("a comma in the list of the hosts is a part of the name on the extension side too",
      !extensionSaysAboutHostList(targetHosts: "a.com,b.com", host: "a.com"))

// MARK: - the end

if fails == 0 {
    print("rule agreement tests: ALL PASS")
} else {
    print("rule agreement tests: \(fails) FAILED")
    exit(1)
}
