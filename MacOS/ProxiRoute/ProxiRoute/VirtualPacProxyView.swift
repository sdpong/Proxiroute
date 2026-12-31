import SwiftUI

// The virtual PAC proxy of the app.
//
// It is the card of the iPhone: the automatic HTTP proxy of the phone points
// at the PAC of this listener, and the PAC sends the WLOC requests to the
// Reloc2 relay of this Mac. It has its own listener and its own switch, so it
// works in every running mode and does not depend on the proxy server.
struct VirtualPacProxyView: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                noticeCard
                WLocSettingsCard(wloc: viewModel.wloc) {
                    viewModel.syncVirtualPac()
                }
                wfcSyncCard
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
    }

    private var noticeCard: some View {
        SettingsCard(icon: "wifi", title: L10n.t("Virtual PAC Proxy")) {
            Form {
                Section {
                    Text(L10n.t("Currently only for iPhone terminals. On the iPhone, keep the Wi-Fi HTTP proxy on Automatic and enter the PAC URL below. No root CA profile is needed; remove any old ProxiRoute WLOC root CA profile. Other terminals are not supported yet."))
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
    }

    private var wfcSyncCard: some View {
        SettingsCard(icon: "phone.badge.waveform", title: L10n.t("Wi-Fi Calling (WFC)")) {
            Form {
                Section {
                    Toggle(L10n.t("Also Enable WFC"), isOn: Binding(
                        get: { viewModel.wfc.isEnabled },
                        set: {
                            viewModel.wfc.setEnabled($0)
                            viewModel.syncWfc()
                        }
                    ))
                    Text(L10n.t("Only switches the WFC setting on or off. The WFC phone address and detailed settings are in Settings > Gateway mode; WFC takes effect only when the gateway mode is running."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if viewModel.runtimeMode != .gateway {
                        Text(L10n.t("WFC takes effect only in the gateway mode."))
                            .font(.caption)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
    }
}
