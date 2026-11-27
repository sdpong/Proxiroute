import Foundation

// What the entry of the dns proxy has to be, and when it is decided.
//
// The round 93 found the app writing the entry of the dns proxy against its
// own decision. The app decides that the entry goes off - the provider is
// not there and the machine has no name - and a write that was already on
// its way lands with the decision of before that and writes the entry on.
// The write that carried the new decision is the one the system refuses:
// the other one is still in flight, and the system takes that one.
//
// It was measured on the twenty seventh of November 2026 on this machine:
// the app decided at 07:04:25.002 that the entry goes off, the write that
// was on its way landed at 07:04:25.138 with the decision of before that,
// and the write that carried the new decision was refused at 07:04:25.134
// with "configuration is stale".
//
// The rules that are checked here:
//   - the entry is on when the person wants the dns of this app, the
//     fallback is not holding it off, and the provider is not holding it
//     off; any one of the three being against it is enough to turn it off
//   - the state of the app is asked for when the decision is asked for, and
//     not before it: the decision follows the state of that moment
//   - the decision is asked for in the answer of the reading of the entry,
//     and not before the reading: that is where the place of it is, and the
//     source of the app is the place where it can be seen

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("dns entry decision tests:")

// ---------------------------------------------------------------- the rule

// The person wants the dns of this app, nothing is holding the entry off,
// and the provider is there: the entry is on.
check(DNSEntryDecision.State(isDNSEnabled: true, dnsOnHold: false, providerIsHolding: false).whatTheEntryHasToBe,
      "the entry is on when the person wants it and nobody is holding it off")

// The person does not want the dns of this app: the entry is off.
check(!DNSEntryDecision.State(isDNSEnabled: false, dnsOnHold: false, providerIsHolding: false).whatTheEntryHasToBe,
      "the entry is off when the person does not want the dns of this app")

// The fallback is holding the entry off: the entry is off.
check(!DNSEntryDecision.State(isDNSEnabled: true, dnsOnHold: true, providerIsHolding: false).whatTheEntryHasToBe,
      "the entry is off while the fallback is holding it off")

// The book of the provider is holding the entry off: the entry is off.
check(!DNSEntryDecision.State(isDNSEnabled: true, dnsOnHold: false, providerIsHolding: true).whatTheEntryHasToBe,
      "the entry is off while the provider is not there")

// Two holds against it and the person against them: the entry is off.
check(!DNSEntryDecision.State(isDNSEnabled: true, dnsOnHold: true, providerIsHolding: true).whatTheEntryHasToBe,
      "the entry is off when the fallback and the provider are both holding it off")

// Everything against it: the entry is off.
check(!DNSEntryDecision.State(isDNSEnabled: false, dnsOnHold: true, providerIsHolding: true).whatTheEntryHasToBe,
      "the entry is off when everything is against it")

// ---------------------------------------------------------------- the moment of the decision

// The state is asked for when the decision is asked for, and not before it.
//
// The door is called exactly once, and the decision is the one of the state
// of that moment: the state is changed between the reading of the entry and
// the decision, and the decision follows the new state.
var asked = 0
var state = DNSEntryDecision.State(isDNSEnabled: true, dnsOnHold: false, providerIsHolding: false)
let theDecision = DNSEntryDecision.whatTheEntryHasToBe(askedNow: {
    asked += 1
    return state
})
check(asked == 1, "the state of the app is asked for once")
check(theDecision, "the entry is on when the state says so")

// The state changes while the entry was being read: the decision follows
// the new state, and not the one of the reading.
state = DNSEntryDecision.State(isDNSEnabled: true, dnsOnHold: true, providerIsHolding: false)
check(!DNSEntryDecision.whatTheEntryHasToBe(askedNow: { state }),
      "the decision follows the state of the moment of the decision")

// The other way round: the state says the entry can be on again.
state = DNSEntryDecision.State(isDNSEnabled: true, dnsOnHold: false, providerIsHolding: false)
check(DNSEntryDecision.whatTheEntryHasToBe(askedNow: { state }),
      "the entry is on again when the state says so")

// The door is asked for every time, and not remembered.
asked = 0
_ = DNSEntryDecision.whatTheEntryHasToBe(askedNow: { state })
_ = DNSEntryDecision.whatTheEntryHasToBe(askedNow: { state })
check(asked == 0, "the app asks for the state itself, and the type does not keep it")

// ---------------------------------------------------------------- the place of the decision

// The place of the decision is in the source of the app, and not in this
// file: the app is too big to be compiled into a test.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let viewModelURL = appDir.appendingPathComponent("ProxiRouteViewModel.swift")
let source = (try? String(contentsOf: viewModelURL, encoding: .utf8)) ?? ""

check(!source.isEmpty, "the source of the app is there to be looked at")

if !source.isEmpty {
    // The function that writes the entry of the dns proxy.
    let start = source.range(of: "func applyDNSProxy(")?.lowerBound
    let end = source.range(of: "private func whatTheDNSEntryHasToBe")?.lowerBound
    check(start != nil && end != nil, "the function that writes the entry is in the source")

    if let start = start, let end = end {
        let theFunction = String(source[start..<end])
        // The reading of the entry, and the decision that goes with it.
        let theReading = theFunction.range(of: "manager.loadFromPreferences {")
        check(theReading != nil, "the reading of the entry is in the function")
        if let theReading = theReading {
            let beforeTheReading = String(theFunction[..<theReading.lowerBound])
            let afterTheReading = String(theFunction[theReading.upperBound...])
            // The decision is not taken before the reading: that is the old
            // way round, and it is the one the first build of the app of
            // this round was measured with.
            check(!beforeTheReading.contains("let enable ="),
                  "the decision of the entry is not taken before the reading of the entry")
            // The decision is taken in the answer of the reading.
            check(afterTheReading.contains("let enable = self.whatTheDNSEntryHasToBe()"),
                  "the decision of the entry is taken in the answer of the reading of the entry")
        }
    }

    // The write of the entry says what was written and who asked for it.
    check(source.contains("the dns proxy entry was written \\(what) from \\(whereFrom)"),
          "the write of the entry says what was written and who asked for it")

    // The state of the app is asked for through the door of the decision.
    check(source.contains("DNSEntryDecision.whatTheEntryHasToBe(askedNow:"),
          "the app asks for the state of the app through the door of the decision")
}
