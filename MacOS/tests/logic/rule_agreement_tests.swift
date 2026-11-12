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

// MARK: - the end

if fails == 0 {
    print("rule agreement tests: ALL PASS")
} else {
    print("rule agreement tests: \(fails) FAILED")
    exit(1)
}
