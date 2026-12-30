import Foundation
import Combine

// The WLOC portal of the virtual PAC proxy.
//
// The virtual PAC proxy is a listener of its own: it serves the PAC file,
// the root CA and the profile, and intercepts the WLOC CONNECT requests. It
// runs in every mode and does not depend on the proxy server.
@MainActor
final class WLocController: ObservableObject {

    @Published private(set) var isEnabled: Bool
    @Published private(set) var isRunning = false
    @Published private(set) var isWorking = false
    @Published private(set) var status = ""
    @Published private(set) var portalBaseURL = ""
    @Published private(set) var fingerprint = ""
    @Published private(set) var settings: WLocSettings

    private let store = WLocCertificateStore()
    private var proxySettings = LocalProxySettings.default
    private var proxyReady = false
    private var activeProxyConfiguration: WLocProxyConfiguration?
    private var listeningAddress: String?

    init() {
        let loaded = WLocSettings.load()
        settings = loaded
        isEnabled = loaded.enabled
    }

    // Called by the view model when the proxy server starts, stops or changes
    // its settings. The portal follows the proxy server and the running mode.
    func updateProxy(settings newSettings: LocalProxySettings, running: Bool) {
        let changed = newSettings != proxySettings
        proxySettings = newSettings
        proxyReady = running
        if !running {
            if isRunning || isWorking { stop() }
            return
        }
        if isEnabled {
            if changed || !isRunning { start() }
        } else if isRunning {
            stop()
        }
    }

    func proxyConfiguration() -> WLocProxyConfiguration? {
        return isRunning ? activeProxyConfiguration : nil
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

    // The address of this Mac on the network changed: the portal URL, the
    // PAC and profile links point at the old address. Start the portal again
    // on the new address so that WLOC and WFC keep the same phone network.
    func networkChanged() {
        guard isEnabled, proxyReady else { return }
        let preferred = UserDefaults.standard
            .string(forKey: GatewayController.interfaceStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let address = WLocNetwork.chooseLANAddress(entries: LocalAddresses.all(),
                                                          preferredInterface: preferred) else {
            return
        }
        guard address != listeningAddress else { return }
        start()
    }

    func start() {
        listeningAddress = nil
        let snapshot = settings.normalized()
        if let problem = snapshot.problem() {
            fail(WLocController.message(for: problem))
            return
        }
        guard proxyReady else {
            fail(L10n.t("The virtual PAC proxy is not running."))
            return
        }
        guard proxySettings.protocolMode.speaksHTTP else {
            fail(L10n.t("The proxy server must speak HTTP for the phone to use the PAC file."))
            return
        }
        guard proxySettings.accessControl.authentication.mode == .none else {
            fail(L10n.t("Turn off proxy server authentication before using the WLOC PAC; the automatic proxy of the phone cannot answer the 407 challenge."))
            return
        }

        activeProxyConfiguration = nil
        isRunning = false
        isWorking = true
        portalBaseURL = ""
        fingerprint = ""
        status = L10n.t("Starting the WLOC portal…")

        let preferred = UserDefaults.standard
            .string(forKey: GatewayController.interfaceStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        do {
            let material = try store.ensureCertificates(hosts: snapshot.hosts)
            let tlsChain = try store.loadTLSIdentityChain()
            guard let address = WLocNetwork.chooseLANAddress(entries: LocalAddresses.all(),
                                                              preferredInterface: preferred) else {
                fail(L10n.t("No usable LAN IPv4 address was found. Connect this Mac to the network the phone uses."))
                return
            }
            guard let proxyHost = resolvedProxyHost(lanAddress: address) else {
                fail(L10n.t("The proxy server listens on an address the phone cannot reach."))
                return
            }
            let proxyEndpoint = "\(proxyHost):\(proxySettings.port)"
            guard let pac = WLocProtocol.pacScript(proxyHost: proxyHost,
                                                   proxyPort: proxySettings.port,
                                                   hosts: snapshot.hosts) else {
                fail(L10n.t("The PAC script could not be generated from the WLOC host list."))
                return
            }
            let portal = WLocPortalContent(
                pac: Data(pac.utf8),
                mobileConfig: material.mobileConfig,
                certificate: material.rootCertificateDER,
                fingerprint: material.fingerprint,
                port: proxySettings.port)
            activeProxyConfiguration = WLocProxyConfiguration(
                hosts: snapshot.hosts,
                tlsCertificates: tlsChain,
                location: snapshot.lockedLocation(),
                portal: portal)
            portalBaseURL = "http://\(proxyEndpoint)"
            fingerprint = material.fingerprint
            listeningAddress = address
            isRunning = true
            isWorking = false
            status = L10n.t("The WLOC portal is served by the virtual PAC proxy.")
            AppLog.write("The WLOC portal is served on \(proxyEndpoint) [\(material.fingerprint)]")
        } catch let error as WLocCertificateError {
            fail(L10n.f("The certificates could not be prepared: %@", error.message))
        } catch {
            fail(L10n.f("The certificates could not be prepared: %@", error.localizedDescription))
        }
    }

    func stop() {
        activeProxyConfiguration = nil
        listeningAddress = nil
        isRunning = false
        isWorking = false
        portalBaseURL = ""
        fingerprint = ""
        status = L10n.t("The WLOC portal is stopped.")
        AppLog.write("The WLOC portal stopped")
    }

    // The virtual PAC proxy of the app could not listen or stopped. The
    // window shows the reason in the card of the WLOC portal.
    func reportServerFailure(_ message: String) {
        fail(message)
    }

    private func fail(_ message: String) {
        activeProxyConfiguration = nil
        listeningAddress = nil
        isRunning = false
        isWorking = false
        portalBaseURL = ""
        fingerprint = ""
        status = message
        AppLog.write("The WLOC portal did not start: \(message)", level: "ERROR")
    }

    private func resolvedProxyHost(lanAddress: String) -> String? {
        let listen = proxySettings.listenAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if listen.isEmpty || listen == "::" || listen == "0.0.0.0" {
            return lanAddress
        }
        if listen == "127.0.0.1" || listen == "::1" {
            return nil
        }
        guard let entry = LocalAddresses.all().first(where: { $0.address == listen }),
              WLocNetwork.isEligible(entry) else {
            return nil
        }
        return listen
    }

    private static func message(for problem: WLocSettingsProblem) -> String {
        switch problem {
        case .hosts:
            return L10n.t("At least one valid WLOC host name is required.")
        case .location:
            return L10n.t("The latitude and longitude must be between -90/90 and -180/180, and the accuracy values must be zero or more.")
        case .port:
            return L10n.t("The PAC proxy port must be between 1 and 65535.")
        }
    }
}
