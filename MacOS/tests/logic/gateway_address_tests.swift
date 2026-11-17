import Foundation

// The gateway follows the card and the address of this machine.
//
// The traffic of the clients is redirected to an address of this machine, and
// the app waits on that address. When the machine is given another address on
// the network of the clients, the rules point at an address that is not there
// any more, and the traffic of the clients is sent to a place where nobody
// waits for it.
//
// These are the parts of it that can be checked without a machine that is
// really the gateway of a network.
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
// What the move did, in the order it did it.
// ---------------------------------------------------------------------------

final class Recorder {
    var calls: [String] = []
    var listenSucceeds = true
    var rulesSucceed = true

    var actions: GatewayAddressMover.Actions {
        return GatewayAddressMover.Actions(
            listen: { [weak self] address in
                self?.calls.append("listen \(address)")
                return self?.listenSucceeds ?? false
            },
            putRulesInPlace: { [weak self] address in
                self?.calls.append("rules \(address)")
                return self?.rulesSucceed ?? false
            },
            tellTheClients: { [weak self] address in
                self?.calls.append("clients \(address)")
            })
    }
}

// a gateway that is where it should be
func inOrder() -> GatewayAddressMover.Machine {
    return GatewayAddressMover.Machine(
        interface: "en0",
        rulesInterface: "en0",
        listeningAddress: "192.168.2.39",
        rulesAddress: "192.168.2.39",
        clientsAddress: "192.168.2.39",
        addressesOnCard: ["192.168.2.39"])
}

// The plan of a machine, or a plan that says that nothing has to be done.
//
// A test that takes the plan apart must not fall over when the plan is not
// there: a plan that is missing is a thing the test has to say is missing.
func planOf(_ machine: GatewayAddressMover.Machine) -> GatewayAddressMover.Plan {
    if let plan = GatewayAddressMover.plan(machine) { return plan }
    return GatewayAddressMover.Plan(address: "", listen: false, rules: false, clients: false)
}

print("gateway address tests:")

// ---------------------------------------------------------------------------
// A gateway that is where it should be is left alone.
// ---------------------------------------------------------------------------

check("a gateway that is where it should be is not moved",
      GatewayAddressMover.plan(inOrder()) == nil)

// a card with a second address does not make the gateway run away
let twoAddresses = GatewayAddressMover.Machine(
    interface: "en0",
    rulesInterface: "en0",
    listeningAddress: "192.168.2.39",
    rulesAddress: "192.168.2.39",
    clientsAddress: "192.168.2.39",
    addressesOnCard: ["192.168.2.39", "10.0.0.7"])
check("a card with a second address does not move the gateway",
      GatewayAddressMover.plan(twoAddresses) == nil)

// a card without an address has nowhere to go
let noAddress = GatewayAddressMover.Machine(
    interface: "en0",
    rulesInterface: "en0",
    listeningAddress: "192.168.2.39",
    rulesAddress: "192.168.2.39",
    clientsAddress: "192.168.2.39",
    addressesOnCard: [])
check("a card without an address does not move the gateway",
      GatewayAddressMover.plan(noAddress) == nil)

// ---------------------------------------------------------------------------
// The machine was given another address.
// ---------------------------------------------------------------------------

// the rules point at the address of the past, and the address of the past is
// not an address of the card any more
let moved = GatewayAddressMover.Machine(
    interface: "en0",
    rulesInterface: "en0",
    listeningAddress: "192.168.2.39",
    rulesAddress: "192.168.2.39",
    clientsAddress: "192.168.2.39",
    addressesOnCard: ["192.168.254.205"])

let plan = GatewayAddressMover.plan(moved)
check("a gateway on an address that is not there any more is moved", plan != nil)
check("the gateway goes to the address the card has now",
      plan?.address == "192.168.254.205")
check("the app waits on the new address", plan?.listen == true)
check("the rules point at the new address", plan?.rules == true)
check("the clients are given the new address", plan?.clients == true)

// ---------------------------------------------------------------------------
// The order of the move.
// ---------------------------------------------------------------------------

let recorder = Recorder()
let outcome = GatewayAddressMover.move(planOf(moved), recorder.actions)
check("the move gets through", outcome == .moved(to: "192.168.254.205"))
check("the app waits on the address, then the rules point at it, then the clients are given it",
      recorder.calls == ["listen 192.168.254.205",
                         "rules 192.168.254.205",
                         "clients 192.168.254.205"])

// ---------------------------------------------------------------------------
// The rules do not point at an address nobody waits on.
// ---------------------------------------------------------------------------

let noListener = Recorder()
noListener.listenSucceeds = false
let failed = GatewayAddressMover.move(planOf(moved), noListener.actions)
check("a move that cannot wait on the address does not get through",
      failed != .moved(to: "192.168.254.205"))
check("the rules do not point at an address nobody waits on",
      noListener.calls == ["listen 192.168.254.205"])

// ---------------------------------------------------------------------------
// The clients are not given an address the rules do not point at.
// ---------------------------------------------------------------------------

let noRules = Recorder()
noRules.rulesSucceed = false
let noRulesOutcome = GatewayAddressMover.move(planOf(moved), noRules.actions)
check("a move whose rules do not get through does not get through",
      noRulesOutcome != .moved(to: "192.168.254.205"))
check("the clients are not given an address the rules do not point at",
      noRules.calls == ["listen 192.168.254.205", "rules 192.168.254.205"])

// ---------------------------------------------------------------------------
// A part that is in place is not done again.
// ---------------------------------------------------------------------------

// the app waits on the address of the card now, and the rules still point at
// the address of the past
let halfMoved = GatewayAddressMover.Machine(
    interface: "en0",
    rulesInterface: "en0",
    listeningAddress: "192.168.254.205",
    rulesAddress: "192.168.2.39",
    clientsAddress: "192.168.254.205",
    addressesOnCard: ["192.168.254.205"])

let halfPlan = GatewayAddressMover.plan(halfMoved)
check("the app is not started again when it already waits on the address",
      halfPlan?.listen == false)
check("the rules are put in place again", halfPlan?.rules == true)
check("the clients are given the address they already have", halfPlan?.clients == false)

let halfRecorder = Recorder()
_ = GatewayAddressMover.move(planOf(halfMoved), halfRecorder.actions)
check("the open connections are not dropped for nothing",
      halfRecorder.calls == ["rules 192.168.254.205"])

// ---------------------------------------------------------------------------
// The card the person chose is the card the rules are for.
// ---------------------------------------------------------------------------

let otherCard = GatewayAddressMover.Machine(
    interface: "en1",
    rulesInterface: "en0",
    listeningAddress: "10.0.0.5",
    rulesAddress: "192.168.2.39",
    clientsAddress: "10.0.0.5",
    addressesOnCard: ["10.0.0.5"])

let cardPlan = GatewayAddressMover.plan(otherCard)
check("the gateway goes to the card the person chose", cardPlan?.address == "10.0.0.5")
check("the rules are made for the card the person chose", cardPlan?.rules == true)
check("the app waits on the address of the card the person chose", cardPlan?.listen == false)

// ---------------------------------------------------------------------------
// The app asks the mover, and it asks it in the poll.
// ---------------------------------------------------------------------------

// A line that calls something, and not a line that talks about it: the name
// of the function is in the source either way, and a line that is commented
// out says nothing about what the app does.
func callsIt(_ source: String, _ call: String) -> Bool {
    for line in source.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        if trimmed.contains(call) { return true }
    }
    return false
}

let appSources = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
let controllerSource = (try? String(contentsOfFile: appSources + "/GatewayController.swift",
                                     encoding: .utf8)) ?? ""
check("the source of the controller is there", !controllerSource.isEmpty)
check("the app asks the mover what has to be done",
      callsIt(controllerSource, "GatewayAddressMover.plan(machine)"))
check("the app moves the gateway with the mover",
      callsIt(controllerSource, "GatewayAddressMover.move(plan, actions)"))
check("the app asks the question in the poll of the helper",
      callsIt(controllerSource, "followTheAddress(result.response)"))
check("the app waits on the address before the rules point at it",
      callsIt(controllerSource, "self.dataPlane.start(address: address)"))

if fails > 0 {
    print("gateway address tests: \(fails) FAIL")
    exit(1)
}
print("gateway address tests: all pass")
