import SwiftUI

// The proxy server that runs inside ProxiRoute.
//
// The other half of what the app does: the extension sends the traffic of
// this machine out, and this server lets the other machines of the network
// send their traffic out through this one.
struct LocalProxyServerView: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var settings = LocalProxySettings.load()
    // The password of the server authentication is never part of the
    // settings: it is typed here and goes to the Keychain on Save.
    @State private var serverPassword = ""
    @State private var saveError = ""

    var body: some View {
        VStack(spacing: 0) {
            headerView
            Divider()
            LocalProxyServerForm(settings: $settings, viewModel: viewModel, password: $serverPassword)
            Divider()
            footerView
        }
        .frame(minWidth: 640, idealWidth: 640, maxWidth: .infinity, minHeight: 460, idealHeight: 520, maxHeight: .infinity)
    }

    private var headerView: some View {
        HStack {
            Image(systemName: "server.rack")
                .font(.title2)
                .foregroundColor(.accentColor)
            Text(L10n.t("Proxy Server"))
                .font(.title2)
                .fontWeight(.semibold)
            Spacer()
            if viewModel.localProxyRunning {
                Text(L10n.t("Running"))
                    .foregroundColor(.green)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var footerView: some View {
        HStack {
            if !saveError.isEmpty {
                Text(saveError)
                    .font(.caption)
                    .foregroundColor(.red)
            }
            Spacer()
            Button(L10n.t("Cancel")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button(L10n.t("Save")) {
                save()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // The password goes to the Keychain; the settings carry only the
    // credential reference. An empty field leaves the saved password alone.
    private func save() {
        var updated = settings
        if updated.accessControl.authentication.mode == .usernamePassword, !serverPassword.isEmpty {
            let stored = LocalProxyAccess.applyPassword(
                serverPassword,
                to: &updated.accessControl.authentication,
                store: KeychainCredentialStore.shared,
                label: "Proxy Server")
            guard stored else {
                saveError = L10n.t("The password could not be saved to the Keychain.")
                return
            }
        }
        viewModel.updateLocalProxySettings(updated)
        dismiss()
    }
}

// The form of the proxy server.
//
// Whether the server listens is not decided here. The running mode decides
// it: the server is the service for the clients of the network, and it is
// added to the traffic of this machine, which is taken over in every mode. So
// the form only says what the server would do, and the state line says what it
// does now.
struct LocalProxyServerForm: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @Binding var settings: LocalProxySettings
    @ObservedObject var viewModel: ProxiRouteViewModel
    @Binding var password: String

    @State private var addresses = LocalAddresses.all()
    // the text of the two CIDR lists is kept as it is typed, so that a comma
    // does not jump to the next line while the person is still typing
    @State private var allowedText: String
    @State private var deniedText: String

    init(settings: Binding<LocalProxySettings>, viewModel: ProxiRouteViewModel, password: Binding<String>) {
        self._settings = settings
        self._viewModel = ObservedObject(wrappedValue: viewModel)
        self._password = password
        self._allowedText = State(initialValue: LocalProxyAccess.rulesText(settings.wrappedValue.accessControl.trustedClients))
        self._deniedText = State(initialValue: LocalProxyAccess.rulesText(settings.wrappedValue.accessControl.deniedClients))
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    Text(L10n.t("State"))
                    Spacer()
                    if viewModel.localProxyRunning {
                        Text(L10n.t("Running"))
                            .foregroundColor(.green)
                    } else {
                        Text(L10n.t("Not Running"))
                            .foregroundColor(.secondary)
                    }
                }

                if viewModel.runtimeMode != .server {
                    Text(L10n.t("The server listens when the running mode is Proxy Server. The traffic of this machine is taken over in every mode."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Picker(L10n.t("Speaks"), selection: $settings.protocolMode) {
                    Text("SOCKS5").tag(LocalProxySettings.Mode.socks5)
                    Text("HTTP").tag(LocalProxySettings.Mode.http)
                    Text(L10n.t("SOCKS5 and HTTP")).tag(LocalProxySettings.Mode.both)
                }

                Toggle(L10n.t("Carry UDP"), isOn: $settings.udpEnabled)
                    .disabled(!settings.protocolMode.speaksSOCKS5)
            } header: {
                Text(L10n.t("The Server"))
            } footer: {
                Text(L10n.t("UDP needs a SOCKS5 association, so it needs SOCKS5. Only clients allowed by the access policy can use the server."))
            }

            Section {
                Picker(L10n.t("Listen Address"), selection: $settings.listenAddress) {
                    Text(L10n.t("Every Address")).tag("")
                    ForEach(addresses) { entry in
                        Text("\(entry.address) (\(entry.name))").tag(entry.address)
                    }
                }

                Picker(L10n.t("Listen Interface"), selection: $settings.listenInterface) {
                    Text(L10n.t("Every Interface")).tag("")
                    Text(L10n.t("Wi-Fi")).tag("wifi")
                    Text(L10n.t("Wired")).tag("ethernet")
                }

                HStack {
                    Text(L10n.t("Port"))
                    Spacer()
                    TextField("8888", value: $settings.port, format: .number)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                }
            } header: {
                Text(L10n.t("Where It Listens"))
            } footer: {
                Text(L10n.t("A port that another program is using is reported with the name of that program."))
            }

            Section {
                Toggle(L10n.t("Use Access Control"), isOn: $settings.accessControl.enabled)

                Picker(L10n.t("Default Policy"), selection: $settings.accessControl.defaultPolicy) {
                    Text(L10n.t("Allow")).tag(AccessDefaultPolicy.allow)
                    Text(L10n.t("Deny")).tag(AccessDefaultPolicy.deny)
                }
                .disabled(!settings.accessControl.enabled)

                Text(L10n.t("Allowed (CIDR, one per line or comma separated)"))
                TextEditor(text: allowedBinding)
                    .font(.body.monospaced())
                    .frame(height: 54)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25)))

                Text(L10n.t("Denied (CIDR, one per line or comma separated)"))
                TextEditor(text: deniedBinding)
                    .font(.body.monospaced())
                    .frame(height: 54)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25)))

                if !ruleErrors.isEmpty {
                    Text(L10n.t("These access rules are invalid and are ignored:"))
                        .foregroundColor(.red)
                    ForEach(ruleErrors, id: \.self) { error in
                        Text(error)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
            } header: {
                Text(L10n.t("Access Control"))
            } footer: {
                Text(L10n.t("A denied client is always refused. A client in neither list gets the default policy. The list is checked before the handshake."))
            }

            Section {
                Toggle(L10n.t("Require Username and Password"), isOn: authBinding)

                if settings.accessControl.authentication.mode == .usernamePassword {
                    HStack {
                        Text(L10n.t("Username"))
                        Spacer()
                        TextField("", text: usernameBinding)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 180)
                    }
                    HStack {
                        Text(L10n.t("Password"))
                        Spacer()
                        SecureField(hasSavedPassword ? L10n.t("Leave empty to keep the saved password") : L10n.t("Enter the password"),
                                    text: $password)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                    }
                    if hasSavedPassword {
                        HStack {
                            Text(L10n.t("A password is saved in the Keychain."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Button(L10n.t("Forget Saved Password")) {
                                LocalProxyAccess.removePassword(from: &settings.accessControl.authentication,
                                                                store: KeychainCredentialStore.shared)
                                password = ""
                            }
                        }
                    }
                }
            } header: {
                Text(L10n.t("Server Authentication"))
            } footer: {
                Text(L10n.t("When authentication is on, SOCKS5 clients must offer username and password (RFC 1929) and HTTP clients must answer the 407 challenge with Basic credentials. The password is kept in the Keychain and is never written to the preferences."))
            }

            Section {
                Picker(L10n.t("The Traffic Goes"), selection: upstreamBinding) {
                    Text(L10n.t("Straight Out")).tag("direct")
                    Text(L10n.t("By the Rules")).tag("rules")
                    ForEach(viewModel.proxyConfigs) { config in
                        Text(config.displayName).tag("proxy:\(config.id)")
                    }
                }
            } header: {
                Text(L10n.t("The Way Out"))
            } footer: {
                Text(L10n.t("By the rules: a client on the network has no program, so only the rules that name a host or a port can match."))
            }

            Section {
                HStack {
                    Text(L10n.t("Most Connections"))
                    Spacer()
                    TextField("64", value: $settings.maxConnections, format: .number)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                }

                HStack {
                    Text(L10n.t("Close Quiet Connections After"))
                    Spacer()
                    TextField("300", value: $settings.idleTimeout, format: .number)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                    Text(L10n.t("seconds"))
                        .foregroundColor(.secondary)
                }
            } header: {
                Text(L10n.t("Limits"))
            } footer: {
                Text(L10n.t("A connection that carries nothing for that many seconds is closed, so a client that goes away does not stay in the list."))
            }

            if !viewModel.localProxyStatus.isEmpty {
                Section {
                    Text(viewModel.localProxyStatus)
                        .font(.callout)
                        .foregroundColor(viewModel.localProxyRunning ? .secondary : .red)
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity)
    }

    private var allowedBinding: Binding<String> {
        Binding(
            get: { allowedText },
            set: { value in
                allowedText = value
                settings.accessControl.trustedClients = LocalProxyAccess.parseRules(value)
            }
        )
    }

    private var deniedBinding: Binding<String> {
        Binding(
            get: { deniedText },
            set: { value in
                deniedText = value
                settings.accessControl.deniedClients = LocalProxyAccess.parseRules(value)
            }
        )
    }

    private var authBinding: Binding<Bool> {
        Binding(
            get: { settings.accessControl.authentication.mode == .usernamePassword },
            set: { on in
                settings.accessControl.authentication.mode = on ? .usernamePassword : .none
                if !on { password = "" }
            }
        )
    }

    private var usernameBinding: Binding<String> {
        Binding(
            get: { settings.accessControl.authentication.username ?? "" },
            set: { settings.accessControl.authentication.username = $0.isEmpty ? nil : $0 }
        )
    }

    private var ruleErrors: [String] {
        settings.accessControl.validationErrors()
    }

    private var hasSavedPassword: Bool {
        settings.accessControl.authentication.passwordRef?.isValid == true
    }

    // the upstream is a picker of three kinds, so it is kept in one string
    private var upstreamBinding: Binding<String> {
        Binding(
            get: {
                switch settings.upstream {
                case .direct: return "direct"
                case .rules: return "rules"
                case .proxy(let id): return "proxy:\(id)"
                }
            },
            set: { value in
                if value == "direct" {
                    settings.upstream = .direct
                } else if value == "rules" {
                    settings.upstream = .rules
                } else if value.hasPrefix("proxy:") {
                    settings.upstream = .proxy(String(value.dropFirst("proxy:".count)))
                }
            }
        )
    }
}
