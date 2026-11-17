import Foundation

// The gateway follows the card and the address of this machine.
//
// The traffic of the clients is redirected to an address of this machine, and
// the app waits on that address. The rules of the filter say which address
// that is, and they say it as it was when the gateway was turned on.
//
// When the machine is given another address on that network - the router
// hands out another lease, the network of the clients is another one - the
// rules point at an address that is not there any more, and the traffic of
// the clients is sent to a place where nobody waits for it.
//
// Nobody used to notice. The path of the machine says that the network is
// there, and it does not say which address the machine has on it: the path
// changes when the network comes and goes, and it does not change when the
// address changes. The rules kept pointing at the address of the past, the app
// kept waiting on it, and everybody said that the gateway was on.
//
// This is the part that says what has to be done and in which order:
//
//   1. the app waits on the address,
//   2. the rules of the filter point at the address,
//   3. the clients are given the address.
//
// The first one is before the second one because a rule that points at an
// address nobody waits on sends the traffic of the clients nowhere. The third
// one is after the second one because a client that is given the new address
// before the rules point at it sends its traffic straight out of the redirect.
//
// The order is the whole point of this file, and it is why the steps are
// given as functions: the order can be seen in a test without a machine that
// is really the gateway of a network.
enum GatewayAddressMover {

    // What the gateway is doing right now.
    struct Machine {
        // the card the traffic of the clients comes in through
        let interface: String
        // the card the rules of the filter are for
        let rulesInterface: String?
        // the address the app waits on
        let listeningAddress: String?
        // the address the rules of the filter point at
        let rulesAddress: String?
        // the address the clients are given
        let clientsAddress: String?
        // the addresses the card has right now
        let addressesOnCard: [String]
    }

    // What a move does.
    struct Actions {
        // the app starts waiting on the address
        let listen: (String) -> Bool
        // the rules of the filter are put in place for the address
        let putRulesInPlace: (String) -> Bool
        // the clients are given the address
        let tellTheClients: (String) -> Void
    }

    // What a move is made of.
    //
    // A part that is already in place is not done again: the app that waits
    // on the address does not have to be started again, and the connections
    // that are open are not dropped for nothing.
    struct Plan {
        // the address the gateway ends up on
        let address: String
        // the app has to wait on it
        let listen: Bool
        // the rules of the filter have to point at it
        let rules: Bool
        // the clients have to be given it
        let clients: Bool
    }

    enum Outcome: Equatable {
        // the gateway is on the address now
        case moved(to: String)
        // the move did not get through
        case failed(reason: String)
    }

    // What has to be done, if anything.
    //
    // It is nothing when the gateway is already where it should be: the
    // address the app waits on is an address of the card, the rules are for
    // that card and point at that address, and the clients are given it.
    static func plan(_ machine: Machine) -> Plan? {
        let card = machine.interface.trimmingCharacters(in: .whitespaces)
        guard !card.isEmpty else { return nil }

        // The address the gateway should be on.
        //
        // The address the app waits on is still an address of the card, and
        // the rules are for that card: the gateway stays where it is. A card
        // may have more than one address, and the gateway does not run away
        // from the address it has because another one showed up.
        //
        // Otherwise the gateway goes to the address the card has now. The
        // first one of them is the address the app has always used for that
        // card, and it is the one the rules of the filter are made for.
        let address: String
        if let listening = machine.listeningAddress,
           machine.rulesInterface == card,
           machine.addressesOnCard.contains(listening) {
            address = listening
        } else {
            guard let first = machine.addressesOnCard.first else { return nil }
            address = first
        }

        let listen = machine.listeningAddress != address
        let rules = machine.rulesInterface != card || machine.rulesAddress != address
        let clients = machine.clientsAddress != address
        guard listen || rules || clients else { return nil }
        return Plan(address: address, listen: listen, rules: rules, clients: clients)
    }

    // The move, in the order it has to be done in.
    static func move(_ plan: Plan, _ actions: Actions) -> Outcome {
        // The app waits on the address before the rules point at it: a rule
        // that points at an address nobody waits on sends the traffic of the
        // clients nowhere.
        if plan.listen, !actions.listen(plan.address) {
            return .failed(reason: "The app cannot wait on \(plan.address).")
        }
        // The rules point at the address before the clients are given it: a
        // client that is given an address the rules do not point at sends its
        // traffic straight out of the redirect.
        if plan.rules, !actions.putRulesInPlace(plan.address) {
            return .failed(reason: "The rules of the filter cannot point at \(plan.address).")
        }
        if plan.clients {
            actions.tellTheClients(plan.address)
        }
        return .moved(to: plan.address)
    }
}
