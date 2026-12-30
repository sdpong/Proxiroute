import SwiftUI
import Foundation

// The settings card of Wi-Fi Calling in the gateway mode.
struct WfcSettingsCard: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var wfc: WfcController
    @ObservedObject var gateway: GatewayController
    let onChanged: () -> Void
    @State private var draft: WfcSettings
    @State private var clientText: String

    init(wfc: WfcController, gateway: GatewayController, onChanged: @escaping () -> Void) {
        self.wfc = wfc
        self.gateway = gateway
        self.onChanged = onChanged
        let loaded = wfc.settings
        _draft = State(initialValue: loaded)
        _clientText = State(initialValue: loaded.clientAddress)
    }

    var body: some View {
        SettingsCard(icon: "phone.arrow.up.right", title: L10n.t("Wi-Fi Calling (Gateway)")) {
            Form {
                Section {
                    Toggle(L10n.t("Enable Wi-Fi Calling Forwarding"), isOn: Binding(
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
                            .foregroundColor(stateColor)
                    }

                    if wfc.isEnabled, wfc.settings.problem() != nil {
                        Text(L10n.t("Enter the IPv4 address of the phone for Wi-Fi Calling."))
                            .font(.caption)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if wfc.isEnabled, !gateway.isRunning {
                        Text(L10n.t("Takes effect in the gateway mode. Turn the gateway mode on for this phone's Wi-Fi Calling traffic to be carried."))
                            .font(.caption)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text(L10n.t("Wi-Fi Calling"))
                } footer: {
                    Text(L10n.t("In the gateway mode the UDP 500 and 4500 datagrams of this phone are taken in by the gateway rules and go by the rules of the app to the upstream. No separate listening port is used. The phone must use this Mac as its IPv4 gateway."))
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
        if !wfc.isEnabled {
            return L10n.t("Off")
        }
        return gateway.isRunning ? L10n.t("Running") : L10n.t("Not Running")
    }

    private var stateColor: Color {
        if wfc.isEnabled && gateway.isRunning { return .green }
        return .secondary
    }

    private func syncDraft() {
        draft = wfc.settings
        clientText = draft.clientAddress
    }
}
