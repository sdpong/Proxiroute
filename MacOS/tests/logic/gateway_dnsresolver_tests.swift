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

// ---------------------------------------------------------------- the file of this test
//
// The file of the machine is not read by this test.
//
// It used to be read: the app was asked where it gets its resolvers, and the
// answer was compared with the file of the machine. That made the answer of
// this test a property of the machine the test ran on:
//   - a machine whose file was empty, or unreadable, or written in a way the
//     app does not understand, said something else - or nothing at all;
//   - the file of the machine changes while the machine is at work (a lease
//     that is given again writes it), so two reads of it in one test could be
//     two different files;
//   - a file given from the outside (PROXIRoute_RESOLV_CONF) was read by the
//     test as well, so the environment of the run could change what the test
//     says.
//
// So the test writes a file of its own and gives the path to the app before
// the first question is asked. From here on the app reads the file of the test
// and nothing else: what this test says is said about the program, and it is
// said the same way on every machine.
//
// The name of the file has the number of the process in it: two runs of this
// test at the same time must not write into the same file.
//
// The path of the file of this test is given by the runner when the test runs
// with it. The runner gives the path to the app before the app starts, so the
// app reads the file of the test without the test having to change anything
// while it runs - a variable that is given while the program runs is not seen
// by every version of the library that reads the environment, and a test that
// leans on that leans on the machine.
//
// When the test runs on its own, the file is made here and the path is given
// to the app while it runs.
let theFileOfTheTest: String
if let given = ProcessInfo.processInfo.environment["PROXIRoute_RESOLV_FILE_OF_THE_TEST"], !given.isEmpty {
    theFileOfTheTest = given
} else {
    theFileOfTheTest = NSTemporaryDirectory()
        + "proxiroute-resolv-conf-of-the-test-\(ProcessInfo.processInfo.processIdentifier)"
    // The path is given to the app before anything is asked of it. The answer
    // of setenv is looked at. If the path could not be given, the app would go
    // on reading the file of the machine, and this test would be a property of
    // the machine again - the very thing it is here to not be.
    // So the test says so and gives up. This is not a check of the app: it is
    // the test refusing to run on a machine whose file it cannot take away.
    guard setenv("PROXIRoute_RESOLV_CONF", theFileOfTheTest, 1) == 0 else {
        print("  FAIL the path of the file of the test could not be given to the app")
        exit(1)
    }
}

// The file of the test: the shape of the file of the system - the addresses
// of the resolvers of a machine, one of them with a scope.
//
// Two of them can be asked and one cannot, so the list of the app has two and
// the resolver of the app is the first of them: the check of the first one is
// a check and not a tautology.
let theTextOfTheFile = """
#
# macOS Notice
#
nameserver 192.168.1.1
nameserver 192.168.2.2
nameserver fe80::1%en0
"""

// The file of the test is written before the first question is asked, and it
// is written into the path that was given. If it cannot be written, the test
// says so and gives up: it must not fall back to the file of the machine,
// because then the answer of the test would be the answer of the machine.
guard (try? theTextOfTheFile.write(toFile: theFileOfTheTest, atomically: true, encoding: .utf8)) != nil else {
    print("  FAIL the file of the test could not be written")
    exit(1)
}

// The app must read this file and nothing else.
//
// It used to be taken for granted: the test gave the path and then went on to
// ask the app what it does with it, and every answer was taken to be the
// answer of the app. But nothing said that the app had taken the path: if the
// environment was not seen (some versions of the library keep the environment
// of the start), the app went on reading the file of the machine, and
// everything this test said after that was said about the machine - silently,
// and with the test still green.
//
// So the path the app uses is asked for, and compared with the path of the
// test. If they are not the same, the test says so and gives up. This is not
// a check of the app: it is the test refusing to run on a machine whose file
// it cannot take away.
guard GatewayDNS.resolvConfPath == theFileOfTheTest else {
    print("  FAIL the app does not read the file of this test")
    exit(1)
}

// ---------------------------------------------------------------- the addresses of the file

print("the addresses of the file:")
let named = GatewayDNS.resolverAddresses(in: theTextOfTheFile)
check(named == ["192.168.1.1", "192.168.2.2", "fe80::1%en0"], "every resolver of the file is named")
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

// the list the app uses: the scoped address is left out, and the ones that
// are left can be asked
print("the list the app uses:")
let usable = GatewayDNS.resolvers(in: theTextOfTheFile)
check(usable == ["192.168.1.1", "192.168.2.2"],
      "the resolver with a scope is left out and the ones that can be asked are kept")
check(GatewayDNS.resolvers(in: "# nothing here\n").isEmpty,
      "a file with no resolver has none that can be asked")
check(GatewayDNS.resolvers(in: "nameserver 192.168.1.1\nnameserver 192.168.1.1\n") == ["192.168.1.1"],
      "the same resolver twice is one resolver")

// ---------------------------------------------------------------- the resolver the app uses
//
// The list the app uses comes from the file it reads. The file is the file of
// this test (see above), so what is said here is said the same way on every
// machine.
print("the resolver the app uses:")
let systemResolvers = GatewayDNS.resolvers()
let theResolverOfTheApp = GatewayDNS.systemResolver()
check(theResolverOfTheApp == nil || GatewayDNS.resolverIsUsable(theResolverOfTheApp ?? ""),
      "the resolver of the app is one the app can ask")
check(systemResolvers.allSatisfy { GatewayDNS.resolverIsUsable($0) },
      "every resolver of the app is one the app can ask")
check(systemResolvers.first == theResolverOfTheApp,
      "the resolver of the app is the first one of the list")

// ---------------------------------------------------------------- the file the app reads, really read
//
// The app is asked where it gets its resolvers, and the file it reads is
// really read here: what the app asks is what the file says.
//
// It used to be the file of the machine, and that is what made this test a
// property of the machine it ran on. The words here are the same on every
// machine now, and they are said about the file the app really read.
print("the file the app reads, really read:")
let theTextThatWasRead = (try? String(contentsOfFile: GatewayDNS.resolvConfPath, encoding: .utf8)) ?? ""
check(GatewayDNS.resolvers(in: theTextThatWasRead) == systemResolvers,
      "the list of the app is the list of the file the app reads")
check(systemResolvers.count <= GatewayDNS.resolverAddresses(in: theTextThatWasRead).count,
      "the list of the app is not longer than the list of the file the app reads")
check(systemResolvers == ["192.168.1.1", "192.168.2.2"],
      "the list of the app is the two resolvers of the file that the app can ask")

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

func withAFileOfTheTest(_ text: String, _ what: () -> Bool) -> Bool {
    // The file of the test is written again with the shape that is wanted,
    // and the app is asked about it. The path is the one the app was given
    // at the start of this test, so the app reads the file of the test and
    // never the file of the machine - not even between the shapes.
    let written = (try? text.write(toFile: theFileOfTheTest, atomically: true, encoding: .utf8)) != nil
    let answer = what()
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
// The addresses here are made up on purpose: the ones of the file of the test
// have been said already by the test above, which asks the file the app read.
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

// The file of the test is not left behind.
try? FileManager.default.removeItem(atPath: theFileOfTheTest)

print("gateway dns resolver tests: ok")
