import Foundation

// The anchor of the rules of the gateway.
//
// The rules of the gateway go into an anchor of their own, and the point of
// that anchor is the one the machine put there itself: "com.apple/*" is a
// point where the rules of the translation of everybody who is named like
// that are in.
//
// This is what was measured on this machine on the seventeenth of November:
//
//   - an anchor of our own name, with nothing in the rules of the machine
//     that points at it, holds the rules and is never applied: the counter of
//     its rules stayed at zero while the traffic of the machine was going
//     through it.
//
//   - an anchor under the name of the machine is applied, and it is applied
//     after the machine has read its own rules again.
//
// The tests here are about the two things that can be told apart without a
// filter: the name of the anchor, and the answer of the filter when it is
// asked about the rules.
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

// ---------------------------------------------------------------------------
// The name of the anchor is under the name of the machine.
// ---------------------------------------------------------------------------

check("the anchor of the gateway is under the name of the machine",
      GatewayAnchor.name.hasPrefix(GatewayAnchor.machinePoint))
check("the anchor of the gateway is not the anchor of the machine itself",
      GatewayAnchor.name != "com.apple")
check("the anchor of the gateway has a name of its own under the name of the machine",
      GatewayAnchor.name.count > GatewayAnchor.machinePoint.count)

// The file of the rules of the anchor is in the folder of the anchors of the
// machine, and it is not the file of the machine itself.
check("the file of the rules of the anchor is in the folder of the anchors",
      GatewayAnchor.rulesPath.hasPrefix("/etc/pf.anchors/"))
check("the file of the rules of the anchor is not the file of the machine",
      GatewayAnchor.rulesPath != "/etc/pf.conf")

// ---------------------------------------------------------------------------
// Is the point of the machine there?
// ---------------------------------------------------------------------------

let machineWithThePoint = """
@0 nat-anchor "com.apple/*" all
  [ Evaluations: 41936     Packets: 0         Bytes: 0           States: 0     ]
@0 rdr-anchor "com.apple/*" all
  [ Evaluations: 78864     Packets: 0         Bytes: 0           States: 0     ]
"""

check("the point of the machine is seen when it is there",
      GatewayAnchor.isAttached(text: machineWithThePoint))
check("the point of the machine is not seen when it is not there",
      !GatewayAnchor.isAttached(text: ""))
check("the point of the machine is not seen when the machine has another point",
      !GatewayAnchor.isAttached(text: "@0 nat-anchor \"com.somebody/*\" all"))
check("the point of the machine is not seen in the rules of the filtering",
      !GatewayAnchor.isAttached(text: "@0 anchor \"com.apple/*\" all"))
check("the point of the machine is seen in the rules of the machine as they are",
      GatewayAnchor.isAttached(text: """
scrub-anchor "com.apple/*" all fragment reassemble
nat-anchor "com.apple/*" all
rdr-anchor "com.apple/*" all
dummynet-anchor "com.apple/*" all
anchor "com.apple/*" all
"""))

// ---------------------------------------------------------------------------
// Are the rules of the gateway in the anchor?
// ---------------------------------------------------------------------------

let anchorWithTheRules = """
TRANSLATION RULES:
no nat on en0 inet from 192.168.2.39 to any
no rdr on en0 inet from 192.168.2.39 to any
rdr pass on en0 inet proto tcp from 192.168.2.0/24 to any -> 192.168.2.39 port 18081
"""

check("the rules of the gateway are seen in the anchor",
      GatewayAnchor.rulesInPlace(text: anchorWithTheRules, address: "192.168.2.39", port: 18081))
check("the rules of the gateway are not seen with another address",
      !GatewayAnchor.rulesInPlace(text: anchorWithTheRules, address: "192.168.2.40", port: 18081))
check("the rules of the gateway are not seen with another port",
      !GatewayAnchor.rulesInPlace(text: anchorWithTheRules, address: "192.168.2.39", port: 18080))
check("the rules of the gateway are not seen in an empty anchor",
      !GatewayAnchor.rulesInPlace(text: "", address: "192.168.2.39", port: 18081))
check("the rules of the gateway are not seen without an address",
      !GatewayAnchor.rulesInPlace(text: anchorWithTheRules, address: "", port: 18081))
check("the rules of the gateway are not seen without a port",
      !GatewayAnchor.rulesInPlace(text: anchorWithTheRules, address: "192.168.2.39", port: 0))

// ---------------------------------------------------------------------------
// What goes into the anchor.
// ---------------------------------------------------------------------------

// The rules of the gateway are the rules of the translation, and nothing else.
//
// The options of the filter belong to the beginning of the ruleset and may
// only be given in the rules of the machine, and the rules of the filtering
// may not come before the rules of the translation: a rule of the filtering
// part in the middle of the translation is a rule the filter refuses.
let rules = GatewayFilter.Rules(interface: "en0",
                                 address: "192.168.2.39",
                                 subnet: "192.168.2.0/24",
                                 redirectPort: 18081)
let rulesText = rules.text
check("the rules of the gateway are the rules of the translation",
      rulesText.contains("rdr pass on en0"))
check("the rules of the gateway have no options in them",
      !rulesText.contains("set timeout"))
check("the rules of the gateway have no anchor in them",
      !rulesText.contains("anchor"))
check("the rules of the gateway have no rule of the filtering in them",
      !rulesText.contains("\npass ") && !rulesText.contains("\nblock ") && !rulesText.contains("\nmatch "))
check("the rules of the gateway are the ones the check looks for",
      rulesText.contains("-> 192.168.2.39 port 18081"))
check("the rules of the gateway are seen in the text of an anchor",
      GatewayAnchor.rulesInPlace(text: rulesText, address: "192.168.2.39", port: 18081))

// ---------------------------------------------------------------------------
// The way the helper works with the anchor.
// ---------------------------------------------------------------------------

let helperDir = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
let filterSource = (try? String(contentsOfFile: helperDir + "/GatewayFilter.swift", encoding: .utf8)) ?? ""
let anchorSource = (try? String(contentsOfFile: helperDir + "/GatewayAnchor.swift", encoding: .utf8)) ?? ""
let helperSource = (try? String(contentsOfFile: helperDir + "/GatewayHelper.swift", encoding: .utf8)) ?? ""

func callsIt(_ source: String, _ needle: String) -> Bool {
    return source.contains(needle)
}

// A needle of several lines: a piece of code that is written in a certain
// way, and not only in a certain word.
func callsIt(_ source: String, _ lines: [String]) -> Bool {
    return source.contains(lines.joined(separator: "\n"))
}

// The gateway goes into the anchor when the point of the machine is there.
//
// The two ways the rules can be in are told apart by these lines and not by
// a word: a word that is somewhere else in the file would not say which way
// the rules went.
check("the gateway goes into the anchor when the point of the machine is there",
      callsIt(filterSource, [
        "if GatewayAnchor.isAttached() {",
        "            return enableInAnchor(rules: rules)",
        "        }",
        "        return enableInTheRulesOfTheMachine(rules: rules)",
      ]))
check("the rules of the gateway are written into the file of the anchor",
      callsIt(filterSource, ["switch GatewayAnchor.write(rules.text) {"]))
check("the rules of the anchor are loaded into the filter",
      callsIt(filterSource, ["switch GatewayAnchor.load() {"]))
check("the helper knows that the rules are in an anchor",
      callsIt(filterSource, ["theRulesAreInAnAnchor = true"]))

// The check looks at the anchor as well as at the rules of the machine.
//
// The rules of an anchor are not in the rules of the machine, and a check
// that only looks at the rules of the machine says that the rules of the
// gateway are gone while they are there.
check("the check looks at the anchor as well as at the rules of the machine",
      callsIt(filterSource, [
        "if GatewayAnchor.isAttached() {",
        "            let text = GatewayAnchor.rulesSnapshot()",
        "            if GatewayAnchor.rulesInPlace(text: text, address: address, port: port) { return true }",
      ]))

// The anchor is emptied when the gateway goes off.
check("the anchor is emptied when the gateway goes off",
      callsIt(filterSource, ["GatewayAnchor.flush()"]))
check("the rules of the machine are left alone when the rules were in an anchor",
      callsIt(filterSource, [
        "if theRulesAreInAnAnchor {",
        "            // the rules of the machine were never touched, and they are not",
      ]))

// The event package writes down the rules of the anchor.
check("the event package writes down the rules of the anchor",
      callsIt(helperSource, ["GatewayAnchor.rulesSnapshot()"]))

// The anchor is loaded into the filter with the name of the anchor, and the
// file of the anchor is checked before it is loaded.
check("the anchor is loaded into the filter with the name of the anchor",
      callsIt(anchorSource, ["[\"-a\", name, \"-f\", rulesPath]"]))
check("the anchor is checked before it is loaded",
      callsIt(anchorSource, ["[\"-n\", \"-a\", name, \"-f\", rulesPath]"]))
check("the anchor is emptied with the name of the anchor",
      callsIt(anchorSource, ["[\"-a\", name, \"-F\", \"all\"]"]))
check("the rules of the anchor are read with the name of the anchor",
      callsIt(anchorSource, ["[\"-a\", name, \"-s\", \"nat\"]"]))

// The helper never writes the file of the machine.
//
// The file of the machine is read by macOS itself, and a system update writes
// it out again: a helper that writes it is a helper that fights with the
// machine. The rules of the gateway go into an anchor of their own, and the
// file of the machine is not touched at all.
check("the helper never writes the file of the machine",
      !callsIt(filterSource, "write(toFile: baseRulesPath")
      && !callsIt(filterSource, "String(contentsOfFile: baseRulesPath, encoding: .utf8).write")
      && !callsIt(anchorSource, "baseRulesPath"))
check("the rules of the machine are only read, never written",
      filterSource.contains("try? String(contentsOfFile: baseRulesPath, encoding: .utf8)")
      && !filterSource.contains("try? String(contentsOfFile: baseRulesPath, encoding: .utf8) {\n        var"))

// ---------------------------------------------------------------------------
// The end.
// ---------------------------------------------------------------------------

if fails == 0 {
    print("gateway_anchor_tests: all ok")
} else {
    print("gateway_anchor_tests: \(fails) failed")
    exit(1)
}
