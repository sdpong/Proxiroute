import Foundation
import Combine

// The Wi-Fi Calling redirect of the proxy server mode.
//
// The helper redirects UDP 500/4500 of one LAN client to the local UDP
// forwarder; the forwarder matches the original ePDG destination through the
// helper and carries the datagrams through the selected SOCKS5 proxy with an
// UDP association. No web or DNS redirect of the gateway mode is enabled.
@MainActor
final class WfcController: ObservableObject {

    static let redirectPort = 18085

    @Published private(set) var isEnabled: Bool
    @Published private(set) var isRunning = false
    @Published private(set) var isWorking = false
    @Published private(set) var status = ""
    @Published private(set) var settings: WfcSettings

    private weak var proxyServer: LocalProxyServer?
    private var proxySettings = LocalProxySettings.default
    private var proxies: [ProxyEndpoint] = []
    private var forwarder: WfcUDPForwarder?
    private var helperConfigured = false
    private var listeningAddress: String?

    init() {
        let loaded = WfcSettings.load()
        settings = loaded
        isEnabled = loaded.enabled
    }

    func update(proxyServer: LocalProxyServer?,
                settings newSettings: LocalProxySettings,
                proxies newProxies: [ProxyEndpoint]) {
        let changed = self.proxyServer !== proxyServer
            || proxySettings != newSettings
            || proxies != newProxies
        self.proxyServer = proxyServer
        proxySettings = newSettings
        proxies = newProxies
        if proxyServer == nil {
            if isRunning || isWorking || forwarder != nil {
                stop()
            }
            return
        }
        if isEnabled {
            if changed { start() }
        } else if isRunning {
            stop()
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        settings.enabled = enabled
        settings.save()
        if enabled {
            if proxyServer != nil {
                start()
            } else {
                status = L10n.t("The proxy server is not running.")
            }
        } else {
            stop()
        }
    }

    @discardableResult
    func apply(_ newSettings: WfcSettings) -> Bool {
        var updated = newSettings.normalized()
        updated.enabled = isEnabled
        if let problem = updated.problem() {
            status = WfcController.message(for: problem)
            AppLog.write("The Wi-Fi Calling settings were not saved: \(status)", level: "ERROR")
            return false
        }
        settings = updated
        settings.save()
        if isEnabled {
            if proxyServer != nil {
                start()
            } else {
                status = L10n.t("The proxy server is not running.")
            }
        } else {
            stop()
        }
        return true
    }

    // The network of the Mac changed. The listener is bound to the LAN
    // address the redirect points at, so a new address needs a new listener
    // and rules that name the new address.
    func networkChanged() {
        guard isEnabled, proxyServer != nil else { return }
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
        teardown()
        listeningAddress = nil
        let snapshot = settings.normalized()
        if let problem = snapshot.problem() {
            fail(WfcController.message(for: problem))
            return
        }
        guard let proxyServer else {
            fail(L10n.t("The proxy server is not running."))
            return
        }
        guard selectedSocks5Proxy() != nil else {
            fail(L10n.t("Wi-Fi Calling must use a SOCKS5 proxy that supports UDP ASSOCIATE. Choose a SOCKS5 proxy in The Way Out."))
            return
        }
        let probe = GatewayHelperClient.status()
        guard probe.ok, probe.response.supportsWFC == true else {
            fail(L10n.t("The helper must be installed and updated for Wi-Fi Calling."))
            return
        }
        let preferred = UserDefaults.standard
            .string(forKey: GatewayController.interfaceStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let entries = LocalAddresses.all()
        guard let address = WLocNetwork.chooseLANAddress(entries: entries,
                                                          preferredInterface: preferred) else {
            fail(L10n.t("No usable LAN IPv4 address was found. Connect this Mac to the network the phone uses."))
            return
        }
        guard let entry = entries.first(where: { $0.address == address }) else {
            fail(L10n.t("No usable LAN IPv4 address was found. Connect this Mac to the network the phone uses."))
            return
        }
        guard !entries.contains(where: { $0.address == snapshot.clientAddress }) else {
            fail(L10n.t("The phone address must be another device on the network, not this Mac."))
            return
        }

        isWorking = true
        isRunning = false
        status = L10n.t("Starting the Wi-Fi Calling proxy…")
        let forwarder = WfcUDPForwarder(configuration: WfcUDPForwarder.Configuration(
            listenAddress: address,
            listenPort: WfcController.redirectPort,
            clientAddress: snapshot.clientAddress,
            lookup: { client, port, redirectAddress, redirectPort in
                let answer = GatewayHelperClient.lookup(clientAddress: client,
                                                        clientPort: port,
                                                        destinationAddress: redirectAddress,
                                                        destinationPort: redirectPort,
                                                        transport: "UDP")
                guard answer.ok,
                      let host = answer.response.originalAddress,
                      let originalPort = answer.response.originalPort else { return nil }
                return (host, originalPort)
            },
            upstream: { [weak proxyServer] host, port, client in
                guard let proxyServer else { return .blocked }
                return proxyServer.upstreamForUDP(host: host, port: port, peer: client)
            },
            log: { message, level in
                AppLog.write(message, level: level)
            }))
        if let failure = forwarder.start() {
            fail(L10n.f("The Wi-Fi Calling UDP listener could not start: %@", failure))
            return
        }
        let enabled = GatewayHelperClient.enableForWFC(interface: entry.name,
                                                       redirectPort: WfcController.redirectPort,
                                                       redirectAddress: address,
                                                       clientAddress: snapshot.clientAddress)
        guard enabled.ok else {
            forwarder.stop()
            fail(L10n.f("The Wi-Fi Calling redirect could not be enabled: %@", enabled.message))
            return
        }
        self.forwarder = forwarder
        helperConfigured = true
        listeningAddress = address
        isRunning = true
        isWorking = false
        status = L10n.f("The Wi-Fi Calling UDP proxy listens on %@; UDP 500 and 4500 from %@ go through the SOCKS5 proxy.",
                        "\(address):\(WfcController.redirectPort)", snapshot.clientAddress)
        AppLog.write("The Wi-Fi Calling UDP proxy listens on \(address):\(WfcController.redirectPort) for \(snapshot.clientAddress)")
    }

    func stop() {
        teardown()
        listeningAddress = nil
        isRunning = false
        isWorking = false
        status = L10n.t("The Wi-Fi Calling proxy is stopped.")
        AppLog.write("The Wi-Fi Calling proxy stopped")
    }

    private func teardown() {
        forwarder?.stop()
        forwarder = nil
        if helperConfigured {
            _ = GatewayHelperClient.disable()
            helperConfigured = false
        }
    }

    private func fail(_ message: String) {
        teardown()
        listeningAddress = nil
        isRunning = false
        isWorking = false
        status = message
        AppLog.write("The Wi-Fi Calling proxy did not start: \(message)", level: "ERROR")
    }

    private func selectedSocks5Proxy() -> ProxyEndpoint? {
        guard case .proxy(let id) = proxySettings.upstream else { return nil }
        return proxies.first { $0.id == id && $0.type.lowercased() == "socks5" }
    }

    private static func message(for problem: WfcSettingsProblem) -> String {
        switch problem {
        case .clientAddress:
            return L10n.t("Enter the IPv4 address of the phone for Wi-Fi Calling.")
        }
    }
}
