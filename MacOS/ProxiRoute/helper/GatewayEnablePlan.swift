import Foundation

// What the machine looks like when the gateway could not be turned on.
//
// The gateway mode has two switches on the machine: the rules of the filter,
// and the forwarding of the machine. The rules point at the port the app
// waits on, and the forwarding carries the traffic of the clients.
//
// Both of them are needed, and one of them alone is worse than neither:
//
//   - the rules without the app: the traffic of the clients is sent to a
//     place where nobody waits, and the clients have no network at all;
//   - the forwarding without the rules: the traffic of the clients goes out
//     of the proxy, and the gateway mode is there to stop exactly that.
//
// So the gateway is either wholly on or wholly off. **A half-open gateway is
// a state that must not exist**, and this is what says what the machine is
// put back to when the gateway could not be turned on.
//
// The whole thing is a value with no door to the machine in it, so that it
// can be looked at and tried without a filter and without a root.
enum GatewayEnablePlan {

    // What is known when the gateway could not be turned on.
    struct Facts: Equatable {
        // did the rules of the gateway go into the filter
        let theRulesWentIn: Bool
        // was the gateway on before this attempt
        let theGatewayWasOn: Bool
        // did this attempt turn the filter of the machine on
        let theFilterWasTurnedOnHere: Bool
        // did this attempt turn the forwarding of the machine on
        let theForwardingWasTurnedOnHere: Bool
    }

    // What has to be put back.
    enum Step: Equatable {
        // the file of the rules says that the rules are in the filter, and
        // they are not: a file that lies is worse than no file at all
        case theFileOfTheRules
        // the filter of the machine was turned on by this attempt
        case theFilterOfTheMachine
        // the forwarding of the machine was turned on by this attempt
        case theForwardingOfTheMachine
    }

    // What is to be done.
    enum Decision: Equatable {
        // the rules are in the filter: the gateway is on
        case theGatewayIsOn
        // the gateway was on and could not be put in place again: it is
        // taken back whole, and the machine is put back the way it was
        case theGatewayIsTakenBack
        // the gateway was off and could not be turned on: it stays off, and
        // only what this attempt turned on is put back
        case theGatewayStaysOff(putBack: [Step])
    }

    // The decision.
    static func decide(_ facts: Facts) -> Decision {
        // The rules are in the filter: the gateway is on, and there is
        // nothing to put back.
        if facts.theRulesWentIn {
            return .theGatewayIsOn
        }

        // The rules are not in the filter, so the gateway is not on.
        //
        // It was on before this attempt: it is taken back whole. The rules
        // that are in the filter are the ones of the old address, and the
        // app is not waiting on that address any more - so the traffic of
        // the clients would be sent to a place where nobody waits. That is
        // the state this round's twenty-seventh measured, and it is the
        // worst of the three: the machine looks like a gateway and is not
        // one.
        if facts.theGatewayWasOn {
            return .theGatewayIsTakenBack
        }

        // It was off before this attempt: it stays off, and only what this
        // attempt turned on is put back.
        //
        // The file of the rules goes in any case: it says that the rules
        // are in the filter, and they are not.
        var putBack: [Step] = [.theFileOfTheRules]
        if facts.theFilterWasTurnedOnHere {
            putBack.append(.theFilterOfTheMachine)
        }
        if facts.theForwardingWasTurnedOnHere {
            putBack.append(.theForwardingOfTheMachine)
        }
        return .theGatewayStaysOff(putBack: putBack)
    }
}
