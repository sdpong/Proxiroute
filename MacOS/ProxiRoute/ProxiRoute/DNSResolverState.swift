import Foundation

// What the app knows about the resolvers of the card of the machine.
//
// The provider of the dns proxy takes the questions of the machine that go to
// an ipv4 resolver into the tunnel: they never leave the machine, and the
// names are asked of the resolver of the proxy over tls.
//
// The questions that go to an ipv6 resolver are not taken. They go out of the
// machine in plain text, with the names in them - it was measured on the
// twenty sixth of November 2026 on this machine, and the capture of the round
// has the names of the machine in it.
//
// So the card of the machine is not given the ipv6 resolver while the entry
// of the dns proxy is on, and it is given it again when the entry goes off.
// The helper of the gateway mode does the work, because the resolvers of a
// card are a thing of the system.
//
// The app is the one that writes the entry, so the app is the one that says
// when the entry is on and when it is off. When the helper is not there, the
// app says that the names go out in plain text over ipv6, and it does not
// say that they do not.
enum DNSResolverState: Equatable {

    // The helper of the gateway mode is not there.
    //
    // Nobody can take the ipv6 resolver of the card away, and the names of
    // the machine that go over ipv6 go out in plain text.
    case noHelper

    // The ipv6 resolver of the card is taken away.
    //
    // The questions of the machine go to the ipv4 resolver, and the provider
    // of the dns proxy takes them into the tunnel.
    case takenAway

    // The card is given the resolvers it had.
    //
    // The entry of the dns proxy is off, and the machine asks the resolvers
    // of the network the way it did before.
    case inPlace

    // The helper did not say.
    case unknown

    // What the helper said.
    //
    // An answer that does not say whether the ipv6 resolver is taken away is
    // an answer that says nothing: the app does not guess.
    static func from(_ response: GatewayProtocol.Response?) -> DNSResolverState {
        guard let response else { return .noHelper }
        guard let hidden = response.resolversHidden else { return .unknown }
        return hidden ? .takenAway : .inPlace
    }

    // The words for the window.
    var title: String {
        switch self {
        case .noHelper: return L10n.t("The helper of the gateway mode is not installed")
        case .takenAway: return L10n.t("The IPv6 resolver of the router is not offered to this Mac")
        case .inPlace: return L10n.t("The IPv6 resolver of the router is offered to this Mac")
        case .unknown: return L10n.t("The state of the resolvers is not known")
        }
    }

    // The words for the window, in full.
    var detail: String {
        switch self {
        case .noHelper:
            return L10n.t("The names this Mac asks over IPv6 go to the router in plain text. The helper of the gateway mode is the one that can take the IPv6 resolver of the card away, and it is not installed.")
        case .takenAway:
            return L10n.t("The names of this Mac are asked of the IPv4 resolver only, and the DNS proxy takes them into the tunnel. The IPv6 resolver of the router is put back when the DNS proxy goes off.")
        case .inPlace:
            return L10n.t("The card is given the resolvers it had. The names this Mac asks over IPv6 go to the router in plain text.")
        case .unknown:
            return L10n.t("The helper of the gateway mode did not say what the card is given.")
        }
    }

    // Whether the names of this machine can go out in plain text over ipv6.
    var leaksOverIPv6: Bool {
        switch self {
        case .noHelper, .inPlace, .unknown: return true
        case .takenAway: return false
        }
    }
}
