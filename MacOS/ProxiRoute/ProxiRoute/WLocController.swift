import Foundation
import Combine

// The WLOC portal of the virtual PAC proxy.
//
// The virtual PAC proxy is a listener of its own: it serves only the PAC
// file and a status page. The Reloc2 relay is a child process on this Mac and
// intercepts the WLOC requests of the phone. It runs in every mode and does
// not depend on the proxy server.
@MainActor
final class WLocController: ObservableObject {

    @Published private(set) var isEnabled: Bool
    @Published private(set) var isRunning = false
    @Published private(set) var isWorking = false
    @Published private(set) var status = ""
    @Published private(set) var portalBaseURL = ""
    @Published private(set) var relayAddress = ""
    @Published private(set) var settings: WLocSettings

    private let engine = WLocRelocEngine()
    private var proxySettings = LocalProxySettings.default
    private var proxyReady = false
    private var listeningAddress: String?
    private var portalContentStorage: WLocPortalContent?
    private var activeRelayKey: RelayKey?
    private var targetApplyGeneration = 0
    private var hasAppliedTarget = false
    private var appliedTarget: WLocRelocTarget?

    private struct RelayKey: Equatable {
        let lanIP: String
        let relayPort: Int
    }

    init() {
        let loaded = WLocSettings.load()
        settings = loaded
        isEnabled = loaded.enabled
        engine.logHandler = { message, level in
            AppLog.write("[Reloc2] \(message)", level: level)
        }
        engine.stateHandler = { [weak self] state in
            self?.relayStateChanged(state)
        }
    }

    // Called by the view model when the virtual PAC server starts, stops or
    // changes its settings. The portal serves the PAC file and the relay
    // follows the WLOC settings.
    func updateProxy(settings newSettings: LocalProxySettings, running: Bool) {
        proxySettings = newSettings
        proxyReady = running
        if !running {
            stopAll(status: isEnabled ? L10n.t("The virtual PAC proxy is not running.") : L10n.t("WLOC is off."))
            return
        }
        guard isEnabled else {
            stopAll(status: L10n.t("WLOC is off."))
            return
        }
        start()
    }

    func portalContent() -> WLocPortalContent? {
        return portalContentStorage
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        settings.enabled = enabled
        settings.save()
        if enabled {
            if proxyReady {
                start()
            } else {
                status = L10n.t("The virtual PAC proxy is not running.")
            }
        } else {
            stop()
        }
    }

    @discardableResult
    func apply(_ newSettings: WLocSettings) -> Bool {
        var updated = newSettings.normalized()
        updated.enabled = isEnabled
        if let problem = updated.problem() {
            status = WLocController.message(for: problem)
            AppLog.write("The WLOC settings were not saved: \(status)", level: "ERROR")
            return false
        }
        settings = updated
        settings.save()
        if isEnabled {
            if proxyReady {
                start()
            } else {
                status = L10n.t("The virtual PAC proxy is not running.")
            }
        } else {
            stop()
        }
        return true
    }

    // The address of this Mac on the network changed: the portal URL, the PAC
    // and the relay address point at the old address. Start the portal and
    // the relay again on the new address.
    func networkChanged() {
        guard isEnabled, proxyReady else { return }
        guard let address = chooseLANAddress() else { return }
        guard address != listeningAddress else { return }
        start()
    }

    func start() {
        let snapshot = settings.normalized()
        if let problem = snapshot.problem() {
            fail(WLocController.message(for: problem))
            return
        }
        guard proxyReady else {
            fail(L10n.t("The virtual PAC proxy is not running."))
            return
        }
        guard let address = chooseLANAddress() else {
            fail(L10n.t("No usable LAN IPv4 address was found. Connect this Mac to the network the phone uses."))
            return
        }
        guard let pac = WLocProtocol.pacScript(proxyHost: address,
                                               proxyPort: snapshot.relocPort,
                                               hosts: snapshot.hosts) else {
            fail(L10n.t("The PAC script could not be generated from the WLOC host list."))
            return
        }
        listeningAddress = address
        let relay = "\(address):\(snapshot.relocPort)"
        portalBaseURL = "http://\(address):\(snapshot.port)"
        relayAddress = relay
        portalContentStorage = WLocPortalContent(pac: Data(pac.utf8),
                                                 portalPort: snapshot.port,
                                                 relayAddress: relay)
        let key = RelayKey(lanIP: address, relayPort: snapshot.relocPort)
        if activeRelayKey != key || !engineIsActive {
            activeRelayKey = key
            hasAppliedTarget = false
            appliedTarget = nil
            targetApplyGeneration += 1
            isRunning = false
            isWorking = true
            status = L10n.t("Starting the Reloc2 WLOC relay…")
            engine.start(lanIP: address, proxyPort: snapshot.relocPort)
        } else {
            applyCurrentTarget()
        }
    }

    func stop() {
        stopAll(status: L10n.t("The WLOC portal is stopped."))
        AppLog.write("The WLOC portal stopped")
    }

    // The virtual PAC proxy of the app could not listen or stopped. The
    // window shows the reason in the card of the WLOC portal.
    func reportServerFailure(_ message: String) {
        fail(message)
    }

    // MARK: - the relay

    private var engineIsActive: Bool {
        switch engine.state {
        case .starting, .running:
            return true
        case .stopped, .failed:
            return false
        }
    }

    private func relayStateChanged(_ state: WLocRelocState) {
        switch state {
        case .stopped:
            hasAppliedTarget = false
            appliedTarget = nil
            isRunning = false
            isWorking = false
            if isEnabled, proxyReady {
                status = L10n.t("The Reloc2 WLOC relay is stopped.")
            }
        case .starting:
            hasAppliedTarget = false
            appliedTarget = nil
            isRunning = false
            isWorking = true
            status = L10n.t("Starting the Reloc2 WLOC relay…")
        case .running:
            hasAppliedTarget = false
            appliedTarget = nil
            isWorking = false
            isRunning = true
            status = runningStatusText()
            applyCurrentTarget()
        case .failed(let message):
            hasAppliedTarget = false
            appliedTarget = nil
            isWorking = false
            isRunning = false
            status = L10n.f("The Reloc2 WLOC relay could not start: %@", message)
            AppLog.write("The Reloc2 WLOC relay could not start: \(message)", level: "ERROR")
        }
    }

    private func runningStatusText() -> String {
        return L10n.f("The Reloc2 WLOC relay listens on %@.", relayAddress)
    }

    private func applyCurrentTarget() {
        guard engine.state == .running else { return }
        let target = settings.normalized().relocTarget()
        if hasAppliedTarget, appliedTarget == target { return }
        hasAppliedTarget = true
        appliedTarget = target
        targetApplyGeneration += 1
        let generation = targetApplyGeneration
        Task { [weak self] in
            guard let self else { return }
            let ok = await self.engine.apply(target)
            guard self.targetApplyGeneration == generation else { return }
            if ok {
                if self.isRunning {
                    self.status = self.runningStatusText()
                }
            } else {
                self.hasAppliedTarget = false
                self.appliedTarget = nil
                self.status = L10n.t("The WLOC coordinates could not be applied to Reloc2.")
                AppLog.write("The WLOC coordinates could not be applied to Reloc2", level: "ERROR")
            }
        }
    }

    private func stopAll(status newStatus: String) {
        targetApplyGeneration += 1
        hasAppliedTarget = false
        appliedTarget = nil
        engine.stop()
        activeRelayKey = nil
        portalContentStorage = nil
        portalBaseURL = ""
        relayAddress = ""
        listeningAddress = nil
        isRunning = false
        isWorking = false
        status = newStatus
    }

    private func fail(_ message: String) {
        targetApplyGeneration += 1
        hasAppliedTarget = false
        appliedTarget = nil
        engine.stop()
        activeRelayKey = nil
        portalContentStorage = nil
        portalBaseURL = ""
        relayAddress = ""
        isRunning = false
        isWorking = false
        status = message
        AppLog.write(message, level: "ERROR")
    }

    private func chooseLANAddress() -> String? {
        let preferred = UserDefaults.standard
            .string(forKey: GatewayController.interfaceStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return WLocNetwork.chooseLANAddress(entries: LocalAddresses.all(),
                                            preferredInterface: preferred)
    }

    private static func message(for problem: WLocSettingsProblem) -> String {
        switch problem {
        case .hosts:
            return L10n.t("At least one valid WLOC host name is required.")
        case .location:
            return L10n.t("The latitude and longitude must be between -90/90 and -180/180, and the accuracy values must be zero or more.")
        case .port:
            return L10n.t("The PAC portal port and the Reloc2 proxy port must be between 1 and 65535.")
        case .portConflict:
            return L10n.t("The PAC portal port and the Reloc2 proxy port must be different.")
        case .radius:
            return L10n.t("The random radius must be zero or more.")
        }
    }
}
