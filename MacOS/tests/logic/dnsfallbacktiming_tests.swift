import Foundation

// When the machine may be answered with the answer of the machine itself.
//
// The account of this is the round 76 (30.76.11, the sixth item) and the open
// account of the round 105 (30.98.10): "the few seconds after the far road
// was found dark - the shape was measured, the boundary was not, and whether
// it can be shorter is not known".
//
// The rule: the fallback starts when the roads have been dark without an
// answer in between for a while.
//
// The rules that are checked here:
//   - the moment the roads are found dark is remembered
//   - it is not pushed further by the failures that come after it
//   - a road that answers forgets it, and the next darkness starts its own
//   - the grace has to be over before the machine may be asked
//   - the far road forgets its own moment when it answers
//   - the provider really asks the timing, at both places where the machine
//     may be asked

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("the start of the fallback:")

// ------------------------------------------------------------------- the grace

check(DNSFallbackTiming.grace == 3,
      "the grace is three seconds")

let timing = DNSFallbackTiming()
check(timing.mayAskTheMachine(now: 200) == false,
      "the roads were never dark: the machine is not asked")
check(timing.darknessSince() == nil,
      "there is no moment of darkness")

// ------------------------------------------------------------- the moment of the dark

timing.noteDark(now: 100)
check(timing.darknessSince() == 100,
      "the moment the roads were found dark is remembered")
check(timing.mayAskTheMachine(now: 101) == false,
      "a road that was found dark a second ago does not start the fallback")
check(timing.mayAskTheMachine(now: 102.9) == false,
      "a road that was found dark less than three seconds ago does not start the fallback")
check(timing.mayAskTheMachine(now: 103) == true,
      "three seconds of darkness start the fallback")
check(timing.mayAskTheMachine(now: 200) == true,
      "a road that has been dark for a long time starts the fallback")

// The moment is not pushed further by the failures that come after it.
timing.noteDark(now: 150)
check(timing.darknessSince() == 100,
      "a failure that comes while the roads are dark does not push the moment further")
check(timing.mayAskTheMachine(now: 160) == true,
      "the fallback is still on after another failure")

// A road that answers forgets the moment.
timing.noteLight(now: 170)
check(timing.darknessSince() == nil,
      "a road that answered forgets the moment of the darkness")
check(timing.mayAskTheMachine(now: 180) == false,
      "a road that came back stops the fallback")
timing.noteDark(now: 190)
check(timing.darknessSince() == 190,
      "the next darkness starts its own moment")
check(timing.mayAskTheMachine(now: 191) == false,
      "the next darkness has to wait for the grace too")
check(timing.mayAskTheMachine(now: 193) == true,
      "the next darkness starts the fallback after the grace")

// ------------------------------------------------- the memory of the far road

let memory = DNSNetworkFallback.Memory(rememberSeconds: 10)
check(memory.isDark(now: 100) == false,
      "a road that has not failed is not dark")
memory.noteFailure(now: 100)
check(memory.isDark(now: 101) == true,
      "a road that failed a moment ago is dark")
memory.noteSuccess()
check(memory.isDark(now: 101) == false,
      "a road that answered is not dark any more")

// ------------------------------------------------------------------ the provider

let extensionDir: URL
if let dir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] {
    extensionDir = URL(fileURLWithPath: dir)
} else {
    extensionDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/extension")
}
func source(_ name: String) -> String {
    let path = extensionDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
let provider = source("DNSProxyProvider.swift")
check(!provider.isEmpty, "the source of the provider is there")
check(provider.contains("DNSProxyProvider.fallbackTiming.mayAskTheMachine()"),
      "the provider asks the timing whether the machine may be asked")
check(provider.contains("DNSProxyProvider.fallbackTiming.noteDark()"),
      "the provider remembers the moment the roads are found dark")
check(provider.contains("DNSProxyProvider.fallbackTiming.noteLight()"),
      "the provider forgets the moment when a road answers")
// The machine may be asked in two places: before the roads are asked, and
// after they have not answered. Both of them have to wait for the grace.
let places = provider.components(separatedBy: "DNSProxyProvider.fallbackTiming.mayAskTheMachine()").count - 1
check(places == 2,
      "both places where the machine may be asked wait for the grace")

print("the start of the fallback: ok")
