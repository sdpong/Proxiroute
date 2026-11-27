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

    // The rules of the app, as the engine reads them.
    //
    // The traffic of the network has no program behind it, so the rules that
    // name one are skipped by the engine.
    var rules: [EngineRule] = []
    var proxies: [ProxyEndpoint] = []
    var chains: [String: [String]] = [:]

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
    func apply() {
        // the rules of the app are the rules the traffic of the network goes
        // by, and they may have changed since the last time
        dataPlane.update(rules: rules, proxies: proxies, chains: chains, options: routeOptions)
        // The dns of this app answers the queries of the terminals of the
        // network when the policy says so. The policy and the servers that
        // carry the question go with it.
        GatewayDNSChannel.apply(policy: dnsPolicy, proxies: proxies)
        if isEnabled {
            start()
        } else {
            stop()
        }
    }

    // The dns policy changed.
    //
    // The dns of this app answers the queries of the terminals of the network
    // when the policy says the names are resolved from somewhere else, so the
    // change is given to it at once: a person who changes the policy expects
    // the next name to be answered the new way.
    func updateDNSPolicy(_ policy: DNSPolicySettings) {
        dnsPolicy = policy
        GatewayDNSChannel.apply(policy: policy, proxies: proxies)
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
            GatewayDNS.giveAddressToClients(nil)
            dataPlane.stop()
            status = L10n.t("The helper of the gateway mode is not installed. Install it with the button in the card of the helper.")
            log("The gateway mode could not be turned on: the helper of the gateway mode is not installed", level: "ERROR")
            startPolling()
            return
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

        // The program that takes the traffic in has to be listening before the
        // rules of the filter are in place: a client whose connection is
        // redirected to a port that nobody listens on is a client with no
        // internet at all.
        switch dataPlane.start(address: redirectAddress) {
        case .failure(let failure):
            isRunning = false
            listeningAddress = nil
            status = failure.reason
            log("The gateway mode could not be started: \(failure.reason)", level: "ERROR")
            return
        case .success:
            // The address the app waits on is the address the rules of the
            // filter are going to point at.
            listeningAddress = redirectAddress
            break
        }

        // The clients of the network are given the address of this machine
        // when they ask for a name.
        //
        // The filter of the system can only take the traffic of the clients
        // in if it changes the port of the traffic and not its address: a
        // filter that changes an address leaves the checksum of the
        // transport wrong, and the machine throws the packet away without a
        // word. The name the client asked for therefore has to become this
        // address, and the name is taken out of the first message of the
        // client when the traffic comes in.
        GatewayDNS.giveAddressToClients(redirectAddress)

        // The addresses of the proxies go with it: the traffic to a proxy
        // does not go through a proxy, or the proxy would be talking to
        // itself.
        let result = enableHelper(redirectAddress: redirectAddress)
        if result.ok {
            isRunning = true
            helperInstalled = true
            stopStartRetry()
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
            GatewayDNSBridge.shared.open()
        } else {
            // The rules of the filter are not in place, so no traffic comes
            // in. The program stops listening as well, or it would wait for
            // a traffic that cannot come.
            //
            // The clients are given the addresses they asked for again: the
            // traffic of the clients is not taken in by anybody.
            GatewayDNS.giveAddressToClients(nil)
            dataPlane.stop()
            isRunning = false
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
    private func enableHelper(redirectAddress: String) -> GatewayHelperClient.Result {
        let name = interface.trimmingCharacters(in: .whitespaces)
        let proxyHosts = proxies.map { $0.host }
        return GatewayHelperClient.enable(interface: name, redirectPort: GatewayDataPlane.redirectPort,
                                          redirectAddress: redirectAddress, proxyHosts: proxyHosts)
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
        guard helperInstalled else {
            dataPlane.stop()
            isRunning = false
            status = ""
            return
        }
        // The rules of the filter go first: the traffic of the network is not
        // taken in any more, and only then does the program stop listening.
        let result = GatewayHelperClient.disable()
        dataPlane.stop()
        if result.ok {
            isRunning = false
            status = L10n.t("The gateway mode is off.")
            log("The gateway mode was turned off", level: "INFO")
        } else {
            status = result.message
            log("The gateway mode could not be turned off: \(result.message)", level: "ERROR")
        }
    }

    // What the traffic of the terminals of the network carried.
    //
    // The window shows it per source: every terminal of the network has a
    // line of its own, and the terminals are told apart by their address.
    func trafficSnapshot() -> (flows: [GatewayDataPlane.GatewayFlow],
                                totals: [GatewayDataPlane.GatewayProxyTotal]) {
        return dataPlane.trafficSnapshot()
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
            GatewayDNS.giveAddressToClients(nil)
            if !status.isEmpty, !status.contains("not installed") {
                status = result.message
            }
            return
        }
        var enabled = result.response.gatewayEnabled ?? false
        if enabled != isRunning {
            isRunning = enabled
            status = enabled
                ? L10n.t("The gateway mode is on.")
                : L10n.t("The gateway mode is off.")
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
        let filterOn = result.response.filterEnabled ?? true
        var forwardingOn = result.response.forwardingEnabled ?? true
        // The rules may be gone while the filter is on and the forwarding is
        // on: the machine takes its own rules back when the network comes and
        // goes, and the helper still remembers that it put the rules of the
        // gateway there. The traffic of the clients then goes straight to the
        // router of the network, which is the one thing the gateway mode is
        // there to stop.
        //
        // The helper is asked whether the rules are really in the filter, and
        // the rules are put in place again when they are not.
        var rulesOn = result.response.rulesInPlace ?? true
        // The gateway follows the card and the address of this machine.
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
        if isEnabled {
            switch followTheAddress(result.response) {
            case .moved:
                // The answer of the helper is from before the move: the rules
                // are in place now, and the forwarding is on.
                enabled = true
                forwardingOn = true
                rulesOn = true
            case .failed:
                // The move has already said what is wrong. The rules are not
                // put in place again here, or the machine would be told the
                // same thing twice.
                break
            case .nothingToDo:
                break
            }
        }
        if isEnabled, !enabled || !filterOn || !forwardingOn || !rulesOn {
            reapplyRules()
        }
        // what the traffic of the network has carried so far
        carriedConnections = dataPlane.statistics.connections
    }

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
                switch self.dataPlane.start(address: address) {
                case .success:
                    self.listeningAddress = address
                    return true
                case .failure(let failure):
                    self.log("The gateway could not wait on \(address): \(failure.reason)", level: "ERROR")
                    return false
                }
            },
            putRulesInPlace: { [weak self] address in
                guard let self else { return false }
                let result = self.enableHelper(redirectAddress: address)
                if !result.ok {
                    self.log("The rules of the filter could not point at \(address): \(result.message)", level: "ERROR")
                }
                return result.ok
            },
            tellTheClients: { address in
                GatewayDNS.giveAddressToClients(address)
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

    private func reapplyRules() {
        let now = Date()
        guard now.timeIntervalSince(lastReapply) > 10 else { return }
        // the answer of the filter is not believed for now
        guard now >= rulesDistrustedUntil else { return }
        lastReapply = now

        let name = interface.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        guard let redirectAddress = LocalAddresses.address(ofInterface: name) else { return }

        let result = enableHelper(redirectAddress: redirectAddress)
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
        } else {
            log("The rules of the gateway could not be put in place again: \(result.message)", level: "ERROR")
            // The window says why the gateway is not there.
            //
            // A gateway that is not there and does not say why is a gateway
            // that cannot be waited for: the person in front of the machine
            // sees that the clients have no network, and the reason is in a
            // log that nobody reads.
            status = L10n.f("The gateway mode could not be turned on: %@", result.message)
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
        guard isEnabled, isRunning else { return }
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
        guard isRunning else {
            dataPlane.stop()
            return
        }
        let result = GatewayHelperClient.disable()
        dataPlane.stop()
        isRunning = false
        if !result.ok {
            log("The gateway mode could not be turned off when the app went away: \(result.message)", level: "ERROR")
        }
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
        guard startAttempts < maxStartAttempts else { return }
        startAttempts += 1
        startRetry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.start()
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
