import SwiftUI
import Foundation

// The settings card of the Wi-Fi Calling redirect in the proxy server mode.
struct WfcSettingsCard: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var wfc: WfcController
    let onChanged: () -> Void
    @State private var draft: WfcSettings
    @State private var clientText: String

    init(wfc: WfcController, onChanged: @escaping () -> Void) {
        self.wfc = wfc
        self.onChanged = onChanged
        let loaded = wfc.settings
        _draft = State(initialValue: loaded)
        _clientText = State(initialValue: loaded.clientAddress)
    }

    var body: some View {
        SettingsCard(icon: "phone.arrow.up.right", title: L10n.t("Wi-Fi Calling")) {
            Form {
                Section {
                    Toggle(L10n.t("Enable Wi-Fi Calling Proxy"), isOn: Binding(
                        get: { wfc.isEnabled },
                        set: {
                            wfc.setEnabled($0)
                            onChanged()
                        }
                    ))

                    HStack {
                        Text(L10n.t("Phone Address"))
                        Spacer()
                        TextField("", text: $clientText)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 170)
                    }

                    HStack {
                        Text(L10n.t("State"))
                        Spacer()
                        Text(stateText)
                            .foregroundColor(wfc.isRunning ? .green : .secondary)
                    }

                    if !wfc.status.isEmpty {
                        Text(wfc.status)
                            .font(.caption)
                            .foregroundColor(wfc.isRunning ? .secondary : (wfc.isEnabled ? .orange : .secondary))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text(L10n.t("Wi-Fi Calling"))
                } footer: {
                    Text(L10n.t("Wi-Fi Calling uses UDP 500 and 4500. Choose a SOCKS5 proxy that supports UDP ASSOCIATE in The Way Out above. HTTP and HTTPS proxies and proxy chains cannot carry UDP traffic. The phone must use this Mac as its IPv4 gateway and must not use this Mac as its DNS server; keep the DNS of the router or a public resolver so that the ePDG name can be resolved."))
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
            SettingsCardFooter {
                Button(L10n.t("Save")) {
                    draft.clientAddress = clientText
                    if wfc.apply(draft) {
                        syncDraft()
                    }
                    onChanged()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .onAppear {
            syncDraft()
        }
    }

    private var stateText: String {
        if wfc.isWorking {
            return L10n.t("Starting…")
        }
        return wfc.isRunning ? L10n.t("Running") : L10n.t("Not Running")
    }

    private func syncDraft() {
        draft = wfc.settings
        clientText = draft.clientAddress
    }
}
