import Foundation

// The file of the rules that is put back.
//
// There are two files for the rules of the gateway:
// /etc/pf.anchors/com.sdpong.proxiroute, the file of the anchor, and
// /var/run/com.sdpong.proxiroute.pf.rules, the file of the rules of the
// machine. They are not the same file, and they are written by two different
// ways of putting the rules in.
//
// A refusal that puts the machine back takes away the file that was written,
// and only that one. The file that this attempt did not write is not its
// business: the file of the anchor holds the rules of a gateway that is
// working, and the old way of putting the rules in has nothing to do with
// it.
//
// What this is about was measured on the nineteenth of November: a helper
// that was run as the user of the console instead of as root wrote the
// rules of the gateway into the file of the rules of the machine - the
// folder of /var/run is open to the user of the console - and the refusal
// that came back would have taken the file of the anchor away as well.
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

// The steps that are put back, whatever the decision is.
func stepsOf(_ decision: GatewayEnablePlan.Decision) -> [GatewayEnablePlan.Step] {
    if case .theGatewayStaysOff(let putBack) = decision { return putBack }
    return []
}

// What is known when the gateway could not be turned on.
func facts(file: GatewayEnablePlan.RulesFile) -> GatewayEnablePlan.Facts {
    return GatewayEnablePlan.Facts(theRulesWentIn: false,
                                   theGatewayWasOn: false,
                                   theFilterWasTurnedOnHere: false,
                                   theForwardingWasTurnedOnHere: false,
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

print("gateway put back tests:")

// ---------------------------------------------------------------------------
// The two files of the rules are two files.
// ---------------------------------------------------------------------------

check("the file of the rules in the anchor is the file of the anchor",
      GatewayFilter.path(of: .theAnchor) == "/etc/pf.anchors/com.sdpong.proxiroute")

check("the file of the rules of the machine is the file of the machine",
      GatewayFilter.path(of: .theMachine) == "/var/run/com.sdpong.proxiroute.pf.rules")

check("the two files of the rules are not the same file",
      GatewayFilter.path(of: .theAnchor) != GatewayFilter.path(of: .theMachine))

// ---------------------------------------------------------------------------
// The file that is put back is the file that was written.
// ---------------------------------------------------------------------------

check("the file of the anchor is put back when the rules went into the anchor",
      GatewayEnablePlan.decide(facts(file: .theAnchor))
      == .theGatewayStaysOff(putBack: [.theFileOfTheRules(.theAnchor)]))

check("the file of the rules of the machine is put back when the rules went into the machine",
      GatewayEnablePlan.decide(facts(file: .theMachine))
      == .theGatewayStaysOff(putBack: [.theFileOfTheRules(.theMachine)]))

check("the file of the anchor is not put back when the rules went into the machine",
      !stepsOf(GatewayEnablePlan.decide(facts(file: .theMachine)))
          .contains(.theFileOfTheRules(.theAnchor)))

check("the file of the rules of the machine is not put back when the rules went into the anchor",
      !stepsOf(GatewayEnablePlan.decide(facts(file: .theAnchor)))
          .contains(.theFileOfTheRules(.theMachine)))

// The switches of the machine are still put back the way they were.
check("the filter of the machine is put back with the file of the rules",
      stepsOf(GatewayEnablePlan.decide(GatewayEnablePlan.Facts(
          theRulesWentIn: false,
          theGatewayWasOn: false,
          theFilterWasTurnedOnHere: true,
          theForwardingWasTurnedOnHere: false,
          theFileOfTheRules: .theAnchor)))
      == [.theFileOfTheRules(.theAnchor), .theFilterOfTheMachine])

// ---------------------------------------------------------------------------
// The filter and the helper say which file they wrote.
// ---------------------------------------------------------------------------

let helperDir = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
let filterSource = (try? String(contentsOfFile: helperDir + "/GatewayFilter.swift",
                                 encoding: .utf8)) ?? ""
let helperSource = (try? String(contentsOfFile: helperDir + "/GatewayHelper.swift",
                                 encoding: .utf8)) ?? ""
check("the source of the filter is there", !filterSource.isEmpty)
check("the source of the helper is there", !helperSource.isEmpty)

check("the filter says which file it wrote the rules into",
      callsIt(filterSource, "theFileOfTheRules: .theAnchor"))
check("the filter says which file it wrote the rules into, in the old way too",
      callsIt(filterSource, "theFileOfTheRules: .theMachine"))
check("only the file that was written is taken away",
      callsIt(filterSource, "path(of: file)"))
check("the helper tells the plan which file it was",
      callsIt(helperSource, "theFileOfTheRules: failure.theFileOfTheRules"))

if fails > 0 {
    print("gateway put back tests: \(fails) FAIL")
    exit(1)
}
print("gateway put back tests: all pass")
