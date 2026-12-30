import SwiftUI
import AppKit
import Foundation

// The settings card of the WLOC local portal.
struct WLocSettingsCard: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var wloc: WLocController
    let onChanged: () -> Void
    @State private var draft: WLocSettings
    @State private var hostsText: String

    init(wloc: WLocController, onChanged: @escaping () -> Void) {
        self.wloc = wloc
        self.onChanged = onChanged
        let loaded = wloc.settings
        _draft = State(initialValue: loaded)
        _hostsText = State(initialValue: loaded.hosts.joined(separator: ", "))
    }

    var body: some View {
        SettingsCard(icon: "location.circle", title: L10n.t("Virtual PAC Proxy (WLOC)")) {
            Form {
                statusSection
                pacSection
                locationSection
                linksSection
                noticeSection
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
            SettingsCardFooter {
                Button(L10n.t("Save")) {
                    applyDraft()
                    onChanged()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .onAppear {
            syncDraft()
        }
    }

    private var statusSection: some View {
        Section {
            Toggle(L10n.t("Enable Virtual PAC Proxy"), isOn: Binding(
                get: { wloc.isEnabled },
                set: {
                    wloc.setEnabled($0)
                    onChanged()
                }
            ))

            HStack {
                Text(L10n.t("State"))
                Spacer()
                Text(stateText)
                    .foregroundColor(wloc.isRunning ? .green : .secondary)
            }

            if !wloc.status.isEmpty {
                Text(wloc.status)
                    .font(.caption)
                    .foregroundColor(wloc.isRunning ? .secondary : (wloc.isEnabled ? .orange : .secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !wloc.fingerprint.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("Root CA SHA-256"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(wloc.fingerprint)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text(L10n.t("Local Portal"))
        } footer: {
            Text(L10n.t("The virtual PAC proxy listens on its own port on this Mac and serves only the PAC, the root CA and its configuration profile. It works in every running mode and does not use the proxy server."))
        }
    }

    private var pacSection: some View {
        Section {
            HStack {
                Text(L10n.t("PAC Proxy Port"))
                Spacer()
                TextField("", value: $draft.port, format: .number)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 130)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("WLOC Hosts"))
                TextField("", text: $hostsText)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .overlay(alignment: .leading) {
                        if hostsText.isEmpty {
                            Text("gs-loc.apple.com, gs-loc-cn.apple.com, gsp-ssl.ls.apple.com")
                                .font(.body.monospaced())
                                .foregroundColor(.secondary)
                                .padding(.leading, 6)
                                .allowsHitTesting(false)
                        }
                    }
            }

            Text(L10n.t("The PAC sends the WLOC hosts to the virtual PAC proxy, with DIRECT as fallback. The virtual PAC proxy speaks HTTP without authentication so the phone can use the PAC automatically."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text(L10n.t("PAC and Proxy"))
        } footer: {
            Text(L10n.t("The phone downloads the PAC from the virtual PAC proxy port; the PAC uses the LAN IPv4 address of this Mac and the port above. Host names are separated by commas, semicolons or spaces."))
        }
    }

    private var locationSection: some View {
        Section {
            Toggle(L10n.t("Rewrite WLOC Location"), isOn: $draft.rewriteLocation)

            HStack {
                Text(L10n.t("Latitude"))
                Spacer()
                TextField("", value: $draft.latitude, format: .number)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 130)
            }

            HStack {
                Text(L10n.t("Longitude"))
                Spacer()
                TextField("", value: $draft.longitude, format: .number)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 130)
            }

            HStack {
                Text(L10n.t("Altitude (m)"))
                Spacer()
                TextField("", value: $draft.altitude, format: .number)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 130)
            }

            HStack {
                Text(L10n.t("Horizontal Accuracy (m)"))
                Spacer()
                TextField("", value: $draft.horizontalAccuracy, format: .number)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 130)
            }

            HStack {
                Text(L10n.t("Vertical Accuracy (m)"))
                Spacer()
                TextField("", value: $draft.verticalAccuracy, format: .number)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 130)
            }
        } header: {
            Text(L10n.t("Location Rewrite"))
        } footer: {
            Text(L10n.t("When the phone asks the WLOC service through the proxy, the WiFi locations in the reply are replaced with these coordinates. Leave this off to forward the request unchanged."))
        }
    }

    private var linksSection: some View {
        Section {
            if let baseURL = portalBaseURL {
                urlRow(label: L10n.t("PAC URL"), url: baseURL + WLocProtocol.pacPath)
                urlRow(label: L10n.t("Profile URL"), url: baseURL + WLocProtocol.mobileConfigPath)
                urlRow(label: L10n.t("Certificate URL"), url: baseURL + WLocProtocol.caCertificatePath)

                Text(L10n.t("On the iPhone: install the profile, then trust the root certificate in Settings > General > About > Certificate Trust Settings. In the Wi-Fi settings of the network, set HTTP Proxy to Automatic and enter the PAC URL above."))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L10n.t("Turn the portal on to get the PAC, profile and certificate links."))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text(L10n.t("Phone Setup"))
        }
    }

    private var noticeSection: some View {
        Section {
            Text(L10n.t("Use only with authorized test devices and networks. This does not change the carrier's E911 information or the real GPS position of the phone; do not rely on it for emergency calls. Newer iOS versions may reject locally installed root certificates or restrict WLOC."))
                .font(.caption)
                .foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text(L10n.t("Notice"))
        }
    }

    private var stateText: String {
        if wloc.isWorking {
            return L10n.t("Starting…")
        }
        return wloc.isRunning ? L10n.t("Running") : L10n.t("Not Running")
    }

    private var portalBaseURL: String? {
        guard wloc.isRunning, !wloc.portalBaseURL.isEmpty else { return nil }
        return wloc.portalBaseURL
    }

    private func urlRow(label: String, url: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 100, alignment: .leading)
            Text(url)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button(L10n.t("Copy")) {
                copyToPasteboard(url)
            }
            .controlSize(.small)
            Button(L10n.t("Open")) {
                openInBrowser(url)
            }
            .controlSize(.small)
            .disabled(URL(string: url) == nil)
        }
    }

    private func syncDraft() {
        draft = wloc.settings
        hostsText = draft.hosts.joined(separator: ", ")
    }

    private func applyDraft() {
        var updated = draft
        updated.hosts = WLocProtocol.splitHosts(hostsText)
        if wloc.apply(updated) {
            syncDraft()
        }
    }

    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    private func openInBrowser(_ string: String) {
        guard let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }
}
