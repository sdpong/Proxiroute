import Foundation

// What the machine looks like when the gateway could not be turned on.
//
// The gateway is either wholly on or wholly off. A half-open gateway is the
// state the twenty-seventh round measured - the rules of the old address
// still in the filter, and nothing waiting on that address any more - and
// it is the worst of the three: the machine looks like a gateway and is not
// one.
//
// These are the parts of it that can be checked without a filter and
// without a root.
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

// What is known when the gateway could not be turned on.
func facts(rulesIn: Bool = false,
           wasOn: Bool = false,
           filterHere: Bool = false,
           forwardingHere: Bool = false,
           file: GatewayEnablePlan.RulesFile = .theMachine) -> GatewayEnablePlan.Facts {
    return GatewayEnablePlan.Facts(theRulesWentIn: rulesIn,
                                   theGatewayWasOn: wasOn,
                                   theFilterWasTurnedOnHere: filterHere,
                                   theForwardingWasTurnedOnHere: forwardingHere,
                                   theFileOfTheRules: file)
}

// A line of code, and not a line that talks about it.
func codeLines(_ source: String) -> [String] {
    return source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.hasPrefix("//") && !$0.isEmpty }
}

func callsIt(_ source: String, _ call: String) -> Bool {
    return codeLines(source).contains { $0.contains(call) }
}

print("gateway enable plan tests:")

// ---------------------------------------------------------------------------
// The rules went in: the gateway is on.
// ---------------------------------------------------------------------------

check("the gateway is on when the rules went in",
      GatewayEnablePlan.decide(facts(rulesIn: true)) == .theGatewayIsOn)

// ---------------------------------------------------------------------------
// The rules did not go in and the gateway was on: it is taken back whole.
// ---------------------------------------------------------------------------

check("a gateway that was on and could not be put in place is taken back",
      GatewayEnablePlan.decide(facts(rulesIn: false, wasOn: true)) == .theGatewayIsTakenBack)

// ---------------------------------------------------------------------------
// The gateway was off: it stays off, and what this attempt turned on goes
// back.
// ---------------------------------------------------------------------------

check("a gateway that was off stays off, and the file of the rules goes",
      GatewayEnablePlan.decide(facts(rulesIn: false, wasOn: false))
      == .theGatewayStaysOff(putBack: [.theFileOfTheRules(.theMachine)]))

check("the filter that this attempt turned on is turned off again",
      GatewayEnablePlan.decide(facts(filterHere: true))
      == .theGatewayStaysOff(putBack: [.theFileOfTheRules(.theMachine), .theFilterOfTheMachine]))

check("the forwarding that this attempt turned on is turned off again",
      GatewayEnablePlan.decide(facts(forwardingHere: true))
      == .theGatewayStaysOff(putBack: [.theFileOfTheRules(.theMachine), .theForwardingOfTheMachine]))

check("both switches that this attempt turned on are turned off again",
      GatewayEnablePlan.decide(facts(filterHere: true, forwardingHere: true))
      == .theGatewayStaysOff(putBack: [.theFileOfTheRules(.theMachine),
                                       .theFilterOfTheMachine,
                                       .theForwardingOfTheMachine]))

// ---------------------------------------------------------------------------
// The invariant: the gateway is never left half open.
// ---------------------------------------------------------------------------

let halfOpen = GatewayEnablePlan.decide(facts(rulesIn: false, wasOn: true))
check("a gateway whose rules are not in is not left on",
      halfOpen != .theGatewayIsOn)

check("a gateway whose rules are in is not taken back",
      GatewayEnablePlan.decide(facts(rulesIn: true, wasOn: true)) != .theGatewayIsTakenBack)

// ---------------------------------------------------------------------------
// The helper really uses the plan, and puts the machine back.
// ---------------------------------------------------------------------------

let helperDir = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
let helperSource = (try? String(contentsOfFile: helperDir + "/GatewayHelper.swift",
                                 encoding: .utf8)) ?? ""
let filterSource = (try? String(contentsOfFile: helperDir + "/GatewayFilter.swift",
                                 encoding: .utf8)) ?? ""
check("the source of the helper is there", !helperSource.isEmpty)
check("the source of the filter is there", !filterSource.isEmpty)

check("the helper asks the plan what the machine looks like",
      callsIt(helperSource, "GatewayEnablePlan.decide("))
check("the helper puts the machine back when the gateway could not be turned on",
      callsIt(helperSource, "GatewayFilter.putBack("))
check("the helper takes the gateway back when it was on",
      callsIt(helperSource, "case .theGatewayIsTakenBack:"))
check("the helper writes down the whole scene",
      callsIt(helperSource, "self.logTheSceneOfAFailure("))
check("the scene says what the card has now",
      callsIt(helperSource, "GatewayNetwork.addresses(ofInterface: interface)"))
check("the scene says what the file of the rules looks like",
      callsIt(helperSource, "GatewayFilter.rulesFileState()"))

check("the refusal carries what this attempt turned on",
      callsIt(filterSource, "putBack: [GatewayEnablePlan.Step]"))
check("the filter says whether it turned the filter on here",
      callsIt(filterSource, "wasTurnedOnHere"))

// ---------------------------------------------------------------------------
// The window says why the gateway is not there.
// ---------------------------------------------------------------------------

let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
let appSource = (try? String(contentsOfFile: appDir + "/GatewayController.swift",
                               encoding: .utf8)) ?? ""
let l10nSource = (try? String(contentsOfFile: appDir + "/L10n.swift",
                               encoding: .utf8)) ?? ""
check("the source of the app is there", !appSource.isEmpty)
check("the source of the words is there", !l10nSource.isEmpty)
// The one form of the sentence that only this fix writes: the others are
// lines of the log, and the log is not what the person in front of the
// machine reads.
check("the window says why the gateway could not be turned on",
      callsIt(appSource, "status = L10n.f(\"The gateway mode could not be turned on: %@\""))
check("the window says it in the language of the user",
      callsIt(l10nSource, "网关模式打不开：%@"))

if fails > 0 {
    print("gateway enable plan tests: \(fails) FAIL")
    exit(1)
}
print("gateway enable plan tests: all pass")
