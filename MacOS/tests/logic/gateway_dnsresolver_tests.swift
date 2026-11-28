import Foundation

// The resolvers the app asks for the names of the terminals.
//
// The question of a terminal is asked of a resolver of the machine, and the
// app has to be able to ask it: an address that the app cannot reach is not
// a resolver, and a way out that takes a minute to open is a way out that the
// terminal does not wait for.
//
// These are the parts of it that can be checked without a root and without a
// machine that is really the gateway of a network.

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("gateway dns resolver tests:")

// ---------------------------------------------------------------- the addresses of the file

// the file of the system on this machine: the link local address of the
// router comes first, and the address of the router comes second
let resolvConf = """
#
# macOS Notice
#
nameserver fe80::1%en0
nameserver 192.168.1.1
"""

print("the addresses of the file:")
let named = GatewayDNS.resolverAddresses(in: resolvConf)
check(named == ["fe80::1%en0", "192.168.1.1"], "every resolver of the file is named")
check(GatewayDNS.resolverAddresses(in: "# nothing here\n").isEmpty,
      "a file with no resolver names none")
check(GatewayDNS.resolverAddresses(in: "nameserver\n").isEmpty,
      "a line with no address names none")

// ---------------------------------------------------------------- the ones the app can ask

print("the ones the app can ask:")
check(GatewayDNS.resolverIsUsable("192.168.1.1"), "a plain address of v4 can be asked")
check(GatewayDNS.resolverIsUsable("223.5.5.5"), "another plain address of v4 can be asked")
check(GatewayDNS.resolverIsUsable("240e:97b:500:2005::4"), "a plain address of v6 can be asked")
check(!GatewayDNS.resolverIsUsable("fe80::1%en0"),
      "an address of v6 with a scope cannot be asked")
check(!GatewayDNS.resolverIsUsable(""), "an empty address cannot be asked")
check(!GatewayDNS.resolverIsUsable("   "), "an address of spaces cannot be asked")

// the list the app uses: the scoped address is left out, and the one that is
// left is the one that answered every question on this machine
print("the list the app uses:")
let usable = GatewayDNS.resolvers(in: resolvConf)
check(usable == ["192.168.1.1"],
      "the resolver with a scope is left out and the other one is kept")
check(GatewayDNS.resolvers(in: "# nothing here\n").isEmpty,
      "a file with no resolver has none that can be asked")
check(GatewayDNS.resolvers(in: "nameserver 192.168.1.1\nnameserver 192.168.1.1\n") == ["192.168.1.1"],
      "the same resolver twice is one resolver")

// the resolver of the machine: it must be one the app can ask
//
// The words here used to change with the machine: a machine with no resolver
// was said in one line and a machine with a resolver in three, so the words a
// test says were different on different machines, and the book of the tests
// (which compares the words) could not tell a change of the code from a
// change of the machine.
//
// So the same words are said in every shape, and the shape of the file is
// checked further down with files of this test.
print("the resolver of the machine:")
let systemResolvers = GatewayDNS.resolvers()
let theResolverOfTheApp = GatewayDNS.systemResolver()
check(theResolverOfTheApp == nil || GatewayDNS.resolverIsUsable(theResolverOfTheApp ?? ""),
      "the resolver of the app is one the app can ask")
check(systemResolvers.allSatisfy { GatewayDNS.resolverIsUsable($0) },
      "every resolver of the app is one the app can ask")
check(systemResolvers.first == theResolverOfTheApp,
      "the resolver of the app is the first one of the list")

// the file of this machine, really read
//
// The test above asks the file of the system through the app, and it was said
// in the round 64 that this test does not read the file of the machine. That
// was half of the truth: the file was read, but nothing that was in it was
// ever said - a machine whose file is empty, or unreadable, or written in a
// way the app does not understand, would still pass every check above.
//
// So the file of the machine is read here as well, and the list that the app
// uses is tied to it: what the app asks is what the file of the machine says.
// The file of this machine is a symlink to the file that the system writes,
// and on the twenty fifth of November 2026 it named two resolvers: the
// address of the router of the network, and the address of the same router
// in the other family of addresses.
print("the file of the machine, really read:")
let machineText = (try? String(contentsOfFile: GatewayDNS.resolvConfPath, encoding: .utf8)) ?? ""
check(GatewayDNS.resolvers(in: machineText) == systemResolvers,
      "the list of the app is the list of the file of the machine")
check(systemResolvers.count <= GatewayDNS.resolverAddresses(in: machineText).count,
      "the list of the app is not longer than the list of the file of the machine")
check(systemResolvers.allSatisfy { GatewayDNS.resolverIsUsable($0) },
      "every nameserver of the machine is one the app can ask")

// ---------------------------------------------------------------- the shapes of the file
//
// The path of the file can be given from the outside, so the app can be fed a
// file of this test: an empty one, a broken one, one that names an address
// the app cannot ask. What the app does with them is said here.
//
// Before this, the checks that carry the meaning were run on a file written
// out in the test itself, and the file of the machine was only looked at: a
// machine whose file was empty, or broken, or written in a way the app does
// not understand, was a machine this test said nothing about.
//
// The words are the same for every shape. The shape is in the file, and the
// file is what changes - a test whose words change with the machine says
// nothing about the code.
print("the shapes of the file:")
let theFixtureOfTheTest = "/tmp/proxiroute-resolv-conf-of-the-test"

func withAFileOfTheTest(_ text: String, _ what: () -> Bool) -> Bool {
    let written = (try? text.write(toFile: theFixtureOfTheTest, atomically: true, encoding: .utf8)) != nil
    setenv("PROXIRoute_RESOLV_CONF", theFixtureOfTheTest, 1)
    let answer = what()
    unsetenv("PROXIRoute_RESOLV_CONF")
    try? FileManager.default.removeItem(atPath: theFixtureOfTheTest)
    return written && answer
}

check(withAFileOfTheTest("") { GatewayDNS.resolvers().isEmpty },
      "a file with nothing in it gives the app no resolver")
check(withAFileOfTheTest("# nothing here\n") { GatewayDNS.resolvers().isEmpty },
      "a file with no resolver gives the app no resolver")
check(withAFileOfTheTest("nameserver\n") { GatewayDNS.resolvers().isEmpty },
      "a line with no address gives the app no resolver")
check(withAFileOfTheTest("nameserver fe80::1%en0\n") { GatewayDNS.resolvers().isEmpty },
      "a file with only an address the app cannot ask gives the app no resolver")
check(withAFileOfTheTest("nameserver 192.168.1.1\nnameserver 192.168.1.1\n") {
    GatewayDNS.resolvers() == ["192.168.1.1"]
}, "the same resolver twice is one resolver of the app")
check(withAFileOfTheTest("nameserver 192.168.1.1\nnameserver fe80::1%en0\n") {
    GatewayDNS.resolvers() == ["192.168.1.1"]
}, "the address the app cannot ask is left out and the other one is kept")
check(withAFileOfTheTest("nameserver 192.168.1.1\nnameserver 192.168.2.2\n") {
    GatewayDNS.systemResolver() == "192.168.1.1"
}, "the resolver of the app is the first one of the file")

// ---------------------------------------------------------------- the note about a resolver

// The line that says a resolver is not asked.
//
// It has to say that, and not something else: the line of a name that was
// learned is a different line, and a line that says one thing and means
// another is worse than no line. And it has to be said once: the file of the
// system is read for every question of a terminal.
//
// The addresses here are made up on purpose: the ones of the machine have
// been said already by the test above, which asks the file of the system.
print("the note about a resolver:")
var noted: [String] = []
let oldHandler = GatewayDNS.logHandler
GatewayDNS.logHandler = { message, _ in noted.append(message) }
GatewayDNS.noteResolverNotAsked("fe80::a1%en0")
GatewayDNS.noteResolverNotAsked("fe80::a1%en0")
GatewayDNS.noteResolverNotAsked("fe80::a2%en0")
GatewayDNS.logHandler = oldHandler
check(noted.count == 2, "the same resolver is said once, and another one is said too")
check(noted.allSatisfy { !$0.contains("was learned") },
      "the line does not say that a name was learned")
check(noted.contains { $0.contains("fe80::a1%en0") && $0.contains("cannot ask it") },
      "the line says which resolver and why it is not asked")

// ---------------------------------------------------------------- the budget of the way out

// How long a terminal waits for the answer of a name before it asks again.
//
// It was measured on this machine: the question of the phone was asked again
// nine seconds after it was asked the first time. The app has to be able to
// answer within that time, and the way out of the channel is a part of it.
let terminalPatience: TimeInterval = 9

print("the budget of the way out:")
check(GatewayDNSChannel.openBudget > 0, "the way out is given a budget")
check(GatewayDNSChannel.waitForServer(budgetLeft: 3) == min(GatewayDNSChannel.openWait, 3),
      "a server is given the wait that is left of the budget")
check(GatewayDNSChannel.waitForServer(budgetLeft: 0.5) == 0.5,
      "a server is given less when less is left")
check(GatewayDNSChannel.waitForServer(budgetLeft: 0) == 0,
      "a server is given nothing when nothing is left")
check(GatewayDNSChannel.waitForServer(budgetLeft: -1) == 0,
      "a server is given nothing when the budget is gone")
check(GatewayDNSChannel.openBudget + 4 * GatewayDNSChannel.resolverWait < terminalPatience,
      "the way out and the resolvers are together inside the time a terminal waits")

print("gateway dns resolver tests: ok")
