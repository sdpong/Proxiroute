import Foundation

// Which rules are put back when the machine took them away.
//
// The helper remembers the rules the gateway was turned on with, and it puts
// them back when the machine takes them away. But those rules name the
// address this machine had at that moment, and the card may have been given
// another address since: putting them back then sends the traffic of the
// clients to an address that is not there any more, and a client that is
// sent there has no internet at all.
//
// So the address of the card is read now, the network of the clients is read
// now, and the address the app is waiting on is read now - and the rules
// that are put back are the ones that are right now.
//
// The whole thing is a value with no door to the machine in it, so that it
// can be looked at and tried without a filter and without a root.
enum GatewayRulesPlan {

    // What is known at the moment.
    struct Facts: Equatable {
        // the address the armed rules point at
        let armedAddress: String
        // the network of the clients, as the armed rules say it
        let armedSubnet: String
        // the addresses the card has now
        let cardAddresses: [String]
        // the network of the clients, as the card says it now. It is empty
        // when the card cannot say.
        let cardSubnet: String
        // the address the app is waiting on, when somebody is waiting
        let appAddress: String?
        // WP14: the ipv6 address the armed rules point at and the ipv6
        // address the card has now. Both are nil when neither family was
        // there when the rules were made - the old shape of the facts.
        let armedAddressV6: String?
        let cardAddressV6: String?

        init(armedAddress: String,
             armedSubnet: String,
             cardAddresses: [String],
             cardSubnet: String,
             appAddress: String?,
             armedAddressV6: String? = nil,
             cardAddressV6: String? = nil) {
            self.armedAddress = armedAddress
            self.armedSubnet = armedSubnet
            self.cardAddresses = cardAddresses
            self.cardSubnet = cardSubnet
            self.appAddress = appAddress
            self.armedAddressV6 = armedAddressV6
            self.cardAddressV6 = cardAddressV6
        }
    }

    // What is to be done.
    enum Decision: Equatable {
        // the rules the gateway was turned on with are put back
        case theArmedRules
        // rules made again for another address are put back
        case rulesFor(address: String, subnet: String)
        // nothing is put back
        case nothing(reason: String)
    }

    // The decision.
    static func decide(_ facts: Facts) -> Decision {
        // The network of the clients, as the card says it now. A card that
        // cannot say keeps the network of the armed rules: a rule with an
        // empty network takes in nothing.
        let subnet = facts.cardSubnet.isEmpty ? facts.armedSubnet : facts.cardSubnet

        // The address the rules point at is still an address of the card, and
        // the network of the clients is the same, and the ipv6 address of
        // the card is the same: the rules are still right, and they are put
        // back as they are.
        let sameV6 = facts.armedAddressV6 == facts.cardAddressV6
        if facts.cardAddresses.contains(facts.armedAddress), facts.armedSubnet == subnet, sameV6 {
            return .theArmedRules
        }
        // The address is still right, the network of the clients is not (or
        // the ipv6 address of the card changed): the rules have to say so.
        if facts.cardAddresses.contains(facts.armedAddress) {
            return .rulesFor(address: facts.armedAddress, subnet: subnet)
        }
        // The card has another address now. The app is waiting on one of
        // them: the rules are made again for that address, and the traffic
        // of the clients is taken in where the app is waiting for it.
        //
        // The app is the one that carries the traffic, so its address is the
        // one the rules have to point at - not the one the helper remembers.
        if let appAddress = facts.appAddress, facts.cardAddresses.contains(appAddress) {
            return .rulesFor(address: appAddress, subnet: subnet)
        }
        // Nobody is waiting on an address of the card. The rules that are put
        // back would point at an address that is not there any more, and
        // that is worse than no rules at all: no rules let the traffic of the
        // clients go straight out to the router of the network, and rules
        // that point at a place where nobody waits send it nowhere.
        return .nothing(reason: "the card has another address now (\(facts.cardAddresses.joined(separator: ", "))) and nobody is waiting on it")
    }
}
