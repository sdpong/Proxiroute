import Foundation
import Combine

// The gateway mode of this machine.
//
// The gateway mode is the mode in which this machine is the gateway of the
// network: the traffic of the other terminals comes in through it and goes
// out by the rules of the app.
//
// Two programs do the work, and they are told apart by what they need:
//
//   - the helper is a program of root. It loads the rules of the packet
//     filter, it turns the forwarding of the machine on, and it asks the
//     kernel where a redirected connection was going. The device of the
//     filter is for root alone, so there is no other way.
//   - the app is a program of the person in front of the machine. It takes
//     the redirected connections in, it decides by the rules where they go,
//     and it carries the bytes.
//
// The app talks to the helper over a unix socket, and the helper checks who
// is on the other end of it.

@MainActor
final class GatewayController: ObservableObject {

    // What the person in front of the window is told.
    @Published private(set) var status: String = ""
    @Published private(set) var isRunning = false
    @Published private(set) var helperInstalled = false
    // how many connections of the network have been carried
    @Published private(set) var carriedConnections = 0
    // whether the helper of the gateway mode is on the machine
    @Published private(set) var helperState: GatewayInstaller.State = .notInstalled
    // whether an installation is going on right now
    @Published private(set) var isInstalling = false
    // what the last installation said
    @Published private(set) var helperMessage: String = ""

    // The part of the gateway mode that runs in the app.
    //
    // The helper is a program of root, and this is the program that takes the
    // traffic of the network in and carries it. The two are told apart by
    // what they need, and they are put in step by this controller: the
    // filter has to be on before the traffic comes in, and it has to be off
    // before the program stops listening.
    private let dataPlane = GatewayDataPlane()

    // The IPv4 and IPv6 addresses the clients of the network can point at
    // as their gateway.
    //
    // The IPv4 address is the one the gateway listens on. The IPv6 address
    // is the one the app waits on for the IPv6 traffic, or the usable IPv6
    // address of the card when the gateway is not running: the card of the
    // gateway shows both, so that a client that uses IPv6 is not told only
    // the IPv4 address.
    var gatewayAddress: String? {
        if let listening = listeningAddress, !listening.isEmpty { return listening }
        let name = interface.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        return LocalAddresses.address(ofInterface: name)
    }

    var gatewayAddressV6: String? {
        if let bound = dataPlane.boundAddressV6, !bound.isEmpty { return bound }
        let name = interface.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        return LocalAddresses.addressV6(ofInterface: name)
    }

    // The interface the traffic of the network comes in through.
    //
    // It is empty when the person has not chosen one, and then the helper
    // is asked to find the interface the machine leaves the network by.
    //
    // The choice is remembered: the gateway mode comes back up when the app
    // is opened again, and it cannot come up without knowing the card the
    // traffic comes in through.
    @Published var interface: String = "" {
        didSet {
            guard interface != oldValue else { return }
            UserDefaults.standard.set(interface, forKey: GatewayController.interfaceStorageKey)
            // The gateway follows the card: the card the program waits on and
            // the card the rules of the filter are for are the same card. A
            // card that is changed while the gateway is on is a gateway that
            // has to come up again on the new card.
            if isEnabled { apply() }
        }
    }

    static let interfaceStorageKey = "gatewayInterface"

    // Whether the gateway mode is wanted.
    //
    // It is the switch in the window, and it is remembered: a machine that
    // is the gateway of its network stays that way when the app is opened
    // again.
    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: GatewayController.storageKey)
            apply()
        }
    }

    static let storageKey = "gatewayEnabled"

    // Whether the switch of the gateway mode may be turned on.
    //
    // The helper is the program of root that does the part of the gateway
    // mode that needs root. Without it the switch would fail every time it
    // was turned on, so it is not offered in the first place.
    var canTurnOn: Bool {
        return GatewayInstaller.canTurnOn(helperState)
    }

    // The configuration of the app that the gateway will use the next time
    // it comes up.
    //
    // It is an optional snapshot and not three empty tables: a table of
    // rules that is empty is a configuration that was accepted, and that is
    // not the same thing as a gateway that was never given a configuration
    // at all. The first one is a configuration; the second one is nothing.
    //
    // The three go together: a table of rules that names a proxy that is not
    // in the set beside it is a table that lets the traffic of that rule
    // straight out. So the snapshot is taken as a whole, and it is thrown
    // away as a whole.
    private var pending: PendingConfiguration?

    // What the app gave the gateway to use.
    struct PendingConfiguration {
        var rules: [EngineRule]
        var proxies: [ProxyEndpoint]
        var chains: [String: [String]]
    }

    // Where the configuration of the app comes from.
    //
    // The gateway does not read the settings of the app itself: the app
    // gives them to it. And it asks for them again every time it is about
    // to come up, because the switch in the settings card can be turned on
    // at any time, and the rules and the proxies may have changed since
    // the last time the app was opened.
    //
    // The answer is an optional snapshot: an app that cannot say what its
    // configuration is says nothing, and a gateway that took an empty
    // table for that answer would take a configuration that nobody gave it.
    var configurationProvider: (() -> (rules: [EngineRule], proxies: [ProxyEndpoint], chains: [String: [String]])?)?

    // Whether the program that carries the traffic of the network is
    // listening.
    //
    // It is not the same thing as the switch of the window: the switch says
    // that the gateway mode is wanted, and this says that the port the
    // traffic of the clients comes in through is waited on. A helper that
    // cannot be asked for a moment does not stop the program from carrying
    // the traffic, and the answer of the helper is not the answer of the
    // question "is the gateway on".
    //
    // It is what tells the two apart: a gateway that never came up has to
    // go through the whole way again, and a gateway that is carrying the
    // traffic only needs the rules of the filter put in place again.
    private var localGatewayIsUp = false

    // The dns policy of the window.
    //
    // The dns of this app answers the queries of the terminals of the network
    // when the policy says the names are resolved from somewhere else. The
    // policy is the one the window edits, and it is the same one the extension
    // applies to the names of this machine.
    var dnsPolicy: DNSPolicySettings = DNSPolicySettings()

    // The switches above the rules.
    //
    // They are the settings of the app: the global mode, the proxy the
    // traffic that no rule names goes through, and whether udp may go
    // through a proxy at all. The gateway mode reads them the way the
    // extension reads them.
    var routeOptions = GatewayRouting.Options()

    // WP05: who may use this machine as a gateway.
    //
    // It is a setting of the machine and not of a profile, and it is kept
    // in a place of its own: the routing options keep their shape and the
    // policy goes with the rules of the filter and with the plane.
    private(set) var accessPolicy = GatewayAccessPolicyStore.load()

    // Whether the gateway sends IPv6 Router Advertisements to the clients
    // named in the settings, and which clients those are.
    //
    // It is a setting of the machine and not of a profile, kept in a place
    // of its own beside the access policy. The Router Advertisements are
    // unicast to the named clients only; no other device of the network is
    // changed.
    private(set) var routerAdvertisement = GatewayRouterAdvertisementStore.load()

    // The phone whose Wi-Fi Calling datagrams (UDP 500/4500) go through the
    // gateway rules, or nil when Wi-Fi Calling is off. The app supplies it
    // when the rules are put in place.
    var wifiCallingClientProvider: (() -> String?)?

    // The proxies that the helper has taken in.
    //
    // The filter of the machine has to leave the traffic to those proxies
    // alone, and to no others: when the rules of the filter are put in place
    // again - the network came and went - it is put in place again with the
    // proxies that are in force, and not with the ones that are waiting.
    private var committedProxies: [ProxyEndpoint] = []

    // Whether the rules of the filter may still be in the machine.
    //
    // The helper puts them there and the helper takes them back, and the app
    // cannot know whether the taking back went through when the helper
    // cannot be asked. The flag is the memory of that: it says that the
    // rules of the filter may still be there, that they point at this
    // machine, and that they have to be taken back when the helper answers
    // again.
    private var theFilterMayStillHaveTheRules = false

    // What the log says.
    var logHandler: ((String, String) -> Void)?

    private var pollTimer: Timer?

    // The address the app is waiting on.
    //
    // It is remembered, because the question "where does the traffic of the
    // clients go" has to be answered with the address the app really waits on
    // and not with the address the card had when the gateway was turned on:
    // the card may have been given another address while the gateway was on.
    private var listeningAddress: String?

    init() {
        // The state of the helper is asked about before the state of the
        // switch. A remembered "on" without the helper is a switch that fails
        // at every start of the app, and there is nothing the person in front
        // of it can do about it, so such a state is not kept.
        let state = GatewayInstaller.state()
        helperState = state
        // the card the traffic comes in through is remembered, so that the
        // gateway can come up by itself when the app is opened again
        interface = UserDefaults.standard.string(forKey: GatewayController.interfaceStorageKey) ?? ""
        let stored = UserDefaults.standard.bool(forKey: GatewayController.storageKey)
        isEnabled = GatewayInstaller.initialGatewayState(stored: stored, state: state)
        if stored && !state.isInstalled {
            // the remembered state is one the machine cannot keep, so it is
            // not kept
            UserDefaults.standard.set(false, forKey: GatewayController.storageKey)
        }
        // The traffic of the network is carried by threads of their own, and
        // the log of the app belongs to the window: the lines are brought to
        // the main thread, or the window would be written to from two
        // threads at once.
        dataPlane.logHandler = { [weak self] message, level in
            // The unified log gets the line at once, on the thread the line
            // was written on.
            //
            // The window is drawn on the main thread, and that part waits for
            // it. The log of the machine does not: a line that waits for the
            // main thread is a line that is lost when the app is busy, and the
            // log of the gateway is the only place where a person can see
            // what the traffic of the network went through.
            AppLog.write(message, level: level)
            Task { @MainActor in
                self?.showInWindow(message, level: level)
            }
        }
        // The names that were learned from the dns of the clients are said in
        // the log as well. A person who wonders why a rule did not match the
        // traffic of a phone has to see whether the name of the place was
        // ever learned at all.
        GatewayDNS.logHandler = dataPlane.logHandler
        // The dns of this app says which way the questions of the terminals
        // went: a question that was answered by the network and a question
        // that was answered by the app have to be told apart.
        GatewayDNSChannel.logHandler = dataPlane.logHandler
        // WP08: the connection limits of the clients of the gateway. They
        // are a setting of the machine and are read when the gateway is made,
        // the same way the access policy is.
        dataPlane.updateClientLimits(GatewayClientLimitsStore.load())
        // A datagram that goes out in plain text is said as well: the names
        // of the terminals must not leave the machine in plain text, and a
        // person in front of the app has to see it when one does.
        LocalProxySocket.datagramNoteHandler = { message in
            AppLog.write(message, level: "WARN")
        }
    }

    // The gateway is asked to start.
    //
    // The helper does the work, and the app asks it. The answer of the
    // helper is what the person is told: if the helper is not installed, or
    // if it refused, the reason is in words.
    //
    // The whole set does not go into the plane here. The plane is given the
    // set in start(), after the checks that say whether the gateway can come
    // up at all: a check that says no leaves the old listener and the set it
    // is routing by as they are, and a set that is put in beside a listener
    // that keeps running would be a set that the filter of the machine does
    // not know about.
    func apply() {
        // The configuration of the app is asked for again before anything
        // else happens.
        //
        // The switch in the settings card can be turned on at any time, and
        // the rules and the proxies of the app may have changed since the
        // last time the gateway was asked. A gateway that comes up with the
        // configuration of an hour ago is a gateway that routes the traffic
        // of the network by rules that are not the ones of the app.
        takeTheConfigurationOfTheApp()
        if isEnabled {
            start()
        } else {
            stop()
        }
    }

    // The configuration of the app goes in as a whole, or it does not go in.
    //
    // The rules, the proxies and the chains go together: a table that names
    // a proxy that the set does not have is a table that lets the traffic of
    // that rule straight out. When the configuration of the app cannot be
    // carried, the configuration that was in force stays as it is - all of
    // it, and not the rules that fit: the gateway mode does not come up
    // because of one broken rule, and a snapshot with the new rules and the
    // old proxies says two things at once.
    //
    // The answer says whether the whole set was taken, and what was not
    // taken.
    @discardableResult
    private func takeTheConfiguration(rules newRules: [EngineRule],
                                      proxies newProxies: [ProxyEndpoint],
                                      chains newChains: [String: [String]]) -> GatewayRouting.Take {
        let take = GatewayRouting.whatTheGatewayCanTake(rules: newRules, proxies: newProxies, chains: newChains,
                                                        as: newProxies, otherChains: newChains)
        guard take.all else { return take }
        pending = PendingConfiguration(rules: newRules, proxies: newProxies, chains: newChains)
        return take
    }

    // The configuration of the app is asked for and taken in.
    //
    // The app is the one that knows the rules, the proxies and the chains,
    // and it gives them to the gateway. A gateway that was never given a
    // configuration has no table to route by, and the traffic of the
    // clients would go straight out.
    private func takeTheConfigurationOfTheApp() {
        guard let provider = configurationProvider else { return }
        guard let configuration = provider() else { return }
        let take = takeTheConfiguration(rules: configuration.rules,
                                        proxies: configuration.proxies,
                                        chains: configuration.chains)
        guard !take.all else { return }
        var names = take.missing
        names.append(contentsOf: take.unknown)
        log("The rules of the app name \(names.joined(separator: ", ")), which the set of the proxies does not have. The configuration that was in force stays as it is.", level: "ERROR")
    }

    // The configuration of the app is set.
    //
    // The rules, the proxies and the chains go together: a table that names
    // a proxy that the set does not have is a table that lets the traffic of
    // that rule straight out. When the configuration of the app cannot be
    // carried, the configuration that was in force stays as it is - and the
    // gateway mode does not come up because of one broken rule.
    func setTheConfiguration(rules newRules: [EngineRule],
                              proxies newProxies: [ProxyEndpoint],
                              chains newChains: [String: [String]]) {
        let take = takeTheConfiguration(rules: newRules, proxies: newProxies, chains: newChains)
        guard take.all else {
            var names = take.missing
            names.append(contentsOf: take.unknown)
            log("The rules of the app name \(names.joined(separator: ", ")), which the set of the proxies does not have. The configuration that was in force stays as it is.", level: "ERROR")
            return
        }
    }

    // The dns policy changed.
    //
    // The dns of this app answers the queries of the terminals of the network
    // when the policy says the names are resolved from somewhere else, so the
    // change is given to it at once: a person who changes the policy expects
    // the next name to be answered the new way.
    //
    // The servers that carry the question are the ones the plane is routing
    // by: a proxy that the filter of the machine does not know about cannot
    // be given to a client of the network.
    func updateDNSPolicy(_ policy: DNSPolicySettings) {
        dnsPolicy = policy
        GatewayDNSChannel.apply(policy: policy, proxies: committedProxies)
    }

    // WP05: the access policy of the gateway changed.
    //
    // An invalid policy is refused and the policy in force stays as it is.
    // A policy that denies a client needs a helper that can enforce it: a
    // helper that does not say that it can is refused with words that say
    // what to do, and the old policy stays. When the gateway is on and the
    // program is carrying the traffic, the rules of the filter are put in
    // place again with the new policy; the policy of the second line in the
    // app goes in at once as well.
    func updateAccessPolicy(_ policy: GatewayAccessControl) {
        let errors = policy.validationErrors()
        guard errors.isEmpty else {
            let reason = errors.joined(separator: "; ")
            status = L10n.f("The access control policy is not valid: %@", reason)
            log("The access control policy of the gateway is not valid: \(reason)", level: "ERROR")
            return
        }
        if GatewayProtocol.policyNeedsEnforcement(policy) {
            let answer = GatewayHelperClient.status()
            guard answer.ok, GatewayProtocol.helperSupportsAccessControl(answer.response) else {
                status = L10n.t("The helper that is on this machine cannot enforce the access control policy. Update the helper before turning the gateway on with a policy that denies clients.")
                log("The access control policy of the gateway was not changed: the helper cannot enforce it", level: "ERROR")
                return
            }
        }
        let changed = policy != accessPolicy
        accessPolicy = policy
        GatewayAccessPolicyStore.save(policy)
        dataPlane.updateAccessPolicy(policy)
        guard isEnabled else { return }
        guard localGatewayIsUp else {
            apply()
            return
        }
        guard changed else { return }
        // A change of the policy is put in place at once and not on the
        // next round of the throttle: a person who turned a client away
        // expects the next connection to be turned away.
        lastReapply = Date.distantPast
        rulesDistrustedUntil = Date.distantPast
        if !reapplyRules() && GatewayProtocol.policyNeedsEnforcement(policy) {
            // The policy could not be put in place. A gateway that keeps
            // carrying the traffic of the clients without the policy of now
            // is worse than a gateway that is off.
            log("The access control policy could not be put in place; the gateway is turned off", level: "ERROR")
            isEnabled = false
        }
    }

    // The Wi-Fi Calling setting of the app changed.
    //
    // When the gateway is on, the rules of the filter are put in place again
    // at once so the ePDG datagrams of the phone come in or stay outside the
    // gateway. The provider above supplies the phone address of the moment.
    func wifiCallingChanged() {
        guard isEnabled else { return }
        guard localGatewayIsUp else {
            apply()
            return
        }
        lastReapply = Date.distantPast
        rulesDistrustedUntil = Date.distantPast
        if !reapplyRules() {
            log("The Wi-Fi Calling rules could not be put in place; the gateway keeps the rules it had", level: "ERROR")
        }
    }

    // WP08: the connection limits of the clients of the gateway changed.
    //
    // A limit is a setting of the machine and not of a profile, and it goes
    // in at once: the plane checks it on every connection and every new flow
    // of datagrams. The connections that are already open keep the place
    // they took, and the next connection of a client that is over its limit
    // is turned away.
    func updateClientLimits(_ limits: [GatewayClientLimit]) {
        GatewayClientLimitsStore.save(limits)
        dataPlane.updateClientLimits(limits)
        log("The client limits of the gateway were saved", level: "INFO")
    }

    // WP08: the labels of the clients of the gateway changed.
    //
    // A label is shown next to the address of the client and is read where
    // the address is shown and when a client is turned away by its limit; no
    // traffic goes by it, so nothing of the gateway has to be started again.
    func updateClientNames(_ names: [String: String]) {
        GatewayClientNamesStore.save(names)
        log("The client labels of the gateway were saved", level: "INFO")
    }

    // The IPv6 Router Advertisement settings changed.
    //
    // The settings are saved at once. When the gateway is on the helper is
    // asked to put them in place at once as well: the next advertisement of
    // the new clients goes out without the gateway being turned off and on,
    // and a client that is no longer named loses the default route through
    // this machine with the goodbye advertisement of the service.
    func updateRouterAdvertisement(_ settings: GatewayProtocol.RouterAdvertisement) {
        routerAdvertisement = settings
        GatewayRouterAdvertisementStore.save(settings)
        log("The IPv6 Router Advertisement settings of the gateway were saved", level: "INFO")
        guard isEnabled else { return }
        let answer = GatewayHelperClient.status()
        guard answer.ok, answer.response.supportsRouterAdvertisement == true else {
            log("The IPv6 Router Advertisement settings could not be given to the helper: the helper does not support IPv6 Router Advertisement", level: "ERROR")
            return
        }
        let result = GatewayHelperClient.routerAdvertisement(settings)
        if result.ok {
            if result.response.routerAdvertisementActive == true {
                log("The IPv6 Router Advertisement service is active", level: "INFO")
            } else {
                log("The IPv6 Router Advertisement service is not active", level: "INFO")
            }
        } else {
            log("The IPv6 Router Advertisement settings could not be put in place: \(result.message)", level: "ERROR")
            status = result.message
        }
    }

    // The rules of the app changed, and the gateway mode is on.
    //
    // The traffic of the terminals of the network goes by the rules of the app,
    // and those rules are the ones the data plane reads. The data plane reads
    // them for every connection it takes in, so the new list goes in without
    // turning the gateway off and on: a person who changes a rule expects the
    // next connection to go by the new rule, and the gateway does not have to
    // be restarted for that.
    //
    // The connections that are open keep the route they were given: a route is
    // decided when the connection is made, and the bytes of a connection that
    // is already going somewhere do not change their way halfway. The same is
    // true of a datagram session that is already there.
    //
    // Only the rules go in. The proxies, the chains and the switches are not
    // part of this: the proxies are in two places that are not this one - the
    // filter of the machine has to leave the traffic to them alone, and the dns
    // of this app has the ones that can carry a datagram - so changing them
    // here alone would leave those two places saying something different.
    //
    // The action of a rule is the id of a proxy or of a chain, so the rules
    // depend on the proxies and on the chains they name. The plane is asked
    // whether it can take the list with the set it was given: a rule that
    // needs a proxy that is not in that set would send the traffic of the
    // network straight out instead of through the proxy. The answer says what
    // was not taken, and the list that is running stays as it is.
    //
    // The rules of the extension are a different thing: the tunnel of this
    // machine has its own table, and the app sends that list there by itself.
    // This is only about the traffic of the other terminals of the network.
    @discardableResult
    func updateRules(_ newRules: [EngineRule],
                      currentProxies: [ProxyEndpoint],
                      currentChains: [String: [String]]) -> WhatCameOfTheRules {
        // The configuration that the gateway will use the next time it comes
        // up is refreshed with the set of the app.
        //
        // The set of the app is the one the gateway is given when it comes
        // up, and a snapshot that keeps an old set of proxies would bring
        // the gateway up with a set that is not the one of the app. It goes
        // in as a whole or not at all: a snapshot with the new rules and the
        // old proxies says two things at once.
        //
        // A list that names a proxy that the app does not have is broken in
        // the app itself, and it must not be the list that goes in later: a
        // configuration that cannot be carried keeps the gateway from coming
        // up, and one broken rule would take the whole gateway down. The
        // configuration that was in force stays as it is in that case.
        let forTheNextStart = takeTheConfiguration(rules: newRules, proxies: currentProxies, chains: currentChains)

        // The rules that are running are asked about the set that is in
        // force: the set the filter of the machine and the dns of this app
        // were built with. A rule that needs a proxy that is not in that set
        // would send the traffic of the network straight out instead of
        // through the proxy, so it does not go in.
        //
        // The proxies and the chains of the plane are not touched: they are
        // the ones the filter of the machine and the dns of this app know,
        // and a proxy that is new to them is not in either of them until
        // the configuration of the gateway is loaded again.
        let taken = dataPlane.updateRulesIfTheyCanBeTaken(newRules,
                                                          currentProxies: currentProxies,
                                                          currentChains: currentChains)
        // Whether the gateway was on is read here, at the moment the list was
        // given: a gateway that comes up or goes down afterwards says nothing
        // about this list.
        return WhatCameOfTheRules(taken: taken,
                                  forTheNextStart: forTheNextStart,
                                  theGatewayWasOn: isRunning,
                                  theModeWasOn: isEnabled)
    }

    // Turns the gateway on.
    func start() {
        // The gateway mode needs the helper: it is the program of root that
        // loads the rules of the filter and turns the forwarding of the
        // machine on. Without it there is nobody to ask, and the switch goes
        // off again - a switch that stays on fails at every start of the app,
        // and the person in front of it can do nothing about it.
        let state = GatewayInstaller.state()
        helperState = state
        guard state.isInstalled else {
            isEnabled = false
            isRunning = false
            // The program that carries the traffic is stopped, so the local
            // side of the gateway is not up.
            //
            // The cleaning of that state is done here and not left to the
            // switch of the window: if the switch is already off, the didSet
            // of it returns at once and the cleaning does not happen, and a
            // state that says the local side is up while the program waits on
            // nothing makes the poll believe that the gateway is on.
            localGatewayIsUp = false
            listeningAddress = nil
            GatewayDNS.giveAddressToClients(nil)
            dataPlane.stop()
            status = L10n.t("The helper of the gateway mode is not installed. Install it with the button in the card of the helper.")
            log("The gateway mode could not be turned on: the helper of the gateway mode is not installed", level: "ERROR")
            startPolling()
            return
        }

        // WP05: the access policy is checked before anything of the machine
        // is touched. A policy that is not valid is refused whole, and a
        // policy that denies a client is only asked for when the helper says
        // that it can enforce it: an old helper ignores the field it does
        // not know, and that silence must not be taken for a policy in force.
        let policyErrors = accessPolicy.validationErrors()
        guard policyErrors.isEmpty else {
            let message = L10n.f("The access control policy is not valid: %@", policyErrors.joined(separator: "; "))
            log("The gateway mode could not be turned on: the access control policy is not valid", level: "ERROR")
            // The switch goes off first: its didSet calls stop(), and stop()
            // writes its own status. The reason is written after it, so that
            // the window says why the gateway did not come up.
            isRunning = false
            isEnabled = false
            status = message
            return
        }
        if GatewayProtocol.policyNeedsEnforcement(accessPolicy) {
            let answer = GatewayHelperClient.status()
            guard answer.ok, GatewayProtocol.helperSupportsAccessControl(answer.response) else {
                let message = L10n.t("The helper that is on this machine cannot enforce the access control policy. Update the helper before turning the gateway on with a policy that denies clients.")
                log("The gateway mode could not be turned on: the helper cannot enforce the access control policy", level: "ERROR")
                isRunning = false
                isEnabled = false
                status = message
                return
            }
        }

        let name = interface.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            status = L10n.t("The gateway mode needs an interface: the network card the other terminals reach this machine through.")
            isRunning = false
            return
        }

        // The address the traffic of the network is redirected to.
        //
        // It is the address of this machine on that card, and not the
        // loopback: the answer of the filter has to come from the same place
        // the traffic was sent to, or the kernel does not recognise it as the
        // answer of the traffic it redirected.
        guard let redirectAddress = LocalAddresses.address(ofInterface: name) else {
            status = L10n.f("The interface %@ has no address on this network.", name)
            isRunning = false
            return
        }

        // The whole configuration of the app is asked about before anything
        // is touched.
        //
        // There has to be one: a gateway that was never given a
        // configuration has no table to route by, and the traffic of the
        // clients would go nowhere the person wanted it to go. A table of
        // rules that is empty is a different thing: it is a configuration
        // that the app accepted, and the switches above the rules still say
        // where the traffic that no rule names goes.
        guard let configuration = pending else {
            status = L10n.t("The gateway mode has not been given the rules of the app yet, so there is nothing to route the traffic of the network by. The gateway mode did not come up.")
            isRunning = false
            log("The gateway mode could not be turned on: the app has not given the gateway a configuration yet", level: "ERROR")
            return
        }
        //
        // A table that names a proxy or a chain that the set of the proxies
        // does not have is a table that lets the traffic of that rule straight
        // out. So the question comes first: when the answer is that the
        // configuration cannot be carried, the listener of before keeps
        // running, the rules of the filter are not touched, and the
        // configuration that is in force stays as it is.
        let notCarried = dataPlane.whatTheSetCannotCarry(rules: configuration.rules,
                                                          proxies: configuration.proxies,
                                                          chains: configuration.chains)
        if !notCarried.isEmpty {
            let names = notCarried.joined(separator: ", ")
            log("The rules of the app name \(names), which the set of the proxies does not have. The configuration that is in force stays as it is.", level: "ERROR")
            status = L10n.f("The rules name %@, which is not in the list of the proxies. The gateway mode did not come up, and the configuration that was in force stays as it is.", names)
            return
        }

        // The listener of before is closed first.
        //
        // A listener that is routing by the new table while the old one is
        // still open would answer the traffic of the old one with the new
        // table, and the filter of the machine does not know the new table
        // yet.
        dataPlane.stop()
        // The policy of the clients goes in with the configuration: the
        // second line of admission in the app has to know who may come in
        // before the first connection is taken.
        dataPlane.updateAccessPolicy(accessPolicy)
        // The clients are given the address they were given again: nobody
        // waits on that address any more, and a client that is given an
        // address where nobody waits has no internet at all.
        GatewayDNS.giveAddressToClients(nil)

        // The port has to be listened on before the rules of the filter are
        // in place: a client whose connection is redirected to a port that
        // nobody listens on is a client with no internet at all.
        //
        // The traffic of that port is not taken in yet: the threads that take
        // it in are started after the configuration of the app went in, so
        // that the first connection is not routed by the table of before.
        switch dataPlane.bind(address: redirectAddress) {
        case .failure(let failure):
            isRunning = false
            localGatewayIsUp = false
            listeningAddress = nil
            // The rules of the filter are taken back when they may still be
            // there: nobody waits on the port now, and the rules that point
            // at this machine would send the traffic of the clients nowhere.
            if theFilterMayStillHaveTheRules {
                takeTheRulesOfTheFilterBack("the port could not be bound")
            }
            status = failure.reason
            log("The gateway mode could not be started: \(failure.reason)", level: "ERROR")
            return
        case .success:
            // The address the app waits on is the address the rules of the
            // filter are going to point at.
            listeningAddress = redirectAddress
            break
        }

        // The addresses of the proxies go with it: the traffic to a proxy
        // does not go through a proxy, or the proxy would be talking to
        // itself.
        // The addresses of the proxies that are in force go with it: the
        // traffic to a proxy does not go through a proxy, or the proxy would
        // be talking to itself.
        //
        // When the configuration of the app cannot be carried by the set of
        // the proxies, the set that is in force is the set of before - the
        // filter has to leave the traffic to the same proxies alone that the
        // plane is routing by, and to no others.
        let result = enableHelper(redirectAddress: redirectAddress,
                                   proxyHosts: configuration.proxies.map { $0.host })
        if result.ok {
            // The whole configuration goes in now, and only now: the helper
            // has taken the rules of the filter in, so the filter leaves the
            // traffic to the proxies alone, and the plane can route the
            // traffic of the network by them.
            //
            // The whole configuration goes in, or none of it does: a table
            // that names a proxy or a chain that the set does not have is a
            // table that lets the traffic of that rule straight out. The table
            // of before is kept in that case - all of it, not the rules that
            // fit: a table with one rule of the new set and the rest of the
            // old one says two things at once, and the first rule that speaks
            // about a flow decides.
            let notTaken = dataPlane.commit(rules: configuration.rules,
                                            proxies: configuration.proxies,
                                            chains: configuration.chains,
                                            options: routeOptions)
            if !notTaken.isEmpty {
                // The set of the app did not go in, so the traffic of the
                // clients is not taken in by anybody. The rules of the filter
                // are taken back as well: they would point at a port where
                // nobody waits.
                let names = notTaken.joined(separator: ", ")
                log("The rules of the app name \(names), which the set of the proxies does not have. The gateway mode did not come up.", level: "ERROR")
                status = L10n.f("The rules name %@, which is not in the list of the proxies. The gateway mode did not come up, and the configuration that was in force stays as it is.", names)
                takeTheRulesOfTheFilterBack("the set of the app did not go in")
                GatewayDNS.giveAddressToClients(nil)
                dataPlane.stop()
                isRunning = false
                localGatewayIsUp = false
                listeningAddress = nil
                return
            }
            // The dns of this app answers the queries of the terminals of the
            // network when the policy says so. The policy and the servers that
            // carry the question go with it.
            GatewayDNSChannel.apply(policy: dnsPolicy, proxies: configuration.proxies)
            // The set is in force now: the helper has taken it in.
            committedProxies = configuration.proxies
            // The traffic is taken in now: it is routed by the table that is
            // in force.
            //
            // The gateway is on only when the whole set went in and the
            // threads that take the traffic in are running. A gateway that
            // says that it is on while nobody waits on the port sends the
            // traffic of the clients nowhere.
            switch dataPlane.go() {
            case .failure(let failure):
                log("The gateway mode could not be started: \(failure.reason)", level: "ERROR")
                status = failure.reason
                takeTheRulesOfTheFilterBack("the traffic could not be taken in")
                GatewayDNS.giveAddressToClients(nil)
                dataPlane.stop()
                isRunning = false
                localGatewayIsUp = false
                listeningAddress = nil
                return
            case .success:
                break
            }
            localGatewayIsUp = true
            isRunning = true
            helperInstalled = true
            stopStartRetry()
            // The clients of the network are given the address of this machine
            // when they ask for a name.
            //
            // The filter of the system can only take the traffic of the
            // clients in if it changes the port of the traffic and not its
            // address: a filter that changes an address leaves the checksum
            // of the transport wrong, and the machine throws the packet away
            // without a word. The name the client asked for therefore has to
            // become this address, and the name is taken out of the first
            // message of the client when the traffic comes in.
            //
            // It is said now, and not when the port was bound: a client that
            // is given the address of this machine while nobody waits on the
            // port has no internet at all.
            // WP14: the clients of both families are given the address the
            // app waits on for their family. The ipv6 address is nil when
            // the app does not wait on one, and then the ipv6 clients fall
            // back to the ipv4 addresses they are given.
            GatewayDNS.giveAddressesToClients(redirectAddress, dataPlane.boundAddressV6)
            status = L10n.f("The gateway mode is on: the traffic of the network comes in through %@.", name)
            // The address is said as well: the gateway is on an address of this
            // machine, and a person who wonders why the traffic of the clients
            // does not come has to see which address it is on.
            log("The gateway mode was turned on on \(name) at \(redirectAddress)", level: "INFO")
            // The door of the dns of this app is opened now.
            //
            // The door is what the terminals of the network ask, and it was
            // opened when the first question came in. That is too late for the
            // first question of a terminal, and it is too late for a person who
            // wants to ask the door whether it works: when no terminal is
            // talking, the door is not there, and there is nothing to ask.
            //
            // The door is on the loopback, so nothing of the network can reach
            // it, and it is opened for the terminals of the network alone.
            _ = GatewayDNSBridge.shared.open()
        } else {
            // The rules of the filter are not in place, so no traffic comes
            // in. The program stops listening as well, or it would wait for
            // a traffic that cannot come.
            //
            // The rules of the filter are taken back first: the question
            // was made and the answer was lost, and the rules may be in the
            // machine even though the helper did not say so. They would
            // point at a port where nobody waits.
            takeTheRulesOfTheFilterBack("the helper did not take the rules of the filter in")
            //
            // The clients are given the addresses they asked for again: the
            // traffic of the clients is not taken in by anybody.
            GatewayDNS.giveAddressToClients(nil)
            dataPlane.stop()
            isRunning = false
            localGatewayIsUp = false
            listeningAddress = nil
            // A helper that is not there is said in the words of the window,
            // and the words point at the button that puts it there. Anything
            // else is said in the words of the helper, which is the one that
            // knows what went wrong.
            status = GatewayInstaller.state().isInstalled
                ? result.message
                : L10n.t("The helper of the gateway mode is not installed. Install it with the button in the card of the helper.")
            log("The gateway mode could not be turned on: \(result.message)", level: "ERROR")
            // The helper is on the machine but it did not answer: it comes up
            // with the machine, and the app may be opened before it is there.
            // The question is asked again in a moment.
            if state == .installed {
                scheduleStartRetry()
            }
        }
        startPolling()
    }

    // The rules of the filter are put in place and the forwarding of the
    // machine is turned on.
    //
    // The helper is asked, because the device of the filter is for root
    // alone. The addresses of the proxies go with it: the traffic to a proxy
    // does not go through a proxy, or the proxy would be talking to itself.
    private func enableHelper(redirectAddress: String,
                               proxyHosts: [String]) -> GatewayHelperClient.Result {
        let name = interface.trimmingCharacters(in: .whitespaces)
        // The rules of the filter may be in the machine from the moment the
        // question is asked and not from the moment the answer comes: a
        // question that was made and whose answer was lost leaves the rules
        // of the filter in the machine, and nobody knows it.
        theFilterMayStillHaveTheRules = true
        let wfcClient = wifiCallingClientProvider?()?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let result = GatewayHelperClient.enable(interface: name, redirectPort: GatewayDataPlane.redirectPort,
                                                redirectAddress: redirectAddress,
                                                redirectAddressV6: dataPlane.boundAddressV6,
                                                proxyHosts: proxyHosts,
                                                routerAdvertisement: routerAdvertisement,
                                                wfcClient: wfcClient.isEmpty ? nil : wfcClient,
                                                accessPolicy: accessPolicy)
        // WP14: the app waits on an ipv6 address of the card, and a helper
        // that does not speak the ipv6 language would leave the ipv6 traffic
        // of the clients outside the rules of the gateway. That silence must
        // not be taken for a gateway that carries ipv6, so the gateway does
        // not come up on such a helper.
        if result.ok, let v6 = dataPlane.boundAddressV6, !v6.isEmpty,
           result.response.supportsIPv6 != true {
            let message = L10n.t("The helper that is on this machine cannot carry the ipv6 traffic of the clients. Update the helper before turning the gateway on with an ipv6 address.")
            return GatewayHelperClient.Result(response: GatewayProtocol.Response.failure(message: message),
                                              failure: message)
        }
        // WP05: a helper that says that it took the rules must also say that
        // it armed them with the policy of now. A helper that does not say
        // so has not enforced the policy, and the gateway does not come up
        // on a promise that was not kept.
        if result.ok,
           GatewayProtocol.policyNeedsEnforcement(accessPolicy),
           !GatewayProtocol.helperAppliesPolicy(result.response, policy: accessPolicy) {
            let message = L10n.t("The helper answered but does not say that it applied the access control policy. The gateway did not come up.")
            return GatewayHelperClient.Result(response: GatewayProtocol.Response.failure(message: message),
                                              failure: message)
        }
        // The Router Advertisement of IPv6 is a part of the gateway and not
        // a reason to keep the gateway off: the IPv4 traffic of the clients
        // is carried even when the IPv6 advertisement could not start. The
        // reason is said in the log, and the settings stay saved for the
        // next time the gateway comes up.
        if result.ok, routerAdvertisement.enabled,
           result.response.routerAdvertisementActive != true {
            log("The IPv6 Router Advertisement service is not active: the helper did not start it", level: "WARN")
        }
        return result
    }

    // The rules of the filter are taken back.
    //
    // The helper has put them in place and the program that carries the
    // traffic does not carry it any more. The rules would send the traffic
    // of the clients to a port where nobody waits, and a client that is
    // sent there has no internet at all.
    //
    // A helper that does not take them back is said out loud: the rules are
    // still in the filter of the machine, and the person in front of it has
    // to know that the clients have no network. The memory of the app keeps
    // them as something that may still be there, and they are taken back
    // when the helper answers again.
    //
    // It says what the helper said, so that the caller can say it in the
    // words of the window.
    @discardableResult
    private func takeTheRulesOfTheFilterBack(_ why: String) -> GatewayHelperClient.Result {
        let result = GatewayHelperClient.disable()
        if result.ok {
            theFilterMayStillHaveTheRules = false
        } else {
            log("The rules of the filter could not be taken back after \(why): \(result.message). The traffic of the clients may still be sent to a port where nobody waits.", level: "ERROR")
        }
        return result
    }

    // Turns the gateway off.
    func stop() {
        stopStartRetry()
        stopPolling()
        // The clients are given the addresses they asked for again: the
        // gateway mode is off, and there is nothing that would take the
        // traffic of the clients in.
        GatewayDNS.giveAddressToClients(nil)
        // The app does not wait on any address any more.
        listeningAddress = nil
        // The rules of the filter go back before the program stops
        // listening: the traffic of the network is not taken in any more.
        //
        // The rules go back when they may still be there. The helper is
        // asked whether it is there, and not what the window remembers about
        // it: a question that failed once clears what the window knows, and
        // the rules of the filter may still be in the machine.
        if theFilterMayStillHaveTheRules {
            let result = takeTheRulesOfTheFilterBack("the gateway mode was turned off")
            if result.ok {
                status = L10n.t("The gateway mode is off.")
                log("The gateway mode was turned off", level: "INFO")
            } else {
                // The program does not carry the traffic any more, and the
                // rules of the filter may still be in the machine. The two
                // are said apart: the gateway is off, and the rules of the
                // machine may still point at this machine.
                status = result.message
            }
        } else {
            status = ""
        }
        dataPlane.stop()
        // The program does not carry the traffic of the network any more, so
        // the gateway mode is off - whatever the helper says about its own
        // rules.
        isRunning = false
        localGatewayIsUp = false
    }

    // What the traffic of the terminals of the network carried.
    //
    // The window shows it per source: every terminal of the network has a
    // line of its own, and the terminals are told apart by their address.
    func trafficSnapshot() -> (flows: [GatewayDataPlane.GatewayFlow],
                                totals: [GatewayDataPlane.GatewayProxyTotal]) {
        return dataPlane.trafficSnapshot()
    }

    // Everything the window asks for in one round: the flows, the totals and
    // the rows of the terminals, taken in one lock and one sort of the plane.
    func trafficRowsSnapshot() -> (flows: [GatewayDataPlane.GatewayFlow],
                                   totals: [GatewayDataPlane.GatewayProxyTotal],
                                   rows: [GatewayDataPlane.GatewayFlowRow]) {
        return dataPlane.trafficRowsSnapshot()
    }

    // The table that is in the plane of the gateway, told as it is.
    //
    // It is read when it is asked for and not taken from the last line of the
    // log: the log says what the table was when the table was put in, and a
    // person who wants to know what is there now has to be told that.
    //
    // It says whether the plane has a configuration at all: a plane that was
    // never given one may still hold a table - the rules can be put in
    // without the whole configuration - and a plane that has one while the
    // gateway is off holds a table that is not the one the traffic goes by.
    func theTableOfTheGateway() -> (isConfigured: Bool, count: Int, identity: String) {
        return dataPlane.theTableInThePlane()
    }

    // The rows of the table of the terminals of the network.
    //
    // The flows that are the same are one row: a phone that asks a resolver
    // for a name asks with a new port every time, and every one of those
    // questions is a flow of its own.
    func flowRows() -> [GatewayDataPlane.GatewayFlowRow] {
        return dataPlane.flowRows()
    }

    // Ends one connection of a terminal of the network.
    //
    // The traffic of a terminal is carried by this program, so the connection
    // can be ended from here - unlike the traffic of this machine, which the
    // extension carries.
    func terminate(flow id: UInt64) {
        dataPlane.terminate(flow: id)
    }

    // Asks the helper whether it is there.
    //
    // It is asked now and then, so that the window says what is really
    // going on: the helper may have been taken away by a person who knows
    // what they are doing, and the machine may have been restarted.
    func refresh() {
        refreshHelperState()
        let result = GatewayHelperClient.status()
        helperInstalled = result.ok
        if !result.ok {
            isRunning = false
            // The helper is not there, so the traffic of the clients is not
            // taken in by anybody. The clients are given the addresses they
            // asked for again: a client that is given the address of this
            // machine and whose traffic is not taken in has no internet at
            // all, and the helper being taken away is meant to let the
            // traffic go straight out.
            //
            // The program that carries the traffic is left as it is: it may
            // still be waiting on the port, and a helper that comes back can
            // be given the rules of the filter again without the gateway
            // being started from the beginning.
            GatewayDNS.giveAddressToClients(nil)
            if !status.isEmpty, !status.contains("not installed") {
                status = result.message
            }
            return
        }
        // The local side of the gateway never came up.
        //
        // The whole way has to be gone through again, and not the rules of the
        // filter alone: a filter that points at a port where nobody waits
        // sends the traffic of the clients nowhere. The move of the address
        // is not tried either: a move that waits on an address and puts the
        // rules of the filter there would make the gateway look as if it
        // were on, and the program is not carrying the traffic at all.
        //
        // It goes through the same door as the switch of the window, so that
        // the configuration of the app is read at that moment and not the one
        // of an hour ago. The retry that is waiting for the helper is the
        // one that does it, so that the attempts are counted in one place and
        // are not for ever.
        if isEnabled, !localGatewayIsUp {
            isRunning = false
            let now = Date()
            if now.timeIntervalSince(lastLocalStart) > GatewayController.localStartRetryFor {
                lastLocalStart = now
                scheduleStartRetry()
            }
            return
        }
        // The gateway follows the card and the address of this machine, and
        // that comes before the state of the gateway is said: the answer of
        // the helper is from before the move, and a move that changed where
        // the gateway is makes the answer of before say nothing about the
        // gateway of now.
        //
        // The rules point at an address of this machine, and the app waits on
        // that address. When the machine is given another address on the
        // network of the clients, the rules point at an address that is not
        // there any more, and the traffic of the clients is sent to a place
        // where nobody waits for it.
        //
        // Nobody noticed it before: the path of the machine says that the
        // network is there, and it does not say which address the machine has
        // on it. The question is asked here, with the rest of the questions
        // to the helper, every few seconds.
        var response = result.response
        var theHelperAnswered = true
        if isEnabled {
            switch followTheAddress(result.response) {
            case .moved:
                // The gateway is on the address it should be on now.
                //
                // What the helper says about its own rules is asked again:
                // the answer of before is from before the move, and a move
                // may have only given the clients their address and left
                // the rules of the filter alone. The rules of the machine
                // may still be gone, and the recovery of the rules is not
                // skipped because of a move.
                let after = GatewayHelperClient.status()
                if after.ok {
                    response = after.response
                } else {
                    // The helper did not answer after the move: what it said
                    // before the move says nothing about the gateway of now.
                    theHelperAnswered = false
                }
            case .failed:
                // The move has already said what is wrong. The rules are not
                // put in place again here, or the machine would be told the
                // same thing twice.
                break
            case .nothingToDo:
                break
            }
        }
        // The rules of the filter belong to the machine, and the machine may
        // put its own rules over them: the filter is then off, or on with
        // the rules of the machine alone. The traffic of the network is not
        // redirected any more, while the helper still says that the gateway
        // is on - it remembers that it put the rules in place, and it does
        // not know that the machine took them away.
        //
        // The other way round is the same trouble with a different face: the
        // switch of the window is on, and the helper says that the gateway
        // is off. That is what a helper that was put in place again looks
        // like, and what a machine that was restarted looks like - the helper
        // does not remember that it had the rules of the gateway in place,
        // and without them the traffic of the network is redirected nowhere.
        //
        // The rules are put in place again. Only the rules of the filter are
        // loaded again: the program that carries the traffic keeps carrying
        // it, and the connections that are open are not dropped.
        let filterOn = response.filterEnabled ?? true
        let forwardingOn = response.forwardingEnabled ?? true
        // The rules may be gone while the filter is on and the forwarding is
        // on: the machine takes its own rules back when the network comes and
        // goes, and the helper still remembers that it put the rules of the
        // gateway there. The traffic of the clients then goes straight to the
        // router of the network, which is the one thing the gateway mode is
        // there to stop.
        //
        // The helper is asked whether the rules are really in the filter, and
        // the rules are put in place again when they are not.
        let rulesOn = response.rulesInPlace ?? true
        // WP05: the rules being in the filter is not enough: they have to be
        // the rules of the policy of now. A helper that speaks the access
        // control language says which policy its rules carry. A helper that
        // does not speak it is only acceptable while the policy does not
        // change who may come in.
        let policyInPlace: Bool
        if GatewayProtocol.policyNeedsEnforcement(accessPolicy) {
            policyInPlace = GatewayProtocol.helperAppliesPolicy(response, policy: accessPolicy)
        } else if GatewayProtocol.helperSupportsAccessControl(response) {
            policyInPlace = response.accessPolicyFingerprint == GatewayProtocol.accessPolicyFingerprint(accessPolicy)
        } else {
            policyInPlace = true
        }
        // The gateway is on when the traffic of the clients comes in through
        // the port of this machine, and that port has to be waited on, and
        // the rules of the filter have to point at it, and the filter and
        // the forwarding have to be on.
        //
        // The answer of the helper is about the rules of the filter, and it
        // is not the answer of the question "is the gateway on": a helper
        // that says that its rules are in place while nobody waits on the
        // port is a gateway that sends the traffic of the clients to a port
        // where nobody waits for it.
        let enabled = theHelperAnswered
            && (response.gatewayEnabled ?? false)
            && localGatewayIsUp
            && filterOn
            && forwardingOn
            && rulesOn
            && policyInPlace
            && theRulesPointWhereTheProgramWaits(response)
        if enabled != isRunning {
            isRunning = enabled
            status = enabled
                ? L10n.t("The gateway mode is on.")
                : L10n.t("The gateway mode is off.")
        }
        // The clients are given the address of this machine when the gateway
        // is ready for it: the program waits on it, and the rules of the
        // filter point at it.
        //
        // They are given it back when the gateway is not ready any more: a
        // client that is given an address where nobody waits has no internet
        // at all.
        if enabled, let listening = listeningAddress {
            publishTheAddressToTheClients(listening)
        } else if GatewayDNS.addressGivenToClients != nil {
            GatewayDNS.giveAddressToClients(nil)
        }
        if isEnabled, !enabled {
            reapplyRules()
        }
        // what the traffic of the network has carried so far
        carriedConnections = dataPlane.statistics.connections
    }

    // The clients are given the address the program waits on.
    //
    // They are given it when the program waits on it: a client that is given
    // an address where nobody waits has no internet at all, and a client
    // that is given an address that the rules of the filter do not point at
    // has no internet either.
    private func publishTheAddressToTheClients(_ address: String) {
        guard localGatewayIsUp, listeningAddress == address else { return }
        GatewayDNS.giveAddressesToClients(address, dataPlane.boundAddressV6)
    }

    // Whether the rules of the filter point at the place the program waits on.
    //
    // The helper remembers what it put in place, and the machine may have
    // taken it away, and the app may have moved to another address since.
    // The gateway is only on when the two say the same place.
    //
    // A helper that does not say where its rules point at is a helper that
    // does not agree: it is not held against it that it is quiet, but it is
    // not taken for saying that it agrees either.
    //
    // The helper that does not say is not held against it: it may not have
    // the answer, and the question of the filter is asked anyway.
    private func theRulesPointWhereTheProgramWaits(_ response: GatewayProtocol.Response) -> Bool {
        guard let listening = listeningAddress else { return false }
        let card = interface.trimmingCharacters(in: .whitespaces)
        guard !card.isEmpty else { return false }
        // The helper has to say where its rules point at: a helper that is
        // quiet about it is not a helper that agrees.
        guard let rulesInterface = response.interface, rulesInterface == card else { return false }
        guard let rulesAddress = response.redirectAddress, rulesAddress == listening else { return false }
        // The address has to be an address of the card. An address that is not
        // there any more is not one the clients can reach.
        let addressesOnCard = LocalAddresses.all().filter { $0.name == card }.map { $0.address }
        return addressesOnCard.contains(listening)
    }

    // How long the app waits before it tries to bring the local side of the
    // gateway up again.
    //
    // The question is asked every few seconds, and a gateway that cannot come
    // up would say so every few seconds otherwise.
    static let localStartRetryFor: TimeInterval = 10

    private var lastLocalStart = Date.distantPast

    // What the attempt to follow the address of this machine said.
    private enum FollowOutcome {
        // the gateway is already where it should be
        case nothingToDo
        // the gateway is on the address now
        case moved
        // the move did not get through
        case failed
    }

    // How long the gateway waits before it tries to follow the address of
    // this machine again.
    //
    // A card that cannot be waited on is not going to be waited on a moment
    // later either, and the app would say so every few seconds otherwise.
    static let moveRetryFor: TimeInterval = 10

    private var lastMoveAttempt = Date.distantPast

    // The gateway follows the card and the address of this machine.
    //
    // The rules of the filter point at an address of this machine, and the app
    // waits on that address. The card may be given another address - the
    // router hands out another lease - and the person in front of the window
    // may choose another card. Both of them leave the rules pointing at an
    // address that is not there any more, and the traffic of the clients is
    // then sent to a place where nobody waits for it.
    //
    // The move is made in the order the address mover says: the app waits on
    // the address, the rules point at it, and the clients are given it.
    private func followTheAddress(_ response: GatewayProtocol.Response) -> FollowOutcome {
        let name = interface.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return .nothingToDo }

        let machine = GatewayAddressMover.Machine(
            interface: name,
            rulesInterface: response.interface,
            listeningAddress: listeningAddress,
            rulesAddress: response.redirectAddress,
            clientsAddress: GatewayDNS.addressGivenToClients,
            addressesOnCard: LocalAddresses.all().filter { $0.name == name }.map { $0.address })

        guard let plan = GatewayAddressMover.plan(machine) else { return .nothingToDo }

        // The move is about the program and about the rules of the filter.
        //
        // The address that the clients are given is not a move of its own: it
        // is given by the question that comes every few seconds, and only
        // when the gateway is ready for it. A move that would only change it
        // would keep the move that matters from being made.
        guard plan.listen || plan.rules else { return .nothingToDo }

        // A move that did not get through is not tried again at once: the
        // app would say so every few seconds otherwise.
        let now = Date()
        guard now.timeIntervalSince(lastMoveAttempt) > GatewayController.moveRetryFor else {
            return .nothingToDo
        }
        lastMoveAttempt = now

        let actions = GatewayAddressMover.Actions(
            listen: { [weak self] address in
                guard let self else { return false }
                // The configuration of the app is asked about before the port
                // is waited on.
                //
                // The move does not change the set of the plane, but a plane
                // that has no set of its own routes the traffic of the
                // clients by an empty table, and that table sends it
                // straight out. A gateway that is moved without a
                // configuration is a gateway that is not a gateway.
                guard let configuration = self.pending else {
                    self.log("The gateway could not follow the address of this machine: the app has not given the gateway a configuration yet", level: "ERROR")
                    return false
                }
                let notCarried = self.dataPlane.whatTheSetCannotCarry(rules: configuration.rules,
                                                                      proxies: configuration.proxies,
                                                                      chains: configuration.chains)
                if !notCarried.isEmpty {
                    self.log("The gateway could not follow the address of this machine: the rules of the app name \(notCarried.joined(separator: ", ")), which the set of the proxies does not have", level: "ERROR")
                    return false
                }
                guard self.dataPlane.hasAConfiguration else {
                    self.log("The gateway could not follow the address of this machine: the program that carries the traffic has no configuration yet", level: "ERROR")
                    return false
                }
                // The clients are given the address they were given again:
                // the old listener is closed before the new one is bound, and
                // nobody waits on the old address from now on.
                GatewayDNS.giveAddressToClients(nil)
                switch self.dataPlane.start(address: address) {
                case .success:
                    self.listeningAddress = address
                    self.localGatewayIsUp = true
                    return true
                case .failure(let failure):
                    // The old listener is closed before the new one is
                    // bound, so the program waits on nothing now. The state
                    // of the gateway is cleared with it: the next question
                    // goes through the whole way again.
                    self.localGatewayIsUp = false
                    self.listeningAddress = nil
                    GatewayDNS.giveAddressToClients(nil)
                    self.log("The gateway could not wait on \(address): \(failure.reason)", level: "ERROR")
                    return false
                }
            },
            putRulesInPlace: { [weak self] address in
                guard let self else { return false }
                let result = self.enableHelper(redirectAddress: address,
                                              proxyHosts: self.committedProxies.map { $0.host })
                if !result.ok {
                    self.log("The rules of the filter could not point at \(address): \(result.message)", level: "ERROR")
                }
                return result.ok
            },
            tellTheClients: { _ in
                // The clients are given the address by the question that
                // comes every few seconds, and only when the gateway is
                // ready for it: the program waits on the address, and the
                // rules of the filter point at it. A client that is given an
                // address where nobody waits has no internet at all.
            })

        switch GatewayAddressMover.move(plan, actions) {
        case .moved(let address):
            log("The gateway followed the address of this machine: it is on \(address) now.", level: "INFO")
            return .moved
        case .failed(let reason):
            log("The gateway could not follow the address of this machine: \(reason)", level: "ERROR")
            return .failed
        }
    }

    // The rules of the filter are put in place again.
    //
    // The question is asked every few seconds, and a helper that refuses
    // would say so in the log every few seconds. The rules are therefore
    // put in place again now and then, and not on every question.
    private var lastReapply = Date.distantPast

    // Until when the answer of the filter is not believed.
    //
    // The rules are put in place again, and the filter is asked again at once.
    // When the filter still says that the rules are not in it, although they
    // have just been put there, the **question** is the one that is wrong -
    // and a question that is wrong must not put the rules back over and over:
    // putting them back reads the rules of the filter again, and the filter
    // forgets the connections that are open when it does.
    //
    // The rules are asked about again after this time: the machine may really
    // take them back by then.
    private var rulesDistrustedUntil = Date.distantPast

    // How long the answer of the filter is not believed after it has lied.
    static let rulesDistrustFor: TimeInterval = 1800

    @discardableResult
    private func reapplyRules() -> Bool {
        let now = Date()
        guard now.timeIntervalSince(lastReapply) > 10 else { return false }
        // the answer of the filter is not believed for now
        guard now >= rulesDistrustedUntil else { return false }
        lastReapply = now

        let name = interface.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return false }
        // The rules of the filter are only put in place again when the
        // program that carries the traffic is really waiting on the address
        // they are going to point at: a filter that points at a port where
        // nobody waits sends the traffic of the clients nowhere.
        guard localGatewayIsUp, let listening = listeningAddress else { return false }
        // The address has to be an address of the card. An address that is
        // not there any more is not one the clients can reach, and the move
        // that follows the address of the machine is the one that has to
        // come first.
        let addressesOnCard = LocalAddresses.all().filter { $0.name == name }.map { $0.address }
        guard addressesOnCard.contains(listening) else { return false }
        let redirectAddress = listening

        // The rules of the filter are put in place again with the proxies that
        // are in force: the filter has to leave the traffic to the same
        // proxies alone that the plane is routing by, and to no others.
        let result = enableHelper(redirectAddress: redirectAddress,
                                   proxyHosts: committedProxies.map { $0.host })
        if result.ok {
            log("The rules of the gateway were put in place again", level: "INFO")
            // The filter is asked again at once. A filter that says that the
            // rules are not in it although they have just been put there is a
            // filter that cannot be asked: it is not asked again for a while.
            let answer = GatewayHelperClient.status()
            let inPlace = answer.ok ? (answer.response.rulesInPlace ?? true) : true
            rulesDistrustedUntil = inPlace
                ? Date.distantPast
                : now.addingTimeInterval(GatewayController.rulesDistrustFor)
            if !inPlace {
                log("The filter does not say that the rules of the gateway are in it, although they have just been put in place. It is not asked again for a while.", level: "WARN")
            }
            return true
        } else {
            log("The rules of the gateway could not be put in place again: \(result.message)", level: "ERROR")
            // The window says why the gateway is not there.
            //
            // A gateway that is not there and does not say why is a gateway
            // that cannot be waited for: the person in front of the machine
            // sees that the clients have no network, and the reason is in a
            // log that nobody reads.
            status = L10n.f("The gateway mode could not be turned on: %@", result.message)
            return false
        }
    }

    // The network of the machine came and went.
    //
    // macOS reads its own rules of the filter again when the network
    // changes, and the rules of the gateway go with them: the helper still
    // says that the gateway is on, the filter is still on, and the forwarding
    // is still on - but the traffic of the clients is not redirected any
    // more, and it goes straight to the router of the network.
    //
    // The rules are put in place again. The connections that are open are
    // dropped by the filter when the rules go in, and the clients open them
    // again - which they would have done anyway, the network having changed.
    func networkChanged() {
        // The local side of the gateway is what has to be up: the rules of
        // the filter are put in place again for the program that carries the
        // traffic, and not for a program that is not carrying it.
        guard isEnabled, localGatewayIsUp else { return }
        // the rules are not put in place again on every change: the filter
        // forgets the connections that are open when it reads its rules
        // again, and a machine whose network flutters would drop them over
        // and over
        let now = Date()
        guard now.timeIntervalSince(lastReapply) > 30 else { return }
        reapplyRules()
    }

    // How often the helper is asked.
    private let pollInterval: TimeInterval = 3.0

    // MARK: - the helper of the gateway mode

    // The app is going away.
    //
    // The gateway mode needs the app: the traffic of the network is
    // redirected to a port that this program listens on, and the port stops
    // listening when the app goes away. Rules that were left behind would
    // send the clients of the network to a port where nobody listens, and a
    // client that is sent there has no internet at all.
    //
    // The state that is remembered is not touched: the gateway comes back up
    // when the app is opened again, and it comes up with the rules of the
    // filter and the app that carries them.
    func shutDown() {
        stopStartRetry()
        stopPolling()
        // The clients are given the addresses they asked for again.
        GatewayDNS.giveAddressToClients(nil)
        // The app does not wait on any address any more.
        listeningAddress = nil
        // The rules of the filter go back when they may still be there: the
        // app is going away and nothing waits on the port, and the rules
        // that point at this machine would send the traffic of the clients
        // nowhere.
        //
        // It is the same door as the one of the gateway being turned off,
        // and the memory of the app is what says whether they may still be
        // there: a question that failed once clears what the window knows,
        // and the rules of the filter may still be in the machine.
        if theFilterMayStillHaveTheRules {
            takeTheRulesOfTheFilterBack("the app went away")
        }
        dataPlane.stop()
        isRunning = false
        localGatewayIsUp = false
    }

    // The gateway is asked to start again in a moment.
    //
    // The helper of the gateway mode is a program of root that comes up with
    // the machine, and the app may be opened before it answers. A gateway
    // that fails because of that is a gateway that does not come up by
    // itself, and the person in front of the window has no way of knowing
    // that the helper was not ready yet.
    //
    // The question is asked a few times and not for ever: a helper that
    // refuses is a helper that is told so in the window.
    private var startRetry: DispatchWorkItem?
    private var startAttempts = 0
    private let maxStartAttempts = 5

    private func scheduleStartRetry() {
        // A retry that is already waiting is the retry that is used.
        //
        // The question is asked again in a moment either way, and a second
        // one would only take the place of the first: it would wait again
        // and it would take one of the attempts of the budget away from the
        // retries that are left.
        guard startRetry == nil else { return }
        guard startAttempts < maxStartAttempts else { return }
        startAttempts += 1
        let work = DispatchWorkItem { [weak self] in
            // The place of the waiting retry is free before the work is
            // done: a retry that is asked for while this one is running is
            // a new one, and it may be scheduled.
            self?.startRetry = nil
            // The whole configuration goes in again, and not only the
            // listener: the rules that were saved while the gateway was
            // waiting are the ones the first connection after it comes up
            // goes by.
            self?.apply()
        }
        startRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func stopStartRetry() {
        startRetry?.cancel()
        startRetry = nil
        startAttempts = 0
    }

    // Asks whether the helper is on the machine.
    //
    // It is a file and a socket, and neither of them needs root to be read:
    // the folder of the privileged helper tools can be read by anybody, and
    // the socket is for the people of the machine.
    func refreshHelperState() {
        helperState = GatewayInstaller.state()
    }

    // Puts the helper of the gateway mode in place.
    //
    // It needs the password of an administrator, and macOS asks for it in the
    // dialog of the administrator. The app cannot be a program of root
    // itself: it is signed ad hoc, and the system does not trust an app
    // without a team to run something as root.
    func installHelper() {
        guard !isInstalling else { return }
        isInstalling = true
        helperMessage = ""
        let appPath = Bundle.main.bundlePath
        GatewayInstaller.install(appPath: appPath) { [weak self] result in
            Task { @MainActor [weak self] in
                self?.finishInstall(result)
            }
        }
    }

    // Takes the helper of the gateway mode out of the machine.
    //
    // The machine goes back the way it was first, and only then is the helper
    // taken away: a helper that is taken away while its rules are in place
    // leaves the traffic of the network being redirected to a port where
    // nobody listens.
    func uninstallHelper() {
        guard !isInstalling else { return }
        isInstalling = true
        helperMessage = ""
        // The clients are given the addresses they asked for again, before
        // anything else: a helper that is taken away is a gateway that is
        // gone, and the clients of the network are then to go straight out.
        // A client that is still given the address of this machine and whose
        // traffic is taken in by nobody has no internet at all.
        GatewayDNS.giveAddressToClients(nil)
        // The gateway goes off first, the way it goes off when the switch is
        // turned off: the rules of the filter go back before the helper is
        // taken away. The script does it as well, but the app asks its own
        // helper, so that the app and the machine agree.
        _ = GatewayHelperClient.disable()
        GatewayInstaller.uninstall { [weak self] result in
            Task { @MainActor [weak self] in
                self?.finishUninstall(result)
            }
        }
    }

    // What the installation said.
    private func finishInstall(_ result: GatewayInstaller.Result) {
        isInstalling = false
        refreshHelperState()
        if result.ok {
            helperMessage = L10n.t("The helper of the gateway mode is installed.")
            log("The helper of the gateway mode was installed", level: "INFO")
        } else {
            helperMessage = result.message
            log("The helper of the gateway mode could not be installed: \(result.message)", level: "ERROR")
        }
    }

    // What the removal said.
    private func finishUninstall(_ result: GatewayInstaller.Result) {
        isInstalling = false
        // the program stops listening as well: the rules of the filter are
        // gone, so nothing comes in any more
        dataPlane.stop()
        isRunning = false
        localGatewayIsUp = false
        // the switch goes off with the helper: there is nothing left to turn
        // it on, and a switch that stays on is a switch that fails at every
        // start of the app.
        //
        // The helper is said to be gone before the switch is turned off, so
        // that the turning off does not ask a helper that is not there to
        // take the rules of the machine back.
        helperInstalled = false
        isEnabled = false
        refreshHelperState()
        if result.ok {
            helperMessage = L10n.t("The helper of the gateway mode is gone.")
            log("The helper of the gateway mode was taken out", level: "INFO")
        } else {
            helperMessage = result.message
            log("The helper of the gateway mode could not be taken out: \(result.message)", level: "ERROR")
        }
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            // The timer runs on the main thread, and the window belongs to the
            // main thread. The jump is written down, so that the compiler
            // does not have to guess where the line is written. The weak
            // reference is taken inside the task, so that nothing that
            // changes is shared between the threads.
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // The line goes to the unified log and to the window.
    private func log(_ message: String, level: String) {
        AppLog.write(message, level: level)
        showInWindow(message, level: level)
    }

    // The line goes to the window only.
    //
    // The lines of the traffic of the network are written to the unified log
    // by the data plane itself, so that they are there even when the window
    // is busy.
    private func showInWindow(_ message: String, level: String) {
        logHandler?(message, level)
    }
}

// What became of a list of rules that was given to the gateway.
//
// The two answers are not one answer: the plane that carries the traffic and
// the snapshot for the next start are two tables. A list can go into the one
// and not into the other.
//
// What the second answer says is only whether this snapshot was accepted. The
// gateway asks the app for its configuration again every time it is about to
// come up, so it does not say which table the next start will route by.
struct WhatCameOfTheRules: Equatable {
    // The answer of the plane that carries the traffic: the list went in
    // whole or not at all.
    var taken: GatewayRouting.Take
    // The answer about the snapshot for the next start: it was refreshed with
    // the set of the app, or it was refused because a rule names something the
    // app itself does not have.
    var forTheNextStart: GatewayRouting.Take
    // Whether the gateway said that it was on at the moment the list was
    // given. A gateway that says that it is off is not a proof that no
    // traffic was flowing: the port may be waited on while the filter of the
    // machine is not in place.
    var theGatewayWasOn: Bool
    // Whether the gateway mode was on at the moment the list was given.
    var theModeWasOn: Bool

    // The answer of the plane, under the names the places that read it use.
    var all: Bool { taken.all }
    var missing: [String] { taken.missing }
    var unknown: [String] { taken.unknown }
}
