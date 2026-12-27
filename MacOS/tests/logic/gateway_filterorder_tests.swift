import Foundation

// The order of the steps when the gateway is turned on.
//
// The rules of the gateway go into /dev/pf, and that door is closed while
// the filter of the machine is off. The filter is off in exactly the moment
// the gateway mode took the gateway back and turned the filter off with it.
//
// It was measured: the app asked for the gateway again and again, and every
// answer was "pfctl: /dev/pf: Permission denied". The gateway could not be
// turned on again at all.
//
// So the order is: the filter first, then the rules, then the forwarding.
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

// The body of one function of the source.
func body(of source: String, named name: String) -> String {
    let pieces = source.components(separatedBy: "private static func ")
    for piece in pieces {
        if piece.hasPrefix(name + "(") {
            return piece
        }
    }
    return ""
}

// The body of a static function that is not private.
func plainBody(of source: String, named name: String) -> String {
    let pieces = source.components(separatedBy: "static func ")
    for piece in pieces {
        if piece.hasPrefix(name + "(") {
            return piece
        }
    }
    return ""
}

// Where something is in a piece of text.
func place(of needle: String, in text: String) -> Int? {
    guard let range = text.range(of: needle) else { return nil }
    return text.distance(from: text.startIndex, to: range.lowerBound)
}

// How many times a call is there in the code (and not in a comment).
func countOfCalls(_ call: String, in source: String) -> Int {
    var count = 0
    for line in source.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        if trimmed.contains(call) { count += 1 }
    }
    return count
}

print("gateway filter order tests:")

let helperDir = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
let helperSource = (try? String(contentsOfFile: helperDir + "/GatewayFilter.swift",
                                 encoding: .utf8)) ?? ""
check("the source of the filter is there", !helperSource.isEmpty)

// ---------------------------------------------------------------------------
// The rules go into an anchor.
// ---------------------------------------------------------------------------

let anchor = body(of: helperSource, named: "enableInAnchor")
check("the way into the anchor is there", !anchor.isEmpty)

let anchorFilter = place(of: "turnTheFilterOn(", in: anchor)
let anchorLoad = place(of: "GatewayAnchor.load()", in: anchor)
let anchorForwarding = place(of: "turnTheForwardingOn(", in: anchor)

check("the filter is turned on before the rules are loaded into the anchor",
      anchorFilter != nil && anchorLoad != nil && anchorFilter! < anchorLoad!)
check("the forwarding is turned on after the rules are loaded into the anchor",
      anchorForwarding != nil && anchorLoad != nil && anchorForwarding! > anchorLoad!)

// ---------------------------------------------------------------------------
// The rules go into the rules of the machine (the older way).
// ---------------------------------------------------------------------------

let machine = body(of: helperSource, named: "enableInTheRulesOfTheMachine")
check("the way into the rules of the machine is there", !machine.isEmpty)

let machineFilter = place(of: "turnTheFilterOn(", in: machine)
let machineLoad = place(of: "\"-f\", gatewayRulesPath]", in: machine)
let machineForwarding = place(of: "turnTheForwardingOn(", in: machine)

check("the filter is turned on before the rules are loaded into the machine",
      machineFilter != nil && machineLoad != nil && machineFilter! < machineLoad!)
check("the forwarding is turned on after the rules are loaded into the machine",
      machineForwarding != nil && machineLoad != nil && machineForwarding! > machineLoad!)

// ---------------------------------------------------------------------------
// The two steps are two steps, and they are used.
// ---------------------------------------------------------------------------

check("the step that turns the filter on is a step of its own",
      body(of: helperSource, named: "turnTheFilterOn").contains("\"-E\""))
check("the step that turns the forwarding on is a step of its own",
      body(of: helperSource, named: "turnTheForwardingOn").contains("net.inet.ip.forwarding=1"))
check("the step that turns the filter on is called in both ways in",
      countOfCalls("turnTheFilterOn(", in: helperSource) >= 2)
check("the step that turns the forwarding on is called in both ways in",
      countOfCalls("turnTheForwardingOn(", in: helperSource) >= 2)

// ---------------------------------------------------------------------------
// The forwarding that was on before the gateway is not the gateway's to turn
// off again: the same rule for ipv4 as for ipv6.
// ---------------------------------------------------------------------------

check("the gateway remembers that it turned the ipv4 forwarding on",
      body(of: helperSource, named: "turnTheForwardingOn")
        .contains("if !wasOn { forwardingEnabledByTheGateway = true }"))
let disable = plainBody(of: helperSource, named: "disable")
check("the ipv4 forwarding is turned off only when the gateway turned it on",
      disable.contains("if forwardingEnabledByTheGateway {")
        && disable.contains("net.inet.ip.forwarding=0"))

if fails > 0 {
    print("gateway filter order tests: \(fails) FAIL")
    exit(1)
}
print("gateway filter order tests: all pass")
