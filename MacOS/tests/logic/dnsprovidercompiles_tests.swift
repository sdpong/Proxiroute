import Foundation

// The file of the provider is compiled by the logic tests.
//
// The account of this is A3 of the 25 rows (report 30.76.11, the fifth item):
// "the file of the provider was never in the list of the sources of the logic
// tests, so every change on that side could only be checked by really
// compiling it and really measuring a window".
//
// So the file of the provider is in the list now, with everything it needs.
// The point of this test is the compiling itself: a change on the side of the
// provider that does not compile is now caught by the suite, and not by the
// install of the next round.
//
// It caught one on the day it was written: the answer of the cache was read
// with a closure whose nil had no type, and the compiler could not tell what
// it was.
//
// The rules that are checked here:
//   - the file of the provider is really in the list of the sources of this
//     test (the list is in the script that runs them)
//   - the two decisions that were taken out of the provider are files of their
//     own, and the provider asks them
//   - the provider has no question that was left open in it

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("the file of the provider in the suite:")

let testsDir: URL
if let tests = ProcessInfo.processInfo.environment["PROXIRoute_TESTS"] {
    testsDir = URL(fileURLWithPath: tests)
} else {
    testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
}
let extensionDir: URL
if let dir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] {
    extensionDir = URL(fileURLWithPath: dir)
} else {
    extensionDir = testsDir.deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/extension")
}
func source(_ name: String) -> String {
    let path = extensionDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
func read(_ path: URL) -> String {
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}

let provider = source("DNSProxyProvider.swift")
check(!provider.isEmpty, "the source of the provider is there")
check(!source("DNSProviderAnswerPlan.swift").isEmpty,
      "the order of the ways to answer is a file of its own")
check(!source("DNSFallbackTiming.swift").isEmpty,
      "the start of the fallback is a file of its own")
check(provider.contains("DNSProviderAnswerPlan.firstStep("),
      "the provider asks the order of the ways to answer")
check(provider.contains("fallbackTiming.mayAskTheMachine()"),
      "the provider asks when the machine may be asked")

// The list of the sources is in the script that runs the tests, and the
// provider has to be in the list of this test. Otherwise the file is read
// here and nowhere else, and the compiling of it does not happen at all.
let runner = read(testsDir.appendingPathComponent("run.sh"))
check(runner.contains("run_test dnsprovidercompiles_tests.swift"),
      "the script that runs the tests runs this one")
check(runner.contains("run_test dnsprovidercompiles_tests.swift \"$EXT/DNSProxyProvider.swift\""),
      "the file of the provider is in the list of the sources of this test")
check(runner.contains("\"$EXT/DNSProviderAnswerPlan.swift\""),
      "the order of the ways to answer is in the list of the sources")
check(runner.contains("\"$EXT/DNSFallbackTiming.swift\""),
      "the start of the fallback is in the list of the sources")

// The file of the provider has no question that was left open in it.
check(!provider.contains("TODO"), "the provider has no question that was left open in it")
check(!provider.contains("FIXME"), "the provider has no question that was left open in it")

print("the file of the provider in the suite: ok")
