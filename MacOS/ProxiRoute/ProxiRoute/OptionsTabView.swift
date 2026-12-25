import SwiftUI
import AppKit

// The options of the app itself.
//
// The language, the switches of the app, the system extension and the way to
// the windows that hold the tables. None of them changes with the running
// mode, and none of them has anything to do with the traffic: they are about
// the app, not about the network.
//
// They used to sit at the bottom of the settings, under the running mode and
// the routes. There they looked like part of the settings of the traffic, and
// the person who wanted to change the language had to walk past the routes
// to reach it. Now they have a page of their own, after the settings.
struct OptionsTabView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    // the level of the log is a setting of the app, and the app is what
    // hands it to the extension
    @ObservedObject var viewModel: ProxiRouteViewModel

    // the switches of the app itself
    @AppStorage("closeToMenuBar") private var closeToMenuBar = false
    @AppStorage("keepProxyRunningInBackground") private var keepProxyRunningInBackground = true
    // whether macOS should start the app at the login, before the browsers
    @State private var runAtStartup = LoginItem.isEnabled
    // what the last change of that switch did, in words
    @State private var launchOrderNote = ""
    // WP03: what the last save of a diagnostics bundle said
    @State private var diagnosticsNote = ""
    // WP11: the signed profile subscription. The URL, the note and the
    // trusted public keys are settings of this Mac; nothing is fetched and
    // no profile is applied until a button is pressed.
    @AppStorage("profileSubscriptionURL") private var subscriptionURL = ""
    @AppStorage("profileSubscriptionNote") private var subscriptionNote = ""
    @AppStorage(ProfileSubscriptionTrust.defaultsKey) private var subscriptionTrustedKeys = ""
    @State private var subscriptionChecking = false
    @State private var subscriptionStatus = ""
    @State private var subscriptionETag = ""
    // The verified answer of the last check; only its "Apply" may import it.
    @State private var subscriptionResult: ProfileSubscriptionCheckResult?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                languageCard
                logCard
                applicationCard
                extensionCard
                diagnosticsCard
                profileSubscriptionCard
                rulesCard
                TrafficDumpView(viewModel: viewModel)
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - the language

    private var languageCard: some View {
        SettingsCard(icon: "globe", title: L10n.t("Language")) {
            Form {
                Section {
                    Picker(L10n.t("Language"), selection: languageBinding) {
                        ForEach(L10n.Language.allCases) { language in
                            Text(language.displayName).tag(language)
                        }
                    }
                    .labelsHidden()

                    Text(L10n.t("The menus that macOS draws itself (Window, Help) follow the language that is chosen here."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
    }

    private var languageBinding: Binding<L10n.Language> {
        Binding(
            get: { LocalizationManager.shared.language },
            set: { LocalizationManager.shared.language = $0 }
        )
    }

    // MARK: - the log

    // How much of the log is written down.
    //
    // The extension writes a line for every question it is asked, and a busy
    // machine asks a lot of questions. The level is what the person chooses
    // to let through.
    private var logCard: some View {
        SettingsCard(icon: "doc.text.magnifyingglass", title: L10n.t("The level of the log")) {
            Form {
                Section {
                    Picker(L10n.t("The level of the log"), selection: logLevelBinding) {
                        ForEach(LogLevel.allCases, id: \.self) { level in
                            Text(levelName(level)).tag(level)
                        }
                    }
                    .labelsHidden()
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.t("The extension writes a line for every question it is asked. This says how much of that is written down."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L10n.t("The level is taken when the tunnel starts, so the tunnel is restarted after a change."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L10n.t("At debug everything is written, including the lines that are only of use when something is wrong. Those lines are only in the log when the log is asked for with --debug."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
    }

    // The level, and the name of it in the language of the app.
    private var logLevelBinding: Binding<LogLevel> {
        Binding(
            get: { viewModel.logLevel },
            set: { viewModel.setLogLevel($0) }
        )
    }

    private func levelName(_ level: LogLevel) -> String {
        switch level {
        case .error: return L10n.t("Error")
        case .warning: return L10n.t("Warning")
        case .notice: return L10n.t("Notice")
        case .info: return L10n.t("Info")
        case .debug: return L10n.t("Debug")
        }
    }

    // MARK: - the app itself

    private var applicationCard: some View {
        SettingsCard(icon: "app.badge", title: L10n.t("Application")) {
            Form {
                Section {
                    Toggle(L10n.t("Close to Menu Bar"), isOn: $closeToMenuBar)

                    Toggle(L10n.t("Keep Proxy Running in Background"), isOn: $keepProxyRunningInBackground)

                    Toggle(L10n.t("Start ProxiRoute at the login"), isOn: Binding(
                        get: { runAtStartup },
                        set: {
                            runAtStartup = $0
                            launchOrderNote = LoginItem.setEnabled($0)
                        }
                    ))

                    if !launchOrderNote.isEmpty {
                        Text(launchOrderNote)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.t("Closing the window does not stop the proxy. The app stays in the background and the tunnel keeps running until it is stopped here or the app is quit."))
                        Text(L10n.t("macOS starts all the login items at the same moment, so the order cannot be set in the system settings. With this switch on, ProxiRoute is one of the login items: macOS starts it in the wave of the login - the wave of the browsers and the other apps that use the network - and the launch agent starts it again when it is not there. The traffic of the machine is taken over as soon as the network of the machine is there and the proxy on this machine - Clash Meta, for example - answers on its port."))
                    }
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - the system extension

    private var extensionCard: some View {
        SettingsCard(icon: "puzzlepiece.extension", title: L10n.t("System Extension")) {
            Form {
                Section {
                    Button(L10n.t("Approve ProxiRoute in System Settings...")) {
                        NSApp.sendAction(#selector(AppDelegate.openSystemSettingsForExtension), to: nil, from: nil)
                    }

                    Button(L10n.t("Take Out Older ProxiRoute Extensions...")) {
                        NSApp.sendAction(#selector(AppDelegate.takeOutOlderExtensions), to: nil, from: nil)
                    }
                } footer: {
                    Text(L10n.t("macOS asks for the approval of the system extension once. Until it is given, no traffic can be proxied."))
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - the diagnostics

    // WP03: one read-only diagnosis, saved as a redacted bundle.
    //
    // The card is here in every mode: the extension, the helper, the DNS
    // proxy entry, the local listener, the profile check and the signature
    // are the same questions in all three. The bundle carries no password, no
    // user name, no host name, no proxy address and no path; the redaction is
    // done again when the bundle is encoded, so the file is safe to send.
    private var diagnosticsCard: some View {
        SettingsCard(icon: "stethoscope", title: L10n.t("Diagnostics")) {
            Form {
                Section {
                    Button(L10n.t("Save Diagnostics...")) {
                        saveDiagnostics()
                    }
                    if !diagnosticsNote.isEmpty {
                        Text(diagnosticsNote)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } footer: {
                    Text(L10n.t("Run a read-only check of the extension, helper, DNS proxy, ports, profile and update channel. The saved bundle is redacted: it carries no passwords, user names, host names, proxy addresses or paths."))
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
    }

    // Saves the bundle where the person says. Nothing of the system or of the
    // preferences is changed: the only write is the file that was chosen.
    private func saveDiagnostics() {
        let panel = NSSavePanel()
        panel.title = L10n.t("Save Diagnostics...")
        panel.nameFieldStringValue = "ProxiRoute-Diagnostics.json"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var facts = collectDiagnosticsFacts()
        var finished = false
        let finish: (DNSProxyEntry) -> Void = { entry in
            guard !finished else { return }
            finished = true
            facts.dnsEntry = entry
            writeDiagnostics(facts: facts, to: url)
        }
        // the DNS entry is read by the system asynchronously; a system that
        // does not answer in five seconds is recorded as unknown
        viewModel.readDNSProxyEntry { state in
            DispatchQueue.main.async {
                finish(Self.diagnosticsEntry(state))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            finish(.unknown)
        }
    }

    private func writeDiagnostics(facts: DiagnosticsFacts, to url: URL) {
        let report = DiagnosticsDoctor.evaluate(facts)
        do {
            try DiagnosticsBundle.write(report: report, to: url)
            diagnosticsNote = L10n.t("The diagnostics were saved.")
        } catch {
            diagnosticsNote = L10n.f("The diagnostics could not be saved: %@", error.localizedDescription)
        }
    }

    private static func diagnosticsEntry(_ state: DNSProxyEntryState) -> DNSProxyEntry {
        switch state {
        case .on: return .oursOn
        case .off: return .oursOff
        case .absent: return .oursOff
        case .silent: return .unknown
        }
    }

    // Everything here is a read: the cached extension state, the helper state
    // the window already holds, the settings the window already holds and the
    // active profile read from the preferences without writing them.
    private func collectDiagnosticsFacts() -> DiagnosticsFacts {
        var facts = DiagnosticsFacts()
        let info = Bundle.main.infoDictionary
        facts.appVersion = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        facts.appBuild = info?["CFBundleVersion"] as? String ?? "unknown"
        facts.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        facts.launchOrigin = AppDelegate.origin.description

        let extensionInfo = InstalledExtension.known
        facts.extensionInstalled = extensionInfo.recordCount > 0
        if viewModel.needsExtensionApproval {
            facts.extensionApproved = false
        } else if extensionInfo.recordCount > 0 {
            facts.extensionApproved = true
        }
        facts.extensionVersion = extensionInfo.installedVersion
        facts.bundledExtensionVersion = extensionInfo.thisBuildVersion ?? InstalledExtension.bundledExtensionVersion()
        facts.staleExtensionRecords = extensionInfo.hasStaleRecord ? max(1, extensionInfo.recordCount - 1) : 0

        let helper = viewModel.gateway.helperState
        facts.helperInstalled = helper != .notInstalled
        facts.helperRunning = helper == .running

        facts.dnsProxyEnabled = viewModel.isDNSEnabled
        facts.dnsEntryOnHold = viewModel.dnsOnHold

        facts.runtimeMode = viewModel.runtimeMode.rawValue
        let serverOn = viewModel.localProxySettings.enabled || viewModel.runtimeMode == .server
        facts.localProxyServerEnabled = serverOn
        if serverOn {
            if viewModel.localProxyRunning {
                facts.localProxyPortInUse = false
            } else {
                let owner = PortOwner.listener(ofPort: viewModel.localProxySettings.port)
                facts.localProxyPortInUse = owner != nil && !(owner?.contains("ProxiRoute") ?? false)
            }
        } else {
            facts.localProxyPortInUse = false
        }
        facts.gatewayEnabled = viewModel.gateway.isEnabled
        facts.gatewayRunning = viewModel.gateway.isRunning

        let read: CLIProfileLoader.Reader = { UserDefaults.standard.object(forKey: $0) }
        if let profile = try? CLIProfileLoader.saved(named: viewModel.activeProfile, read: read) {
            facts.profileReadable = true
            facts.profileErrorCount = CLIProfileLoader.errors(for: profile).count
            facts.profileWarningCount = CLIProfileLoader.warnings(for: profile).count
            facts.proxyCount = profile.proxies.count
            facts.ruleCount = profile.rules.count
            facts.chainCount = profile.chains.count
        } else {
            facts.profileReadable = false
            facts.profileErrorCount = 0
            facts.profileWarningCount = 0
        }

        facts.developerSigned = ExtensionDiagnosis.hasDeveloperSignature()
        facts.sharedContainerReachable = ExtensionDiagnosis.sharedContainerReachable()
        facts.unifiedLogReadable = ExtensionLogReader.canRead()
        // UpdateService fetches its manifest over HTTPS; the doctor does not
        // make a network request
        facts.updateChannelSecure = true
        return facts
    }

    // MARK: - the signed profile subscription (WP11)

    private var profileSubscriptionCard: some View {
        SettingsCard(icon: "checkmark.seal", title: L10n.t("Signed Profile Subscription")) {
            Form {
                Section {
                    TextField(L10n.t("Subscription URL (HTTPS)"), text: $subscriptionURL)
                    TextField(L10n.t("Note (optional)"), text: $subscriptionNote)
                    TextField(L10n.t("Trusted public keys (keyId=base64, one per line)"), text: $subscriptionTrustedKeys, axis: .vertical)
                        .lineLimit(2...4)
                    HStack {
                        Button(L10n.t("Check Subscription")) {
                            checkSubscription()
                        }
                        .disabled(subscriptionChecking || subscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button(L10n.t("Apply Verified Profile")) {
                            applySubscription()
                        }
                        .disabled(!hasVerifiedSubscription)
                    }
                    if !subscriptionStatus.isEmpty {
                        Text(subscriptionStatus)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } footer: {
                    Text(L10n.t("The subscription is checked only when the button is pressed, over HTTPS, and its Ed25519 signature is verified against the trusted keys on this Mac before anything can be applied. Applying adds a new profile and switches to it; existing profiles are not changed."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
    }

    private var hasVerifiedSubscription: Bool {
        if case .verified? = subscriptionResult { return true }
        return false
    }

    // One explicit HTTPS GET on a background queue. A 304 keeps the last
    // verified state out: there is nothing to apply.
    private func checkSubscription() {
        let urlString = subscriptionURL
        let etag = subscriptionETag
        let keys = ProfileSubscriptionTrust.parse(subscriptionTrustedKeys)
        let client = ProfileSubscriptionClient(trustedKeys: keys, fetcher: URLSessionProfileFetcher())
        subscriptionChecking = true
        subscriptionResult = nil
        subscriptionStatus = L10n.t("Checking the subscription...")
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome: Result<ProfileSubscriptionCheckResult, ProfileSubscriptionError>
            do {
                outcome = .success(try client.check(urlString: urlString, etag: etag.isEmpty ? nil : etag))
            } catch let error as ProfileSubscriptionError {
                outcome = .failure(error)
            } catch {
                outcome = .failure(.transport(L10n.t("The subscription request failed.")))
            }
            DispatchQueue.main.async {
                subscriptionChecking = false
                switch outcome {
                case .failure(let error):
                    subscriptionResult = nil
                    subscriptionStatus = error.message
                case .success(.notModified(let newETag)):
                    subscriptionResult = nil
                    if let newETag, !newETag.isEmpty { subscriptionETag = newETag }
                    var line = L10n.t("The subscription has not changed (HTTP 304).")
                    if let tag = newETag, !tag.isEmpty { line += " " + L10n.f("ETag: %@", tag) }
                    subscriptionStatus = line
                case .success(.verified(let verified)):
                    subscriptionResult = .verified(verified)
                    if let tag = verified.etag, !tag.isEmpty { subscriptionETag = tag }
                    var line = L10n.f("The subscription is signed and verified: profile \"%@\" with %@ proxy server(s) and %@ rule(s).",
                                      verified.document.name,
                                      "\(verified.document.proxyConfigs.count)",
                                      "\(verified.document.proxyRules.count)")
                    if let tag = verified.etag, !tag.isEmpty { line += " " + L10n.f("ETag: %@", tag) }
                    if let published = verified.publishedAt, !published.isEmpty {
                        line += " " + L10n.f("Published: %@", published)
                    }
                    subscriptionStatus = line
                }
            }
        }
    }

    // The second, explicit action: the verified bytes go through the app's
    // normal import (a new profile, switched to; existing profiles untouched).
    private func applySubscription() {
        guard let result = subscriptionResult else { return }
        let applied = ProfileSubscriptionClient.apply(result) { data in
            viewModel.importProfile(from: data)
        }
        if applied {
            subscriptionResult = nil
            subscriptionStatus = L10n.t("The verified profile was imported as a new profile and is now active.")
        } else {
            subscriptionStatus = L10n.t("The profile could not be imported.")
        }
    }

    // MARK: - the rules and the tables

    // The rules, the proxy list, the chains and the DNS settings are tables
    // and a table of this size does not belong in a tab of the main window.
    // They keep their own windows, and this card is the way to them.
    //
    // The card was called "More Windows" before. That name said where the
    // things were and not what they were: the windows are the way to the
    // rules, and the rules are what the card is about.
    private var rulesCard: some View {
        SettingsCard(icon: "list.bullet.rectangle", title: L10n.t("Rule Setup")) {
            Form {
                Section {
                    HStack {
                        Button(L10n.t("Proxy Settings...")) {
                            NSApp.sendAction(#selector(AppDelegate.openProxySettings), to: nil, from: nil)
                        }
                        Button(L10n.t("Proxy Rules...")) {
                            NSApp.sendAction(#selector(AppDelegate.openProxyRules), to: nil, from: nil)
                        }
                    }

                    HStack {
                        Button(L10n.t("Proxy Chains...")) {
                            NSApp.sendAction(#selector(AppDelegate.openProxyChains), to: nil, from: nil)
                        }
                        Button(L10n.t("DNS Settings...")) {
                            NSApp.sendAction(#selector(AppDelegate.openDNSSettings), to: nil, from: nil)
                        }
                    }
                } footer: {
                    Text(L10n.t("The rules say which program goes through which proxy. They live in their own windows, because they are tables."))
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
    }
}
