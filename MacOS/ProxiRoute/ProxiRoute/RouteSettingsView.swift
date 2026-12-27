import SwiftUI

// The switches that sit above the rules.
//
// Everything here changes the way the whole machine goes out, not the way one
// program goes out. The rules are in their own window.
struct RouteSettingsView: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var settings = RouteSettings.load()

    var body: some View {
        VStack(spacing: 0) {
            headerView
            Divider()
            RouteSettingsForm(settings: $settings, viewModel: viewModel)
            Divider()
            footerView
        }
        .frame(minWidth: 620, idealWidth: 620, maxWidth: .infinity, minHeight: 380, idealHeight: 420, maxHeight: .infinity)
    }

    private var headerView: some View {
        HStack {
            Image(systemName: "arrow.triangle.branch")
                .font(.title2)
                .foregroundColor(.accentColor)
            Text(L10n.t("Gateway"))
                .font(.title2)
                .fontWeight(.semibold)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var footerView: some View {
        HStack {
            Spacer()
            Button(L10n.t("Cancel")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button(L10n.t("Save")) {
                viewModel.updateRouteSettings(settings)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// The form of the routing options.
//
// It is a form of its own and not a part of a bigger one, so that it can sit
// in the settings of the window as well as in the window of its own. The
// settings it works on are handed in, and whoever owns them decides when they
// are written.
struct RouteSettingsForm: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @Binding var settings: RouteSettings
    @ObservedObject var viewModel: ProxiRouteViewModel

    var body: some View {
        Form {
            RouteSettingsSections(settings: $settings, viewModel: viewModel).sections()
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity)
    }
}

// The sections of the routing options.
//
// They are a piece of code of their own, and not a form, because they have to
// sit in two forms: the form of the window of their own, and the form of the
// card of the gateway mode. A form inside a form is a form the system does
// not like, so the sections are handed to the form that wants them and the
// form decides what they look like.
struct RouteSettingsSections: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @Binding var settings: RouteSettings
    @ObservedObject var viewModel: ProxiRouteViewModel

    @StateObject private var interfaces = InterfaceList.shared

    // The body is the sections as well: the form that wants them asks for
    // them by name, so that they are its own children and not a view inside
    // a cell.
    var body: some View {
        sections()
    }

    // The sections themselves.
    @ViewBuilder
    func sections() -> some View {
        Section {
            Toggle(L10n.t("Global Mode"), isOn: $settings.globalMode)

            if settings.globalMode {
                Picker(L10n.t("Everything Goes Through"), selection: $settings.globalProxyId) {
                    Text("DIRECT").tag("DIRECT")
                    ForEach(viewModel.proxyConfigs) { config in
                        Text(config.displayName).tag(config.id)
                    }
                }
                .disabled(viewModel.proxyConfigs.isEmpty)

                Text(L10n.t("The traffic that no rule names goes through this proxy. A rule that names a program still decides."))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text(L10n.t("Where the Traffic Goes"))
        }

        Section {
            Picker(L10n.t("Outgoing Interface"), selection: $settings.outboundInterface) {
                Text(L10n.t("Automatic")).tag("")
                ForEach(interfaceChoices, id: \.self) { kind in
                    Text(interfaceLabel(kind)).tag(kind)
                }
            }

            Text(L10n.t("The traffic to the proxy leaves through this interface. A Mac that is plugged in and also on a wireless network sends it the way you say here."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text(L10n.t("The Way Out"))
        }

        Section {
            Toggle(L10n.t("Send UDP Through a Proxy"), isOn: $settings.proxyUDP)

            Text(L10n.t("Only a SOCKS5 proxy can carry UDP. When this is off, UDP always goes out directly."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(L10n.t("Keep Local Traffic Local"), isOn: $settings.localNetworkDirect)

            Text(L10n.t("The addresses of this network and of this machine go out directly. A proxy on the internet cannot answer for a server here, and a program that asks the nameserver of your router would wait for an answer that never comes."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text(L10n.t("DNS Forwarding"))
                Spacer()
                Text(viewModel.isDNSEnabled ? L10n.t("On") : L10n.t("Off"))
                    .foregroundColor(.secondary)
            }

            Text(L10n.t("DNS forwarding is in the DNS settings. With it on, the answers are seen, and the rules can name a host name."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text(L10n.t("UDP and DNS"))
        }

        GatewayAccessPolicySection(viewModel: viewModel)

        GatewayClientPolicySection(viewModel: viewModel)

        GatewayRouterAdvertisementSection(viewModel: viewModel)
    }

    // The kinds of the interfaces that are of use right now. The loopback is
    // left out: binding the traffic to it means that the traffic goes nowhere.
    private var interfaceChoices: [String] {
        var seen: [String] = []
        for entry in interfaces.interfaces where !seen.contains(entry.kind) {
            seen.append(entry.kind)
        }
        return seen
    }

    private func interfaceLabel(_ kind: String) -> String {
        switch kind {
        case "wifi": return L10n.t("Wi-Fi")
        case "ethernet": return L10n.t("Wired")
        default: return L10n.t("Other")
        }
    }
}

// WP05: who may use the gateway.
//
// The policy is a setting of this machine and it is saved with its own
// button: the routing options of the form are saved by the button of the
// card, and a policy that was typed but not saved must not be taken for a
// policy that is in force.
struct GatewayAccessPolicySection: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel

    @State private var policy: GatewayAccessControl
    @State private var trustedText: String
    @State private var deniedText: String

    init(viewModel: ProxiRouteViewModel) {
        self.viewModel = viewModel
        let loaded = GatewayAccessPolicyStore.load()
        _policy = State(initialValue: loaded)
        _trustedText = State(initialValue: GatewayAccessPolicyStore.formatClientList(loaded.trustedClients))
        _deniedText = State(initialValue: GatewayAccessPolicyStore.formatClientList(loaded.deniedClients))
    }

    // The policy as it was typed.
    private var candidate: GatewayAccessControl {
        var next = policy
        next.trustedClients = GatewayAccessPolicyStore.parseClientList(trustedText)
        next.deniedClients = GatewayAccessPolicyStore.parseClientList(deniedText)
        return next
    }

    private var errors: [String] {
        return candidate.validationErrors()
    }

    var body: some View {
        Section {
            Toggle(L10n.t("Only Allowed Clients May Use the Gateway"), isOn: $policy.enabled)

            Picker(L10n.t("Default Policy"), selection: $policy.defaultPolicy) {
                Text(L10n.t("Allow")).tag(AccessDefaultPolicy.allow)
                Text(L10n.t("Deny")).tag(AccessDefaultPolicy.deny)
            }
            .pickerStyle(.segmented)

            Text(L10n.t("Allowed Clients"))
                .font(.caption)
                .foregroundColor(.secondary)
            TextEditor(text: $trustedText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 56, maxHeight: 90)

            Text(L10n.t("Denied Clients"))
                .font(.caption)
                .foregroundColor(.secondary)
            TextEditor(text: $deniedText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 56, maxHeight: 90)

            Text(L10n.t("One IPv4 CIDR per line, or separated by commas. For example: 192.168.1.10 or 192.168.1.0/24."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(L10n.t("Denied clients always win over allowed clients. The gateway only accepts IPv4 addresses."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(L10n.t("Log Denied Clients"), isOn: $policy.auditDenied)
            Toggle(L10n.t("Log Allowed Clients"), isOn: $policy.auditAllowed)

            if !errors.isEmpty {
                Text(L10n.f("The access policy is not valid: %@", errors.joined(separator: "; ")))
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button(L10n.t("Save")) {
                    let next = candidate
                    guard next.validationErrors().isEmpty else { return }
                    viewModel.gateway.updateAccessPolicy(next)
                    policy = next
                    trustedText = GatewayAccessPolicyStore.formatClientList(next.trustedClients)
                    deniedText = GatewayAccessPolicyStore.formatClientList(next.deniedClients)
                }
                .disabled(!errors.isEmpty)
            }
        } header: {
            Text(L10n.t("Access Control"))
        }
    }
}

// The IPv6 Router Advertisements of the gateway.
//
// A client keeps the router of the network as its IPv6 default gateway until
// it is told that this machine is its IPv6 default router. The Router
// Advertisement is sent to the named clients only, unicast, and only while
// the gateway is on. A setting is saved with its own button, the same way
// the access policy is.
struct GatewayRouterAdvertisementSection: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel

    @State private var enabled: Bool
    @State private var clientsText: String

    init(viewModel: ProxiRouteViewModel) {
        self.viewModel = viewModel
        let loaded = GatewayRouterAdvertisementStore.load()
        _enabled = State(initialValue: loaded.enabled)
        _clientsText = State(initialValue: GatewayRouterAdvertisementStore.formatClients(loaded.clients))
    }

    private var invalid: [String] {
        return GatewayRouterAdvertisementStore.invalidClients(clientsText)
    }

    var body: some View {
        Section {
            Toggle(L10n.t("Send IPv6 Router Advertisements to Listed Clients"), isOn: $enabled)

            Text(L10n.t("Router Advertisement Clients"))
                .font(.caption)
                .foregroundColor(.secondary)
            TextEditor(text: $clientsText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 56, maxHeight: 90)

            Text(L10n.t("One client per line: a MAC address, an IPv4 address, or an IPv6 link-local address. For example: 192.168.1.10, 00:11:22:33:44:55, or fe80::1. Only these clients receive a Router Advertisement; other devices of the network are not changed."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(L10n.t("The Router Advertisement offers this Mac as the IPv6 default router while the gateway is on. It does not send a prefix or DNS server; the client keeps its addresses and DNS."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !invalid.isEmpty {
                Text(L10n.f("These clients are not valid and will be left out: %@", invalid.joined(separator: ", ")))
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button(L10n.t("Save")) {
                    let settings = GatewayProtocol.RouterAdvertisement(
                        enabled: enabled,
                        clients: GatewayRouterAdvertisementStore.parseClients(clientsText))
                    viewModel.gateway.updateRouterAdvertisement(settings)
                    let stored = GatewayRouterAdvertisementStore.load()
                    enabled = stored.enabled
                    clientsText = GatewayRouterAdvertisementStore.formatClients(stored.clients)
                }
            }
        } header: {
            Text(L10n.t("IPv6 Router Advertisement"))
        }
    }
}

// WP08: the limits and the labels of the clients of the gateway.
//
// Both are settings of this machine and are saved with the button of their
// own, the same way the access policy is: a limit that was typed but not
// saved must not be taken for a limit in force.
struct GatewayClientPolicySection: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel

    @State private var limitsText: String
    @State private var namesText: String

    init(viewModel: ProxiRouteViewModel) {
        self.viewModel = viewModel
        _limitsText = State(initialValue: GatewayClientLimitsStore.formatLimits(GatewayClientLimitsStore.load()))
        _namesText = State(initialValue: GatewayClientNamesStore.format(GatewayClientNamesStore.load()))
    }

    var body: some View {
        Section {
            Text(L10n.t("Client Limits"))
                .font(.caption)
                .foregroundColor(.secondary)
            TextEditor(text: $limitsText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 56, maxHeight: 90)
            Text(L10n.t("One client per line: an IP address or CIDR and the maximum number of connections, for example 192.168.1.10 20. The limit applies to the TCP connections and the UDP flows of that client."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(L10n.t("Client Labels"))
                .font(.caption)
                .foregroundColor(.secondary)
            TextEditor(text: $namesText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 56, maxHeight: 90)
            Text(L10n.t("One client per line: an IP address and a label, for example 192.168.1.10 Phone. The label is only shown next to the address."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button(L10n.t("Save")) {
                    viewModel.gateway.updateClientLimits(GatewayClientLimitsStore.parseLimits(limitsText))
                    viewModel.gateway.updateClientNames(GatewayClientNamesStore.parse(namesText))
                    limitsText = GatewayClientLimitsStore.formatLimits(GatewayClientLimitsStore.load())
                    namesText = GatewayClientNamesStore.format(GatewayClientNamesStore.load())
                }
            }
        } header: {
            Text(L10n.t("Clients and Limits"))
        }
    }
}
