import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

// The tab the window shows.
//
// The status bar item can ask for a tab: the settings are the tab a person
// wants when the window comes back from the menu bar, and the tab is a piece
// of the window that lives outside of it.
extension Notification.Name {
    static let proxirouteSelectTab = Notification.Name("com.sdpong.proxiroute.selectTab")
}

struct ContentView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel
    // What the machine is doing right now. It is watched on its own and not
    // through the view model: it changes every second, and a window that
    // watches the view model is drawn again every time anything in it changes.
    @ObservedObject private var activity: ProxiRouteViewModel.MachineActivity
    @State private var selectedTab = 0
    @State private var activitySearchText = ""
    // whether the long form of the notice is shown
    @State private var showNoticeDetails = false
    // WP13b: the form of the temporary manual override and the note of the
    // last refusal. Nothing here is stored in the preferences.
    @State private var showManualOverrideForm = false
    @State private var overrideProcessNames = ""
    @State private var overrideTargetHosts = ""
    @State private var overrideTargetPorts = ""
    @State private var overrideTransport: ManualOverrideTransport = .both
    @State private var overrideAction = ""
    @State private var overrideTTLSeconds = 300
    @State private var overrideNote = ""

    init(viewModel: ProxiRouteViewModel) {
        self.viewModel = viewModel
        self.activity = viewModel.activity
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            noticeBanner
            manualOverrideBanner
            tabSelector
            Divider()
            contentView
        }
        .frame(minWidth: 800, minHeight: 600)
        .sheet(isPresented: $showManualOverrideForm) {
            manualOverrideForm
        }
        .sheet(item: $viewModel.trafficDumpExportPrompt) { prompt in
            TrafficDumpExportPromptView(viewModel: viewModel, prompt: prompt)
        }
        .alert(L10n.t("Traffic Dump"), isPresented: Binding(
            get: { viewModel.trafficDumpNotice != nil },
            set: { if !$0 { viewModel.trafficDumpNotice = nil } }
        )) {
            Button(L10n.t("OK")) { viewModel.trafficDumpNotice = nil }
        } message: {
            Text(viewModel.trafficDumpNotice ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .proxirouteSelectTab)) { note in
            if let tab = note.object as? Int, tab >= 0, tab < 5 {
                selectedTab = tab
            }
        }
    }

    // WP13b: the marker of a manual override that is active. It shows the
    // label, the time that is left and the way to end it before its time.
    @ViewBuilder
    private var manualOverrideBanner: some View {
        if let state = viewModel.manualOverride {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "bolt.shield.fill")
                    .foregroundColor(Color.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.f("Manual override active: %@ · %@ s left",
                                state.label, "\(viewModel.manualOverrideRemaining)"))
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    if !viewModel.manualOverrideDelivered {
                        Text(L10n.t("The extension was not updated. The override is active in the app only."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Button(L10n.t("Cancel Override")) {
                    viewModel.cancelManualOverride()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.12))
        }
    }

    // WP13b: the form of a temporary manual override. It is never saved: the
    // start hands the request to the view model and the state lives in memory.
    private var manualOverrideForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("Manual Override"))
                .font(.headline)
            Text(L10n.t("Temporarily send the selected process or target through a proxy or chain. The override expires by itself, is never saved to the profile, and the original rules are restored when it ends."))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField(L10n.t("Process names (comma or semicolon separated)"), text: $overrideProcessNames)
            TextField(L10n.t("Target hosts (semicolon separated, optional)"), text: $overrideTargetHosts)
            TextField(L10n.t("Target ports (e.g. 443 or 8000-9000, optional)"), text: $overrideTargetPorts)
            Picker(L10n.t("Protocol"), selection: $overrideTransport) {
                ForEach(ManualOverrideTransport.allCases, id: \.rawValue) { transport in
                    Text(transport == .both ? L10n.t("TCP and UDP") : transport.rawValue)
                        .tag(transport)
                }
            }
            Picker(L10n.t("Proxy or chain"), selection: $overrideAction) {
                Text(L10n.t("Choose...")).tag("")
                ForEach(viewModel.manualOverrideChoices(), id: \.action) { choice in
                    Text(choice.title).tag(choice.action)
                }
            }
            Stepper(L10n.f("Lifetime: %@ s", "\(overrideTTLSeconds)"),
                    value: $overrideTTLSeconds,
                    in: ManualOverride.minimumTTLSeconds...ManualOverride.maximumTTLSeconds,
                    step: 60)
            if !overrideNote.isEmpty {
                Text(overrideNote)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L10n.t("Close")) { showManualOverrideForm = false }
                Button(L10n.t("Start Override")) { startOverrideFromForm() }
                    .disabled(overrideAction.isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 480)
    }

    // WP13b: the form is checked by the view model and the pure logic; a
    // refusal is shown in the form and nothing is started.
    private func startOverrideFromForm() {
        let request = ManualOverrideRequest(processNames: overrideProcessNames,
                                            targetHosts: overrideTargetHosts,
                                            targetPorts: overrideTargetPorts,
                                            transport: overrideTransport,
                                            action: overrideAction,
                                            ttlSeconds: overrideTTLSeconds)
        if let problem = viewModel.startManualOverride(request) {
            overrideNote = L10n.t(problem.messageKey)
            return
        }
        overrideNote = ""
        showManualOverrideForm = false
    }
    
    // A notice the user has to act on: the system extension still waits for the
    // one-time approval, or the system bound the tunnel to an older extension.
    // It is a banner and not a dialog: a dialog on every launch is worse than the
    // problem it describes.
    @ViewBuilder
    private var noticeBanner: some View {
        if let problem = viewModel.extensionProblem {
            // The button depends on the problem: only a problem that a command
            // can fix offers one. The extension that does not answer at all is
            // fixed by a signature, and a command in a terminal would be a lie.
            switch viewModel.extensionProblemAction {
            case .copyRemoveCommand:
                noticeBar(
                    icon: "exclamationmark.triangle.fill",
                    text: problem,
                    actionTitle: L10n.t("Copy the command"),
                    action: {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ExtensionDiagnosis.removeOldExtensionsCommand, forType: .string)
                    },
                    dismiss: { viewModel.dismissExtensionProblem() }
                )
            case .none:
                noticeBar(
                    icon: "exclamationmark.triangle.fill",
                    text: problem,
                    details: viewModel.extensionProblemDetails,
                    actionTitle: nil,
                    action: {},
                    dismiss: { viewModel.dismissExtensionProblem() }
                )
            }
        } else if viewModel.needsExtensionApproval {
            noticeBar(
                icon: "lock.shield.fill",
                text: "macOS has to approve ProxiRoute once, and until it does no traffic can be proxied. Look in System Settings > General > Login Items & Extensions > Network Extensions (on macOS 26 and later: Network > VPN & Filters) and switch ProxiRoute on. If ProxiRoute is not listed there, this build did not pass the system's signature check and needs a build signed with a Developer ID.",
                actionTitle: "Open System Settings",
                action: openSystemSettings,
                dismiss: { viewModel.dismissExtensionProblem() }
            )
        }
    }

    // The notice can be pushed away for this session. The problem stays in the activity
    // log, and the menu has the way to act on it, so hiding it does not hide it for good.
    // actionTitle is optional: a notice that explains a problem nobody can fix
    // with a command has no button to offer.
    //
    // details is optional too: a notice that is a standing condition says what it
    // is in one line and keeps the long form one click away. Five lines of text
    // about something that is true on every launch is a third of the window.
    private func noticeBar(icon: String, text: String, details: String? = nil, actionTitle: String?, action: @escaping () -> Void, dismiss: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: icon)
                    .foregroundColor(Color.orange)
                Text(text)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if details != nil {
                    Button(showNoticeDetails ? L10n.t("Hide details") : L10n.t("Details")) {
                        showNoticeDetails.toggle()
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(Color.orange)
                }
                if let actionTitle = actionTitle {
                    Button(actionTitle, action: action)
                }
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .foregroundColor(Color.orange)
                }
                .buttonStyle(.plain)
                .help(L10n.t("Hide this notice for now"))
            }
            if let details = details, showNoticeDetails {
                Text(details)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 26)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }
    
    private func openSystemSettings() {
        // the pane with the network extension switches (macOS 13 and later keep them
        // inside Login Items & Extensions)
        guard let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    private var tabSelector: some View {
        HStack(spacing: 0) {
            TabButton(title: L10n.t("Statistics"), isSelected: selectedTab == 0) {
                selectedTab = 0
            }
            TabButton(title: L10n.t("Live Connections"), isSelected: selectedTab == 1) {
                selectedTab = 1
            }
            TabButton(title: L10n.t("Activity Logs"), isSelected: selectedTab == 2) {
                selectedTab = 2
            }
            // the settings live here, and not in the menus of the menu bar:
            // a menu is a place for the things that are done, not for the
            // things that are set
            TabButton(title: L10n.t("Settings"), isSelected: selectedTab == 3) {
                selectedTab = 3
            }
            // the options of the app itself: the language, the switches of the
            // app, the system extension and the way to the rules. They do not
            // change with the running mode, so they have a page of their own.
            TabButton(title: L10n.t("Options"), isSelected: selectedTab == 4) {
                selectedTab = 4
            }
            // The virtual PAC proxy: the iPhone automatic proxy and the WLOC
            // portal. It has a listener of its own and runs in every mode.
            TabButton(title: L10n.t("Virtual PAC Proxy"), isSelected: selectedTab == 5) {
                selectedTab = 5
            }
            // WP13b: the door to the temporary manual override. It is a sheet
            // and not a tab: it is an action on the rules of the moment, not
            // a page of the app.
            Button(L10n.t("Manual Override...")) {
                overrideNote = ""
                showManualOverrideForm = true
            }
            .buttonStyle(.plain)
            .foregroundColor(viewModel.manualOverride == nil ? Color.accentColor : Color.orange)
            .padding(.horizontal, 8)
            Spacer()
            // what the app is doing right now, at the end of the row of the
            // tabs. The mode is a thing a person wants to see without opening
            // a tab for it.
            TabStatusView(viewModel: viewModel, activity: activity)
        }
        .frame(height: 40)
        .background(Color(NSColor.controlBackgroundColor))
    }

    private var contentView: some View {
        Group {
            switch selectedTab {
            case 0:
                StatisticsPageView(
                    viewModel: viewModel,
                    activity: activity,
                    showsSource: viewModel.runtimeMode != .local,
                    emptyTitle: emptyTrafficTitle,
                    emptyHint: emptyTrafficHint
                )
            case 1:
                LiveConnectionsView(
                    flows: activity.liveFlows,
                    canTerminate: viewModel.canTerminateFlows || viewModel.canTerminateGatewayFlows,
                    onKill: viewModel.killFlow,
                    onKillProcess: viewModel.killFlows,
                    canCapture: viewModel.canCaptureTrafficFromConnections,
                    capturedFlowIDs: viewModel.trafficDumpActive ? viewModel.trafficDumpCapturedFlows : [],
                    onCapture: { flow in viewModel.captureTrafficDump(for: flow) },
                    onStopCapture: { flow in viewModel.stopTrafficDumpCapture(for: flow) },
                    onRefreshCapture: { viewModel.refreshTrafficDumpStatus() },
                    emptyTitle: emptyFlowTitle,
                    emptyHint: emptyFlowHint
                )
            case 3:
                SettingsTabView(viewModel: viewModel)
            case 4:
                OptionsTabView(viewModel: viewModel)
            case 5:
                VirtualPacProxyView(viewModel: viewModel)
            default:
                ActivityLogsView(
                    logs: filteredActivityLogs,
                    searchText: $activitySearchText,
                    onClear: viewModel.clearActivityLogs,
                    onQueryTheRuleTableOfTheGateway: viewModel.queryTheRuleTableOfTheGateway,
                    theLastTableQuery: viewModel.theLastTableQuery
                )
            }
        }
    }

    // The tables of the traffic are empty for different reasons in the
    // different modes, and an empty table that does not say why is a table
    // that looks broken.
    // Every mode takes the traffic of this machine over, so the tables are
    // empty because no traffic has gone through yet - and not because the
    // extension is stopped.
    private var emptyTrafficTitle: String {
        switch viewModel.runtimeMode {
        case .local, .gateway, .server:
            return L10n.t("No traffic yet")
        }
    }

    private var emptyTrafficHint: String {
        switch viewModel.runtimeMode {
        case .local:
            return L10n.t("The traffic of this machine goes through the proxy. Every proxy the traffic goes through gets a line here")
        case .gateway:
            return L10n.t("The traffic of this machine and of the other terminals goes through the proxy. Every proxy the traffic goes through gets a line here")
        case .server:
            return L10n.t("The traffic of this machine goes through the tunnel, and the traffic of the clients goes through the proxy server. Both leave the machine by the proxies of the rules, and every proxy gets a line here")
        }
    }

    private var emptyFlowTitle: String {
        switch viewModel.runtimeMode {
        case .local, .gateway, .server:
            return L10n.t("No active connections")
        }
    }

    private var emptyFlowHint: String {
        switch viewModel.runtimeMode {
        case .local:
            return L10n.t("The traffic of this machine goes through the proxy. Connections that are proxied show up here")
        case .gateway:
            return L10n.t("The traffic of this machine and of the other terminals goes through the proxy. Connections that are proxied show up here")
        case .server:
            return L10n.t("The connections of this machine and of the clients of the network show up here. This machine is a client of its own proxy as well")
        }
    }

    private var filteredActivityLogs: [ProxiRouteViewModel.ActivityLog] {
        let q = activitySearchText
        if q.isEmpty {
            return activity.activityLogs
        }
        return activity.activityLogs.filter {
            $0.timestamp.localizedCaseInsensitiveContains(q) ||
            $0.level.localizedCaseInsensitiveContains(q) ||
            $0.message.localizedCaseInsensitiveContains(q)
        }
    }
}

struct TabButton: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    let title: String
    let isSelected: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Text(title)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(isSelected ? Color.blue.opacity(0.2) : Color.clear)
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }
}

// What the app is doing right now, at the end of the row of the tabs.
//
// It is one line: the mode, and what the app is doing in it. The two states
// of the app (the traffic of this machine, and the proxy server) live in
// the card of the running mode, because they are the states of the mode:
// they say something different under every option of the picker.
//
// Before, this line said the same thing in every mode, and the person had
// to open the settings to find out what the app was doing. Here it says it
// without a click.
struct TabStatusView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel
    // the clients of the proxy server are part of what the machine is doing
    // right now: they are watched on their own, so that the window is drawn
    // again when they change and not on every change of the view model
    @ObservedObject var activity: ProxiRouteViewModel.MachineActivity

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(title)
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.trailing, 16)
        .help(L10n.t("Running Mode"))
    }

    // green when the app is doing what it was asked to do, orange when it was
    // asked for something it cannot do at the moment
    private var color: Color {
        switch viewModel.runtimeMode {
        case .local, .gateway:
            return viewModel.isProxyActive ? .green : .orange
        case .server:
            return viewModel.localProxyRunning ? .green : .orange
        }
    }

    private var title: String {
        switch viewModel.runtimeMode {
        case .local:
            let state = viewModel.isProxyActive ? L10n.t("Proxied") : L10n.t("Not Proxied")
            let waiting = viewModel.waitingForUpstream ? " \u{00b7} " + L10n.t("Waiting for the upstream") : ""
            return "\(L10n.t("Local")) \u{00b7} \(state)\(waiting)"
        case .gateway:
            let state = viewModel.isProxyActive ? L10n.t("Proxied") : L10n.t("Not Proxied")
            let waiting = viewModel.waitingForUpstream ? " \u{00b7} " + L10n.t("Waiting for the upstream") : ""
            return "\(L10n.t("Gateway")) \u{00b7} \(state)\(waiting)"
        case .server:
            let state = viewModel.localProxyRunning ? L10n.t("Running") : L10n.t("Not Running")
            let clients = activity.localProxyClients
            return "\(L10n.t("Proxy Server")) \u{00b7} \(state) \u{00b7} \(L10n.f("Clients: %@", "\(clients)"))"
        }
    }
}

// The traffic of every proxy the traffic went through: one row for each, the way Proxifier
// shows what a proxy carried.
//
// One row per proxy and not one row per connection: a program that opens a hundred
// connections goes out as a single line, and the direct connections are one line as well.
// The bytes of a direct connection are not shown, because macOS hands those flows straight
// back to the system and the extension never gets to see them.
struct ProxyTrafficView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    let rows: [ProxiRouteViewModel.ProxyTraffic]
    // Whether the traffic of this machine and the traffic of the clients of
    // the network are told apart. The local mode has only this machine, so
    // there is nothing to tell apart there.
    var showsSource = false
    // what the empty table says. The reason for the emptiness is not the
    // same in the gateway mode and in the server mode.
    var emptyTitle = L10n.t("No traffic yet")
    var emptyHint = L10n.t("Every proxy the traffic goes through gets a line here")

    var body: some View {
        Group {
            if rows.isEmpty {
                emptyState
            } else if showsSource {
                tableWithSource
            } else {
                table
            }
        }
    }

    // The name of the source of a row: this machine, or the address of the
    // client the traffic came from.
    private func sourceName(_ source: TrafficMerge.Source) -> String {
        if let address = source.clientAddress {
            return GatewayClientNamesStore.displayName(for: address)
        }
        return L10n.t("This machine")
    }

    // The table without the source.
    //
    // The two tables are written out both: a table that has a column of its
    // own only in some of the modes cannot be built with one set of columns,
    // and SwiftUI only allows a column to come and go with macOS 14.4.
    private var table: some View {
        Table(rows) {
            TableColumn(L10n.t("Proxy")) { row in
                Text(row.proxy)
                    .foregroundColor(row.proxy == "Direct" ? .secondary : .primary)
            }
            .width(min: 150, ideal: 260)

            TableColumn(L10n.t("Connections")) { row in
                Text("\(row.connections)")
            }
            .width(90)

            TableColumn(L10n.t("Sent")) { row in
                Text(row.bytesKnown ? TrafficFormat.bytes(row.bytesUp) : L10n.t("not seen"))
                    .foregroundColor(row.bytesKnown ? .primary : .secondary)
            }
            .width(90)

            TableColumn(L10n.t("Received")) { row in
                Text(row.bytesKnown ? TrafficFormat.bytes(row.bytesDown) : L10n.t("not seen"))
                    .foregroundColor(row.bytesKnown ? .primary : .secondary)
            }
            .width(90)

            TableColumn(L10n.t("Total")) { row in
                Text(row.bytesKnown ? TrafficFormat.bytes(row.bytesUp + row.bytesDown) : L10n.t("not seen"))
                    .foregroundColor(row.bytesKnown ? .primary : .secondary)
            }
            .width(90)
        }
    }

    // The table with the source: every client of the network has a line of
    // its own, next to the line of this machine.
    private var tableWithSource: some View {
        Table(rows) {
            TableColumn(L10n.t("Source")) { row in
                Text(sourceName(row.source))
                    .foregroundColor(.secondary)
            }
            .width(min: 110, ideal: 150)

            TableColumn(L10n.t("Proxy")) { row in
                Text(row.proxy)
                    .foregroundColor(row.proxy == "Direct" ? .secondary : .primary)
            }
            .width(min: 130, ideal: 220)

            TableColumn(L10n.t("Connections")) { row in
                Text("\(row.connections)")
            }
            .width(90)

            TableColumn(L10n.t("Sent")) { row in
                Text(row.bytesKnown ? TrafficFormat.bytes(row.bytesUp) : L10n.t("not seen"))
                    .foregroundColor(row.bytesKnown ? .primary : .secondary)
            }
            .width(90)

            TableColumn(L10n.t("Received")) { row in
                Text(row.bytesKnown ? TrafficFormat.bytes(row.bytesDown) : L10n.t("not seen"))
                    .foregroundColor(row.bytesKnown ? .primary : .secondary)
            }
            .width(90)

            TableColumn(L10n.t("Total")) { row in
                Text(row.bytesKnown ? TrafficFormat.bytes(row.bytesUp + row.bytesDown) : L10n.t("not seen"))
                    .foregroundColor(row.bytesKnown ? .primary : .secondary)
            }
            .width(90)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.bar.doc.horizontal")
                .font(.system(size: 44))
                .foregroundColor(.gray)
            Text(emptyTitle)
                .font(.title3)
                .foregroundColor(.gray)
            Text(emptyHint)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// WP06: what the throughput chart shows: the whole traffic or one proxy, one
// source or one application.
enum StatisticsChartDimension: String, CaseIterable, Hashable {
    case total
    case proxy
    case source
    case application
}

// WP06: the statistics page. The throughput of the time window is on top,
// with the alerts and the rankings of the proxies, the sources, the
// applications and the rules; the table of the traffic by proxy stays under
// them, the way it always was.
struct StatisticsPageView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel
    @ObservedObject var activity: ProxiRouteViewModel.MachineActivity
    let showsSource: Bool
    let emptyTitle: String
    let emptyHint: String

    @State private var granularity: StatisticsTimeline.Granularity = .oneSecond
    @State private var dimension: StatisticsChartDimension = .total
    @State private var selectedKey = ""

    private static let peakClock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let fileClock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            VSplitView {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        overviewBar
                        chartCard
                        alertsSection
                        rankingsSection
                    }
                    .padding(12)
                }
                .frame(minHeight: 180, idealHeight: 310)

                ProxyTrafficView(rows: activity.proxyTraffic,
                                 showsSource: showsSource,
                                 emptyTitle: emptyTitle,
                                 emptyHint: emptyHint)
                    .frame(minHeight: 140, idealHeight: 240)
            }
        }
    }

    private var window: StatisticsTimeline.Window {
        return granularity == .oneSecond
            ? activity.statisticsOneSecond
            : activity.statisticsFiveSeconds
    }

    private func dimensionTitle(_ item: StatisticsChartDimension) -> String {
        switch item {
        case .total: return L10n.t("Total")
        case .proxy: return L10n.t("Proxy")
        case .source: return L10n.t("Source")
        case .application: return L10n.t("Application")
        }
    }

    private var dimensionEntries: [StatisticsDigest.Entry] {
        switch dimension {
        case .total: return []
        case .proxy: return activity.statisticsDigest.byProxy
        case .source: return activity.statisticsDigest.bySource
        case .application: return activity.statisticsDigest.byApp
        }
    }

    private var activeDimensionKey: String {
        if dimensionEntries.contains(where: { $0.key == selectedKey }) { return selectedKey }
        return dimensionEntries.first?.key ?? ""
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Text(L10n.t("Throughput"))
                .font(.headline)
            Picker("", selection: $granularity) {
                Text(L10n.t("1 second")).tag(StatisticsTimeline.Granularity.oneSecond)
                Text(L10n.t("5 seconds")).tag(StatisticsTimeline.Granularity.fiveSeconds)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 150)
            Picker("", selection: $dimension) {
                ForEach(StatisticsChartDimension.allCases, id: \.self) { item in
                    Text(dimensionTitle(item)).tag(item)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 130)
            if dimension != .total, !dimensionEntries.isEmpty {
                Picker("", selection: Binding(get: { activeDimensionKey }, set: { selectedKey = $0 })) {
                    ForEach(dimensionEntries, id: \.key) { entry in
                        Text(entry.label).tag(entry.key)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }
            Spacer()
            Button(L10n.t("Reset Chart")) {
                viewModel.resetStatisticsTimeline()
            }
            Button(L10n.t("Export CSV")) {
                export(.csv)
            }
            Button(L10n.t("Export JSON")) {
                export(.json)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var overviewBar: some View {
        let overview = activity.statisticsDigest.overview
        return HStack(spacing: 18) {
            overviewItem(L10n.t("Connections"), "\(overview.totalConnections)")
            overviewItem(L10n.t("Sent"), TrafficFormat.bytes(overview.totalBytesUp))
            overviewItem(L10n.t("Received"), TrafficFormat.bytes(overview.totalBytesDown))
            overviewItem(L10n.t("Live Connections"), "\(overview.activeFlows)")
            if let peak = window.peak {
                let time = Self.peakClock.string(from: Date(timeIntervalSince1970: peak.at))
                overviewItem(L10n.t("Peak"), "\(ThroughputFormat.rate(peak.bytesPerSecond)) @ \(time)")
            }
            Spacer()
        }
    }

    private func overviewItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
            Text(value)
                .font(.callout.monospacedDigit())
        }
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L10n.t("Throughput"))
                    .font(.headline)
                Spacer()
                Text("\(L10n.t("Sent")) / \(L10n.t("Received"))")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            ThroughputChartView(window: window, dimension: dimension, key: activeDimensionKey)
                .frame(height: 150)
        }
        .padding(8)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(6)
    }

    private var alertsSection: some View {
        let alerts = activity.statisticsDigest.alerts
        return VStack(alignment: .leading, spacing: 4) {
            Text(L10n.t("Alerts"))
                .font(.headline)
            if alerts.isEmpty {
                Text(L10n.t("No alerts"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(Array(alerts.enumerated()), id: \.offset) { _, alert in
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundColor(.orange)
                        Text(alertText(alert))
                            .font(.callout)
                    }
                    .help(alert.details.joined(separator: ", "))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func alertText(_ alert: StatisticsDigest.Alert) -> String {
        switch alert.kind {
        case .proxyUnavailable: return L10n.t("Proxy unavailable")
        case .upstreamWaiting: return L10n.t("Waiting for the upstream")
        case .extensionProblem: return L10n.t("The extension reported a problem")
        case .chainUnhealthy: return L10n.f("Unhealthy chains: %@", "\(alert.count)")
        case .highIdleConnections: return L10n.f("Idle connections: %@", "\(alert.count)")
        }
    }

    private var rankingsSection: some View {
        let digest = activity.statisticsDigest
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                   GridItem(.flexible(), spacing: 10)],
                         alignment: .leading, spacing: 10) {
            RankingCard(title: L10n.t("Top Proxies"), entries: digest.byProxy, showsHits: false)
            RankingCard(title: L10n.t("Top Sources"), entries: digest.bySource, showsHits: false)
            RankingCard(title: L10n.t("Top Applications"), entries: digest.byApp, showsHits: false)
            RankingCard(title: L10n.t("Top Rules"), entries: digest.byRule, showsHits: true)
        }
    }

    // The file is redacted by default: the view model builds it and the save
    // panel only chooses where it goes. The write is one atomic write, so a
    // reader never sees half a file.
    private func export(_ format: StatisticsExport.Format) {
        guard let data = viewModel.exportStatisticsData(format: format, granularity: granularity) else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("Export Statistics")
        let stamp = Self.fileClock.string(from: Date())
        panel.nameFieldStringValue = "proxiroute-statistics-\(stamp).\(format.fileExtension)"
        if format == .json {
            panel.allowedContentTypes = [.json]
        } else if let csvType = UTType(filenameExtension: "csv") {
            panel.allowedContentTypes = [csvType]
        }
        if panel.runModal() == .OK, let url = panel.url {
            try? data.write(to: url, options: .atomic)
        }
    }
}

// The throughput over the window, drawn with a Canvas: no new dependency,
// and the paths are only the points of the window. The blue line is what
// was sent, the green line is what was received, and the orange dashed line
// marks the busiest bucket.
struct ThroughputChartView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    let window: StatisticsTimeline.Window
    let dimension: StatisticsChartDimension
    let key: String

    private func bytes(at point: StatisticsTimeline.Point) -> StatisticsTimeline.Bytes {
        switch dimension {
        case .total:
            return StatisticsTimeline.Bytes(up: point.up, down: point.down)
        case .proxy:
            return point.byProxy[key] ?? StatisticsTimeline.Bytes()
        case .source:
            return point.bySource[key] ?? StatisticsTimeline.Bytes()
        case .application:
            return point.byApp[key] ?? StatisticsTimeline.Bytes()
        }
    }

    private var hasTraffic: Bool {
        return window.points.contains { bytes(at: $0).total > 0 }
    }

    private var peak: (at: Double, rate: Double)? {
        var best: (at: Double, rate: Double)? = nil
        for point in window.points {
            let value = bytes(at: point)
            guard value.total > 0 else { continue }
            let rate = Double(value.total) / max(point.seconds, 0.001)
            if best == nil || rate > (best?.rate ?? 0) {
                best = (point.at, rate)
            }
        }
        return best
    }

    var body: some View {
        Group {
            if !hasTraffic {
                Text(L10n.t("Waiting for traffic samples"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        let points = window.points
                        guard points.count > 1 else { return }
                        let leftInset: CGFloat = 6
                        let rightInset: CGFloat = 6
                        let topInset: CGFloat = 22
                        let bottomInset: CGFloat = 6
                        let plotWidth = max(1, size.width - leftInset - rightInset)
                        let plotHeight = max(1, size.height - topInset - bottomInset)
                        let seconds = max(points.first?.seconds ?? 1, 0.001)

                        var maxRate = 0.0
                        for point in points {
                            let value = bytes(at: point)
                            maxRate = max(maxRate, Double(value.total) / seconds)
                        }
                        let ceiling = max(maxRate, 1)

                        for step in 0...3 {
                            let y = topInset + plotHeight * CGFloat(step) / 3
                            var grid = Path()
                            grid.move(to: CGPoint(x: leftInset, y: y))
                            grid.addLine(to: CGPoint(x: leftInset + plotWidth, y: y))
                            context.stroke(grid, with: .color(Color.secondary.opacity(0.18)), lineWidth: 1)
                        }

                        func line(forUp up: Bool) -> Path {
                            var path = Path()
                            for (index, point) in points.enumerated() {
                                let value = bytes(at: point)
                                let rate = Double(up ? value.up : value.down) / seconds
                                let x = leftInset + plotWidth * CGFloat(index) / CGFloat(max(points.count - 1, 1))
                                let y = topInset + plotHeight - plotHeight * CGFloat(min(max(rate, 0) / ceiling, 1))
                                if index == 0 {
                                    path.move(to: CGPoint(x: x, y: y))
                                } else {
                                    path.addLine(to: CGPoint(x: x, y: y))
                                }
                            }
                            return path
                        }

                        context.stroke(line(forUp: true), with: .color(Color.blue), lineWidth: 1.5)
                        context.stroke(line(forUp: false), with: .color(Color.green), lineWidth: 1.5)

                        if let peak, let index = points.firstIndex(where: { $0.at == peak.at }) {
                            let x = leftInset + plotWidth * CGFloat(index) / CGFloat(max(points.count - 1, 1))
                            var marker = Path()
                            marker.move(to: CGPoint(x: x, y: topInset))
                            marker.addLine(to: CGPoint(x: x, y: topInset + plotHeight))
                            context.stroke(marker, with: .color(Color.orange),
                                           style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        }
                    }
                    if let peak {
                        Text(L10n.f("Peak: %@", ThroughputFormat.rate(peak.rate)))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .padding(4)
                    }
                }
            }
        }
    }
}

// One card of the rankings: the busiest five at first, and the whole list
// when the person opens it.
struct RankingCard: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    let title: String
    let entries: [StatisticsDigest.Entry]
    let showsHits: Bool
    @State private var expanded = false

    private var visible: [StatisticsDigest.Entry] {
        return expanded ? entries : Array(entries.prefix(5))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.headline)
                Spacer()
                if entries.count > 5 {
                    Button(expanded ? L10n.t("Show less") : L10n.t("Show all")) {
                        expanded.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundColor(.blue)
                }
            }
            if entries.isEmpty {
                Text(L10n.t("No data yet"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(Array(visible.enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 6) {
                        Text(entry.label)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if showsHits {
                            Text(L10n.f("%@ hits", "\(entry.hits)"))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                        } else {
                            Text(TrafficFormat.bytes(entry.totalBytes))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                    }
                    .help(L10n.f("%@ connections, sent %@, received %@",
                                 "\(entry.connections)",
                                 TrafficFormat.bytes(entry.bytesUp),
                                 TrafficFormat.bytes(entry.bytesDown)))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(6)
    }
}

// The numbers in the tables, the way the system writes them.
enum TrafficFormat {
    // One formatter, used by every cell of every table.
    //
    // A ByteCountFormatter is a heavy object: it builds a number formatter and a
    // unit table inside itself. Making one per cell is not noticed in a table
    // with a few rows, but the tables are redrawn every second and the
    // connections table has a row per open connection with three number cells
    // in it. That was hundreds of formatters a second, and they are the bulk
    // of what the window throws away.
    //
    // The formatter is not thread safe, and the tables are drawn on the main
    // thread, so one is enough.
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    static func bytes(_ count: Int64) -> String {
        // The formatter writes "Zero KB" for nothing, which reads like a fault.
        // A connection that has not moved a byte has moved no bytes.
        if count <= 0 { return "0 B" }
        return byteFormatter.string(fromByteCount: count)
    }

    // m:ss, or h:mm:ss once it runs past an hour
    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        if s >= 3600 {
            return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
        }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// The connections that are proxied right now. A channel that stops carrying traffic is a
// channel that hangs, so the list shows how long each one has been quiet and lets the user
// close it by hand instead of waiting for the proxy to time out.
//
// Closing one by hand needs the message channel between the app and the extension, and the
// system checks that channel against the app's signature. A build that is not signed by a
// developer can list the connections but not close them.
struct LiveConnectionsView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    let flows: [ProxiRouteViewModel.LiveFlow]
    let canTerminate: Bool
    let onKill: (UInt64) -> Void
    let onKillProcess: (String) -> Void
    // WP16: the traffic dump of the extension. A row whose flow is being
    // captured gets a mark, and the context menu offers capture or stop.
    var canCapture = false
    var capturedFlowIDs: Set<UInt64> = []
    var onCapture: (ProxiRouteViewModel.LiveFlow) -> Void = { _ in }
    var onStopCapture: (ProxiRouteViewModel.LiveFlow) -> Void = { _ in }
    var onRefreshCapture: () -> Void = {}
    // what the empty table says
    var emptyTitle = L10n.t("No active connections")
    var emptyHint = L10n.t("Connections that are proxied show up here")
    @State private var selection: UInt64?
    // WP06: the search, the filters and the order of the table. The rules
    // themselves are in LiveConnectionFilter and are checked on their own.
    @State private var searchText = ""
    @State private var applicationFilter = ""
    @State private var proxyFilter = ""
    @State private var stateFilter: LiveConnectionFilter.State = .all
    @State private var sort: LiveConnectionFilter.Sort = .defaultOrder
    @State private var ascending = false

    var body: some View {
        Group {
            if flows.isEmpty {
                emptyState
            } else {
                VStack(spacing: 0) {
                    filterBar
                    Divider()
                    if visibleFlows.isEmpty {
                        filteredEmptyState
                    } else {
                        table(visibleFlows)
                    }
                }
            }
        }
        .onAppear { onRefreshCapture() }
        // While a capture is running its status is polled here too: when the
        // dump reaches a limit the capture item and the marks must go away.
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if canCapture { onRefreshCapture() }
        }
    }

    // The rows of the table as the filter sees them. A flow of a client or
    // of a terminal has no program: the column says "unknown" the same way
    // the table always did.
    private var allRows: [LiveConnectionFilter.Row] {
        return flows.map { flow in
            LiveConnectionFilter.Row(id: flow.id,
                                     process: flow.process.isEmpty ? "unknown" : flow.process,
                                     destination: flow.destination,
                                     port: flow.port,
                                     proxy: flow.proxy,
                                     protocolName: flow.protocolName,
                                     bytesUp: flow.bytesUp,
                                     bytesDown: flow.bytesDown,
                                     idle: flow.idle,
                                     connections: flow.connections)
        }
    }

    private var query: LiveConnectionFilter.Query {
        return LiveConnectionFilter.Query(search: searchText,
                                           application: applicationFilter,
                                           destination: "",
                                           proxy: proxyFilter,
                                           state: stateFilter,
                                           sort: sort,
                                           ascending: ascending)
    }

    private var visibleRows: [LiveConnectionFilter.Row] {
        return LiveConnectionFilter.filter(allRows, query: query)
    }

    private var visibleFlows: [ProxiRouteViewModel.LiveFlow] {
        let byId = Dictionary(uniqueKeysWithValues: flows.map { ($0.id, $0) })
        return visibleRows.compactMap { byId[$0.id] }
    }

    private var applicationOptions: [String] {
        return Array(Set(allRows.map { $0.process })).sorted()
    }

    private var proxyOptions: [String] {
        return Array(Set(allRows.map { $0.proxy })).sorted()
    }

    private var hasActiveFilters: Bool {
        return !searchText.isEmpty || !applicationFilter.isEmpty || !proxyFilter.isEmpty || stateFilter != .all
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField(L10n.t("Search connections..."), text: $searchText)
                .textFieldStyle(.plain)
                .frame(minWidth: 120, maxWidth: 200)
            Picker("", selection: $applicationFilter) {
                Text(L10n.t("All Applications")).tag("")
                ForEach(applicationOptions, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 150)
            Picker("", selection: $proxyFilter) {
                Text(L10n.t("All Proxies")).tag("")
                ForEach(proxyOptions, id: \.self) { proxy in
                    Text(proxy).tag(proxy)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 160)
            Picker("", selection: $stateFilter) {
                Text(L10n.t("All States")).tag(LiveConnectionFilter.State.all)
                Text(L10n.t("Active")).tag(LiveConnectionFilter.State.active)
                Text(L10n.t("Idle")).tag(LiveConnectionFilter.State.idle)
            }
            .labelsHidden()
            .frame(maxWidth: 110)
            Picker("", selection: $sort) {
                Text(L10n.t("Default Order")).tag(LiveConnectionFilter.Sort.defaultOrder)
                Text(L10n.t("Application")).tag(LiveConnectionFilter.Sort.application)
                Text(L10n.t("Destination")).tag(LiveConnectionFilter.Sort.destination)
                Text(L10n.t("Proxy")).tag(LiveConnectionFilter.Sort.proxy)
                Text(L10n.t("Sent")).tag(LiveConnectionFilter.Sort.sent)
                Text(L10n.t("Received")).tag(LiveConnectionFilter.Sort.received)
                Text(L10n.t("Total")).tag(LiveConnectionFilter.Sort.total)
                Text(L10n.t("Idle")).tag(LiveConnectionFilter.Sort.idle)
                Text(L10n.t("Connections")).tag(LiveConnectionFilter.Sort.connections)
            }
            .labelsHidden()
            .frame(maxWidth: 130)
            Button {
                ascending.toggle()
            } label: {
                Image(systemName: ascending ? "arrow.up" : "arrow.down")
            }
            .buttonStyle(.plain)
            .help(ascending ? L10n.t("Ascending") : L10n.t("Descending"))
            Spacer()
            if hasActiveFilters {
                Button(L10n.t("Clear Filters")) {
                    searchText = ""
                    applicationFilter = ""
                    proxyFilter = ""
                    stateFilter = .all
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(NSColor.controlBackgroundColor))
    }

    private func table(_ rows: [ProxiRouteViewModel.LiveFlow]) -> some View {
        Table(rows, selection: $selection) {
            TableColumn(L10n.t("Application")) { flow in
                let capturing = isCapturingFlow(flow)
                HStack(spacing: 6) {
                    if capturing {
                        Image(systemName: "record.circle.fill")
                            .foregroundColor(.red)
                            .help(L10n.t("Capturing traffic"))
                    }
                    Text(flow.process.isEmpty ? "unknown" : flow.process)
                        .foregroundColor(capturing ? .red : .primary)
                }
            }
            .width(min: 110, ideal: 150)

            TableColumn(L10n.t("Destination")) { flow in
                Text(flow.port > 0 ? "\(flow.destination):\(flow.port)" : flow.destination)
                    .foregroundColor(isCapturingFlow(flow) ? .red : .primary)
            }
            .width(min: 150, ideal: 220)

            TableColumn(L10n.t("Proto")) { flow in
                Text(flow.protocolName)
            }
            .width(48)

            // How many connections the row stands for.
            //
            // The rows of the terminals of the network stand for every flow
            // that went the same way: a phone that asks a resolver for a name
            // asks with a new port every time, and all of those questions
            // are one row. The number says how many they are.
            TableColumn(L10n.t("Connections")) { flow in
                Text(flow.connections > 1 ? "\(flow.connections)" : "")
            }
            .width(60)

            TableColumn(L10n.t("Proxy")) { flow in
                Text(flow.proxy)
            }
            .width(min: 130, ideal: 180)

            TableColumn(L10n.t("Sent")) { flow in
                Text(TrafficFormat.bytes(flow.bytesUp))
            }
            .width(70)

            TableColumn(L10n.t("Received")) { flow in
                Text(TrafficFormat.bytes(flow.bytesDown))
            }
            .width(70)

            TableColumn(L10n.t("Idle")) { flow in
                Text(TrafficFormat.duration(flow.idle))
                    .foregroundColor(flow.idle >= LiveConnectionFilter.idleThreshold ? .orange : .primary)
            }
            .width(60)
        }
        .contextMenu {
            Button(L10n.t("Copy Details")) {
                if let flow = selectedFlow { copyDetails(flow) }
            }
            .disabled(selectedFlow == nil)

            Divider()

            if canCapture, let flow = selectedFlow, flow.origin == .machine {
                if isCapturingFlow(flow) {
                    Button(L10n.t("Stop Capture")) { onStopCapture(flow) }
                } else {
                    Button(L10n.t("Capture Traffic")) { onCapture(flow) }
                }
                Divider()
            }

            Button(L10n.t("Terminate connection")) {
                if let id = selection { onKill(id) }
            }
            .disabled(selection == nil || !canTerminate)

            Button(L10n.t("Terminate all connections of this process")) {
                if let process = selectedProcess { onKillProcess(process) }
            }
            .disabled(selectedProcess == nil || !canTerminate)
        }
    }

    // The details of a row as one text, for the clipboard. The lines are the
    // columns of the table and the words the app already has.
    private func copyDetails(_ flow: ProxiRouteViewModel.LiveFlow) {
        var lines: [String] = []
        lines.append("\(L10n.t("Application")): \(flow.process.isEmpty ? "unknown" : flow.process)")
        lines.append("\(L10n.t("Destination")): \(flow.port > 0 ? "\(flow.destination):\(flow.port)" : flow.destination)")
        lines.append("\(L10n.t("Proto")): \(flow.protocolName)")
        lines.append("\(L10n.t("Connections")): \(flow.connections)")
        lines.append("\(L10n.t("Proxy")): \(flow.proxy)")
        lines.append("\(L10n.t("Sent")): \(TrafficFormat.bytes(flow.bytesUp))")
        lines.append("\(L10n.t("Received")): \(TrafficFormat.bytes(flow.bytesDown))")
        lines.append("\(L10n.t("Idle")): \(TrafficFormat.duration(flow.idle))")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        selection = nil
    }

    private var filteredEmptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 36))
                .foregroundColor(.gray)
            Text(L10n.t("No connections match the filters"))
                .font(.callout)
                .foregroundColor(.secondary)
            Button(L10n.t("Clear Filters")) {
                searchText = ""
                applicationFilter = ""
                proxyFilter = ""
                stateFilter = .all
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 44))
                .foregroundColor(.gray)
            Text(emptyTitle)
                .font(.title3)
                .foregroundColor(.gray)
            Text(emptyHint)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var selectedFlow: ProxiRouteViewModel.LiveFlow? {
        guard let id = selection else { return nil }
        return visibleFlows.first(where: { $0.id == id })
    }

    private var selectedProcess: String? {
        guard let flow = selectedFlow, !flow.process.isEmpty else { return nil }
        return flow.process
    }

    // A row is being captured when one of its member flows is in the set the
    // extension reported. Only the flows of this machine pass through the
    // traffic dump; clients and gateway terminals never do.
    private func isCapturingFlow(_ flow: ProxiRouteViewModel.LiveFlow) -> Bool {
        guard flow.origin == .machine else { return false }
        let members = flow.originIds.isEmpty ? [flow.originId] : flow.originIds
        return members.contains { capturedFlowIDs.contains($0) }
    }
}

struct ActivityLogsView: View {    let logs: [ProxiRouteViewModel.ActivityLog]
    @Binding var searchText: String
    let onClear: () -> Void
    let onQueryTheRuleTableOfTheGateway: () -> Void
    let theLastTableQuery: ProxiRouteViewModel.GatewayTableQuerySnapshot?

    var body: some View {
        VStack(spacing: 0) {
            // The answer is above the search bar and not under it: the search
            // bar filters the lines of the log, and an answer that was
            // filtered away by a word in the search would be an answer that
            // is not there.
            if let theLastTableQuery {
                answerPanel(theLastTableQuery)
                Divider()
            }
            searchBar
            Divider()
            LogTextView(logs: logs)
        }
    }

    // The answer of the last question, with the moment it was made at.
    //
    // It is not a part of the log: it is a question and its answer, and the
    // log can be cleared while it is still on the screen.
    private func answerPanel(_ answer: ProxiRouteViewModel.GatewayTableQuerySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L10n.t("Last query result"))
                    .font(.headline)
                Spacer()
                Text(L10n.f("The question was asked at %@.", Self.timeOfTheDay.string(from: answer.when)))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            ForEach(Array(answer.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(.callout, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.controlBackgroundColor))
    }

    // The time of the day of the answer.
    private static let timeOfTheDay: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.gray)
            TextField(L10n.t("Search logs..."), text: $searchText)
                .textFieldStyle(.plain)
            Spacer()
            // It asks the gateway for the table it holds right now, and puts
            // the answer above the log: the table of the gateway lives in the
            // memory of the app, and a person who wants to know which table
            // is there has to ask for it.
            //
            // It is a reading of the memory and of what the controller has
            // recorded. It does not ask the helper again and it does not show
            // that the traffic of a terminal went by the table.
            Button(L10n.t("Query the rule table of the gateway"), action: onQueryTheRuleTableOfTheGateway)
            Button(L10n.t("Clear"), action: onClear)
        }
        .padding()
        .background(Color(NSColor.controlBackgroundColor))
    }
}

// builds the colored, monospaced segments shared by both log views
enum LogText {
    static let font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    static func seg(_ string: String, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.foregroundColor: color, .font: font])
    }

    // The text of a list of lines of the log.
    static func make(_ logs: [ProxiRouteViewModel.ActivityLog]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for log in logs {
            out.append(seg("[\(log.timestamp)] ", .secondaryLabelColor))
            // a warning is worth seeing: it says that something is not right
            // even though the app carries on
            let isBad = log.level == "ERROR" || log.level == "WARN"
            out.append(seg("[\(log.level)] ", isBad ? .systemRed : .systemBlue))
            out.append(seg(log.message, .labelColor))
            out.append(seg("\n", .labelColor))
        }
        return out
    }
}

// read-only NSTextView so the whole log behaves like a text area, multi-row
// drag select, select all and copy all work like any text box
//
// The log is given as the lines it holds, not as a text that was made out of
// them. The text is built here, where the text view is, and only the part
// that is new is added to it.
//
// It was built in the body of the view before, and that cost a lot: the body
// is run again every time the log grows, and each run built the whole text
// again - a colored segment for the time, one for the level, one for the
// message and one for the line break of every line in the log. With five
// hundred lines in the log that is two thousand little objects, thrown away
// and made again, every time a line arrived.
struct LogTextView: NSViewRepresentable {
    // The lines the log holds.
    let logs: [ProxiRouteViewModel.ActivityLog]

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false

        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.textContainerInset = NSSize(width: 8, height: 8)
            textView.font = LogText.font
        }
        context.coordinator.install(text: scrollView, logs: logs)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.install(text: scrollView, logs: logs)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    // Keeps the text of the text view in step with the lines of the log.
    //
    // The lines are compared with the ones that are already in the view. When
    // the log only grew, the new lines are added at the end and the text that
    // is already there is left alone - which keeps the selection and the
    // scroll position of the person who is reading it.
    final class Coordinator {
        // the lines the text view holds
        private var shown: [ProxiRouteViewModel.ActivityLog] = []
        // whether the text view is built yet
        private var built = false

        func install(text scrollView: NSScrollView, logs: [ProxiRouteViewModel.ActivityLog]) {
            guard let textView = scrollView.documentView as? NSTextView,
                  let storage = textView.textStorage else { return }

            // the first time: the whole log is written
            if !built {
                built = true
                storage.setAttributedString(LogText.make(logs))
                shown = logs
                return
            }

            // nothing changed, leave the current selection and scroll position alone
            if shown.count == logs.count { return }

            // the log only grew: the new lines are added at the end
            if shown.count < logs.count, logs.prefix(shown.count).map(\.id) == shown.map(\.id) {
                let previousSelection = textView.selectedRanges
                let wasAtBottom = isScrolledToBottom(scrollView)

                storage.append(LogText.make(Array(logs[shown.count...])))

                let length = (storage.string as NSString).length
                let validSelection = previousSelection.filter { value in
                    let r = value.rangeValue
                    return r.location + r.length <= length
                }
                if let sel = validSelection.first, sel.rangeValue.length > 0 {
                    textView.selectedRanges = validSelection
                } else if wasAtBottom {
                    textView.scrollToEndOfDocument(nil)
                }
                shown = logs
                return
            }

            // the log was trimmed or rewritten: it is written again
            storage.setAttributedString(LogText.make(logs))
            shown = logs
        }

        private func isScrolledToBottom(_ scrollView: NSScrollView) -> Bool {
            let docHeight = scrollView.documentView?.bounds.height ?? 0
            let visible = scrollView.contentView.bounds
            return visible.maxY >= docHeight - 24
        }
    }
}
