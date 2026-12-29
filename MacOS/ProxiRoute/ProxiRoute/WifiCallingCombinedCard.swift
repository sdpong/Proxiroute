import SwiftUI
import Foundation

// The combined card of WLOC and Wi-Fi Calling.
//
// Some carriers need the location service (WLOC) and Wi-Fi Calling to be
// active at the same time. The two features already share the proxy server
// and the LAN address of this Mac; this card turns them on together and
// shows the two states and the phone setup in one place.
struct WifiCallingCombinedCard: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var wloc: WLocController
    @ObservedObject var wfc: WfcController
    let onChanged: () -> Void

    var body: some View {
        SettingsCard(icon: "phone.badge.waveform", title: L10n.t("Wi-Fi Calling (WLOC + WFC)")) {
            Form {
                Section {
                    Toggle(L10n.t("Enable WLOC and Wi-Fi Calling Together"), isOn: Binding(
                        get: { wloc.isEnabled && wfc.isEnabled },
                        set: { enabled in
                            wloc.setEnabled(enabled)
                            wfc.setEnabled(enabled)
                            onChanged()
                        }
                    ))

                    if wloc.isEnabled != wfc.isEnabled {
                        Text(L10n.t("Only one of WLOC and Wi-Fi Calling is enabled. Turn both on for carriers that require them together."))
                            .font(.caption)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack {
                        Text("WLOC")
                        Spacer()
                        Text(stateText(for: wloc.isRunning))
                            .foregroundColor(wloc.isRunning ? .green : .secondary)
                    }
                    if wloc.isEnabled, !wloc.isRunning, !wloc.status.isEmpty {
                        Text(wloc.status)
                            .font(.caption)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack {
                        Text(L10n.t("Wi-Fi Calling"))
                        Spacer()
                        Text(stateText(for: wfc.isRunning))
                            .foregroundColor(wfc.isRunning ? .green : .secondary)
                    }
                    if wfc.isEnabled, !wfc.isRunning, !wfc.status.isEmpty {
                        Text(wfc.status)
                            .font(.caption)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !wfc.settings.clientAddress.isEmpty {
                        HStack {
                            Text(L10n.t("Phone Address"))
                            Spacer()
                            Text(wfc.settings.clientAddress)
                                .textSelection(.enabled)
                                .foregroundColor(.secondary)
                        }
                    }

                    if !wloc.portalBaseURL.isEmpty {
                        linkRow(label: L10n.t("PAC URL"),
                                url: wloc.portalBaseURL + WLocProtocol.pacPath)
                        linkRow(label: L10n.t("Profile URL"),
                                url: wloc.portalBaseURL + WLocProtocol.mobileConfigPath)
                        linkRow(label: L10n.t("Certificate URL"),
                                url: wloc.portalBaseURL + WLocProtocol.caCertificatePath)
                    }
                } header: {
                    Text(L10n.t("Both Together"))
                } footer: {
                    Text(L10n.t("Some carriers require WLOC and Wi-Fi Calling to be active together. Turn both on here, then set the phone IPv4 gateway to this Mac, keep the phone DNS on the router or a public resolver, and set its HTTP proxy to the PAC URL above. The proxy server must speak HTTP with authentication off for the PAC, and use a SOCKS5 proxy in The Way Out for UDP 500 and 4500."))
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
    }

    private func stateText(for running: Bool) -> String {
        return running ? L10n.t("Running") : L10n.t("Not Running")
    }

    private func linkRow(label: String, url: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            Text(url)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
