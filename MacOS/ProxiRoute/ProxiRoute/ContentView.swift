import SwiftUI
import AppKit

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

    init(viewModel: ProxiRouteViewModel) {
        self.viewModel = viewModel
        self.activity = viewModel.activity
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            noticeBanner
            tabSelector
            Divider()
            contentView
        }
        .frame(minWidth: 800, minHeight: 600)
        .onReceive(NotificationCenter.default.publisher(for: .proxirouteSelectTab)) { note in
            if let tab = note.object as? Int, tab >= 0, tab < 5 {
                selectedTab = tab
            }
        }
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
                ProxyTrafficView(rows: activity.proxyTraffic,
                                showsSource: viewModel.runtimeMode != .local,
                                emptyTitle: emptyTrafficTitle,
                                emptyHint: emptyTrafficHint)
            case 1:
                LiveConnectionsView(
                    flows: activity.liveFlows,
                    canTerminate: viewModel.canTerminateFlows || viewModel.canTerminateGatewayFlows,
                    onKill: viewModel.killFlow,
                    onKillProcess: viewModel.killFlows,
                    emptyTitle: emptyFlowTitle,
                    emptyHint: emptyFlowHint
                )
            case 3:
                SettingsTabView(viewModel: viewModel)
            case 4:
                OptionsTabView(viewModel: viewModel)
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
        if let address = source.clientAddress { return address }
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
    // what the empty table says
    var emptyTitle = L10n.t("No active connections")
    var emptyHint = L10n.t("Connections that are proxied show up here")
    @State private var selection: UInt64?

    var body: some View {
        Group {
            if flows.isEmpty {
                emptyState
            } else {
                table
            }
        }
    }

    private var table: some View {
        Table(flows, selection: $selection) {
            TableColumn(L10n.t("Application")) { flow in
                Text(flow.process.isEmpty ? "unknown" : flow.process)
            }
            .width(min: 110, ideal: 150)

            TableColumn(L10n.t("Destination")) { flow in
                Text(flow.port > 0 ? "\(flow.destination):\(flow.port)" : flow.destination)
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
                    .foregroundColor(flow.idle >= 30 ? .orange : .primary)
            }
            .width(60)
        }
        .contextMenu {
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

    private var selectedProcess: String? {
        guard let id = selection else { return nil }
        return flows.first(where: { $0.id == id })?.process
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
