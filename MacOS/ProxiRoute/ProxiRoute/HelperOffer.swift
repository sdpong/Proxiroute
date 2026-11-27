import Foundation

// Whether the way to install the helper of the gateway mode is offered.
//
// The helper is named after the gateway mode because that is where it came
// from, and the running mode used to decide whether it could be installed at
// all: the button that puts it in place was in the card of the gateway, and
// that card was only shown in the gateway mode. A machine that ran the tunnel
// had no way to get the helper - and the helper is the one program of root
// that can take the ipv6 resolver of the card away, so the names of that
// machine went out over ipv6 in plain text and there was no door to close
// them.
//
// The decision is here and not in a window: it is asked with the running
// mode, the state of the helper and the state of the resolvers, and it gives
// an answer and the reason for it. A rule that lives only in a window cannot
// be looked at without a machine.
//
// What was not measured: that the helper can be put in place on a machine
// that is not the gateway of its network. The installer of the app does the
// same work as the installer of the package, and the helper travels inside
// the app bundle, so the way in is there in every mode - but nobody watched
// it happen on a machine that runs the tunnel.

enum HelperOffer {

    // Why the way to install the helper is offered.
    //
    // The reasons are told apart here and not in the windows, because the
    // windows say different things for them: a machine that is the gateway
    // of its network is told that the gateway does not work without the
    // helper, and a machine that runs the tunnel is told what the helper is
    // wanted for, because the name of it is of the gateway and the thing it
    // does for is not.
    enum Why: Equatable {
        // The gateway mode does not work at all without the helper.
        case theGatewayNeedsIt

        // The card of the machine is still given the ipv6 resolver of the
        // router, so the names this Mac asks over ipv6 go out in plain text.
        case theNamesGoOutInPlainText

        // Nobody has said what the card is given. The helper is the one that
        // can say it, and the one that can change it.
        case theStateIsNotKnown
    }

    // Why the way to install the helper is not offered.
    enum Because: Equatable {
        // The helper is on the machine: there is nothing to install.
        case theHelperIsThere

        // The card is already as it should be: the names do not go out in
        // plain text over ipv6, and there is nothing to fix.
        case theResolversAreTakenAway

        // The app does not know yet what it is doing, and it does not ask for
        // the password of an administrator on a guess.
        case theModeIsNotKnown
    }

    // The answer, and the reason for it.
    enum Verdict: Equatable {
        case offer(Why)
        case noOffer(Because)

        // Whether the way to install the helper is on the screen.
        var isOffered: Bool {
            if case .offer = self { return true }
            return false
        }

        // The reason of the offer, when there is an offer.
        var why: Why? {
            if case .offer(let why) = self { return why }
            return nil
        }

        // The reason there is no offer, when there is none.
        var because: Because? {
            if case .noOffer(let because) = self { return because }
            return nil
        }
    }

    // Whether the way to install the helper is offered.
    //
    // The running mode is not the deciding thing any more. The helper is
    // what takes the ipv6 resolver of the card away, and the names of the
    // machine go out in plain text over ipv6 in every mode of the app: the
    // mode only says what the traffic of the machine goes through, and not
    // whether the names go out in plain text. The mode is asked for the
    // reason of the answer, so that the window can say on this machine what
    // the helper is wanted for.
    //
    // The mode may be nil: the app knows its own mode, but a rule that is
    // asked of a machine has to have an answer for every state of one, and
    // the state in which the app does not know what it is doing is one of
    // them. Nothing is offered then.
    static func shouldOffer(runtimeMode: RuntimeMode?,
                            helperIsInstalled: Bool,
                            resolverState: DNSResolverState) -> Verdict {
        // The helper is on the machine: there is nothing to install, and the
        // button would be a button that does nothing.
        guard !helperIsInstalled else {
            return .noOffer(.theHelperIsThere)
        }

        // The card is already as it should be: the ipv6 resolver of it is
        // taken away, so the names do not go out in plain text over ipv6 and
        // there is nothing to fix.
        //
        // The app does not guess this: the state of the resolvers is what
        // the helper said, and a state that says the resolver is taken away
        // is a helper that is there.
        guard resolverState.leaksOverIPv6 else {
            return .noOffer(.theResolversAreTakenAway)
        }

        // The app does not know yet what it is doing.
        guard let mode = runtimeMode else {
            return .noOffer(.theModeIsNotKnown)
        }

        // The gateway mode needs the helper to work at all, and the tunnel
        // mode needs it to keep the names of the machine from going out in
        // plain text over ipv6. They are the same door, and the round 97
        // found that the tunnel mode could not see it.
        if mode == .gateway {
            return .offer(.theGatewayNeedsIt)
        }
        if resolverState == .unknown {
            return .offer(.theStateIsNotKnown)
        }
        return .offer(.theNamesGoOutInPlainText)
    }
}

// The words for the reason of the offer.
//
// They are the words of the app, so they are here and not in the windows
// that show them: the window of the dns says them, and the card of the
// settings says what the helper is.
//
// What they do not say: that the names are not going out in plain text. The
// helper takes the ipv6 resolver of the card away while the entry of the dns
// proxy is on, and the entry is put back when it goes off - that is the
// design of the app and not a promise of this text.
extension HelperOffer.Why {

    var words: String {
        switch self {
        case .theGatewayNeedsIt:
            return L10n.t("The gateway mode does not work without the helper: it is the program of root that loads the rules of the packet filter and turns the forwarding of the machine on. It is also the one that can take the IPv6 resolver of the card away, so that the names this Mac asks over IPv6 do not go to the router in plain text while the DNS proxy is on.")
        case .theNamesGoOutInPlainText:
            return L10n.t("The helper of the gateway mode is the one program of root that can take the IPv6 resolver of the card away. It is named after the gateway mode, and putting it in place here does not turn the gateway on and does not change the traffic of this machine: it gives the app the hand it needs, so that the names this Mac asks over IPv6 do not go to the router in plain text while the DNS proxy is on.")
        case .theStateIsNotKnown:
            return L10n.t("Nobody has said yet what the card of this machine is given. The helper of the gateway mode is the one that can say it and the one that can change it: putting it in place gives the app the hand it needs to take the IPv6 resolver of the card away, so that the names this Mac asks over IPv6 do not go to the router in plain text while the DNS proxy is on.")
        }
    }
}
