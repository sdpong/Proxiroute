import SwiftUI

// The DNS policy window: who resolves a name, which names are excluded, which
// resolver answers, and whether the proxy server is the one that resolves.
//
// It is a window of its own and not a sheet, so it has to close itself. That is
// also why the two buttons at the bottom do what they say: Cancel throws the
// changes away and closes the window, Save writes them, hands them to the
// extension and closes the window.
//
// The window also shows what the DNS proxy is doing right now. Without that,
// a setting that changes nothing on screen looks like a setting that is broken.
struct DNSSettingsView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel

    @State private var mode: DNSPolicySettings.Mode = .system
    @State private var ipv6: IPv6Support.Choice = .automatic
    @State private var networkHasIPv6 = false
    @State private var excludedText = ""
    @State private var resolversText = ""
    @State private var remoteResolversText = ""
    @State private var askTheNetworkWhenTheRoadIsDark = false
    @State private var machineResolversText = ""
    @State private var autoDetect = true
    @State private var leakProtection = false
    @State private var status: DNSStatus?
    @State private var entryState: DNSProxyEntryState = .silent
    @State private var savedNote: String?

    var body: some View {
        VStack(spacing: 0) {
            headerView
            Divider()

            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker(L10n.t("Resolution"), selection: $mode) {
                            ForEach(DNSPolicySettings.Mode.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        Text(mode.detail)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Divider()
                        Text(L10n.t("What the three settings mean"))
                            .font(.caption)
                            .fontWeight(.medium)
                        modeList
                    }
                    .padding(.vertical, 8)
                }

                Section {
                    Toggle(L10n.t("Leak protection (proxy server always resolves)"), isOn: $leakProtection)
                    Text(L10n.t("The proxy server is always given the host name, whatever its own setting says. The address this Mac resolved can then never be the address the proxy connects to. The query itself still goes to the resolver of this Mac, so this is not a way to hide the names that are looked up."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("IPv6").fontWeight(.medium)
                        Picker("IPv6", selection: $ipv6) {
                            ForEach(IPv6Support.Choice.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        // The label of the picker is hidden: the section has a
                        // title of its own, and a segmented picker shows its
                        // label next to the segments - so the word was written
                        // twice.
                        .labelsHidden()
                        Text(ipv6.detail)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(networkHasIPv6
                             ? L10n.t("The network of this Mac carries IPv6 right now.")
                             : L10n.t("The network of this Mac does not carry IPv6 right now."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.t("Excluded domains")).fontWeight(.medium)
                        Text(L10n.t("One per line. An excluded name is answered by the resolver of this Mac and never becomes a proxy destination. Use *.example.com for everything below a domain."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextEditor(text: $excludedText)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(height: 80)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(Color.secondary.opacity(0.3))
                            )
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.t("Upstream resolvers")).fontWeight(.medium)
                        Text(L10n.t("One per line, for example 1.1.1.1 or 8.8.8.8:53. The first one that can be read answers every name that is not excluded."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextEditor(text: $resolversText)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(height: 60)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(Color.secondary.opacity(0.3))
                            )
                    }
                    .padding(.vertical, 4)

                    Toggle(L10n.t("Detect the system resolver automatically"), isOn: $autoDetect)
                    Text(L10n.t("With this off and no resolver listed above, the resolver of this Mac answers. With this on, the resolver of this Mac is used when the list above is empty. It does not decide whether DNS is watched: the DNS proxy always takes the queries, so that the names of the addresses are known."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                // The remote mode is the one that needs a resolver somewhere
                // else, so the list is only shown when it means something.
                if mode == .remote {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.t("Remote resolvers")).fontWeight(.medium)
                            Text(L10n.t("One per line, for example 1.1.1.1. A name that the resolver of this Mac cannot answer is asked again from one of these, and that question travels through the proxy. A SOCKS5 proxy is needed for it: an HTTP proxy cannot carry a datagram."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            TextEditor(text: $remoteResolversText)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(height: 60)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(Color.secondary.opacity(0.3))
                                )
                        }
                        .padding(.vertical, 4)
                    }
                }

                // The answer of this machine itself, for the time when the road
                // of the other side of the world is dark.
                //
                // It is a section of its own, because it is the one setting
                // that lets a name leave this machine in plain text.
                Section {
                    Toggle(L10n.t("Use this Mac's own answer when the road is dark"),
                           isOn: $askTheNetworkWhenTheRoadIsDark)
                    Text(L10n.t("When the road of the other side of the world does not answer, the extension asks the resolvers below and answers the program with what they say. The name leaves this Mac in plain text, and the network sees every name that is looked up this way."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if askTheNetworkWhenTheRoadIsDark {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.t("Resolvers of this Mac")).fontWeight(.medium)
                            Text(L10n.t("One per line, for example 192.168.1.1 or 192.168.1.1:53. With no resolver listed there is no fallback at all: the extension does not guess which resolver this Mac has."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            TextEditor(text: $machineResolversText)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(height: 60)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(Color.secondary.opacity(0.3))
                                )
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        statusView
                    }
                    .padding(.vertical, 4)
                }
            }
            .formStyle(.grouped)

            Divider()
            footerButtons
        }
        .frame(minWidth: 660, idealWidth: 660, maxWidth: .infinity, minHeight: 660, idealHeight: 660, maxHeight: .infinity)
        // the window is reused when it is opened again, so the fields are filled
        // from the stored settings every time the window comes up
        .onAppear(perform: load)
        .onAppear {
            // the helper may have been taken away while the window was closed,
            // so the state of it is asked before the window says anything
            // about the way to install it
            viewModel.gateway.refreshHelperState()
        }
        .onChange(of: viewModel.dnsSettingsOpenCount) { _ in load() }
    }

    private var headerView: some View {
        HStack {
            Image(systemName: "network")
                .font(.title2)
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.t("DNS Settings"))
                    .font(.title2)
                    .fontWeight(.semibold)
                Text(L10n.f("Profile: %@", viewModel.activeProfile))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding()
        .background(Color(NSColor.controlBackgroundColor))
    }

    // the three settings, and what each of them means
    private var modeList: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(DNSPolicySettings.Mode.allCases) { option in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: option == mode ? "largecircle.fill.circle" : "circle")
                        .foregroundColor(option == mode ? .accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(option.title)
                            .fontWeight(option == mode ? .semibold : .regular)
                        Text(option.serverGets)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    // what the DNS proxy is doing right now
    private var statusView: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: statusIcon)
                    .foregroundColor(statusColor)
                Text(statusTitle)
                    .fontWeight(.medium)
                Spacer()
                Button(L10n.t("Refresh")) { refreshStatus() }
                    .buttonStyle(.link)
            }
            Text(statusDetail)
                .font(.caption)
                .foregroundColor(.secondary)
            if entryState != .on {
                Text(entryStateText)
                    .font(.caption)
                    .foregroundColor(entryState == .silent ? .secondary : .orange)
            }
            // The card of the machine and the resolvers it is given.
            //
            // The questions of the machine that go to an ipv4 resolver are
            // taken into the tunnel by the provider of the dns proxy, and the
            // ones that go to an ipv6 resolver are not taken: they go out of
            // the machine in plain text, with the names in them. The card is
            // not given the ipv6 resolver while the entry of the dns proxy is
            // on, and the window says whether that is the case.
            HStack(spacing: 6) {
                Image(systemName: viewModel.resolverState.leaksOverIPv6
                      ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundColor(viewModel.resolverState.leaksOverIPv6 ? .orange : .green)
                Text(viewModel.resolverState.title)
                    .fontWeight(.medium)
                Spacer()
            }
            Text(viewModel.resolverState.detail)
                .font(.caption)
                .foregroundColor(.secondary)
            // The way out of the plain text over ipv6.
            //
            // The card of the machine said that the helper of the gateway
            // mode is not installed, and that was all it said: the running
            // mode used to decide whether the helper could be installed at
            // all, so a machine in the tunnel mode was told that the names
            // of the machine go out in plain text and had no way to stop it.
            //
            // The offer is the way, and it is asked of a rule of its own so
            // that it can be looked at without a machine.
            if let offer = helperOffer, let why = offer.why {
                VStack(alignment: .leading, spacing: 4) {
                    Text(why.words)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button(L10n.t("Install the Helper")) {
                        viewModel.gateway.installHelper()
                    }
                    .disabled(viewModel.gateway.isInstalling)

                    if viewModel.gateway.isInstalling {
                        Text(L10n.t("The password of an administrator is asked for. The installation waits for it."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // Whether the way to install the helper is offered here.
    //
    // The rule is a rule of its own, so that it can be looked at without a
    // machine: the running mode does not hide the way any more, and a
    // machine that runs the tunnel is told what the helper is wanted for.
    private var helperOffer: HelperOffer.Verdict? {
        let verdict = HelperOffer.shouldOffer(
            runtimeMode: viewModel.runtimeMode,
            helperIsInstalled: viewModel.gateway.helperState.isInstalled,
            resolverState: viewModel.resolverState
        )
        return verdict.isOffered ? verdict : nil
    }

    // What the system says about the entry of the dns proxy, in words.
    //
    // It was said in the round 65 that this is only in the log, and a person
    // who cannot see the state of the entry cannot tell whether the names of
    // this machine are in plain text or not.
    private var entryStateText: String {
        switch entryState {
        case .on:
            return L10n.t("The DNS proxy entry is on in the system.")
        case .off:
            return L10n.t("The DNS proxy entry is off in the system. ProxiRoute writes it again while the tunnel runs, but the names of the addresses are unknown until then.")
        case .absent:
            return L10n.t("The DNS proxy entry is not in the system at all. ProxiRoute writes it again while the tunnel runs.")
        case .silent:
            return L10n.t("The system would not say whether the DNS proxy entry is on.")
        }
    }

    private var statusIcon: String {
        guard let status else { return "questionmark.circle" }
        return status.running ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }

    private var statusColor: Color {
        guard let status else { return .secondary }
        return status.running ? .green : .orange
    }

    private var statusTitle: String {
        guard let status else { return L10n.t("The state of the DNS proxy is not known yet.") }
        return status.running ? L10n.t("The DNS proxy is running.") : L10n.t("The DNS proxy is not running.")
    }

    private var statusDetail: String {
        guard let status else {
            return L10n.t("ProxiRoute looks in the log of the system extension for it. The window shows it as soon as the extension has written something.")
        }
        var text = L10n.f("%@ queries, %@ answers, %@ names known.",
                          "\(status.queries)", "\(status.answers)", "\(status.names)")
        if !status.lastName.isEmpty {
            text += L10n.f(" Last answer: %@ -> %@.", status.lastName, status.lastAddresses)
        }
        return text
    }

    private var footerButtons: some View {
        HStack(spacing: 12) {
            if let savedNote {
                Text(savedNote)
                    .font(.caption)
                    .foregroundColor(.green)
            }
            Spacer()
            Button(L10n.t("Cancel")) { cancel() }
                .keyboardShortcut(.cancelAction)
            Button(L10n.t("Save")) { save() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }

    // fills the window with the settings that are stored right now
    private func load() {
        let policy = viewModel.storedDNSPolicy()
        mode = policy.mode
        ipv6 = policy.ipv6
        // the answer of the network is looked at now, and it is watched from
        // here on: the network of a machine changes while it runs
        IPv6Support.startWatching()
        networkHasIPv6 = IPv6Support.networkHasIPv6
        excludedText = DNSPolicySettings.formatList(policy.excludedDomains)
        resolversText = DNSPolicySettings.formatList(policy.upstreamResolvers)
        remoteResolversText = DNSPolicySettings.formatList(policy.remoteResolvers)
        askTheNetworkWhenTheRoadIsDark = policy.askTheNetworkWhenTheRoadIsDark
        machineResolversText = DNSPolicySettings.formatList(policy.machineResolvers)
        autoDetect = policy.autoDetectUpstream
        leakProtection = policy.leakProtection
        refreshStatus()
    }

    // throws the changes away and closes the window
    private func cancel() {
        load()
        closeWindow()
    }

    // writes the settings, hands them to the extension and closes the window
    private func save() {
        var policy = viewModel.storedDNSPolicy()
        policy.mode = mode
        policy.ipv6 = ipv6
        policy.excludedDomains = DNSPolicySettings.parseList(excludedText)
        policy.upstreamResolvers = DNSPolicySettings.parseList(resolversText)
        policy.remoteResolvers = DNSPolicySettings.parseList(remoteResolversText)
        policy.askTheNetworkWhenTheRoadIsDark = askTheNetworkWhenTheRoadIsDark
        policy.machineResolvers = DNSPolicySettings.parseList(machineResolversText)
        policy.autoDetectUpstream = autoDetect
        policy.leakProtection = leakProtection
        viewModel.updateDNSPolicy(policy)
        savedNote = L10n.f("Saved: %@", policy.summary)
        // the note is there long enough to be read, then the window goes away
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { closeWindow() }
    }

    private func refreshStatus() {
        viewModel.readDNSStatus { status in
            DispatchQueue.main.async { self.status = status }
        }
        viewModel.readDNSProxyEntry { state in
            DispatchQueue.main.async { self.entryState = state }
        }
    }

    // the window is a window of its own, so it closes itself
    private func closeWindow() {
        for window in NSApplication.shared.windows where window.title == "DNS Settings" {
            window.close()
            return
        }
    }
}
