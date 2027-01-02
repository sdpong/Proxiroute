import Foundation
import NetworkExtension
import SystemExtensions
import Combine
import AppKit

// A flag that says whether the system answered.
//
// The system does not always answer about the dns proxy entry, and when it
// does not, the entry has to be written anyway: writing it does not need the
// answer. The flag is a class and not a variable because it is read and
// written from two places.
//
// The flag and the claim of the write of the entry are in DNSAnswer.swift.

class ProxiRouteViewModel: NSObject, ObservableObject {
    @Published var isProxyActive = false
    // Whether the app is waiting for an upstream that runs on this machine.
    //
    // The traffic is not taken over while this is on: taking it over before
    // the upstream is there means that every connection of the machine goes
    // to a port that nothing answers on.
    @Published private(set) var waitingForUpstream = false
    @Published var isTrafficLoggingEnabled = true
    // the system DNS proxy lets the extension learn which names belong to which addresses, which
    // host name rules and "send hostname" need. per profile, on by default
    @Published var isDNSEnabled = true
    // Is the dns proxy held off right now?
    //
    // It is held off when the machine could not get an answer for a name: both
    // roads of the dns were closed, and the dns proxy of this app could only
    // say "the question was not answered". The switch of the person is not
    // touched - the program turned the dns proxy off for a while, and it will
    // turn it on again by itself. The window says so while it is so.
    @Published private(set) var dnsOnHold = false
    // What the card of this machine is given as resolvers.
    //
    // The provider of the dns proxy takes the questions of the machine that go
    // to an ipv4 resolver into the tunnel, and the ones that go to an ipv6
    // resolver are not taken: they go out in plain text, with the names in
    // them. So the ipv6 resolver of the card is taken away while the entry of
    // the dns proxy is on, and it is put back when the entry goes off.
    //
    // The helper of the gateway mode does the work, because the resolvers of a
    // card are a thing of the system. When the helper is not there, the window
    // says that the names go out in plain text over ipv6.
    @Published private(set) var resolverState: DNSResolverState = .unknown
    // set once the extension is installed, the DNS entry is only touched after that
    private var extensionReady = false
    // the tunnel start is watched: macOS can stop it again at once without saying why (#282)
    private var tunnelStartPending = false
    // The marks of a tunnel of the app that is coming up.
    //
    // A person who asks for the tunnel to be restarted twice must not get two
    // tunnels: the second asking is answered with nothing to do while the
    // tunnel is coming up.  The mark of a start is set before the app asks
    // the system for the tunnel, because the asking is in more than one step
    // - the preferences are loaded first - and in the window between the
    // asking of it and the moment the attempt is begun, nothing else says
    // that a start is on its way.
    private let theTunnelThatIsComingUp = TheTunnelThatIsComingUp()
    private var tunnelWatchdog: DispatchWorkItem?
    private var tunnelFailureObserver: NSObjectProtocol?
    // The status of the tunnel is watched as long as the app watches the
    // tunnel.
    //
    // The keeper looks at the tunnel every ten seconds, and the window
    // between the tunnel going down and the keeper noticing it is a window
    // in which a callback of the tunnel of before can still write the state
    // of the channel and the count of the silent tunnels. The notice of the
    // system comes at once, and it is the notice that says that the tunnel
    // of before is not the one of now.
    //
    // The observers of the state of the tunnel. Every start registers one on
    // the session it was given, and the observers of the starts that are over
    // are taken away when a new start is registered - unless the tunnel that
    // is up belongs to their session: that observer is the one that sees the
    // tunnel that is up go down, and a start that is being asked for does not
    // say that the tunnel that is up is down.
    private var tunnelStatusObservers: [(observer: NSObjectProtocol, session: NETunnelProviderSession)] = []
    private var tunnelRepairTried = false
    // The tunnel can be stopped by macOS at any time, and it does not always
    // say why.
    //
    // The case that happens here most often is the DNS proxy entry: the entry
    // names the extension, and when the system writes a configuration for an
    // extension it stops every provider of that extension - the tunnel as
    // well. Nothing brings the tunnel back then, and the window keeps saying
    // that the traffic of the machine is taken over while it is not.
    //
    // So the state of the tunnel is looked at from time to time while the app
    // believes that it is up, and the tunnel is started again when it is down
    // and nobody asked for it to be down.
    private var tunnelKeeperTimer: Timer?
    // How many times the tunnel was started again after macOS stopped it. It
    // goes back to zero when the tunnel is seen to be up.
    private var tunnelRepairAttempts = 0
    // Whether a repair is on its way. Two repairs at the same time would fight
    // each other over the same session.
    private var tunnelRepairInFlight = false
    // Whether the app asked for the tunnel to be stopped. The keeper leaves the
    // tunnel alone while this is on.
    private var tunnelStopRequested = false
    // How often the state of the tunnel is looked at, in seconds.
    private let tunnelKeeperInterval: TimeInterval = 10
    // The smallest gap between two repairs, in seconds.
    private let tunnelRepairMinGap: TimeInterval = 10
    // How many times the tunnel is started again before the app stops trying
    // and says that it could not be done.
    private let tunnelRepairMaxAttempts = 3
    // The old records of the system extension were taken out of the system, so
    // the extension is not there any more and macOS has to install it again.
    //
    // This is what tells the answer to the question macOS asks when the
    // extension that is installed may be replaced: after a cleanup the answer
    // is yes, because there is nothing to keep. Without it the answer would
    // be "no" - the versions are the same - and the extension would stay out
    // of the system and the tunnel would never come up.
    private var extensionCleanedUp = false
    // the timer that asks the system again whether the extension has been approved
    private var approvalWatchTimer: Timer?
    private var approvalWatchAttempts = 0
    private let approvalWatchInterval = 20.0
    private let approvalWatchLimit = 45
    // the timer that waits for the network extension APIs of macOS to answer
    private var networkConfigurationWatch: Timer?
    private let networkConfigurationTimeout = 12.0
    
    var tunnelSession: NETunnelProviderSession?
    private var logTimer: Timer?
    // the live connections are polled on their own timer: they are not a log, they are what the
    // user terminates a hanging connection from
    private var flowTimer: Timer?
    // What the machine is doing right now.
    //
    // It is an object of its own and not part of the view model: a window that
    // watches the view model is drawn again every time anything in it is
    // published, and these are published every second. The window of the rules
    // was drawn again three times a second because of them, and drawing the
    // table of the rules is expensive: every name of every rule is parsed and
    // measured again on every one of those draws. The window shows none of
    // the traffic.
    //
    // The windows that show the traffic watch this object. The windows that
    // show none of it are not drawn again when it changes.
    let activity = MachineActivity()
    // Whether a connection can be closed by hand. It needs the message channel, which is closed
    // for a build that is not signed by a developer.
    @Published private(set) var canTerminateFlows = false

    // WP16: the traffic dump state the active connections page reads.
    //
    // trafficDumpActive is what the extension answered last time: only a
    // running dump shows the capture item in the context menu, not a card
    // switch that has merely been turned on. trafficDumpSettings keeps the
    // card's settings across page changes. The captured flow ids are the rows
    // that show the capturing mark.
    @Published private(set) var trafficDumpActive = false
    @Published private(set) var trafficDumpCapturedFlows: Set<UInt64> = []
    @Published var trafficDumpSettings = TrafficDumpSettings()

    // WP16: the prompt that offers the export as soon as the dump stops,
    // whether the last capture was stopped by hand or its connection went
    // away. The notice reports the end of an export started from the prompt.
    struct TrafficDumpExportPrompt: Identifiable, Equatable {
        let id = UUID()
        let packets: Int
        let bytes: Int
    }
    @Published var trafficDumpExportPrompt: TrafficDumpExportPrompt?
    @Published var trafficDumpNotice: String?

    // Whether a connection of a terminal of the network can be ended.
    //
    // The traffic of the terminals is carried by the gateway, and the gateway
    // is this program, so its connections can be ended from here. The traffic
    // of this machine is carried by the extension, and that one is the
    // extension's business.
    var canTerminateGatewayFlows: Bool { gateway.isRunning }
    // WP01: the secrets live in the Keychain; the profile only carries refs.
    private let credentialStore: CredentialStoring = KeychainCredentialStore.shared
    // WP10b: the non-blocking bridge of an interactive proxy authentication
    // prompt, and the request the window is showing.
    let proxyAuthPrompts = ProxyAuthPromptBridge()
    @Published var pendingProxyAuthPrompt: ProxyAuthPromptRequest?
    @Published private(set) var proxyConfigs: [ProxyConfig] = []
    @Published private(set) var profiles: [String] = []
    @Published private(set) var activeProfile: String = "Default"
    // what the last import had to leave out, shown to the user once
    @Published var lastImportNotes: [String] = []
    // The health of the proxies the chains walk through, as the extension
    // reported it. The key is the label of the proxy, e.g. "the proxy 125":
    // false means the proxy does not answer and is skipped.
    //
    // The extension does not write the address of a remote proxy down, so the
    // key holds the id of the proxy and not its address.
    @Published private(set) var chainHealth: [String: Bool] = [:]
    // how long the last probe of a hop took, in milliseconds, and when it was,
    // under the same key as the health
    @Published private(set) var chainHealthLatency: [String: Double] = [:]
    @Published private(set) var chainHealthProbedAt: [String: Date] = [:]
    // Bumped every time the DNS settings window is opened.
    //
    // The window is reused when it is opened again, and a SwiftUI view that
    // stays in a window does not get its onAppear called a second time. Without
    // this the window would show what was typed the last time it was open, even
    // when the settings were changed somewhere else in the meantime.
    @Published private(set) var dnsSettingsOpenCount = 0

    func noteDNSSettingsOpened() {
        dnsSettingsOpenCount += 1
    }
    // macOS asks the user to approve the system extension once. Until that happens
    // nothing can be proxied, so the GUI says where the switch is and opens the pane.
    @Published var needsExtensionApproval = false
    // set when the extension that answered the handshake is not this build: an
    // older ProxiRoute is still registered and the system bound the tunnel to it.
    // Then the rules and the proxies never arrive and nothing is proxied, so the
    // window has to say why instead of showing an empty list.
    @Published private(set) var extensionProblem: String? = nil
    // The long form of the notice, when there is one. The bar itself says
    // what the problem is in one line, and this is what the "Details" button
    // shows.
    @Published private(set) var extensionProblemDetails: String? = nil
    // Whether the notice in the window is a standing condition - something
    // that is true from the first launch until the app is signed - rather
    // than something that happened. A standing condition can be pushed away
    // for good; an event can not.
    private var extensionProblemIsStanding = false
    // where a pushed-away standing notice is remembered
    //
    // Every standing notice has a key of its own: they are different
    // conditions, and pushing one of them away is not a reason to hide the
    // others.
    private static let standingNoticeDismissedKey = "standingExtensionNoticeDismissed"
    private static let unsignedBuildNoticeDismissedKey = "standingExtensionNoticeDismissed.unsignedBuild"
    // the key of the standing notice that is on the screen, if there is one
    private var standingNoticeKey: String?
    // what the notice in the window offers. Not every problem has a command:
    // the one that says the extension does not answer at all is fixed by a
    // signature, not by a command in a terminal.
    enum ExtensionProblemAction {
        case none
        case copyRemoveCommand
    }
    @Published private(set) var extensionProblemAction: ExtensionProblemAction = .none

    // Whether the extension answers over the provider channel.
    //
    // The system checks that channel against the app's signature, so a build
    // that is not signed by a developer gets no message through it. That decides
    // how a change reaches the running extension: over the channel, or with a
    // restart of the tunnel.
    //
    // The handshake says which one it is when the tunnel comes up. Before it
    // has said anything the channel is unknown, and that is not the same as
    // closed: a rule that is changed in that moment is sent, and the answer is
    // waited for. A change that is made while the handshake is still running
    // is not a sign that the channel is closed.
    private enum ExtensionChannel {
        /// The handshake has not said yet.
        case unknown
        /// The extension of this build answered.
        case open
        /// Nothing answered. The channel is closed.
        case closed
        /// Another build answered: it does not read the rules of this one.
        case mismatch
    }
    private var extensionChannel: ExtensionChannel = .unknown

    // What the handshakes have seen since the app started: how many tunnel
    // starts in a row ended without an answer.
    //
    // The channel of one tunnel says nothing about the next one, and the
    // handshake of the next one begins at nothing: that is right for the
    // channel, and wrong for the rule sync messages. On a build that is not
    // signed by a developer every tunnel ends the same way, and every start
    // of a tunnel sends the list again into a channel that has not answered
    // once. The row is what tells a slow extension from a channel that does
    // not carry the messages of this build - see ProviderChannelSilence.
    //
    // It is read and written where the channel is: on the main thread, in
    // the handshake and in the two places that send the list.
    //
    // The value lives in a box of its own. The gate of a stop is handed to
    // the clearing of the extension as an escaping closure, and that gate
    // has to read the round of now without holding the ViewModel: a value
    // captured in the gate would freeze the round, and the ViewModel
    // captured with it would be memory that is already going when the
    // closure runs. The box is the one reference both of them can share.
    private let theSilenceOfTheChannel = ChannelSilenceBox()
    // The reads and the writes of the silence go through this computed
    // property, so that the call sites keep reading the way they always
    // have: the box is an interior detail of the gate, not a new shape for
    // the whole class.
    private var channelSilence: ProviderChannelSilence {
        get { theSilenceOfTheChannel.theSilence }
        set { theSilenceOfTheChannel.theSilence = newValue }
    }

    // The list of rules that went in with a start of the tunnel.
    //
    // The start of the tunnel is the way the rules go in without the
    // provider channel, and the rule sync message of the tunnel of now may
    // be left out when the list that went in with the start is the list of
    // the preferences of now.
    //
    // The identity of the list belongs to one start and to nothing else: a
    // start that threw, a tunnel that was asked to stop, a tunnel that went
    // down and a start that was given up on take it away again. It is read
    // and written on the main thread, like the silence of the channel.
    private var theListThatGoesInWithTheStart = TheListThatGoesInWithTheStart()

    // The tokens of the starts of the tunnel.
    //
    // Every start of the tunnel gets one, and every callback of that start
    // carries it: the success of the start, the failure of it, the notice
    // that the tunnel is up. The token is handed out the moment the start is
    // asked for - the answer of the system comes late, and a late answer of
    // a start that is over must not write anything for the start of now.
    //
    // The token says which start a callback belongs to. It does not say
    // which tunnel came up: the session of the provider is the same object
    // for every tunnel, so that is a question of its own, and the list of
    // the start is what answers it.
    private let theTokensOfTheStarts = TunnelStartTokens()

    // Whether the channel to the extension is open.
    private var providerChannelAvailable: Bool { extensionChannel == .open }

    // The flows the extension reported in the unified log, by id.
    private var loggedFlows: [UInt64: LoggedFlow] = [:]
    // The ids of the flows that are open right now.
    private var liveFlowIds: Set<UInt64> = []
    // How many connections went through each proxy.
    private var proxyConnections: [String: Int] = [:]
    // The flows the extension reported over the message channel. They say more than the ones
    // from the log, so they win when they are there.
    private var providerFlows: [LiveFlow] = []
    // The totals the extension counted itself, by proxy.
    //
    // They are the numbers the table shows. The app cannot count them on its own: it only
    // sees what the unified log hands it, and a flow that opened and closed before the app
    // started is gone from the log by the time the app looks.
    private var extensionTotals: [(proxy: String, up: Int64, down: Int64, connections: Int)] = []

    // WP04b: the hits of the rules, merged from the extension (the traffic
    // of this machine) and, when they are wired in, the gateway and the
    // proxy server (the traffic of the network). The store is memory only:
    // the hits are not part of a profile and are not written down anywhere.
    private let ruleHits = RuleHitStore()
    @Published private(set) var ruleHitSummary: RuleHitStore.Summary = .empty

    // WP13b: the temporary manual override. It lives in memory only: the
    // persistent rules are never written to, and the effective list sent to
    // the extension is computed from them. The timer counts the remaining
    // seconds and expires the override at its moment.
    @Published private(set) var manualOverride: ManualOverrideState? = nil
    @Published private(set) var manualOverrideRemaining: Int = 0
    @Published private(set) var manualOverrideDelivered = false
    private var manualOverrideTracker = ManualOverrideTracker()
    private var manualOverrideTimer: Timer?

    // WP06: the throughput of the last minute at one second and of the last
    // ten minutes at five seconds. They are fed by the snapshots of the
    // traffic table and of the live flows that are already published, and
    // they live in memory only: nothing here is written to disk.
    private var statisticsTimeline = StatisticsTimeline(granularity: .oneSecond)
    private var statisticsLongTimeline = StatisticsTimeline(granularity: .fiveSeconds)
    private var lastStatisticsRecordAt = Date.distantPast
    // Called on the main thread when a new sample was recorded, so that the
    // menu bar can follow the throughput without watching SwiftUI.
    var onStatisticsUpdated: (() -> Void)?

    private let maxLogEntries = 500
    // trim back to this when the cap is hit, so we don't shift on every entry
    private let trimToEntries = 400
    // How often the extension is asked for its log over the message channel.
    // That is the way a build that is signed by a developer reads it; a build
    // that is not signed follows the unified log instead.
    private let logPollingInterval = 1.0
    private let flowPollingInterval = 1.0
    private let extensionIdentifier = NetworkConfigOwner.extensionIdentifier
    private let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    private var connectionIdCounter: Int = 0
    private var activityIdCounter: Int = 0
    
    // The proxy config lives in ProxyConfig.swift now (WP01): the password is
    // memory-only and the persisted shape carries a CredentialRef.
    typealias ProxyConfig = ProxyConfigRecord

    struct ConnectionLog: Identifiable {
        let id: Int
        let timestamp: String
        let connectionProtocol: String
        let process: String
        let destination: String
        let port: String
        let proxy: String
    }
    
    struct ActivityLog: Identifiable {
        let id: Int
        let timestamp: String
        let level: String
        let message: String
    }

    // What the machine is doing right now: the traffic, the flows that are
    // open, the lines of the log, and the clients of the proxy server.
    //
    // These change every second. They live in an object of their own so that
    // the windows that show none of them are not drawn again when they do:
    // a window that watches the view model watches everything in it.
    // Only the view model writes these; the windows read them.
    final class MachineActivity: ObservableObject {
        // The flows that are proxied right now.
        @Published var liveFlows: [LiveFlow] = []
        // The traffic per proxy: one row for every proxy the traffic went through.
        @Published var proxyTraffic: [ProxyTraffic] = []
        // The connections of the log.
        @Published var connections: [ConnectionLog] = []
        // The lines of the activity log.
        @Published var activityLogs: [ActivityLog] = []
        // how many clients of the network are connected right now
        @Published var localProxyClients = 0
        // WP06: the two windows of the throughput and the digest of the
        // statistics page. They live here for the same reason as the traffic
        // rows: a window that shows none of them is not drawn again when
        // they change.
        @Published var statisticsOneSecond: StatisticsTimeline.Window = StatisticsTimeline.Window.empty(.oneSecond)
        @Published var statisticsFiveSeconds: StatisticsTimeline.Window = StatisticsTimeline.Window.empty(.fiveSeconds)
        @Published var statisticsDigest: StatisticsDigest = .empty
    }

    // A flow that is proxied right now. The extension reports the ones that are open, so the
    // app can list them and terminate one that hangs.
    struct LiveFlow: Identifiable {
        // Where the flow comes from.
        //
        // The traffic of this machine goes through the tunnel, and the traffic
        // of the other terminals of the network goes through the proxy server.
        // This machine is a client of its own proxy as well, so both are
        // listed together - but they are closed in different places.
        enum Origin {
            // the traffic of this machine, carried by the tunnel
            case machine
            // the traffic of a client of the network, carried by the proxy server
            case client
            // the traffic of a terminal of the network, carried by the gateway
            case gateway

            // The origin as a word, for the key of the row.
            //
            // The rows of the table are made of the key, and the key says
            // where the traffic comes from: the traffic of this machine and
            // the traffic of a client of the network are never one row.
            var key: String {
                switch self {
                case .machine: return "machine"
                case .client: return "client"
                case .gateway: return "gateway"
                }
            }
        }
        // the id in the table. the two kinds of flow come out of two places
        // that both count from one, so the ids of the clients are put in a
        // range of their own
        let id: UInt64
        // the id inside the place the flow comes from
        let originId: UInt64
        // The flows of the place the flow comes from that this row stands for.
        //
        // The rows of the terminals of the network stand for more than one
        // flow: the flows that are the same are one row, because a phone
        // that asks a resolver for a name asks with a new port every time,
        // and every one of those questions is a flow of its own. The row
        // keeps the flows under it, so that the whole row is closed and not
        // only one of the lines under it.
        var originIds: [UInt64] = []
        let origin: Origin
        let protocolName: String
        let process: String
        let destination: String
        let port: Int
        let proxy: String
        let bytesUp: Int64
        let bytesDown: Int64
        let age: TimeInterval
        let idle: TimeInterval
        // How many connections the row stands for.
        //
        // A row of the terminals of the network can stand for a whole pile
        // of questions that went the same way, and the number says so.
        var connections: Int = 1

        // The id a flow of a client of the network gets in the table.
        //
        // The extension and the proxy server count their flows each from one,
        // so the same number can be a flow of this machine and a flow of a
        // client at the same time. The clients get the top half of the range.
        static func clientTableId(_ id: UInt64) -> UInt64 {
            return id | 0x8000_0000_0000_0000
        }

        // The id a flow of a terminal of the gateway gets in the table.
        //
        // The gateway counts its flows from one as well, and the clients of
        // the proxy server have the top half of the range, so the terminals
        // get the half below it. The two kinds are told apart by the range
        // they are in.
        static func gatewayTableId(_ id: UInt64) -> UInt64 {
            return id | 0x4000_0000_0000_0000
        }

        // Whether this flow and another one would draw the same row.
        //
        // The age and the idle time of a flow grow every second, so they are
        // compared with a resolution of a second: a connection that has not
        // moved for a second draws the same row as the one before, and the
        // table does not have to be built again for it.
        func sameAs(_ other: LiveFlow) -> Bool {
            return id == other.id
                && origin == other.origin
                && protocolName == other.protocolName
                && process == other.process
                && destination == other.destination
                && port == other.port
                && proxy == other.proxy
                && bytesUp == other.bytesUp
                && bytesDown == other.bytesDown
                && Int(age) == Int(other.age)
                && Int(idle) == Int(other.idle)
                && connections == other.connections
                && originIds == other.originIds
        }

        // The flow as the rows take it.
        //
        // The rows are made of the key of a flow, and the key is what says
        // whether two flows are the same.
        var asRowInput: LiveFlowRows.Flow {
            return LiveFlowRows.Flow(originId: originId,
                                     key: LiveFlowRows.Key(origin: origin.key, process: process,
                                                          protocolName: protocolName,
                                                          destination: destination, port: port,
                                                          proxy: proxy),
                                     bytesUp: bytesUp, bytesDown: bytesDown,
                                     age: age, idle: idle)
        }
    }

    // What one proxy carried: how many connections went through it and how many bytes it carried.
    // One row for every proxy the traffic went through, the way Proxifier shows what a proxy did.
    struct ProxyTraffic: Identifiable {
        // The traffic of this machine and the traffic of the clients of the
        // network are counted apart: they are told apart by the source.
        let source: TrafficMerge.Source
        let id: String
        let proxy: String
        let connections: Int
        let bytesUp: Int64
        let bytesDown: Int64
        // Whether the bytes are known at all. The bytes of a direct connection are not: macOS
        // hands those flows straight back to the system, so the extension never sees them.
        let bytesKnown: Bool

        // Whether this row and another one would draw the same line.
        func sameAs(_ other: ProxyTraffic) -> Bool {
            return id == other.id
                && proxy == other.proxy
                && connections == other.connections
                && bytesUp == other.bytesUp
                && bytesDown == other.bytesDown
                && bytesKnown == other.bytesKnown
        }
    }

    // A flow the extension reported in the unified log.
    private struct LoggedFlow {
        let id: UInt64
        let proto: String
        let process: String
        let destination: String
        let port: Int
        let proxy: String
        let startedAt: Date
        var lastActivity: Date
        var bytesUp: Int64 = 0
        var bytesDown: Int64 = 0
        // whether the flow has ended. an ended flow is only kept until the totals of the
        // extension have arrived: after that they are the numbers that are shown, and a
        // flow that is over has no reason to be held on to.
        var ended = false
    }

    // when every window is hidden or minimized there's no point polling logs
    private var isWindowVisible = true

    override init() {
        super.init()
        // WP10b: the prompt bridge reports the new request on the main queue.
        proxyAuthPrompts.onRequest = { [weak self] request in
            self?.pendingProxyAuthPrompt = request
        }
        // both arrays are capped at maxLogEntries, reserve up front so a busy
        // session doesn't keep reallocating the backing storage as it fills
        activity.connections.reserveCapacity(maxLogEntries)
        activity.activityLogs.reserveCapacity(maxLogEntries)
        loadTrafficLoggingSetting()
        loadLogLevelSetting()
        loadDNSSetting()
        loadProfiles()
        restoreWorkingListsIfTheyAreMissing()
        migrateStoredProxyCredentials()
        loadProxyConfig()
        // The list of the rules of right now is remembered before the tunnel
        // comes up: the extension writes the line about it down in the log
        // when it comes up, and the app reads that line back.
        rememberTheListThatHasToBeRunning()
        // the list of what the launch agent waits for is written down right
        // away, so that the agent of the next login waits for the upstream of
        // this profile and not for the one of the profile before it
        refreshUpstreamWaitFile()
        // The running mode says what the app does with the traffic of this
        // machine. An app that was written before the mode existed is taken
        // over by the mode that fits what it was doing, so that an update
        // does not change what the app does.
        runtimeMode = RuntimeModeStore.load(localProxyWasEnabled: localProxySettings.enabled)
        // and it is written down right away, so that the next start reads the
        // mode and not the old settings it was made of
        RuntimeModeStore.save(runtimeMode)
        // The lines the app writes itself go through the sink, so that they
        // are put on the screen on the main thread.
        activitySink.onLine = { [weak self] level, message in
            self?.appendActivityLine(level, message)
        }
        // the proxy server of the app needs to know the interfaces
        startLocalProxyInterfaceWatch()
        // and the machine is asked now and then whether it can get an answer
        // for a name at all: the dns proxy of this app must not leave the
        // machine without a way out to the names of the network
        startDNSFallbackTimer()
        // The gateway reads the configuration of the app from here.
        //
        // It asks for it every time it is about to come up: the switch in the
        // settings card can be turned on at any time, and the rules and the
        // proxies of the app may have changed since the last time the gateway
        // was asked. A gateway that comes up with the configuration of an
        // hour ago routes the traffic of the network by rules that are not
        // the ones of the app.
        gateway.configurationProvider = { [weak self] in
            guard let self else { return nil }
            return (self.localProxyRules(), self.gatewayProxyEndpoints(), self.localProxyChains())
        }
        // The Wi-Fi Calling phone of the gateway rules is read at the moment
        // the rules are put in place.
        gateway.wifiCallingClientProvider = { [weak self] in
            guard let self, self.wfc.isEnabled else { return nil }
            let phone = self.wfc.settings.clientAddress
            return WfcSettings.isIPv4(phone) ? phone : nil
        }
        // and it starts when the mode says so
        if runtimeMode.runsLocalProxyServer {
            startLocalProxyServer()
        }
        // The virtual PAC proxy has a switch of its own and starts with the
        // app when it is on, whatever the running mode is.
        syncVirtualPac()
        // The gateway mode comes up with the app, the same way the proxy
        // server does.
        //
        // A machine that was the gateway of its network stays that way when
        // the app is opened again: the rules of the filter are in the helper,
        // which comes up with the machine, and the program that carries the
        // traffic of the network is this app. An app that comes up without
        // asking the helper would leave the traffic of the clients pointed
        // at a port that nobody listens on - and a client that is sent there
        // has no internet at all.
        if runtimeMode.runsGateway {
            startGateway()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(occlusionChanged),
            name: NSApplication.didChangeOcclusionStateNotification,
            object: nil
        )
        startProxyWhenTheNetworkIsThere()
    }

    // The traffic of the machine is taken over when the network of the
    // machine is there.
    //
    // The app can come up before the network does - the login item of macOS
    // starts it in the wave of the login, and the wave is before the Wi-Fi
    // has associated - and a tunnel that is put up on a machine without a
    // network carries nothing. The proxy waits for the network instead, and
    // the app itself is there right away.
    //
    // The wait is not long: a machine whose network never comes up would
    // otherwise never start the proxy, and a proxy that is wanted is better
    // than one that is never there.
    private func startProxyWhenTheNetworkIsThere() {
        if NetworkReadiness.isUp() {
            installAndStartProxy()
            return
        }
        AppLog.write("the network of the machine is not there yet, the proxy waits for it")
        let deadline = Date().addingTimeInterval(NetworkReadiness.waitLimit)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self else { return }
            if NetworkReadiness.isUp() || Date() >= deadline {
                self.installAndStartProxy()
                return
            }
            self.startProxyWhenTheNetworkIsThere()
        }
    }

    @objc private func occlusionChanged() {
        isWindowVisible = NSApp.occlusionState.contains(.visible)
        updatePollingState()
    }

    // single place that decides whether the poll timer should be running
    private func updatePollingState() {
        if isTrafficLoggingEnabled && tunnelSession != nil && isWindowVisible {
            startLogPollingTimer()
        } else {
            stopLogPollingTimer()
        }
        // the live connections are not a log, so they are polled whenever the tunnel runs
        if tunnelSession != nil {
            startFlowPollingTimer()
        } else {
            stopFlowPollingTimer()
        }
    }

    private func stopLogPollingTimer() {
        DispatchQueue.main.async { [weak self] in
            self?.logTimer?.invalidate()
            self?.logTimer = nil
        }
    }

    private func stopFlowPollingTimer() {
        DispatchQueue.main.async { [weak self] in
            self?.flowTimer?.invalidate()
            self?.flowTimer = nil
        }
    }
    
    private func loadTrafficLoggingSetting() {
        isTrafficLoggingEnabled = UserDefaults.standard.object(forKey: "trafficLoggingEnabled") as? Bool ?? true
    }

    // The level of the log.
    //
    // The extension writes a line for every question it is asked, and the
    // person decides how much of that is written down.
    //
    // It is not a setting of the profile: it belongs to the app and to the
    // machine, and it is the same whatever profile is in use.
    @Published var logLevel: LogLevel = .info

    // The answer of the last question that was asked of the gateway.
    //
    // It is the answer of a moment and it is kept on the screen: the table
    // of the gateway can be another one a second later, and a reader of the
    // screen must not take the answer for the table that is running now.
    // The time it was asked is written with it, so that a reader knows how
    // old it is.
    @Published var theLastTableQuery: GatewayTableQuerySnapshot? = nil

    private func loadLogLevelSetting() {
        let stored = UserDefaults.standard.string(forKey: "logLevel")
        logLevel = stored.flatMap { LogLevel.level(named: $0) } ?? .info
        // the log of the app is held back by the same level as the log of
        // the extension: the two logs are one log for the person who reads
        // them
        AppLog.theLevel = logLevel
    }

    // The level of the log is changed.
    //
    // The extension cannot be sent a message on a build that is not signed by
    // a developer, so the level travels with the configuration of the tunnel
    // and is read when the provider starts. That is why the tunnel is
    // restarted here: a level that is not taken is not in force.
    func setLogLevel(_ level: LogLevel) {
        guard level != logLevel else { return }
        logLevel = level
        AppLog.theLevel = level
        UserDefaults.standard.set(level.name, forKey: "logLevel")
        addLog("INFO", L10n.f("The level of the log is now %@. The tunnel is restarted so that the extension takes it.", level.name))
        // The dns proxy is a provider of its own, and it reads the level out
        // of its own configuration when it starts: the configuration is
        // written again here, or the dns proxy would start with the level
        // that was chosen before and would take the log of the tunnel down
        // with it - the level is one for the whole extension, and the two
        // providers share it.
        applyDNSProxy(from: "the level of the log")
        restartTheTunnelForTheNewLevel()
    }

    // The tunnel goes down and comes up again, so that the extension reads
    // the level of the log out of the configuration it is given.
    //
    // It is the same path the rule sync uses: the stop is asked for, the
    // start waits for the tunnel to be really down, and a tunnel that the
    // person stopped by hand is not started behind their back.
    private func restartTheTunnelForTheNewLevel() {
        guard !self.manualStop.isStopped else { return }
        let session = tunnelSession
        // The rules are not cleared here: the tunnel comes up again with the
        // list of the rules of right now, and the table of the extension is
        // replaced in one step when it comes up. A clear in between would
        // leave the table empty while the tunnel is down.
        stopTheTunnel(clearsTheRules: false) { [weak self] theStopWasIssued, theStopThatWasAskedFor in
            guard let self = self else { return }
            // The answer of this stop is the answer of something that is
            // over: a start was asked for after it, or a tunnel came up after
            // it. That start is not started again by this one.
            guard theStopWasIssued, let theStopThatWasAskedFor else { return }
            self.startTheTunnelWhenItIsDown(session: session, theStopThatWasAskedFor: theStopThatWasAskedFor)
        }
    }
    
    func toggleTrafficLogging() {
        isTrafficLoggingEnabled.toggle()
        UserDefaults.standard.set(isTrafficLoggingEnabled, forKey: "trafficLoggingEnabled")
        sendTrafficLoggingToExtension(isTrafficLoggingEnabled)
        updatePollingState()
    }
    
    private func loadDNSSetting() {
        isDNSEnabled = UserDefaults.standard.object(forKey: "dnsEnabled") as? Bool ?? true
        loadDNSPolicySetting()
    }

    func toggleDNS() {
        isDNSEnabled.toggle()
        UserDefaults.standard.set(isDNSEnabled, forKey: "dnsEnabled")
        // The choice of the person is the choice of the person: the program
        // does not hold the dns proxy off behind their back, and it does not
        // take it back either.
        dnsOnHold = false
        dnsFallback.forget()
        providerBook.forget()
        // The row of the darks starts over as well: the machine is asked
        // again, and the answer of that question is the first of a new row.
        theDarksOfTheMachine.forget()
        applyDNSProxy(from: "the switch")
    }

    // the DNS policy decides which names may become a proxy destination, which
    // resolver answers them and whether the proxy server resolves them itself
    @Published var dnsPolicy = DNSPolicySettings()

    // The switches above the rules: the global mode, the interface the
    // traffic leaves through, and whether udp may use a proxy.
    @Published var routeSettings = RouteSettings.load()

    // What the app does with the traffic of this machine: take it over
    // itself, wait for the clients of the network, or nothing at all.
    //
    // The two things are exclusive. Both at the same time means the extension
    // carries every flow of this machine and the server relays the flows of
    // the network, and the processor of the machine pays for both.
    @Published private(set) var runtimeMode: RuntimeMode = .local

    // The proxy server that runs inside this app, so that the other machines
    // of the network can send their traffic out through this one.
    @Published var localProxySettings = LocalProxySettings.load()
    @Published private(set) var localProxyStatus = ""
    @Published private(set) var localProxyRunning = false
    // how many clients of the network are connected right now
    @Published private(set) var localProxyClients = 0
    private let localProxyServer = LocalProxyServer()

    // The virtual PAC proxy: a listener of its own for the WLOC portal and
    // the iPhone automatic proxy. It runs independently of the running mode
    // and of the proxy server.
    private let virtualPacServer = LocalProxyServer()
    private var virtualPacRunning = false
    private var virtualPacStarting = false
    private var virtualPacActiveSettings: LocalProxySettings?
    @Published private(set) var virtualPacRunningPublished = false

    // The lines of the activity log that the app writes itself.
    //
    // The proxy server and the gateway helper write their lines from their own
    // threads, and the sink hands them over on the main thread.
    private let activitySink = ActivityLogSink()

    // The gateway mode: this machine is the gateway of the network, and the
    // traffic of the other terminals comes in through it.
    //
    // The helper does the part that needs root, and the app asks it over a
    // unix socket.
    let gateway = GatewayController()

    // The WLOC local portal: the first phase serves the PAC file, the root CA
    // and the configuration profile of the certificate to the phone.
    let wloc = WLocController()

    // The Wi-Fi Calling settings of the gateway mode.
    let wfc = WfcController()

    // How many times the app took a list of rules in since it started.
    //
    // It is counted at the places that really take a list in - a profile that
    // is switched, a list that is restored from a profile, a list that is
    // rewritten because a proxy or a chain is gone, and a list that the rules
    // window wrote. The window remembers the number it read its list in, and
    // it writes nothing when the number has moved on: a profile that was
    // switched and switched back leaves a list that reads the same, and the
    // comparison of the lists alone would let the window write over what the
    // app took in in between.
    let theGenerationsOfTheRules = RuleListGenerations()

    // What became of the list of the rules that was given to the gateway the
    // last time the rules changed in the window.
    //
    // It is the answer of the moment the list was given and it is not changed
    // afterwards: the gateway may come up or go down later, and that says
    // nothing about that list. It is cleared when the rules change without the
    // window - a profile that is switched, a proxy or a chain that is taken
    // away - because then it would be an answer about a list that is not the
    // list of the window any more.
    @Published private(set) var theLastChangeOfTheRulesOfTheGateway: TheAnswerOfTheGateway?

    // The answer of the gateway about a list, and the list it is about.
    struct TheAnswerOfTheGateway {
        let change: GatewayRulesChange
        // The list that was given to the gateway. The window shows the answer
        // only while the list in the preferences is this list: a list that
        // another program wrote in between is not the list of this answer.
        let theListItIsAbout: [[String: Any]]
    }

    // The traffic of the clients of the proxy server.
    //
    // The extension counts the traffic of this machine, and it runs in every
    // mode. The server counts the traffic of the clients itself. In the
    // server mode both are shown together: this machine is a client of its
    // own proxy as well.
    private var serverFlows: [LocalProxyServer.ServerFlow] = []
    private var serverTotals: [LocalProxyServer.ServerProxyTotal] = []
    // the traffic of the terminals of the network, carried by the gateway
    //
    // The flows that are the same are one row: a phone that asks a resolver
    // for a name asks with a new port every time, and the list of the
    // window would otherwise show a line for every one of those questions.
    private var gatewayRows: [GatewayDataPlane.GatewayFlowRow] = []
    private var gatewayTotals: [GatewayDataPlane.GatewayProxyTotal] = []
    private var gatewayTrafficTimer: Timer?
    private var serverTrafficTimer: Timer?

    private func loadDNSPolicySetting() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: "dnsPolicy"),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            dnsPolicy = DNSPolicySettings.fromDictionary(dict)
        } else {
            dnsPolicy = DNSPolicySettings()
        }
    }

    // saves the policy and hands it to the extension, which publishes it where
    // the DNS proxy provider can see it
    func updateDNSPolicy(_ policy: DNSPolicySettings) {
        dnsPolicy = policy
        let d = UserDefaults.standard
        if let data = try? JSONSerialization.data(withJSONObject: policy.toDictionary()) {
            d.set(data, forKey: "dnsPolicy")
            // the profile carries a copy of its own. without this the profile
            // keeps the policy it had, and the settings look like they were
            // never saved: the exported profile has the old policy in it and
            // switching away and back throws the change away
            d.set(data, forKey: profileDNSPolicyKey(activeProfile))
        }
        sendDNSPolicyToExtension()
        // The dns of this app answers the queries of the terminals of the
        // network: the policy that is in force now is the one it goes by.
        gateway.updateDNSPolicy(policy)
        addLog("INFO", L10n.f("DNS settings saved: %@", policy.summary))
    }

    // the policy as it is stored right now.
    //
    // The window reads this instead of the copy in memory: the window is reused
    // when it is opened again, and a window that shows an old copy would save
    // that old copy back over the settings that were changed in the meantime.
    func storedDNSPolicy() -> DNSPolicySettings {
        let d = UserDefaults.standard
        if let data = d.data(forKey: "dnsPolicy"),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return DNSPolicySettings.fromDictionary(dict)
        }
        return dnsPolicy
    }

    // what the DNS proxy is doing, read from the log the extension writes.
    //
    // The message channel is not an option: it is checked against the app's
    // signature and a build that is not signed by a developer gets no message
    // through it. The log is what is left, and it is where the window gets the
    // numbers from.
    func readDNSStatus(completion: @escaping (DNSStatus?) -> Void) {
        UnifiedLogBacklog.read(seconds: 180) { lines in
            completion(DNSStatus.newest(in: lines))
        }
    }

    // What the system says about the entry of the dns proxy.
    //
    // Four things and not two: the entry can be there and on, it can be there
    // and off, it can be gone, and the system can refuse to say. The window
    // tells them apart, because they mean different things to the person who
    // reads them.
    func readDNSProxyEntry(completion: @escaping (DNSProxyEntryState) -> Void) {
        let manager = NEDNSProxyManager.shared()
        let startedAt = Date()
        manager.loadFromPreferences { error in
            self.noteTheTimeOfTheEntry(from: "the window", startedAt: startedAt, error: error)
            guard error == nil else {
                completion(.silent)
                return
            }
            // The entry of this app and the entry of another app look the
            // same to the system, and macOS has one slot for the dns proxy:
            // only ours is ever spoken about.
            let ours = manager.providerProtocol?.providerBundleIdentifier == self.extensionIdentifier
            // The state that the window sees is put in the book: it is a
            // state of the entry, and the book is the one place that says
            // what the state of the entry is.
            _ = self.theBookOfTheEntry.theStateOfTheEntry(isOurs: ours, isOn: manager.isEnabled)
            guard ours else {
                completion(.absent)
                return
            }
            completion(manager.isEnabled ? .on : .off)
        }
    }

    // How long the system took to answer about the dns proxy entry.
    //
    // The system does not always answer at once, and the time it takes says
    // something about what it is busy with: a system that is changing the
    // configuration of the proxy answers late, and sometimes not at all.
    //
    // The number is written down every time, so that the question "when does
    // the system not answer" is a question that can be looked at afterwards
    // instead of one that has to be guessed at.
    //
    // It is written into the log of the system and not only into the window:
    // the app can come up without a window, and then the log of the window is
    // nowhere to be seen.
    private func noteTheTimeOfTheEntry(from whereFrom: String, startedAt: Date, error: Error?) {
        let ms = milliseconds(since: startedAt)
        if let error {
            // The refusal is said with the domain and the code of it. The
            // words on their own do not say which refusal it was, and the
            // pair does: it was measured on the twenty sixth of November
            // 2026 that eleven refusals in a row all said "permission
            // denied" and that nothing said what they were.
            let pair = AppLog.theDomainAndTheCode(of: error)
            AppLog.write("the dns proxy entry was read from \(whereFrom): the system said \(error.localizedDescription) [\(pair)] after \(ms) ms", level: "ERROR")
        } else {
            AppLog.write("the dns proxy entry was read from \(whereFrom): the system answered in \(ms) ms")
        }
    }

    // How long the system took to take the dns proxy entry.
    //
    // The write is the other half of the same question: the entry comes back
    // when the system says it has taken it, and the time it takes is the time
    // the machine is without its way out to the names.
    //
    // What was written is said too, and who asked for it: the app writes the
    // entry from several places, and the log has to say which one of them
    // was the writer.
    private func noteTheTimeOfTheWrite(from whereFrom: String, what: String, startedAt: Date, error: Error?) {
        let ms = milliseconds(since: startedAt)
        if let error {
            // The refusal is said with the domain and the code of it, for
            // the same reason as the refusal of the read above.
            let pair = AppLog.theDomainAndTheCode(of: error)
            AppLog.write("the dns proxy entry was written \(what) from \(whereFrom): the system said \(error.localizedDescription) [\(pair)] after \(ms) ms", level: "ERROR")
        } else {
            AppLog.write("the dns proxy entry was written \(what) from \(whereFrom): the system took it in \(ms) ms")
        }
    }

    // How long ago something happened, in whole milliseconds.
    //
    // The seconds and the milliseconds are two lines, and the cast is on the
    // second one: a cast and a multiplication of a thousand on the same line
    // are the old way of making a time of milliseconds, and the check of the
    // shape of the program knows it. A measurement of how long something took
    // is allowed to be multiplied by a thousand - a time that is waited is
    // not - and this is a measurement.
    private func milliseconds(since startedAt: Date) -> Int {
        let seconds = Date().timeIntervalSince(startedAt)
        let inMilliseconds = seconds * 1000
        return Int(inMilliseconds)
    }

    private func sendDNSPolicyToExtension() {
        guard let session = tunnelSession else { return }
        let message: [String: Any] = [
            "action": "setDNSPolicy",
            "policy": dnsPolicy.toDictionary()
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? session.sendProviderMessage(data) { _ in }
    }

    // The routing options are sent to the extension as soon as they change,
    // so that they take effect without restarting the tunnel.
    func updateRouteSettings(_ settings: RouteSettings) {
        routeSettings = settings
        settings.save()
        sendRouteOptionsToExtension(routeOptionsInEffect)
        // the gateway mode reads the same settings, and it reads them right
        // away: a person who turns the global mode on expects the traffic of
        // the network to change way at once
        updateGatewayRouteOptions(settings)
        addLog("INFO", L10n.t("Gateway settings saved"))
    }

    // The routing options are the settings of the gateway: they say where the
    // traffic goes when this machine is the gateway of the network. The other
    // modes use the defaults, the way the app did before the modes existed -
    // so the person who wants to route the traffic of the other terminals
    // switches to the gateway mode, and everything else stays the way it was.
    private var routeOptionsInEffect: RouteSettings {
        runtimeMode == .gateway ? routeSettings : RouteSettings()
    }

    // Applies the running mode.
    //
    // The two things the app can do - take the traffic of this machine over,
    // and wait for the clients of the network - are exclusive. Both at the
    // same time means the extension carries every flow of this machine and
    // the server relays the flows of the whole network, and the processor of
    // the machine pays for both.
    //
    // The mode is written down before the work begins, so that an app that is
    // stopped in the middle comes up in the mode it was last asked for and
    // not in the one it was halfway through.
    func applyRuntimeMode(_ mode: RuntimeMode) {
        guard mode != runtimeMode else { return }
        runtimeMode = mode
        RuntimeModeStore.save(mode)
        syncLocalProxyEnabled()

        // The traffic of this machine is taken over in every mode: that is
        // what the app does. The mode says which service is added for the
        // other terminals of the network.
        startTunnelIfNotRunning()
        // the routing options belong to the gateway mode, so they change with
        // the mode and the extension has to hear about it
        sendRouteOptionsToExtension(routeOptionsInEffect)
        // The dns proxy is not a part of the tunnel: it has a switch of its
        // own, it keeps running in every mode, and the mode does not change
        // it. Writing its configuration again would restart it, and for the
        // seconds that it is restarting every name fails to resolve - so the
        // mode switch leaves it alone.

        if mode.runsLocalProxyServer {
            if !localProxyRunning {
                startLocalProxyServer()
            }
        } else {
            stopLocalProxyServer()
        }
        // The virtual PAC proxy follows its own switch. When the proxy server
        // takes the same port the virtual PAC proxy waits until the port is
        // free again.
        syncVirtualPac()

        // The gateway mode is a service for the other terminals of the
        // network, so it starts and stops with the mode, the same way the
        // proxy server does.
        if mode.runsGateway {
            startGateway()
        } else {
            stopGateway()
        }
    }

    // The gateway mode.
    //
    // The helper is a program of root, and the app asks it over a unix
    // socket. The answer of the helper is what the window shows: if the
    // helper is not there, or if it refused, the reason is in words.
    func startGateway() {
        gateway.logHandler = { [weak self] message, level in
            // The unified log already has the line: the gateway writes it
            // there at once, so that it is there even when the window is
            // busy. Here it only goes to the window.
            //
            // The line names the proxy by its id, and the window shows the
            // name: the id is what the log of the machine carries.
            guard let self = self else { return }
            self.addLog(level, ProxyLabelText.resolvedIn(message, labels: self.proxyLabelsById))
        }
        // the rules and the proxies of the app are what the traffic of the
        // network goes by
        gateway.setTheConfiguration(rules: localProxyRules(),
                                    proxies: gatewayProxyEndpoints(),
                                    chains: localProxyChains())
        gateway.routeOptions = GatewayRouting.Options(routeSettings)
        // The dns of this app answers the queries of the terminals of the
        // network when the policy says the names are resolved from somewhere
        // else. The policy of the window goes with it.
        gateway.dnsPolicy = dnsPolicy
        gateway.apply()
        // The traffic of the terminals of the network is shown in the tables
        // of the window, and the gateway is the one that has it.
        startGatewayTrafficTimer()
    }

    // The routing options of the gateway mode.
    //
    // The gateway reads the settings of the app itself, and not the copy that
    // goes to the extension: the extension gets the defaults when the app is
    // not the gateway of the network, because the switches above the rules
    // are about the traffic of the other terminals. The gateway is that
    // traffic, so it reads the settings as they are.
    func updateGatewayRouteOptions(_ settings: RouteSettings) {
        gateway.routeOptions = GatewayRouting.Options(settings)
        // The configuration that goes in is the configuration of the app now.
        //
        // The rules, the proxies and the chains may have changed since the
        // last time, and they go in together: a table that names a proxy that
        // is not in the set beside it would send the traffic of the network
        // straight out.
        gateway.setTheConfiguration(rules: localProxyRules(),
                                    proxies: gatewayProxyEndpoints(),
                                    chains: localProxyChains())
        gateway.apply()
    }

    // What the rules of the app cover for the traffic of the network.
    //
    // The card of the gateway mode says it, because a rule that says TCP and
    // a rule that names a program look the same in the list of the rules and
    // mean very different things for a client of the network.
    var gatewayCoverage: GatewayCoverage.Report {
        return GatewayCoverage.report(rules: localProxyRules())
    }

    // The proxy the global mode sends everything to, as the engine reads it.
    //
    // It is nil when the global mode sends everything straight out, and when
    // it names a proxy that is not in the list any more.
    var gatewayGlobalProxy: ProxyEndpoint? {
        guard routeSettings.globalMode, routeSettings.globalProxyId != "DIRECT" else { return nil }
        return proxyConfigs.first(where: { $0.id == routeSettings.globalProxyId }).map { config in
            ProxyEndpoint(id: config.id, name: config.name, type: config.type,
                          host: config.host, port: config.port,
                          username: config.username, password: config.password,
                          auth: config.auth, authLabel: config.authLabel)
        }
    }

    // The gateway mode goes off.
    func stopGateway() {
        gateway.isEnabled = false
        gateway.stop()
        stopGatewayTrafficTimer()
        publishTraffic()
        publishLiveFlows()
    }

    // The app is going away.
    //
    // The gateway mode needs the app: the traffic of the network is
    // redirected to a port that the app listens on, and the port stops
    // listening when the app goes away. The rules of the filter go with it,
    // or the clients of the network are sent to a port where nobody listens.
    func shutDownGateway() {
        gateway.shutDown()
    }

    func shutDownWLoc() {
        if wloc.isEnabled || wloc.isRunning {
            wloc.stop()
        }
        virtualPacServer.stop()
        virtualPacServer.setWLocPortal(nil)
        virtualPacRunning = false
        virtualPacStarting = false
        virtualPacActiveSettings = nil
        virtualPacRunningPublished = false
    }

    // The proxies of the app as the local proxy server reads them.
    private func proxyEndpoints() -> [ProxyEndpoint] {
        return proxyConfigs.map { config in
            ProxyEndpoint(id: config.id, name: config.name, type: config.type,
                          host: config.host, port: config.port,
                          username: config.username, password: config.password,
                          tls: config.tls, auth: config.auth, authLabel: config.authLabel)
        }
    }

    // The listener settings of the virtual PAC portal. The port belongs to
    // the WLOC settings, and the listener always speaks HTTP without
    // authentication because the automatic proxy of the phone cannot answer
    // a challenge.
    private func virtualPacSettings(_ snapshot: WLocSettings) -> LocalProxySettings {
        var pac = localProxySettings
        pac.enabled = true
        pac.protocolMode = .http
        pac.listenAddress = "0.0.0.0"
        pac.listenInterface = ""
        pac.port = snapshot.port
        pac.udpEnabled = false
        pac.accessControl = LocalProxySettings.default.accessControl
        return pac
    }

    // The virtual PAC server only serves the PAC portal and the status page;
    // the WLOC interception is done by the Reloc2 relay.
    private func configureVirtualPacServer() {
        virtualPacServer.servesPortalOnly = true
        virtualPacServer.logHandler = { [weak self] message, level in
            self?.addLog(level, message)
            AppLog.write(message, level: level)
        }
    }

    // Stops the listener of the virtual PAC proxy and forgets its state.
    private func stopVirtualPacListener() {
        virtualPacServer.stop()
        virtualPacServer.setWLocPortal(nil)
        virtualPacRunning = false
        virtualPacStarting = false
        virtualPacActiveSettings = nil
        virtualPacRunningPublished = false
    }

    // The virtual PAC proxy follows its own switch, not the running mode.
    // The port and the WLOC settings are taken from the WLOC settings; when
    // any of them changes the listener is made again.
    func syncVirtualPac() {
        let snapshot = wloc.settings.normalized()
        let pacSettings = virtualPacSettings(snapshot)
        configureVirtualPacServer()
        guard wloc.isEnabled else {
            stopVirtualPacListener()
            wloc.updateProxy(settings: pacSettings, running: false)
            return
        }
        // The proxy server mode has its own port and is the plain proxy. If
        // it uses the PAC portal port or the Reloc2 relay port, the proxy
        // server keeps it and the card of the virtual PAC proxy says why it
        // waits.
        if runtimeMode == .server && (localProxySettings.port == pacSettings.port
                                      || localProxySettings.port == snapshot.relocPort) {
            stopVirtualPacListener()
            wloc.updateProxy(settings: pacSettings, running: false)
            if localProxySettings.port == pacSettings.port {
                wloc.reportServerFailure(L10n.f("The port %@ is in use by the proxy server. Choose another port for the virtual PAC proxy.", "\(pacSettings.port)"))
            } else {
                wloc.reportServerFailure(L10n.f("The Reloc2 proxy port %@ is in use by the proxy server. Choose another port for the Reloc2 proxy.", "\(snapshot.relocPort)"))
            }
            return
        }
        if virtualPacRunning, virtualPacActiveSettings == pacSettings {
            wloc.updateProxy(settings: pacSettings, running: true)
            virtualPacServer.setWLocPortal(wloc.portalContent())
            return
        }
        // A start already on its way for the same settings needs no second
        // listener; the interface watch reports the network several times
        // while the app comes up.
        if virtualPacStarting, virtualPacActiveSettings == pacSettings {
            return
        }
        stopVirtualPacListener()
        virtualPacStarting = true
        virtualPacActiveSettings = pacSettings
        virtualPacServer.start(settings: pacSettings) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.virtualPacStarting = false
                switch result {
                case .started:
                    self.virtualPacRunning = true
                    self.virtualPacRunningPublished = true
                    self.virtualPacActiveSettings = pacSettings
                    self.wloc.updateProxy(settings: pacSettings, running: true)
                    self.virtualPacServer.setWLocPortal(self.wloc.portalContent())
                case .failed(let reason):
                    self.virtualPacRunning = false
                    self.virtualPacRunningPublished = false
                    self.virtualPacActiveSettings = nil
                    self.wloc.updateProxy(settings: pacSettings, running: false)
                    self.wloc.reportServerFailure(reason)
                }
            }
        }
    }

    // The Wi-Fi Calling switch belongs to the gateway mode: the gateway
    // rules take the ePDG datagrams of the phone to the rule table.
    func syncWfc() {
        gateway.wifiCallingChanged()
    }

    // The mode is the one switch: the server listens when the mode says so,
    // and it is quiet otherwise. The setting is kept in step with the mode,
    // so that the two never say different things about the same server.
    private func syncLocalProxyEnabled() {
        guard localProxySettings.enabled != runtimeMode.runsLocalProxyServer else { return }
        localProxySettings.enabled = runtimeMode.runsLocalProxyServer
        localProxySettings.save()
    }

    private func startTunnelIfNotRunning() {
        // the extension is not installed yet, so there is nothing to start.
        // It is installed when the app starts, and the tunnel goes with it.
        guard extensionReady else { return }
        guard !isProxyActive, tunnelSession == nil else { return }
        startProxy()
    }

    // The proxy server of the app.
    //
    // It is started and stopped with the setting, and it is given the proxy
    // list and the rules of the app, so that it can send the traffic of a
    // client the way the app would.
    // The proxy server binds its listener to one of the interfaces of the
    // machine, and it has to know which ones are there.
    func startLocalProxyInterfaceWatch() {
        InterfaceList.shared.onChange = { [weak self] list in
            LocalProxyServer.setInterfaces(list)
            self?.wloc.networkChanged()
            self?.syncVirtualPac()
        }
        // The rules of the filter belong to the machine, and the machine takes
        // its own rules back when the network comes and goes. The rules of the
        // gateway go with them, and the traffic of the clients goes straight
        // to the router of the network.
        InterfaceList.shared.onPathChange = { [weak self] in
            // The network of the machine is a new one: the connections that
            // the app keeps open are bound to the network that is not there
            // any more, and the answers that are remembered are about
            // addresses that are not the addresses any more. They are thrown
            // away here, so that the next question opens a new connection.
            DNSOverTLS.forgetTheRoad()
            DNSCache.clear()
            self?.gateway.networkChanged()
            self?.wloc.networkChanged()
            self?.syncVirtualPac()
            // The way out of the machine is asked right away: the network has
            // changed, and the machine may be in the dark for a moment - it
            // was in the dark after it woke up on the 22nd of November 2026.
            self?.askTheMachineNow()
        }
        LocalProxyServer.setInterfaces(InterfaceList.shared.entries.map { (kind: $0.kind, name: $0.name) })
    }

    func updateLocalProxySettings(_ settings: LocalProxySettings) {
        var settings = settings
        // the running mode is the one switch: the server listens when the
        // mode is "server", and it is quiet otherwise. A setting that could
        // say the opposite would be a second switch, and two switches for
        // one thing are a thing that is out of step with itself.
        settings.enabled = runtimeMode.runsLocalProxyServer
        localProxySettings = settings
        settings.save()
        if settings.enabled {
            startLocalProxyServer()
        } else {
            stopLocalProxyServer()
        }
        // The forwarded WLOC requests follow the same way out.
        syncVirtualPac()
    }

    func startLocalProxyServer() {
        ensureReferencedProxyCredentials()
        // The proxy server mode owns its port. The virtual PAC portal and
        // the Reloc2 relay step aside when both name the same port;
        // syncVirtualPac brings them back when the port is free or another
        // port is chosen.
        if (virtualPacRunning || virtualPacStarting),
           wloc.isEnabled,
           localProxySettings.port == wloc.settings.port
            || localProxySettings.port == wloc.settings.relocPort {
            stopVirtualPacListener()
        }
        localProxyServer.proxyConfigs = proxyEndpoints()
        localProxyServer.rules = localProxyRules()
        localProxyServer.chains = localProxyChains()
        localProxyServer.logHandler = { [weak self] message, level in
            self?.addLog(level, message)
            // the unified log as well: the activity log of the app is only
            // there while the window is open, and the server has to be
            // readable when it is not
            AppLog.write(message, level: level)
        }
        localProxyServer.start(settings: localProxySettings) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .started(let address):
                    self.localProxyRunning = true
                    self.localProxyStatus = L10n.f("The proxy server listens on %@", address)
                    // the traffic of the clients is shown in the tables of the
                    // window, and the server is the one that has it
                    self.startServerTrafficTimer()
                case .failed(let reason):
                    self.localProxyRunning = false
                    self.localProxyStatus = reason
                }
            }
        }
    }

    func stopLocalProxyServer() {
        stopServerTrafficTimer()
        localProxyServer.stop()
        localProxyRunning = false
        activity.localProxyClients = 0
        serverFlows = []
        serverTotals = []
        publishTraffic()
        localProxyStatus = L10n.t("The proxy server is off")
    }

    // The traffic of the server is asked for once a second.
    //
    // The tables of the window show the traffic that is there, and in the
    // server mode the server is the one that has it.
    private func startServerTrafficTimer() {
        DispatchQueue.main.async { [weak self] in            guard let self = self else { return }
            guard self.serverTrafficTimer == nil else { return }
            self.serverTrafficTimer = Timer.scheduledTimer(
                withTimeInterval: self.serverTrafficInterval,
                repeats: true
            ) { [weak self] _ in
                self?.pollServerTraffic()
            }
            self.pollServerTraffic()
        }
    }

    private func stopServerTrafficTimer() {
        serverTrafficTimer?.invalidate()
        serverTrafficTimer = nil
    }

    private func pollServerTraffic() {
        // the lists are not refreshed while a menu is drawn - see pollFlows
        guard !StandardMenuLocalizer.isDrawing else { return }
        let snapshot = localProxyServer.trafficSnapshot()
        serverFlows = snapshot.flows
        serverTotals = snapshot.totals
        activity.localProxyClients = localProxyServer.connectionCount
        // publishTraffic already publishes the live flows when it runs; the
        // separate call is only for a round that was held back by its interval
        if !publishTraffic() { publishLiveFlows() }
    }

    // how often the traffic of the server is read
    private let serverTrafficInterval: TimeInterval = 1.0

    // The traffic of the gateway is asked for once a second.
    //
    // The tables of the window show the traffic that is there, and in the
    // gateway mode the gateway is the one that has the traffic of the
    // terminals of the network.
    private func startGatewayTrafficTimer() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard self.gatewayTrafficTimer == nil else { return }
            self.gatewayTrafficTimer = Timer.scheduledTimer(
                withTimeInterval: self.gatewayTrafficInterval,
                repeats: true
            ) { [weak self] _ in
                self?.pollGatewayTraffic()
            }
            self.pollGatewayTraffic()
        }
    }

    private func stopGatewayTrafficTimer() {
        gatewayTrafficTimer?.invalidate()
        gatewayTrafficTimer = nil
        gatewayRows = []
        gatewayTotals = []
    }

    private func pollGatewayTraffic() {
        // the lists are not refreshed while a menu is drawn - see pollFlows
        guard !StandardMenuLocalizer.isDrawing else { return }
        let snapshot = gateway.trafficRowsSnapshot()
        gatewayRows = snapshot.rows
        gatewayTotals = snapshot.totals
        // publishTraffic already publishes the live flows when it runs; the
        // separate call is only for a round that was held back by its interval
        if !publishTraffic() { publishLiveFlows() }
    }

    // how often the traffic of the gateway is read
    private let gatewayTrafficInterval: TimeInterval = 1.0

    // The rules of the app, in the shape the server needs. A client on the
    // network has no program, so the rules that name one are of no use to it.
    private func localProxyRules() -> [EngineRule] {
        return EngineRulesFromPreferences.rules(of: UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? [])
    }

    // The chains of the app, in the shape the rule engine needs them: the
    // id of a chain and the proxies it walks through, in order. A rule that
    // points at a chain is read by that id.
    private func localProxyChains() -> [String: [String]] {
        var out: [String: [String]] = [:]
        for chain in chains {
            out[chain.id] = chain.proxyIds
        }
        return out
    }

    // MARK: - WP13b: the temporary manual override

    // The actions the override may point at: every proxy and every chain that
    // has a hop. The title is for the picker only; the rule and the log use
    // the action (the id of the proxy or the chain action).
    func manualOverrideChoices() -> [ManualOverrideChoice] {
        var out: [ManualOverrideChoice] = []
        for config in proxyConfigs {
            out.append(ManualOverrideChoice(action: config.id, title: config.displayName))
        }
        for chain in chains where !chain.proxyIds.isEmpty {
            out.append(ManualOverrideChoice(action: chain.action, title: chain.displayName))
        }
        return out
    }

    private func manualOverrideCatalog() -> ManualOverrideCatalog {
        var chainsById: [String: [String]] = [:]
        for chain in chains where !chain.proxyIds.isEmpty {
            chainsById[chain.id] = chain.proxyIds
        }
        return ManualOverrideCatalog(proxyIds: Set(proxyConfigs.map { $0.id }), chains: chainsById)
    }

    // The list of rules that is in force right now: the override rule in
    // front when one is active, the rules of the preferences untouched
    // otherwise. The preferences are only read, never written.
    private func effectiveRulesForExtension() -> [[String: Any]] {
        let saved = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
        return ManualOverride.effectiveRules(original: saved, active: manualOverrideTracker.active)
    }

    // Starts a temporary override and sends the list with the override rule
    // in front to the extension. Returns the reason when the request is
    // refused, nil when it started.
    @discardableResult
    func startManualOverride(_ request: ManualOverrideRequest) -> ManualOverrideProblem? {
        if manualOverrideTracker.active != nil {
            cancelManualOverride()
        }
        let now = Date()
        let stateID = "ov-" + UUID().uuidString.prefix(8)
        switch manualOverrideTracker.start(request, at: now, id: String(stateID), catalog: manualOverrideCatalog()) {
        case .refused(let problem):
            noteManualOverride("WARN", ManualOverrideLog.refused(problem))
            return problem
        case .started(let state):
            manualOverride = state
            manualOverrideRemaining = state.remainingSeconds(at: now)
            manualOverrideDelivered = false
            noteManualOverride("INFO", ManualOverrideLog.started(state))
            startManualOverrideTimer()
            sendRulesToExtensionForManualOverride(id: state.id, rules: effectiveRulesForExtension())
            return nil
        }
    }

    // Ends the override before its time and puts the original rules back.
    func cancelManualOverride() {
        let now = Date()
        guard let state = manualOverrideTracker.cancel() else { return }
        noteManualOverride("INFO", ManualOverrideLog.cancelled(state, at: now))
        finishManualOverride(state)
    }

    // Puts the state away and sends the original rules to the extension
    // again. The override rule was never written to the preferences, so the
    // original list is the list of the preferences, exactly as it was.
    private func finishManualOverride(_ state: ManualOverrideState) {
        manualOverride = nil
        manualOverrideRemaining = 0
        manualOverrideDelivered = false
        stopManualOverrideTimer()
        let rules = effectiveRulesForExtension()
        let canSend = providerChannelAvailable && tunnelSession != nil
        noteManualOverride(canSend ? "INFO" : "WARN",
                           ManualOverrideLog.restored(id: state.id, ruleCount: rules.count,
                                                      extensionUpdated: canSend))
        sendRulesToExtensionForManualOverride(id: state.id, rules: rules)
    }

    // The timer asks the pure tracker once a second where the override is.
    // The expiry is decided by the clock handed in and not by the timer: a
    // timer that fires late still expires the override at its moment.
    private func startManualOverrideTimer() {
        stopManualOverrideTimer()
        manualOverrideTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.manualOverrideTimerFired()
        }
    }

    private func stopManualOverrideTimer() {
        manualOverrideTimer?.invalidate()
        manualOverrideTimer = nil
    }

    private func manualOverrideTimerFired() {
        let now = Date()
        switch manualOverrideTracker.tick(at: now) {
        case .idle:
            stopManualOverrideTimer()
        case .active(let remainingSeconds):
            if manualOverrideRemaining != remainingSeconds {
                manualOverrideRemaining = remainingSeconds
            }
        case .expired(let state):
            noteManualOverride("INFO", ManualOverrideLog.expired(state, at: now))
            finishManualOverride(state)
        }
    }

    // Sends the given list to the extension over the provider channel. When
    // the channel is not open the state is kept as it is - the app does not
    // pretend the extension was updated - and the log says so.
    private func sendRulesToExtensionForManualOverride(id: String, rules: [[String: Any]]) {
        guard providerChannelAvailable, let session = tunnelSession else {
            if manualOverride?.id == id { manualOverrideDelivered = false }
            noteManualOverride("WARN", ManualOverrideLog.channelUnavailable(id: id, ruleCount: rules.count))
            return
        }
        let change = ruleSyncBook.currentChange()
        rememberTheListThatHasToBeRunning(theList: rules)
        let gate: RuleSyncGate = { [weak self] body in
            guard let self = self else { return false }
            return self.ruleSyncBook.runIfCurrent(change) { body() }
        }
        RuleManager.applyRulesReporting(session: session, rules: rules, from: "manual override", gate: gate) { [weak self] outcome in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch outcome {
                case .theRulesAreIn(let count):
                    if self.manualOverride?.id == id {
                        self.manualOverrideDelivered = true
                    }
                    self.noteManualOverride("INFO", ManualOverrideLog.sent(id: id, ruleCount: count))
                case .theRulesWereLeftBehind:
                    break
                default:
                    if self.manualOverride?.id == id {
                        self.manualOverrideDelivered = false
                    }
                    self.noteManualOverride("WARN", ManualOverrideLog.deliveryFailed(id: id))
                }
            }
        }
    }

    // One line of a manual override goes to the unified log and to the
    // activity log of the window. The line is made by ManualOverrideLog and
    // holds ids and counts only.
    private func noteManualOverride(_ level: String, _ line: String) {
        AppLog.write(line, level: level)
        addLog(level, line)
    }

    // The configuration of the app, delivered to the extension.
    //
    // The extension is a program of its own and it stays up when the app
    // goes away: the rules and the proxies reach it when the tunnel is set
    // up, and a tunnel that is already up keeps the configuration it was set
    // up with. An app that is started again - or a build that is put in place
    // of another one - would leave the extension with the configuration of
    // the run before, and the rules of the app would not be the rules that
    // the extension follows.
    //
    // So the configuration is written again as soon as the handshake says
    // that the extension on the other end is this build and can be talked
    // to. It is the same thing the command line does when it applies a
    // profile, in the same order: the proxies first, because a rule that
    // points at a proxy needs it to be there, then the dns policy, then the
    // rules in one step.
    private func pushConfigurationToExtension(session: NETunnelProviderSession) {
        sendProxyConfigsToExtension(session: session)

        // the dns policy: the rules that name a host are matched against the
        // map that the dns proxy builds, and the policy is what tells the dns
        // proxy how to answer. The provider is not restarted by this - the
        // policy is published in the shared container, and the dns proxy
        // reads it there.
        let policy = dnsPolicy.toDictionary()
        if !policy.isEmpty {
            let message: [String: Any] = ["action": "setDNSPolicy", "policy": policy]
            if let data = try? JSONSerialization.data(withJSONObject: message) {
                try? session.sendProviderMessage(data) { _ in }
            }
        }

        // the rules, in one step: a list that is built rule by rule leaves a
        // gap in which the traffic that arrives matches half of the list
        //
        // The list is the one of right now, and it goes into the book of the
        // changes like any other list. It is not the list that is the
        // problem - it is the clear that comes with it: the clear empties the
        // table of the extension, and a change of the rules window may have
        // put its rules in while this list was on its way. The clear would
        // take them away with it.
        // The number of the change comes before the list is read: a change of
        // the rules window that comes in between makes this list old before
        // it is even sent, and the gate then stops it.
        let change = ruleSyncBook.currentChange()
        let rules = effectiveRulesForExtension()
        // The list that goes out is the list that has to be running, and the
        // app waits for the line of the extension that says it is in.
        self.rememberTheListThatHasToBeRunning(theList: rules)
        let gate: RuleSyncGate = { [weak self] body in
            guard let self = self else { return false }
            return self.ruleSyncBook.runIfCurrent(change) { body() }
        }
        RuleManager.applyRulesReporting(session: session, rules: rules, gate: gate) { [weak self] outcome in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch outcome {
                case .theRulesAreIn(let count):
                    self.addLog("INFO", L10n.f("Rules sent to the extension: %@ rule(s)", "\(count)"))
                case .theRulesWereRefused(let count, let skipped, let reason):
                    self.addLog("WARN", L10n.f("The extension took %@ rule(s) and refused %@: %@",
                                              "\(count)", "\(skipped)", reason ?? L10n.t("Unknown error")))
                case .theTableRunsAnotherList:
                    // The extension was asked what is in its table, and it
                    // said: it is another list. That is a fact and not a
                    // guess, and it is not the same as "the rules of before
                    // are running".
                    self.addLog("ERROR", L10n.t("The extension says that another list of rules is running, and not the one that was asked for"))
                case .unconfirmed:
                    // The message did not go through, so it says nothing about
                    // the table of the extension. The fact about the table
                    // comes from the extension itself, and it is said when it
                    // comes.
                    self.addLog("WARN", L10n.t("The message to the extension did not go through, so it says nothing about what the extension is running"))
                case .theRulesWereLeftBehind:
                    // A newer change took over: its list is the one that has to
                    // be running, and this one is not it any more. Nothing is
                    // asked of it.
                    break
                }
            }
        }

        // the switches above the rules
        sendRouteOptionsToExtension(routeOptionsInEffect)
    }

    private func sendRouteOptionsToExtension(_ settings: RouteSettings) {
        guard let session = tunnelSession else { return }
        let message: [String: Any] = [
            "action": "setRouteOptions",
            "options": settings.toDictionary()
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? session.sendProviderMessage(data) { _ in }
    }

    private func sendTrafficLoggingToExtension(_ enabled: Bool) {
        guard let session = tunnelSession else { return }
        
        let message: [String: Any] = [
            "action": "setTrafficLogging",
            "enabled": enabled
        ]
        
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        
        try? session.sendProviderMessage(data) { _ in }
    }
    
    // Moves every old plaintext password of the active and saved profiles to
    // the Keychain, and writes the preferences back without the password.
    private func migrateStoredProxyCredentials() {
        _ = ProxyCredentialVault.migrateSnapshots(defaults: .standard, store: credentialStore)
    }

    private func loadProxyConfig() {
        if let data = UserDefaults.standard.data(forKey: "proxyConfigs") {
            // The secrets are read when a proxy is really needed (a rule, the
            // global mode, the local server or the editor asks for one). The
            // keychain asks the person after every rebuild of the app, so
            // reading all secrets of the list on every start asks for the
            // same item again and again even when no traffic uses it.
            let result = ProxyCredentialVault.load(data, store: credentialStore, readSecrets: false)
            proxyConfigs = result.configs
            if result.migrated, let encoded = ProxyCredentialVault.encode(result.configs) {
                UserDefaults.standard.set(encoded, forKey: "proxyConfigs")
            }
        } else {
            proxyConfigs = []
        }
        loadChains()
    }

    // Reads the secrets of the proxies the app is about to need.
    //
    // The keychain item of a proxy is read only when an enabled rule, a chain
    // those rules walk, the global mode or the local proxy server names that
    // proxy. A proxy whose password is only kept for another day is not read
    // at the start, so the keychain does not ask for it after a rebuild.
    @discardableResult
    private func ensureReferencedProxyCredentials() -> Bool {
        var needed: Set<String> = []
        if routeSettings.globalMode, routeSettings.globalProxyId != "DIRECT" {
            needed.insert(routeSettings.globalProxyId)
        }
        if case .proxy(let id) = localProxySettings.upstream {
            needed.insert(id)
        }
        for rule in localProxyRules() where rule.enabled {
            if let chainId = ProxyRuleEngine.chainId(from: rule.action),
               let chain = chains.first(where: { $0.id == chainId }) {
                needed.formUnion(chain.proxyIds)
            } else {
                needed.insert(rule.action)
            }
        }
        var loaded = false
        for index in proxyConfigs.indices
        where needed.contains(proxyConfigs[index].id) && proxyConfigs[index].password == nil {
            guard let ref = proxyConfigs[index].credentialRef, ref.isValid else { continue }
            do {
                if let secret = try credentialStore.password(for: ref) {
                    proxyConfigs[index].password = secret
                    loaded = true
                }
            } catch {
                // The connection will fail its authentication and say so;
                // nothing is written over the ref here.
            }
        }
        return loaded
    }

    // The password of a proxy for the editor: read from the keychain when the
    // list was loaded without the secrets, so saving the proxy does not clear
    // a secret the person did not touch.
    func proxyPasswordForEditing(id: String) -> String? {
        guard let index = proxyConfigs.firstIndex(where: { $0.id == id }) else { return nil }
        if let secret = proxyConfigs[index].password { return secret }
        guard let ref = proxyConfigs[index].credentialRef, ref.isValid else { return nil }
        do {
            guard let secret = try credentialStore.password(for: ref) else { return nil }
            proxyConfigs[index].password = secret
            return secret
        } catch {
            return nil
        }
    }

    // A proxy for the check button, with its secret read if the list did not
    // read it at the start.
    func proxyForChecking(_ config: ProxyConfig) -> ProxyConfig {
        if config.password != nil { return config }
        guard let ref = config.credentialRef, ref.isValid else { return config }
        do {
            guard let secret = try credentialStore.password(for: ref) else { return config }
            var out = config
            out.password = secret
            return out
        } catch {
            return config
        }
    }

    // the proxy chains: an ordered list of proxies a connection walks through
    @Published var chains: [ProxyChain] = []

    // the type of every proxy, by id, so a chain can be checked against it
    var proxyTypesById: [String: String] {
        var out: [String: String] = [:]
        for config in proxyConfigs { out[config.id] = config.type.lowercased() }
        return out
    }

    private func loadChains() {
        chains = ProxyChain.list(from: UserDefaults.standard.data(forKey: "chains"))
    }

    // MARK: - Profiles
    //
    // a profile bundles the proxy configs + rules. the live "proxyConfigs" and
    // "proxyRules" UserDefaults keys always hold the active profile so the rest
    // of the app and the extension keep reading them unchanged. switching just
    // snapshots the current profile and swaps in another one's data.

    private func profileConfigsKey(_ name: String) -> String { "profile.\(name).proxyConfigs" }
    private func profileRulesKey(_ name: String) -> String { "profile.\(name).proxyRules" }
    private func profileLoggingKey(_ name: String) -> String { "profile.\(name).trafficLoggingEnabled" }
    private func profileCloseKey(_ name: String) -> String { "profile.\(name).closeToMenuBar" }
    private func profileStartupKey(_ name: String) -> String { "profile.\(name).runAtStartup" }
    private func profileDNSKey(_ name: String) -> String { "profile.\(name).dnsEnabled" }
    private func profileDNSPolicyKey(_ name: String) -> String { "profile.\(name).dnsPolicy" }
    private func profileChainsKey(_ name: String) -> String { "profile.\(name).chains" }

    private func loadProfiles() {
        let d = UserDefaults.standard
        var names = d.stringArray(forKey: "profiles") ?? []
        if names.isEmpty {
            // The list of the profiles is not in the settings. The profiles
            // that are there are taken as the list, so that the name of a
            // profile and the rules of the person are not lost.
            //
            // It happened on the 10th of November 2026: the list was not in
            // the settings, the app made a profile called Default, and the
            // proxies and the rules of the person were written over with
            // nothing.
            names = profileNamesInTheSettings()
            if names.isEmpty {
                // first run, seed a Default profile from whatever is already stored
                names = ["Default"]
                d.set(names, forKey: "profiles")
                d.set("Default", forKey: "activeProfile")
                // the working keys are the ones of the profile that is made
                workingSetProfile = "Default"
                flushWorkingSet(to: "Default")
            } else {
                d.set(names, forKey: "profiles")
            }
        }
        profiles = names
        let stored = d.string(forKey: "activeProfile")
        if let stored = stored, names.contains(stored) {
            activeProfile = stored
        } else {
            // the profile that was active is not in the list any more: the
            // first one of the list takes its place, and not a new profile
            // that is made on the way
            activeProfile = names.first ?? "Default"
            d.set(activeProfile, forKey: "activeProfile")
        }
        // The working keys are the ones of the profile that is active.
        //
        // They are when they hold something. When they hold nothing and the
        // profile holds something, they are not: the profile was not loaded,
        // and empty working keys must not be written over the lists that are
        // there.
        let workingConfigs = d.data(forKey: "proxyConfigs")
        let workingRules = d.array(forKey: "proxyRules")
        let workingHasSomething = (workingConfigs?.isEmpty == false) || (workingRules?.isEmpty == false)
        let profileHasSomething = d.object(forKey: profileConfigsKey(activeProfile)) != nil
            || d.object(forKey: profileRulesKey(activeProfile)) != nil
        workingSetProfile = (workingHasSomething || !profileHasSomething) ? activeProfile : ""
    }

    // The lists of the active profile, when the working keys do not hold them.
    //
    // The working keys are a copy of the lists of the profile that is active.
    // When the copy is not there and the profile has its lists, the copy is
    // made again: the app works with the lists of the person and not with
    // nothing.
    private func restoreWorkingListsIfTheyAreMissing() {
        let d = UserDefaults.standard
        let workingConfigs = d.data(forKey: "proxyConfigs")
        let workingRules = d.array(forKey: "proxyRules")
        let workingHasSomething = (workingConfigs?.isEmpty == false) || (workingRules?.isEmpty == false)
        guard !workingHasSomething else { return }
        if let data = d.data(forKey: profileConfigsKey(activeProfile)), !data.isEmpty {
            d.set(data, forKey: "proxyConfigs")
        }
        if let rules = d.array(forKey: profileRulesKey(activeProfile)), !rules.isEmpty {
            d.set(rules, forKey: "proxyRules")
            // The list of the profile is the list the app works with now, so
            // the next generation begins: a window that read the list before
            // this must not write over it.
            theGenerationsOfTheRules.aListWasTakenIn()
        }
        if let chains = d.data(forKey: profileChainsKey(activeProfile)), !chains.isEmpty {
            d.set(chains, forKey: "chains")
        }
        workingSetProfile = activeProfile
    }

    // The names of the profiles that are in the settings.
    //
    // The name of a profile is in a key of the settings that begins with
    // "profile." and that has the name of the profile in it. The list of the
    // profiles is a key of its own, and it can be gone while the profiles are
    // there.
    private func profileNamesInTheSettings() -> [String] {
        let prefix = "profile."
        var names: [String] = []
        for key in UserDefaults.standard.dictionaryRepresentation().keys {
            guard key.hasPrefix(prefix) else { continue }
            let rest = key.dropFirst(prefix.count)
            guard let dot = rest.firstIndex(of: ".") else { continue }
            let name = String(rest[rest.startIndex..<dot])
            if !name.isEmpty && !names.contains(name) { names.append(name) }
        }
        return names.sorted()
    }

    // copy the live working keys into a profile's snapshot
    private func flushWorkingSet(to name: String) {
        let d = UserDefaults.standard
        // The lists are written back only into the profile they came from.
        //
        // The working keys are emptied when a profile that has no snapshot of
        // its own is loaded, and those empty keys must not be written over
        // the lists of a profile that has them: the proxies and the rules of
        // the person would be gone, and nothing would say why.
        if workingSetProfile == name {
            d.set(d.data(forKey: "proxyConfigs"), forKey: profileConfigsKey(name))
            d.set(d.array(forKey: "proxyRules") ?? [], forKey: profileRulesKey(name))
            d.set(d.data(forKey: "chains"), forKey: profileChainsKey(name))
        }
        d.set(isTrafficLoggingEnabled, forKey: profileLoggingKey(name))
        d.set(d.bool(forKey: "closeToMenuBar"), forKey: profileCloseKey(name))
        // a copy of the switch of the login, so that the profile carries it
        // when it is exported. The switch itself belongs to the app: see
        // loadWorkingSet.
        d.set(d.bool(forKey: "runAtStartup"), forKey: profileStartupKey(name))
        d.set(isDNSEnabled, forKey: profileDNSKey(name))
        d.set(d.data(forKey: "dnsPolicy"), forKey: profileDNSPolicyKey(name))
    }

    // The profile the working keys came from.
    //
    // The working keys are what the app works with, and they are written
    // back into the profile when the profile is left. They are written back
    // into the profile they came from and into no other.
    //
    // A build that starts with working keys that are not there - the profile
    // of the person is not in the settings any more - would write empty
    // lists over the lists that are there, and the proxies and the rules of
    // the person would be gone without a word.
    //
    // That is what happened on the 10th of November 2026: the list of the
    // profiles was not in the settings, the app made a profile called
    // Default, and the proxies and the rules of the person were written over
    // with nothing. They were found again in a snapshot of the disk.
    private var workingSetProfile: String = ""

    // load a profile's snapshot into the live working keys
    private func loadWorkingSet(from name: String) {
        let d = UserDefaults.standard
        // The profile is only the source of the working keys when it has a
        // snapshot of its own. A profile that was never used has none, and
        // then the working keys are not taken from it: they are emptied, and
        // the empty working keys are not written back into any profile.
        let hasConfigs = d.object(forKey: profileConfigsKey(name)) != nil
        let hasRules = d.object(forKey: profileRulesKey(name)) != nil
        workingSetProfile = (hasConfigs || hasRules) ? name : ""
        if let data = d.data(forKey: profileConfigsKey(name)) {
            d.set(data, forKey: "proxyConfigs")
        } else {
            d.removeObject(forKey: "proxyConfigs")
        }
        if let rules = d.array(forKey: profileRulesKey(name)) {
            d.set(rules, forKey: "proxyRules")
        } else {
            d.removeObject(forKey: "proxyRules")
        }
        // traffic logging is per profile, default on when the snapshot has none
        d.set(d.object(forKey: profileLoggingKey(name)) as? Bool ?? true, forKey: "trafficLoggingEnabled")
        // window-close behaviour is per profile too, default off
        d.set(d.object(forKey: profileCloseKey(name)) as? Bool ?? false, forKey: "closeToMenuBar")
        // Whether the app starts at the login is NOT per profile.
        //
        // The launch agent starts the app, and the app then loads the profile
        // that is active. The agent knows nothing about profiles, and a
        // profile cannot decide whether the app should be there at the login:
        // the profile that is active at the login may well be another one.
        //
        // So the switch belongs to the app, and a profile does not touch it.
        //
        // It used to be per profile, and that is the third reason the switch
        // never did anything: the profile that was active held the answer
        // from the day it was saved, every start of the app wrote that answer
        // over the switch, and the person who had just turned the switch on
        // found it off again the next morning.
        // DNS is on by default, also for profiles saved before the setting existed
        d.set(d.object(forKey: profileDNSKey(name)) as? Bool ?? true, forKey: "dnsEnabled")
        // the DNS policy is per profile too, a profile saved before the setting
        // existed keeps the default policy
        if let policyData = d.data(forKey: profileDNSPolicyKey(name)) {
            d.set(policyData, forKey: "dnsPolicy")
        } else {
            d.removeObject(forKey: "dnsPolicy")
        }
        // the chains are per profile too
        if let chainsData = d.data(forKey: profileChainsKey(name)) {
            d.set(chainsData, forKey: "chains")
        } else {
            d.removeObject(forKey: "chains")
        }
    }

    // reload in-memory state from the working keys and push it to the extension
    private func applyActiveProfile() {
        loadProxyConfig()
        loadTrafficLoggingSetting()
        loadDNSSetting()
        // window-close behaviour is read live from the key, only startup needs applying
        // The switch of the login belongs to the app and not to the profile,
        // so it is read from where the person set it and not from the profile
        // that is being loaded.
        LoginItem.applyToSystem(LoginItem.isEnabled)
        if tunnelSession != nil {
            // The rules of the profile are the ones that are running now, and
            // the person did not make this change in the rules window. So it
            // is a change of its own: it begins one, and it owns the mark of
            // the restart. A change that only carries the rules along would
            // not be allowed to ask for the restart while the window's change
            // is the one that is running.
            _ = ruleSyncBook.beginChange()
            deliverChangeToExtension()
            sendTrafficLoggingToExtension(isTrafficLoggingEnabled)
            sendDNSPolicyToExtension()
        }
        applyDNSProxy(from: "the profile")
        updatePollingState()
        // the rules of the new profile are the ones the agent has to wait for
        refreshUpstreamWaitFile()
    }

    // WP09: reload the active profile from the stored copy into the running
    // app (the control channel's --reload).
    func reloadActiveProfile() {
        applyActiveProfile()
    }

    func switchProfile(to name: String) {
        guard name != activeProfile, profiles.contains(name) else { return }
        flushWorkingSet(to: activeProfile)
        loadWorkingSet(from: name)
        activeProfile = name
        UserDefaults.standard.set(name, forKey: "activeProfile")
        // The list of the profile that is active now is the list the app
        // works with: the next generation begins, and a window that read the
        // list of the profile before must not write over this one - not even
        // when the two lists read the same, which they do when the person
        // switches back.
        theGenerationsOfTheRules.aListWasTakenIn()
        // The answer about the gateway was about the list of the profile
        // before, and it is not about the list of this one.
        theLastChangeOfTheRulesOfTheGateway = nil
        applyActiveProfile()
    }

    func createProfile(_ rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !profiles.contains(name) else { return }
        // new profiles start empty
        UserDefaults.standard.removeObject(forKey: profileConfigsKey(name))
        UserDefaults.standard.set([[String: Any]](), forKey: profileRulesKey(name))
        profiles.append(name)
        UserDefaults.standard.set(profiles, forKey: "profiles")
        switchProfile(to: name)
    }

    func renameProfile(_ old: String, to rawNew: String) {
        let new = rawNew.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty, profiles.contains(old), !profiles.contains(new) else { return }
        let d = UserDefaults.standard
        // make sure the active profile's snapshot is current before moving it
        if old == activeProfile { flushWorkingSet(to: old) }
        d.set(d.data(forKey: profileConfigsKey(old)), forKey: profileConfigsKey(new))
        d.set(d.array(forKey: profileRulesKey(old)), forKey: profileRulesKey(new))
        d.set(d.object(forKey: profileLoggingKey(old)), forKey: profileLoggingKey(new))
        d.set(d.object(forKey: profileCloseKey(old)), forKey: profileCloseKey(new))
        d.set(d.object(forKey: profileStartupKey(old)), forKey: profileStartupKey(new))
        d.set(d.object(forKey: profileDNSKey(old)), forKey: profileDNSKey(new))
        d.set(d.data(forKey: profileDNSPolicyKey(old)), forKey: profileDNSPolicyKey(new))
        d.set(d.data(forKey: profileChainsKey(old)), forKey: profileChainsKey(new))
        d.removeObject(forKey: profileConfigsKey(old))
        d.removeObject(forKey: profileRulesKey(old))
        d.removeObject(forKey: profileLoggingKey(old))
        d.removeObject(forKey: profileCloseKey(old))
        d.removeObject(forKey: profileStartupKey(old))
        d.removeObject(forKey: profileDNSKey(old))
        d.removeObject(forKey: profileDNSPolicyKey(old))
        d.removeObject(forKey: profileChainsKey(old))
        if let i = profiles.firstIndex(of: old) { profiles[i] = new }
        d.set(profiles, forKey: "profiles")
        if activeProfile == old {
            activeProfile = new
            d.set(new, forKey: "activeProfile")
        }
    }

    func deleteProfile(_ name: String) {
        guard profiles.count > 1, profiles.contains(name) else { return }
        // can't delete the one we're on, move to another first
        if name == activeProfile, let other = profiles.first(where: { $0 != name }) {
            switchProfile(to: other)
        }
        let d = UserDefaults.standard
        d.removeObject(forKey: profileConfigsKey(name))
        d.removeObject(forKey: profileRulesKey(name))
        d.removeObject(forKey: profileLoggingKey(name))
        d.removeObject(forKey: profileCloseKey(name))
        d.removeObject(forKey: profileStartupKey(name))
        d.removeObject(forKey: profileDNSKey(name))
        d.removeObject(forKey: profileDNSPolicyKey(name))
        d.removeObject(forKey: profileChainsKey(name))
        profiles.removeAll { $0 == name }
        d.set(profiles, forKey: "profiles")
    }

    // build a portable .pbprofile json for a profile: the canonical
    // schemaVersion 2 document of the frozen contract. It carries credential
    // references and never a plaintext password.
    func exportProfileData(_ name: String) -> Data? {
        guard profiles.contains(name) else { return nil }
        // make sure the active profile's snapshot reflects the latest edits
        if name == activeProfile { flushWorkingSet(to: name) }
        let d = UserDefaults.standard
        let configs: [ProxyConfig]
        if let data = d.data(forKey: profileConfigsKey(name)),
           let decoded = try? JSONDecoder().decode([ProxyConfig].self, from: data) {
            configs = decoded
        } else {
            configs = []
        }
        let rules = d.array(forKey: profileRulesKey(name)) as? [[String: Any]] ?? []
        let policy = (d.data(forKey: profileDNSPolicyKey(name))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? dnsPolicy.toDictionary()
        let stored = ProfileExchange.StoredProfile(
            name: name,
            proxyConfigs: configs,
            rules: rules,
            chains: ProxyChain.list(from: d.data(forKey: profileChainsKey(name))),
            dnsEnabled: d.object(forKey: profileDNSKey(name)) as? Bool ?? true,
            dnsPolicy: policy,
            trafficLoggingEnabled: d.object(forKey: profileLoggingKey(name)) as? Bool ?? true,
            closeToMenuBar: d.object(forKey: profileCloseKey(name)) as? Bool ?? false,
            runAtStartup: d.object(forKey: profileStartupKey(name)) as? Bool ?? false,
            routing: nil)
        return try? ProfileSchema.encode(ProfileExchange.document(from: stored))
    }

    // Optional passphrase-encrypted export: the redacted profile is encrypted
    // with AES-GCM and a PBKDF2-HMAC-SHA256 key.
    func exportEncryptedProfileData(_ name: String, passphrase: String) -> Data? {
        guard let plain = exportProfileData(name) else { return nil }
        return try? ProfileEncryption.encrypt(plain, passphrase: passphrase)
    }

    // create a new profile from a .pbprofile json, a Windows/Linux profile, a
    // schemaVersion 2 document or a Proxifier .ppx and switch to it. Existing
    // profiles are never changed: the profile always gets a new name.
    @discardableResult
    func importProfile(from data: Data, name: String? = nil, passphrase: String? = nil) -> Bool {
        var payload = data
        let wasEncrypted = ProfileEncryption.isEncrypted(data)
        if wasEncrypted {
            guard let passphrase = passphrase, !passphrase.isEmpty,
                  let decrypted = try? ProfileEncryption.decrypt(data, passphrase: passphrase) else {
                lastImportNotes = [L10n.t("The encrypted profile could not be read. Check the passphrase and try again.")]
                return false
            }
            payload = decrypted
        }
        var notes: [String] = []
        // a Proxifier profile is xml, not json: it is converted first
        if PPXImporter.looksLikePPX(payload) {
            guard let imported = PPXImporter.parse(payload, name: name ?? "Proxifier") else { return false }
            notes = imported.warnings
            guard let converted = try? JSONSerialization.data(withJSONObject: imported.profile) else { return false }
            payload = converted
        }
        let document: ProfileSchema.Document
        do {
            document = try ProfileExchange.decode(payload)
        } catch let error as ProfileExchangeError {
            lastImportNotes = [error.message]
            return false
        } catch {
            lastImportNotes = [L10n.t("The profile could not be read.")]
            return false
        }
        let imported = ProfileExchange.imported(from: document, credentialStore: credentialStore)
        notes.append(contentsOf: imported.notes)
        lastImportNotes = notes

        var base = imported.name.trimmingCharacters(in: .whitespaces)
        if base.isEmpty { base = "Imported" }
        let name = uniqueProfileName(base)

        let d = UserDefaults.standard
        // the records never carry a plaintext password: a legacy password was
        // moved to the credential store, a ref that did not resolve was dropped
        if let safe = ProxyCredentialVault.encode(imported.proxies) {
            d.set(safe, forKey: profileConfigsKey(name))
        } else {
            d.removeObject(forKey: profileConfigsKey(name))
        }
        d.set(imported.rules, forKey: profileRulesKey(name))
        d.set(imported.trafficLoggingEnabled, forKey: profileLoggingKey(name))
        d.set(imported.closeToMenuBar, forKey: profileCloseKey(name))
        d.set(imported.runAtStartup, forKey: profileStartupKey(name))
        d.set(imported.dnsEnabled, forKey: profileDNSKey(name))
        // the policy travels with the profile, a profile without one keeps the default
        if let policyDict = imported.dnsPolicy,
           let policyData = try? JSONSerialization.data(withJSONObject: policyDict) {
            d.set(policyData, forKey: profileDNSPolicyKey(name))
        } else {
            d.removeObject(forKey: profileDNSPolicyKey(name))
        }
        // the chains travel with the profile in the current shape
        if let chainsData = try? JSONEncoder().encode(imported.chains) {
            d.set(chainsData, forKey: profileChainsKey(name))
        }

        profiles.append(name)
        d.set(profiles, forKey: "profiles")
        switchProfile(to: name)
        return true
    }

    private func uniqueProfileName(_ base: String) -> String {
        if !profiles.contains(base) { return base }
        var i = 2
        while profiles.contains("\(base) (\(i))") { i += 1 }
        return "\(base) (\(i))"
    }

    private func saveProxyConfigs() {
        var configs = proxyConfigs
        for i in configs.indices where configs[i].password != nil {
            _ = ProxyCredentialVault.store(&configs[i], store: credentialStore)
        }
        proxyConfigs = configs
        if let data = ProxyCredentialVault.encode(configs) {
            UserDefaults.standard.set(data, forKey: "proxyConfigs")
        }
        refreshUpstreamWaitFile()
    }

    func addProxyConfig(_ config: ProxyConfig) {
        var newConfig = config
        _ = ProxyCredentialVault.store(&newConfig, store: credentialStore)
        proxyConfigs.append(newConfig)
        saveProxyConfigs()
        deliverChangeToExtension()
    }

    func updateProxyConfig(_ config: ProxyConfig) {
        guard let index = proxyConfigs.firstIndex(where: { $0.id == config.id }) else { return }
        let old = proxyConfigs[index]
        var updated = config
        if updated.password == nil || updated.password?.isEmpty == true {
            // The password was cleared: the Keychain item goes with it.
            if updated.credentialRef == nil || !(updated.credentialRef?.isValid ?? false) {
                updated.credentialRef = old.credentialRef
            }
            ProxyCredentialVault.clear(&updated, store: credentialStore)
        } else {
            if updated.credentialRef == nil || !(updated.credentialRef?.isValid ?? false) {
                updated.credentialRef = old.credentialRef
            }
            _ = ProxyCredentialVault.store(&updated, store: credentialStore)
            if let oldRef = old.credentialRef, let newRef = updated.credentialRef,
               oldRef.isValid, newRef.isValid, oldRef != newRef {
                try? credentialStore.remove(oldRef)
            }
        }
        proxyConfigs[index] = updated
        saveProxyConfigs()
        deliverChangeToExtension()
    }

    // MARK: - Proxy chains

    private func saveChains() {
        if let data = try? JSONEncoder().encode(chains) {
            UserDefaults.standard.set(data, forKey: "chains")
        }
    }

    func addChain(_ chain: ProxyChain) {
        chains.append(chain)
        saveChains()
        pushChainsToExtension()
    }

    func updateChain(_ chain: ProxyChain) {
        if let index = chains.firstIndex(where: { $0.id == chain.id }) {
            let previous = chains[index]
            chains[index] = chain
            // what the extension knew about the health of the old policy does
            // not belong to the new one
            if previous.policy != chain.policy {
                clearChainHealth(of: Array(Set(previous.proxyIds + chain.proxyIds)))
            }
            saveChains()
            pushChainsToExtension()
        }
    }

    // The last probe of these proxies is forgotten: the health shown next to
    // the chain is the health of the policy that is set now.
    private func clearChainHealth(of proxyIds: [String]) {
        for id in proxyIds {
            let key = "the proxy \(id)"
            chainHealth.removeValue(forKey: key)
            chainHealthLatency.removeValue(forKey: key)
            chainHealthProbedAt.removeValue(forKey: key)
        }
    }

    // a chain that is removed leaves the rules that used it on DIRECT, so they
    // do not silently go direct anyway
    func removeChain(_ chain: ProxyChain) {
        if var saved = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] {
            var changed = false
            for i in saved.indices where (saved[i]["action"] as? String) == chain.action {
                saved[i]["action"] = "DIRECT"
                changed = true
            }
            if changed {
                UserDefaults.standard.set(saved, forKey: "proxyRules")
                // The list the app works with is another list now, so the
                // next generation begins: a window that read the list before
                // must not write over this one.
                theGenerationsOfTheRules.aListWasTakenIn()
                // The answer about the gateway was about the list before.
                theLastChangeOfTheRulesOfTheGateway = nil
                // The list of the rules changed, and it changed without the
                // rules window: the rules that used the chain are on DIRECT
                // now. So this is a change of its own, and the list that is
                // running has to be the new one.
                _ = ruleSyncBook.beginChange()
                deliverChangeToExtension()
            }
        }
        chains.removeAll { $0.id == chain.id }
        clearChainHealth(of: chain.proxyIds)
        saveChains()
        pushChainsToExtension()
    }

    // how many rules point at this chain
    func rulesUsingChain(id: String) -> Int {
        let saved = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
        return saved.filter { ($0["action"] as? String) == ProxyChain.actionPrefix + id }.count
    }

    private func pushChainsToExtension() {
        deliverChangeToExtension()
    }

    // WP10b: asks the window for the credentials of a proxy that needs them.
    // The request is handed to the prompt bridge and the answer comes back
    // through the completion; neither side blocks the window.
    func askForProxyCredentials(_ request: ProxyAuthPromptRequest,
                                completion: @escaping (ProxyAuthPromptResult) -> Void) {
        proxyAuthPrompts.request(request) { [weak self] result in
            DispatchQueue.main.async {
                if self?.pendingProxyAuthPrompt?.id == request.id {
                    self?.pendingProxyAuthPrompt = nil
                }
                completion(result)
            }
        }
    }

    // The answer of the prompt window.
    func resolveProxyAuthPrompt(_ result: ProxyAuthPromptResult) {
        guard let pending = pendingProxyAuthPrompt else { return }
        pendingProxyAuthPrompt = nil
        proxyAuthPrompts.resolve(id: pending.id, result: result)
    }

    func rulesUsingProxy(id: String) -> Int {
        let saved = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
        return saved.filter { ($0["action"] as? String) == id }.count
    }

    func removeProxyConfig(_ config: ProxyConfig) {
        // reset any rules pointing to this config to DIRECT so they don't silently go direct anyway
        if var saved = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] {
            var changed = false
            for i in saved.indices where (saved[i]["action"] as? String) == config.id {
                saved[i]["action"] = "DIRECT"
                changed = true
            }
            if changed {
                UserDefaults.standard.set(saved, forKey: "proxyRules")
                // The list the app works with is another list now, so the
                // next generation begins: a window that read the list before
                // must not write over this one.
                theGenerationsOfTheRules.aListWasTakenIn()
                // The answer about the gateway was about the list before.
                theLastChangeOfTheRulesOfTheGateway = nil
                // The list of the rules changed, and it changed without the
                // rules window: the rules that used the proxy are on DIRECT
                // now. So this is a change of its own, and the list that is
                // running has to be the new one.
                _ = ruleSyncBook.beginChange()
                deliverChangeToExtension()
            }
        }
        if var stored = proxyConfigs.first(where: { $0.id == config.id }) {
            ProxyCredentialVault.clear(&stored, store: credentialStore)
        }
        proxyConfigs.removeAll { $0.id == config.id }
        saveProxyConfigs()
        deliverChangeToExtension()
    }
    
    private func installAndStartProxy() {
        // The order of the start is written down, so that it can be seen
        // afterwards. The log of the agent and the log of the app are the
        // same file: the agent starts the app at the login, and what the
        // person sees in it is when the app was there and when the traffic
        // of the machine was taken over.
        AppLog.write("the proxy is starting")
        UpstreamWait.appendLoginLog("the proxy is starting")
        // The extension is asked for on every start, as it always was.
        //
        // An earlier version of this file skipped the request when the build
        // has no team id, on the ground that macOS does not validate the
        // restricted entitlements of an ad-hoc signature. That was measured
        // with a small program of its own, and it was the wrong measurement:
        // the program did not carry the entitlements of the app, so the
        // system refused the program and not the extension. The extension of
        // the app itself does run on this machine - the unified log of the
        // 8th of November shows it working, asking for its container every
        // few seconds and answering the app.
        //
        // So the request is made, and the app says what it knows about its
        // own signature instead of deciding for the system.
        //
        // Except when the extension of this build is already in the system.
        //
        //   Asking for it again does not update the record that is already
        //   there: macOS makes a new one, under a new folder in
        //   /Library/SystemExtensions, and the old one is marked "terminated
        //   waiting to uninstall on reboot". The records pile up, and the
        //   network configuration of the app - which carries the signature of
        //   the extension of the day it was written - can end up bound to a
        //   record that is on its way out. macOS then says "the VPN app used
        //   by this configuration is not installed" and nothing is proxied,
        //   while the window shows no reason for it.
        //
        //   So the app looks at what the system has first, and asks for the
        //   extension only when it is not there.
        //
        // Stop our own tunnel first so macOS replaces the running extension binary with
        // the newly installed one instead of reusing the old cached process. Only the
        // configurations this app wrote are touched: another app's tunnel (the upstream
        // release, the user's own Proxifier) must keep running.
        NETransparentProxyManager.loadAllFromPreferences { [weak self] managers, error in
            guard let self = self else { return }

            let ours = NetworkConfigOwner.ourManagers(managers ?? [])
            if let existing = ours.first,
               let session = existing.connection as? NETunnelProviderSession,
               session.status != .disconnected && session.status != .invalid {
                session.stopTunnel()
                // Brief pause to let the old extension fully terminate
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    self.requestExtensionIfNeeded()
                }
            } else {
                self.requestExtensionIfNeeded()
            }
        }
    }

    // Asks the system for the extension, but only when it is not there.
    //
    // The question is asked first, and it is a question that changes nothing:
    // the properties request only reads what the system has. Asking for the
    // extension itself is what makes a new record, and with the developer
    // mode of the system turned on it does so on every start of the app.
    //
    // When the system cannot answer, the extension is asked for as it always
    // was: asking for an extension that is already there costs a record that
    // macOS cleans up, while not asking for one that is missing costs the
    // proxy.
    private func requestExtensionIfNeeded() {
        InstalledExtension.query { [weak self] information in
            guard let self = self else { return }

            // The records that are on their way out are left alone.
            //
            // Taking them out of the system takes the record that is in use
            // with them - the tool of the system cannot take out one record of
            // a bundle id, only all of them - and macOS takes the network
            // configuration of the app away with the extension it points at.
            // Doing that on every start of the app would be a new record and a
            // new configuration every time, which is the pile-up this is all
            // about. The records that are on their way out go at the next
            // restart of the machine, and they do no harm until then: the
            // tunnel is bound to the record that is in use.
            //
            // They are taken out only when the tunnel is broken because of
            // them, and then the extension is installed again and the
            // configuration is written again right after. That is the repair
            // path, and it is the only place where the records are touched.
            if !InstalledExtension.needsActivationRequest(isCurrent: information.isCurrent,
                                                     hasStaleRecord: information.hasStaleRecord,
                                                     didCleanUp: false) {
                self.addLog("INFO", L10n.t("The system extension of this build is already installed. macOS is not asked for it again."))
                // The extension is there and it is this build's, so the tunnel
                // can go up right away.
                //
                // And the app knows that the extension of this build is in
                // the system, which is what the DNS proxy waits for. Without
                // this the DNS proxy is never written at all: the switch of
                // the proxy opens only in the branch where macOS was asked
                // to install the extension, and that branch is not taken when
                // the extension is already there - which is the case of every
                // start after the first one.
                //
                // The result was a machine whose traffic was proxied and
                // whose names were not known: the provider of the DNS never
                // started, the entry of ProxiRoute DNS was not in the
                // settings of the system, and every rule that names a host
                // missed.
                self.extensionReady = true
                self.startProxy()
                self.applyDNSProxy(from: "the extension")
                return
            }
            // The extension that is in the system is not the one of this build,
            // or there is none. Which one it is, is worth saying out loud: the
            // reason a new build takes the place of an old one is the thing
            // that was missing for a long time - the app looked at the system,
            // saw a record that was in use, and took it for its own.
            if let installed = information.installedVersion,
               let build = information.thisBuildVersion,
               installed != build {
                self.addLog("INFO", L10n.f("The system extension that is in use is version %@ and this build carries version %@. macOS is asked for the one of this build.",
                                           installed, build))
            }
            self.submitExtensionActivationRequest()
        }
    }
    
    private func submitExtensionActivationRequest() {
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: extensionIdentifier,
            queue: .main
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }
    
    // Writes this app's network configuration. Only the configurations this app wrote
    // are reused or changed: the other ones in the list belong to other builds of
    // ProxiRoute and to other proxy apps; taking them over would switch the user's
    // own proxy off.
    private func ensureNetworkConfiguration(completion: ((NETransparentProxyManager) -> Void)? = nil) {
        startNetworkConfigurationWatch()
        NETransparentProxyManager.loadAllFromPreferences { [weak self] managers, error in
            guard let self = self else { return }
            self.stopNetworkConfigurationWatch()

            if let error = error {
                self.addLog("ERROR", L10n.f("Failed to load managers: %@", error.localizedDescription))
                // The start did not go out: the tunnel is not coming up any
                // more, and the person may ask for it again.
                DispatchQueue.main.async { self.theTunnelThatIsComingUp.theTunnelIsNotComingUpAnyMore() }
                return
            }

            let ours = NetworkConfigOwner.ourManagers(managers ?? [])
            if ours.count > 1 {
                // More than one configuration of this app is in the system: an
                // earlier build wrote one under a different app bundle id and it
                // was never removed. The one that belongs to an app that is not
                // installed can never start, and macOS shows them all with the
                // same name, so the person cannot tell which one is in use. All
                // of them go and one new one is written.
                self.addLog("INFO", L10n.f("Found %@ saved network configurations of this app. Removing the old ones and writing a single new one.", "\(ours.count)"))
                NetworkConfigOwner.clearAll(ours) {
                    self.writeNetworkConfiguration(completion: completion)
                }
                return
            }
            self.writeNetworkConfiguration(managers: ours, completion: completion)
        }
    }

    // The network extension APIs of macOS answer an app that is signed by a
    // developer. An ad-hoc build gets no answer at all: the call is made, the
    // callback is never called, and the window sits there looking ready while
    // nothing is proxied and nothing says why.
    //
    // So the answer is waited for. When it does not come, the reason is said
    // out loud instead of leaving the person with a window that looks fine.
    private func startNetworkConfigurationWatch() {
        stopNetworkConfigurationWatch()
        networkConfigurationWatch = Timer.scheduledTimer(
            withTimeInterval: networkConfigurationTimeout,
            repeats: false
        ) { [weak self] _ in
            guard let self = self else { return }
            self.networkConfigurationWatch = nil
            self.reportSilentNetworkExtension()
        }
    }

    private func stopNetworkConfigurationWatch() {
        networkConfigurationWatch?.invalidate()
        networkConfigurationWatch = nil
    }

    // macOS did not answer at all.
    //
    // The usual reason is the signature: the network extension APIs of macOS
    // only answer an app that has a team id, and an ad-hoc build has none.
    // The app says which one it is, because the two need different things.
    private func reportSilentNetworkExtension() {
        let team = ExtensionDiagnosis.teamIdentifier()
        if !ExtensionDiagnosis.hasTeamIdentifier(team) {
            reportUnsignedBuild()
            return
        }
        extensionProblem = L10n.t("macOS did not answer when the tunnel configuration was read. Nothing is proxied until it does. The tunnel is usually started again by opening the app once more.")
        extensionProblemDetails = L10n.t("This is not the ordinary case: the app is signed by a developer, so macOS answers the network extension APIs of such an app. If it keeps happening, the system is busy, or another build of ProxiRoute is bound to the tunnel - the activity log says which one answered.")
        extensionProblemAction = .none
        extensionProblemIsStanding = false
        addLog("ERROR", L10n.t("macOS did not answer the request for the tunnel configuration within 12 seconds. The tunnel was not started, and no traffic is proxied."))
    }

    private func writeNetworkConfiguration(managers: [NETransparentProxyManager] = [], completion: ((NETransparentProxyManager) -> Void)? = nil) {
        let manager = managers.first ?? NETransparentProxyManager()
        manager.localizedDescription = NetworkConfigOwner.configDescription
        manager.isEnabled = true

        let providerProtocol = NETunnelProviderProtocol()
        providerProtocol.providerBundleIdentifier = self.extensionIdentifier
        providerProtocol.serverAddress = "ProxiRoute"
        NetworkConfigOwner.mark(providerProtocol)
        manager.protocolConfiguration = providerProtocol

        manager.saveToPreferences { saveError in
            DispatchQueue.main.async {
                if let saveError = saveError {
                    self.addLog("ERROR", L10n.f("Failed to save preferences: %@", saveError.localizedDescription))
                    return
                }
                completion?(manager)
            }
        }
    }
    
    // The rules and the proxy list, in the shape the extension reads them.
    private func tunnelStartOptions() -> [String: Any]? {
        ensureReferencedProxyCredentials()
        let proxies: [[String: Any]] = proxyConfigs.map { config in
            var dict: [String: Any] = [
                "id": config.id,
                "proxyType": config.type,
                "proxyHost": config.host,
                "proxyPort": config.port,
                "sendDomainToProxy": config.sendDomain,
                "sendAppIdToProxy": config.sendAppId
            ]
            if let u = config.username { dict["proxyUsername"] = u }
            if let p = config.password { dict["proxyPassword"] = p }
            // WP10a: the TLS shape travels with an https proxy.
            if config.type.lowercased() == "https" {
                dict["tls"] = (config.tls ?? ProfileSchema.ProxyTLS()).wireObject
            }
            // WP10b: the authentication method travels with the proxy.
            if let auth = config.auth { dict["auth"] = auth.wireObject }
            if let label = config.authLabel { dict["authLabel"] = label }
            return dict
        }
        let chains: [[String: Any]] = chains.map { $0.wireObject() }
        let rules = effectiveRulesForExtension()
        var payload: [String: Any] = [
            "version": 1,
            "proxies": proxies,
            "chains": chains,
            "rules": RuleManager.rulePayload(rules)
        ]
        // the DNS policy as well: the rules that name a host need the map that the
        // DNS proxy builds with it, and the policy is what tells the DNS proxy how
        let policy = dnsPolicy.toDictionary()
        if !policy.isEmpty { payload["dnsPolicy"] = policy }
        // the switches above the rules. they go with the configuration, because
        // a tunnel that is set up by the system (and not by a message from the
        // app) has to know them too
        payload["routeOptions"] = routeOptionsInEffect.toDictionary()
        // WP12: the loopback bridge the extension can reach when the provider
        // channel is shut by the ad-hoc signature. The port and token are for
        // this app session and are never written to disk.
        if let bridge = trafficDumpBridge.startIfNeeded() {
            payload["trafficDumpBridge"] = bridge.wire
        }
        // The level of the log goes with the configuration of the tunnel.
        //
        // It cannot be sent as a message: a build that is not signed by a
        // developer gets no message through to its own extension, and the
        // level of the log has to work there as well.
        var options: [String: Any] = ["proxiroute": payload]
        options["logLevel"] = logLevel.name
        return options
    }

    // The identity of the list of rules of the preferences of now.
    //
    // It is the list of the preferences, in the shape the extension reads it,
    // and the identity is made of it in the same way as everywhere else: see
    // rememberTheListThatHasToBeRunning(), which asks the extension about
    // this very list.
    private func identityOfTheListOfThePreferences() -> String {
        let rules = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
        return RuleListIdentity.identity(of: RuleManager.rulePayload(rules))
    }

    // The identity of the list of rules that goes in with the options of a
    // start of the tunnel.
    //
    // It is read out of the options themselves, and not out of the
    // preferences: it has to be the identity of the list that went in with
    // this start, and not the identity of a list that is somewhere else. A
    // list that was saved between the ask for the start and the tunnel being
    // up is another list, and the tunnel of the start carries the one of the
    // options.
    private func identityOfTheListThatGoesIn(with options: [String: Any]?) -> String? {
        guard let options,
              let payload = options["proxiroute"] as? [String: Any],
              let rules = payload["rules"] as? [[String: Any]] else { return nil }
        return RuleListIdentity.identity(of: rules)
    }

    // Starts the proxy.
    //
    // The traffic of this machine is taken over, and everything that is taken
    // over goes to the upstream proxies of the rules. When one of those runs
    // on this machine - Clash Meta on 127.0.0.1, for example - and is not
    // ready yet, every connection of the machine would go to a port that
    // nothing answers on, and the machine would be without a network.
    //
    // So the start waits for the upstream. The wait has a limit: an upstream
    // that never comes is not a reason to never start, and a person has to be
    // able to use the proxy without it.
    //
    // macOS starts all the login items at the same moment, so the order in
    // which the app and the upstream come up cannot be set anywhere. Waiting
    // is the way out of it.
    /// Starts the tunnel.
    ///
    /// - Parameter isARestart: the start is part of the restart of a tunnel
    ///   that was already running. The mark of a tunnel that the person
    ///   stopped by hand is not taken away then: the person may have stopped
    ///   it while the restart was on its way, and the tunnel is not started
    ///   again behind their back.
    func startProxy(isARestart: Bool = false) {
        // The tunnel of the app is coming up: the app is asking the system for
        // it, and it has not come up yet.
        //
        // The mark is set here, before the asking: the asking is in more than
        // one step - the preferences are loaded first, and the attempt is
        // begun in the answer of that - and in the window between the asking
        // of the start and the moment the attempt is begun, a second asking
        // of the person would ask for a second start of the tunnel.
        theTunnelThatIsComingUp.aStartIsOnItsWayNow(
            until: Date().addingTimeInterval(TheTunnelThatIsComingUp.theLimitOfTheStart))
        // The tunnel is wanted again, so the keeper must not fight the start
        // that is done here.
        tunnelStopRequested = false
        // The mark of a stop by hand is taken away only when the start is not
        // part of a restart: a restart that is on its way does not take it
        // away, so the person who stopped the tunnel in the meantime is not
        // overruled.
        manualStop.wantedAgain(isARestart: isARestart)
        let endpoints = localUpstreamEndpoints()
        guard !endpoints.isEmpty else {
            startProxyNow()
            return
        }

        waitingForUpstream = true
        addLog("INFO", L10n.f("Waiting for the upstream proxy %@", endpoints.map(\.text).joined(separator: ", ")))

        UpstreamReadiness.wait(for: endpoints, timeout: upstreamWaitTimeout, onReady: { endpoint in
            DispatchQueue.main.async {
                self.addLog("INFO", L10n.f("The upstream proxy %@ is ready", endpoint.text))
            }
        }, completion: { missing in
            DispatchQueue.main.async {
                self.waitingForUpstream = false
                if !missing.isEmpty {
                    self.addLog("WARN", L10n.f("The upstream proxy %@ did not answer. The proxy starts anyway", missing.map(\.text).joined(separator: ", ")))
                }
                self.startProxyNow()
            }
        })
    }

    private func startProxyNow() {
        ensureNetworkConfiguration { manager in
            self.addLog("INFO", L10n.t("Configuration saved"))
            AppLog.write("rule sync restart: the configuration is saved, the tunnel is started")
            self.reloadAndStartTunnel(manager: manager)
        }
    }

    // How long the start waits for an upstream of this machine, in seconds.
    //
    // Clash Meta is up in a second or two, so the wait is over long before the
    // limit - the limit is there for an upstream that never comes.
    private let upstreamWaitTimeout: TimeInterval = 20

    // The upstream proxies of the rules that run on this machine.
    //
    // Only the proxies that a rule really uses are looked at: a proxy that is
    // in the list but in no rule carries no traffic, and waiting for it would
    // hold the start of the proxy for nothing.
    //
    // The list is in the order of how much each one of them carries. The
    // start of the proxy waits for the first one - the one that the most
    // rules use - and not for all of them: a proxy that carries three rules
    // out of twenty-six must not hold up the whole proxy because it is not up
    // yet. That is what makes the proxy come up right behind the upstream
    // that carries the traffic, instead of behind the slowest one of them.
    func localUpstreamEndpoints() -> [UpstreamEndpoint] {
        let saved = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
        // how many rules use every proxy
        var counts: [String: Int] = [:]
        for rule in saved {
            guard (rule["enabled"] as? Bool) ?? true else { continue }
            let action = rule["action"] as? String ?? ""
            guard !action.isEmpty, action != "DIRECT" else { continue }
            // a rule that names a chain uses every proxy of that chain
            if action.hasPrefix(ProxyChain.actionPrefix) {
                let chainId = String(action.dropFirst(ProxyChain.actionPrefix.count))
                if let chain = chains.first(where: { $0.id == chainId }) {
                    for id in chain.proxyIds { counts[id, default: 0] += 1 }
                }
                continue
            }
            counts[action, default: 0] += 1
        }
        let used = Set(counts.keys)

        var usage: [(endpoint: UpstreamEndpoint, rules: Int)] = []
        for config in proxyConfigs where used.contains(config.id) {
            usage.append((endpoint: UpstreamEndpoint(host: config.host, port: config.port),
                          rules: counts[config.id] ?? 0))
        }
        // no rule at all: every proxy of the list is a candidate
        if used.isEmpty {
            for config in proxyConfigs {
                usage.append((endpoint: UpstreamEndpoint(host: config.host, port: config.port), rules: 0))
            }
        }
        return UpstreamWait.orderedLocalEndpoints(usage)
    }

    // Writes down what the launch agent has to wait for.
    //
    // The agent of the next login has to wait for the upstream of then and
    // not for the one of today, so the list is written every time the proxies
    // or the rules change.
    func refreshUpstreamWaitFile() {
        guard LaunchOrderAgent.isEnabled || LaunchOrderAgent.isInstalled else { return }
        LaunchOrderAgent.writeWaitFile(for: localUpstreamEndpoints())
    }

    // makes the system DNS proxy entry match the profile's Enable DNS setting. on: the extension sees
    // the dns answers and can build the ip -> name map used by host name rules and "send hostname".
    // off: the entry is switched off so macOS sends dns the normal way and another tool can use the
    // one dns proxy slot macOS has. only our own entry is ever changed.
    //
    // The entry is written again on every start, even when it already says what we want.
    // macOS records the code signature of the extension in the saved configuration, and an
    // ad-hoc build gets a new signature every time it is made. A configuration that still
    // points at an older build is ignored by the system: the dns proxy provider is never
    // started, the ip -> name map stays empty, and every host name rule misses.
    func applyDNSProxy(attempt: Int = 0, from whereFrom: String = "the write") {
        guard extensionReady else { return }
        // The DNS proxy is a provider of its own and not a part of the tunnel:
        // it answers the queries of the system and remembers which name belongs
        // to which address.
        //
        // The running mode does not decide it. The map it builds is needed the
        // moment the traffic of this machine is proxied, and the proxy server
        // uses it as well, so it is of use in every mode - and the person asked
        // for it with a switch of its own. The switch decides, the mode does
        // not.
        //
        // The hold of the fallback decides with it: when the machine could not
        // get an answer for a name, the entry is turned off for a while, and
        // the switch of the person says that the dns is wanted - the program
        // turned the entry off for a moment, and it turns it on again by
        // itself.
        //
        // What the entry has to be is decided when it is written, and not when
        // the entry was read: the reading of the entry can take a second
        // while the system is busy, and in that second the provider can go
        // away and the app can decide that the entry goes off.
        // See whatTheDNSEntryHasToBe().
        //
        // The entry can be turned off by the system at any time, and it is
        // watched for as long as the person wants it.
        //
        // The hold of the fallback does not stop the watching. The entry has
        // to be there when the way out is tried again, and the system can take
        // the whole configuration away at any time - what the hold decides is
        // what is written, not whether the entry is looked at.
        if isDNSEnabled {
            startDNSCheckTimer()
        } else {
            stopDNSCheckTimer()
        }
        let manager = NEDNSProxyManager.shared()
        // The system does not always answer about the dns proxy entry, and when
        // it does not, the entry has to be written anyway: writing it does not
        // need the answer.
        //
        // That is not a theory. On this machine the entry was taken away on the
        // 23rd of November 2026 and the system stopped answering about it: the
        // entry was never written again, the hold of the fallback kept the
        // door closed from the outside, and the machine walked in plain text
        // until the app was started again by hand.
        // One write of the entry at a time.
        //
        // The read comes before the write, and the write is what the system
        // refuses when another write has changed the configuration in
        // between. So the gate is taken before the reading of the entry: a
        // request that comes while a write is on its way does not even read
        // the entry, it is written down and it is written after.
        guard self.takeTheGateOfTheWrite(attempt: attempt) else { return }
        let answered = DNSAnswered()
        let readStartedAt = Date()
        manager.loadFromPreferences { [weak self] loadError in
            guard let self = self else { return }
            // The state of the entry is taken out of the object of the system
            // at the moment the answer of the system lands.
            //
            // The object of the system is one object, and every read of the
            // app fills it and every write of the app changes it: it was
            // measured on the twenty seventh of November 2026 on this machine
            // that two NEDNSProxyManager.shared() are one object, and that a
            // NEDNSProxyManager() that the app makes itself is that same
            // object too. So the state has to be taken while it is the state
            // that this read found, and it has to be given the number of the
            // writes of the entry that have landed by then.
            //
            // It is taken here and not where the decision is taken, because
            // the instrument can hold the answer back for six seconds after
            // this, and a write of the entry can land in between.
            let theStateOfTheEntry = self.theBookOfTheEntry.theStateOfTheEntry(
                isOurs: manager.providerProtocol?.providerBundleIdentifier == self.extensionIdentifier,
                isOn: manager.isEnabled)
            // The instrument of the two halves of one write: the answer of
            // the system is held back, so that the write that does not wait
            // for it is in the air when the answer comes.
            let held = DNSAnswerInstrument.howLongTheAnswerIsHeld()
            if held > 0 {
                AppLog.write("the answer about the dns proxy entry is held back by the instrument: \(held) ms")
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(held) / 1000) {
                    self.theAnswerAboutTheEntry(answered: answered, manager: manager, loadError: loadError,
                                                attempt: attempt, from: whereFrom, readStartedAt: readStartedAt,
                                                theStateOfTheEntry: theStateOfTheEntry)
                }
                return
            }
            self.theAnswerAboutTheEntry(answered: answered, manager: manager, loadError: loadError,
                                        attempt: attempt, from: whereFrom, readStartedAt: readStartedAt,
                                        theStateOfTheEntry: theStateOfTheEntry)
        }
        // The system did not answer in five seconds. The entry is written
        // anyway.
        //
        // Writing the entry does not need the answer of the system: the entry
        // is written, and the system is told what it is. The read is only
        // needed to know what is there, and when the system does not answer
        // there is nothing to know - the entry has to be written all the same,
        // because an entry that is not there is a machine without a way out to
        // the names.
        //
        // The five seconds are a number that was measured: the system answers
        // the question about the entry in 0 to 9 milliseconds when it is not
        // busy, and it was seen to take from 12 to 86 seconds when it was
        // changing the configuration of the proxy. Five seconds is long enough
        // for the answer of a system that is not busy, and short enough that
        // the machine does not wait for a system that is.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard !answered.value else { return }
            AppLog.write("the system did not answer about the dns proxy entry in five seconds: the entry is written without asking", level: "WARN")
            self.addLog("WARN", L10n.t("The system did not answer about the DNS proxy entry. It is written again without asking."))
            // The instrument of the two halves of one write: the gap
            // between the two halves is kept open, so that the answer of
            // the system can land inside it.
            let gap = DNSAnswerInstrument.howLongTheGapIsKeptOpen()
            if gap > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(gap) / 1000) {
                    self.theFallbackWritesTheEntry(answered: answered, manager: manager, attempt: attempt, from: whereFrom)
                }
                return
            }
            self.theFallbackWritesTheEntry(answered: answered, manager: manager, attempt: attempt, from: whereFrom)
        }
    }

    // The answer of the system about the entry of the dns proxy has come.
    //
    // This is the second half of one write: the read of the entry is the
    // first half of it, and the write that does not wait for the answer of
    // the system is the other half of the same write. One of them writes
    // the entry, and the other one does not.
    private func theAnswerAboutTheEntry(answered: DNSAnswered, manager: NEDNSProxyManager,
                                        loadError: Error?, attempt: Int, from whereFrom: String,
                                        readStartedAt: Date, theStateOfTheEntry: DNSEntryState) {
        answered.value = true
        // The read says who asked for it, and not only that it was on
        // the way of a write: the read is the first half of a write, and
        // the second half of a write that is already on its way is a
        // write that is refused with "configuration is stale".
        //
        // It was measured on the twenty seventh of November 2026: the
        // read of the rewrite and the read of the provider came three
        // milliseconds apart, and the two writes that followed them
        // carried two different decisions.
        self.noteTheTimeOfTheEntry(from: whereFrom, startedAt: readStartedAt, error: loadError)
        // The entry was written without waiting for the answer of the
        // system, and the answer came after that.
        //
        // The answer is still worth having, and it is written down above:
        // it says how long the system took, and that is the question of
        // the round.
        //
        // The state of the entry is worth having too: it says whether the
        // entry is already what it should be. Writing it again when it is
        // would write the same thing a second time, and the system would
        // change the configuration of the proxy all over again: the
        // provider would be stopped and started once more, and the machine
        // would be without its way out to the names for those seconds - and
        // the tunnel would go down with it.
        //
        // The claim of the write.
        //
        // The half that does not wait for the answer of the system can take
        // the claim first: it asks for it at the five seconds, and the
        // answer of the system can come later than that. It was measured on
        // this machine on the twenty seventh of November 2026: with the
        // answer of the system held back, that half claimed the write in
        // twelve attempts out of twelve.
        //
        // The claim says that one of the two halves writes the entry. It
        // does not say that the decision of the half that comes afterwards
        // is thrown away: this half has read the entry of the system.
        //
        // But the state it has read is not always the state of the entry
        // after the write that was made without asking. That write landed
        // after this read, and it changed the entry. And the object of the
        // system is one object, which every read of the app fills and every
        // write of the app changes, so what is in it is the state of the
        // last one that landed - and not the state of this read.
        //
        // It was measured on the twenty seventh of November 2026 on this
        // machine: the late half looked at a state that was older than the
        // write that was made without asking, and it wrote the entry a
        // second time with the same value.
        //
        // So the state of this read is carried along with it, and the number
        // of the writes of the entry that had landed when the state was
        // taken. When a write has landed since, that state is old, and the
        // state that the write produced is the one the decision is taken
        // from.
        //
        // So the decision of this half is taken, and the entry is written
        // again only when it is not what it should be. The half that does
        // not wait for the answer of the system stays the rescue it is: the
        // entry is written when the system does not answer, and the state of
        // the entry is not known then.
        let theClaimWasTaken = answered.claimTheWriteOfTheEntry()
        if theClaimWasTaken {
            self.theAnswerDecidesTheEntry(manager: manager, loadError: loadError, attempt: attempt,
                                          from: whereFrom, theGateIsOurs: true,
                                          theStateOfTheEntry: theStateOfTheEntry)
            return
        }
        AppLog.write("the dns proxy entry was written without asking, and the system answered afterwards: the entry is looked at again")
        // The decision is taken on the main queue: the gate of the write
        // lives there, and a write that comes after the one that was made
        // without asking has to take the gate again.
        DispatchQueue.main.async {
            self.theAnswerDecidesTheEntry(manager: manager, loadError: loadError, attempt: attempt,
                                          from: "\(whereFrom) after the answer came late", theGateIsOurs: false,
                                          theStateOfTheEntry: theStateOfTheEntry)
        }
    }

    // The decision of the half that waits for the answer of the system.
    //
    // This half has read the entry of the system, so it knows two things
    // that the half that does not wait for the answer of the system does
    // not know: whether the entry is there, and whether it is ours. That is
    // what lets it say that there is nothing to write.
    //
    // It is told whether the gate of the write is its own. The gate is its
    // own when this half took the claim of the write. It is not its own
    // when the half that does not wait for the answer of the system took
    // the claim and wrote the entry: that write let the gate go, and a
    // write that comes after it has to take the gate again, or two writes
    // are on their way at the same time and the system refuses the second
    // one with "configuration is stale".
    //
    // It is told the state that its own read found. That state can be old:
    // a write of the entry can have landed between the answer of the system
    // and this moment, and the entry is not what the state says any more.
    // The number of the writes says whether that has happened.
    private func theAnswerDecidesTheEntry(manager: NEDNSProxyManager, loadError: Error?,
                                           attempt: Int, from whereFrom: String, theGateIsOurs: Bool,
                                           theStateOfTheEntry: DNSEntryState) {
        // The state that the decision is taken from.
        //
        // The state of the book is the newest one, and it is never old: the
        // write that brought the number of the writes up put the state it
        // produced there with it. So when the state that this half holds is
        // old, the state of the book is the state of the entry, and this
        // half decides from that one and not from the one it read.
        //
        // The two questions are asked one after the other, and the answer of
        // the second one is the one that is used: a write that lands between
        // them is a write that the first question did not know about, and
        // the second one picks the state that the write produced.
        let theStateIsOld = self.theBookOfTheEntry.isOld(theStateOfTheEntry)
        let theStateToUse = self.theBookOfTheEntry.theStateToDecideFrom(theStateThatIsHeld: theStateOfTheEntry)
        if theStateIsOld {
            AppLog.write("the state that this half read is old: \(theStateOfTheEntry.theNumberOfTheWrites) writes of the dns proxy entry had landed when it was read, \(self.theBookOfTheEntry.theNumberOfTheWrites) have landed now")
        }
        let ours = theStateToUse.isOurs
        // The entry has to be there, even while the hold is on.
        //
        // The system takes the whole configuration away when the signature
        // of the extension does not fit it any more, and the repair of the
        // tunnel takes it out on purpose. Without the entry there is no way
        // back: the hold would keep it away for ever, the machine would
        // walk in plain text for ever, and nothing would ever be able to
        // turn the dns proxy on again. That is what happened on the twenty
        // second of November 2026, and it was the same door from the other
        // side: the first version of the hold could close the door and
        // could not open it.
        // The decision is taken here, at the moment of the write, and not
        // when the reading of the entry began: the reading can take a
        // second while the system is busy, and in that second the
        // provider can go away and the app can decide that the entry
        // goes off.
        //
        // It was measured on the twenty seventh of November 2026 on this
        // machine: the app decided at 07:04:25.002 that the entry goes
        // off (the provider was not there and the machine had no name),
        // and the write that was already on its way landed at
        // 07:04:25.138 with the decision of before that, which said the
        // opposite. The write that carried the new decision was refused:
        // the system took the one that was on its way.
        let enable = self.whatTheDNSEntryHasToBe()
        if enable || !ours {
            guard theGateIsOurs || self.takeTheGateOfTheWrite(attempt: attempt) else { return }
            self.writeTheDNSProxyEntry(manager: manager, enable: enable, attempt: attempt, from: whereFrom)
            return
        }
        // The entry is there and it has to be turned off.
        //
        // It is ours: the branch above takes an entry that is not ours
        // as an entry that is gone, and writes our own in its place,
        // so nothing of anybody else is ever touched.
        let note = L10n.t("DNS proxy is off (Enable DNS in the settings tab). Host name rules and send hostname do not work.")
        guard loadError == nil, theStateToUse.isOn else {
            // Nothing was written: the entry is already off.
            //
            // The gate is let go of it only when this half holds it: the
            // write that was made without asking has let it go already,
            // and letting it go a second time would let go of a write that
            // is on its way now.
            if theGateIsOurs {
                self.theWriteOfTheEntryIsOver()
            }
            DispatchQueue.main.async { self.addLog("INFO", note) }
            return
        }
        guard theGateIsOurs || self.takeTheGateOfTheWrite(attempt: attempt) else { return }
        manager.isEnabled = false
        let offStartedAt = Date()
        manager.saveToPreferences { error in
            if error == nil {
                // The write has landed: the number of the writes of the entry
                // goes up, and the state of the entry is the state that was
                // written. The entry was ours and it is off now.
                self.theBookOfTheEntry.aWriteHasLanded(isOurs: true, isOn: false)
            }
            DispatchQueue.main.async {
                self.noteTheTimeOfTheWrite(from: whereFrom, what: "off", startedAt: offStartedAt, error: error)
                self.theWriteOfTheEntryIsOver()
                if let error = error {
                    self.addLog("ERROR", L10n.f("Could not switch the DNS proxy off: %@", error.localizedDescription))
                } else {
                    self.addLog("INFO", note)
                    // The card of the machine is given the resolvers it
                    // had: the entry is off, and the questions that go to
                    // an ipv6 resolver may go out in plain text now.
                    self.keepTheResolversOfTheCard(alongWithTheEntry: false)
                }
            }
        }
    }

    // The write of the entry that does not wait for the answer of the
    // system.
    //
    // This is the first half of one write, and the read of the entry is the
    // second half of it. The two of them do not always run on the same
    // queue, and the flag that says "the entry has been written" is the
    // only thing that keeps them from writing it twice.
    private func theFallbackWritesTheEntry(answered: DNSAnswered, manager: NEDNSProxyManager,
                                           attempt: Int, from whereFrom: String) {
        guard answered.claimTheWriteOfTheEntry() else {
            AppLog.write("the answer of the system about the dns proxy entry came first: the entry is not written again")
            return
        }
        self.writeTheDNSProxyEntry(manager: manager, enable: self.whatTheDNSEntryHasToBe(), attempt: attempt, from: "\(whereFrom) without asking")
    }
    // What the entry of the dns proxy has to be: on, or off.
    //
    // It is read at the moment of the write, and not at the moment of the
    // reading of the entry.
    //
    // The reading of the entry can take a second while the system is busy -
    // it was seen to take 800 and 927 milliseconds on this machine - and in
    // that second the provider can go away and the app can decide that the
    // entry goes off. The decision that was taken before the reading is not
    // the decision that is wanted at the moment of the write, and the write
    // that lands with the old decision puts the entry in the state the app
    // has just decided against.
    //
    // It was measured on the twenty seventh of November 2026 on this machine:
    // the app decided at 06:54:55.150 that the entry goes off, and the write
    // that was already on its way landed at 06:54:55.234 with the decision
    // of 06:54:55.155. The entry was written on and it stayed on for thirty
    // one seconds with no provider behind it.
    private func whatTheDNSEntryHasToBe() -> Bool {
        DNSEntryDecision.whatTheEntryHasToBe(askedNow: {
            DNSEntryDecision.State(isDNSEnabled: self.isDNSEnabled,
                                   dnsOnHold: self.dnsOnHold,
                                   providerIsHolding: self.providerBook.isHolding())
        })
    }

    // Takes the gate of the write, and watches it.
    //
    // The gate is let go when the write is over, and it is let go also when
    // the system does not answer about the write: a write that hangs must
    // not keep the door closed for ever.
    //
    // The gate is taken once for a write that is wanted, and once more for
    // a write that comes after the one that was made without asking: two
    // writes must not be on their way at the same time.
    private func takeTheGateOfTheWrite(attempt: Int) -> Bool {
        guard self.theGateOfTheWrite.wants(attempt: attempt) else {
            AppLog.write("the entry of the dns proxy is written already: the write that is wanted waits for it")
            return false
        }
        let theNumberOfThisWrite = self.theGateOfTheWrite.theNumberOfTheWrite
        // The gate has to let go even when the system does not answer.
        DispatchQueue.main.asyncAfter(deadline: .now() + theGateHoldsFor) {
            guard self.theGateOfTheWrite.isStillOnItsWay(number: theNumberOfThisWrite) else { return }
            AppLog.write("the system did not answer about the write of the dns proxy: the gate is let go", level: "WARN")
            self.theWriteOfTheEntryIsOver()
        }
        return true
    }

    // A write of the entry of the dns proxy is over.
    //
    // The gate is let go of it, and if somebody wanted the entry written
    // while that write was on its way, it is written now - with the decision
    // of this moment, because the decision is taken when the write goes.
    private func theWriteOfTheEntryIsOver() {
        DispatchQueue.main.async {
            guard let attempt = self.theGateOfTheWrite.theWriteIsOver() else { return }
            AppLog.write("the write of the dns proxy that was wanted is going now")
            self.applyDNSProxy(attempt: attempt, from: "the one that waited")
        }
    }

    // Writes the entry of the dns proxy into the system.
    //
    // It does not read the system first: writing the entry does not need to
    // know what is in the system, and the system does not always answer when
    // it is asked about it.
    private func writeTheDNSProxyEntry(manager: NEDNSProxyManager, enable: Bool, attempt: Int, from whereFrom: String) {
        let proto = dnsProxyProtocol()
        manager.providerProtocol = proto
        manager.localizedDescription = "ProxiRoute DNS"
        manager.isEnabled = enable
        let writeStartedAt = Date()
        // The four moments of the write, read with the clock that only goes
        // forward.
        //
        // The time of the write that is written down below is the time from
        // here to the moment the app gets round to the answer, and that is
        // two times and not one: the time the system took, and the time the
        // app was busy. On the twenty sixth of November 2026 on this machine
        // a refusal was written down as twelve thousand and twenty nine
        // milliseconds, and there was no way to tell the two apart.
        let handedOverAt = AppLog.MonotonicClock.now()
        manager.saveToPreferences { error in
            // The moment the answer of the system came in: it is taken here,
            // before the answer is given to the main queue, because the
            // queue can be busy and the answer cannot wait there.
            let answeredAt = AppLog.MonotonicClock.now()
            // Whether the answer came on the main thread. It can come on any
            // thread, and the log has to say which one it was.
            let theCallbackWasOnTheMainThread = Thread.isMainThread
            if error == nil {
                // The write has landed: the number of the writes of the entry
                // goes up, and the state of the entry is the state that was
                // written - ours, and on or off as it was written.
                //
                // The state is not read out of the object of the system here:
                // the object is one object, and a read of the app can have
                // filled it between this write and this moment.
                self.theBookOfTheEntry.aWriteHasLanded(isOurs: true, isOn: enable)
            }
            // The moment the answer was given to the main queue.
            let dispatchedAt = AppLog.MonotonicClock.now()
            DispatchQueue.main.async {
                // The moment the main queue came round to the answer.
                let inTheMainBlockAt = AppLog.MonotonicClock.now()
                let timing = AppLog.WriteTiming(handedOverAt: handedOverAt,
                                                answeredAt: answeredAt,
                                                dispatchedAt: dispatchedAt,
                                                inTheMainBlockAt: inTheMainBlockAt,
                                                theCallbackWasOnTheMainThread: theCallbackWasOnTheMainThread)
                self.noteTheTimeOfTheWrite(from: whereFrom, what: enable ? "on" : "off", startedAt: writeStartedAt, error: error)
                // The time of the system and the time of the app are said
                // apart, and the refusal of the system is said with the
                // domain and the code of it.
                AppLog.write(timing.theLine(of: enable ? "on" : "off", from: whereFrom,
                                            theError: error.map { DNSProviderRevival.whatTheSystemSaid($0) }),
                             level: error == nil ? "INFO" : "ERROR")
                // The write is over: the gate is let go of it, and the write
                // that somebody wanted while it was on its way goes now.
                self.theWriteOfTheEntryIsOver()
                if let error = error {
                    // The system refuses the configuration while the
                    // extension is still waiting for its approval, and it
                    // says so with a bare "permission denied". It is a state
                    // that passes, so it is worth a few tries: without the
                    // dns proxy there is no ip -> name map, and every rule
                    // that names a host misses.
                    if attempt < 12 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                            self.applyDNSProxy(attempt: attempt + 1, from: whereFrom)
                        }
                        return
                    }
                    // The failure is written into the log of the system
                    // and not only into the log of the window: the app
                    // can come up without a window, and then the log of
                    // the window is nowhere to be seen.
                    AppLog.write("the DNS proxy could not be written: \(error.localizedDescription)", level: "ERROR")
                    self.addLog("ERROR", L10n.f("DNS proxy setup failed: %@. Host name rules and send hostname will not work.", error.localizedDescription))
                } else {
                    AppLog.write("the DNS proxy is written")
                    if enable {
                        self.addLog("INFO", L10n.t("DNS proxy enabled"))
                        // The machine has no name from the moment the entry is
                        // on, and the provider is the one that has to give it
                        // back. So the write is followed by a short question.
                        self.watchTheFirstAnswer()
                    } else {
                        self.addLog("INFO", L10n.t("The DNS proxy entry was written again and it is off: the machine is asked through the resolver of the network until the way out works again."))
                    }
                    // The card of the machine is given the resolvers that go
                    // with the entry.
                    //
                    // The questions of the machine that go to an ipv4 resolver
                    // are taken into the tunnel by the provider, and the ones
                    // that go to an ipv6 resolver are not: they go out in plain
                    // text, with the names in them. So the ipv6 resolver of the
                    // card is taken away while the entry is on, and it is put
                    // back when the entry goes off.
                    //
                    // It is done after the write and not before: the entry is
                    // what decides, and the card of the machine must not be
                    // changed for an entry that was not written.
                    self.keepTheResolversOfTheCard(alongWithTheEntry: enable)
                    // Writing the entry can take the tunnel down with it.
                    //
                    // The entry names the extension, and the system stops
                    // the providers of an extension whose configuration it
                    // does not know any more - the tunnel as well, and it
                    // stays down until it is written again. The traffic of
                    // this machine would go out unproxied while the window
                    // says that it is taken over.
                    //
                    // The tunnel is not started again from here: the
                    // system may stop it a moment later still, and a
                    // start that is made too early is a start that is
                    // made against a tunnel that is about to go down.
                    // The keeper watches the tunnel and starts it again
                    // when it is down and nobody asked for it.
                }
            }
        }
    }

    // The card of the machine is given the resolvers that go with the entry.
    //
    // The questions of the machine that go to an ipv4 resolver are taken into
    // the tunnel by the provider of the dns proxy, and the ones that go to an
    // ipv6 resolver are not taken: they go out of the machine in plain text,
    // with the names in them. It was measured on the twenty sixth of November
    // 2026 on this machine - the capture of the round has the names of the
    // machine in it, on the wire, next to the questions that never left.
    //
    // So the ipv6 resolver of the card is taken away while the entry of the
    // dns proxy is on, and it is put back when the entry goes off. The helper
    // of the gateway mode does it, because the resolvers of a card are a
    // thing of the system and the app is a program of the person in front of
    // the machine.
    //
    // When the helper is not there, the window says that the names go out in
    // plain text over ipv6. The app does not say that they do not.
    func keepTheResolversOfTheCard(alongWithTheEntry entryIsOn: Bool) {
        let result = GatewayHelperClient.resolvers(mode: entryIsOn ? "entry-on" : "entry-off")
        // A helper that is not there at all is a different thing from a
        // helper that could not do what it was asked: the card of the machine
        // is left alone, and the window says that the names go out in plain
        // text over ipv6.
        let state: DNSResolverState = result.helperIsNotThere
            ? .noHelper
            : DNSResolverState.from(result.response)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard self.resolverState != state else { return }
            self.resolverState = state
            switch state {
            case .takenAway:
                AppLog.write("the ipv6 resolver of the card was taken away: the names of the machine go to the ipv4 resolver only")
                self.addLog("INFO", L10n.t("The IPv6 resolver of the router is not offered to this Mac while the DNS proxy is on."))
            case .inPlace:
                AppLog.write("the resolvers of the card were put back")
                self.addLog("INFO", L10n.t("The IPv6 resolver of the router is offered to this Mac again."))
            case .noHelper:
                AppLog.write("the helper of the gateway mode is not there: the names of the machine go out in plain text over ipv6", level: "WARN")
            case .unknown:
                break
            }
        }
    }

    // The configuration that goes with the dns proxy.
    //
    // It holds the policy of the dns and the servers that can carry a query
    // to a resolver that is somewhere else. Both are needed by the dns proxy
    // provider itself, and the provider gets them from here when it starts.
    private func dnsProviderConfiguration() -> [String: Any] {
        var configuration: [String: Any] = [:]
        let policy = dnsPolicy.toDictionary()
        if !policy.isEmpty { configuration["dnsPolicy"] = policy }
        // WP01: the relay passwords are no longer in the provider configuration
        // (the system stores it). The tunnel provider serves the relay list on
        // a loopback broker with a random token; the DNS provider reads the
        // broker descriptor from the shared container.
        // The dns proxy is a provider of its own, and it writes to the same
        // log: the level of the log goes with its configuration as well.
        configuration["logLevel"] = logLevel.name
        return configuration
    }

    // The protocol of the dns proxy of this app.
    //
    // The policy and the list of servers go with the configuration of the dns
    // proxy itself.
    //
    // The dns proxy is a provider of its own: it does not live in the tunnel
    // and it is not restarted when the tunnel comes up. The policy used to
    // reach it through the shared container of the app group, and when the two
    // providers were not in the same process it never arrived: the dns proxy
    // worked with the default policy, which does not resolve names remotely,
    // and every name the resolver of the network did not know stayed
    // unanswered.
    //
    // The system hands the configuration of a dns proxy to the provider when
    // it starts. The policy goes there: the provider gets its own
    // configuration from the system, and does not have to hope that it shares
    // a process with the tunnel.
    private func dnsProxyProtocol() -> NEDNSProxyProviderProtocol {
        let proto = NEDNSProxyProviderProtocol()
        proto.providerBundleIdentifier = extensionIdentifier
        proto.providerConfiguration = dnsProviderConfiguration()
        return proto
    }

    // macOS can turn the DNS proxy entry off by itself.
    //
    // The entry keeps the code signature of the extension it was written for,
    // and an ad-hoc build has a new signature every time it is made. The system
    // then refuses the entry, says so in its own log ("the configuration was
    // disabled") and the DNS proxy stops. Nothing else notices: the ip -> name
    // map stays empty, so the proxy server is given an address where a name was
    // meant, and a site that only answers to a name cannot be reached.
    //
    // So the entry is looked at from time to time while the tunnel runs, and it
    // is written again when it is off.
    private func ensureDNSProxyEntry() {
        // The entry is looked at as long as the person wants it, and the hold
        // of the fallback does not stop the looking.
        //
        // The entry has to be there when the way out is tried again, and the
        // system can take the whole configuration away at any time. What the
        // hold decides is what is written, not whether the entry is looked at:
        // an entry that is off on purpose is left alone, and an entry that is
        // gone is written again.
        guard isDNSEnabled else { return }
        let now = Date()
        guard now.timeIntervalSince(lastDNSCheckAt) > dnsCheckInterval else { return }
        lastDNSCheckAt = now

        let readStartedAt = Date()
        NEDNSProxyManager.shared().loadFromPreferences { [weak self] error in
            guard let self = self else { return }
            self.noteTheTimeOfTheEntry(from: "the check", startedAt: readStartedAt, error: error)
            guard error == nil else { return }
            let manager = NEDNSProxyManager.shared()
            let ours = manager.providerProtocol?.providerBundleIdentifier == self.extensionIdentifier
            // The state of the entry is taken out of the object of the system
            // at the moment the answer of the system lands, and it is put in
            // the book: the book is the one place that says what the state
            // of the entry is.
            _ = self.theBookOfTheEntry.theStateOfTheEntry(isOurs: ours, isOn: manager.isEnabled)
            // The card of the machine is given the resolvers that go with the
            // entry as it is in the system right now.
            //
            // The entry is turned on and off by more than one way: the app
            // writes it, the system takes it away, the hold of the fallback
            // keeps it off, and the agent of the app turns it off when the app
            // is gone. So the state of the entry is read here, and the card is
            // made to follow it: the card must not be left with the ipv6
            // resolver taken away while the entry is off, and it must not be
            // given it back while the entry is on.
            //
            // The entry of another app is not ours, and the card of the
            // machine is not touched for it.
            self.keepTheResolversOfTheCard(alongWithTheEntry: manager.isEnabled && ours)
            switch DNSFallbackBook.decide(entryIsThere: ours,
                                          entryIsOn: manager.isEnabled,
                                          hold: self.dnsOnHold || self.providerBook.isHolding()) {
            case .checkTheProvider:
                // The entry is there. That is not the same as the provider
                // running, and the difference is asked about further down.
                self.checkTheDNSProxyAnswers(entryIsOnInTheSystem: manager.isEnabled)
            case .leaveItOff:
                // The entry is off because the hold wants it off. Nothing is
                // written, and nothing is said about it.
                //
                // The hold of the provider book is the one that has no way
                // out: it ends when the provider answers, and the provider
                // is only called when the entry is on. So the app gives the
                // provider another chance from time to time, and the chance
                // is the entry being written on again.
                //
                // The chance is given while the tunnel is down as it is at
                // any other time: the provider has a door of its own that
                // does not go through the tunnel (it was measured on the
                // twenty eighth of November 2026, 30.93.2), so there is
                // nothing the tunnel being down would keep from working.
                self.giveTheProviderAnotherChanceIfItIsDue()
                break
            case .writeItOn:
                DispatchQueue.main.async {
                    // The entry is written on while the tunnel is down as it
                    // is at any other time: the provider answers through a
                    // door that does not go through the tunnel (it was
                    // measured on the twenty eighth of November 2026,
                    // 30.93.2), and the names of the machine must not go to
                    // the resolver of the network in plain text while the
                    // provider is there, answering.
                    if ours {
                        self.addLog("INFO", L10n.t("The DNS proxy entry was off in the system. It is being written again, so host names are known again."))
                    } else {
                        self.addLog("INFO", L10n.t("The DNS proxy entry was taken away by the system. It is written again, so host names are known again."))
                    }
                    self.applyDNSProxy(from: "the check")
                }
            case .writeItOff:
                DispatchQueue.main.async {
                    self.addLog("INFO", L10n.t("The DNS proxy entry was taken away by the system. It is written again, and it stays off until the way out works again."))
                    self.applyDNSProxy(from: "the check")
                }
            }
        }
    }

    // The line that is said when the tunnel goes down.
    //
    // The app does not change what it does while the tunnel is down: it
    // keeps looking at the entry of the dns proxy, it keeps asking the
    // machine whether it can get a name, and it keeps writing the entry on
    // and giving the provider its chance. The provider has a door of its own
    // that does not go through the tunnel (it was measured on the twenty
    // eighth of November 2026, 30.93.2).
    //
    // It is said once, at the moment the tunnel goes down, and not on every
    // look of the app: the app looks at the tunnel every ten seconds, and a
    // tunnel that is down for an hour would put three hundred and sixty lines
    // of the same words into the log.
    private func sayTheTunnelIsDown() {
        AppLog.write("the tunnel is down: the app keeps looking at the entry of the dns proxy and the provider")
    }

    // Is the dns proxy really answering the dns of this machine?
    //
    // After a new version of the extension is put in place, the system has
    // been seen to keep the entry and never call the provider: the
    // configuration is there, the provider is installed, and the dns proxy
    // is silent. The queries of the machine then go past it, the names of the
    // network are not known, and no window says anything about it.
    //
    // The provider is asked, and the question is asked again and again: a
    // proxy that has answered once was left alone afterwards, and that had a
    // hole in it - the system can stop calling the provider at any time, and
    // then nothing says anything about it any more.
    // The provider is asked every fifteen seconds, whatever the entry says.
    //
    // The state of the entry is the newest one that is known: the check of
    // the entry reads it from the system every thirty seconds, and a write
    // that lands puts it in the book as well. It is the state of the system
    // and not the state that the app wants - see the note of the state in
    // the function below.
    private func checkTheDNSProxyAnswers() {
        self.checkTheDNSProxyAnswers(entryIsOnInTheSystem: self.theBookOfTheEntry.theEntryIsOnInTheSystem)
    }

    private func checkTheDNSProxyAnswers(entryIsOnInTheSystem: Bool) {
        // The question is asked again and again, and not only until the first
        // yes.
        //
        // A proxy that has answered once was left alone afterwards, and that
        // had a hole in it: the system can keep the entry and stop calling
        // the provider at any time - it was seen after a new version of the
        // extension was put in place - and then the names of the machine are
        // not known any more and no window says anything about it.
        //
        // The question is cheap: it is a name that is not a name, asked of
        // the resolver of this machine, and the answer of this proxy is told
        // apart from the answer of the resolver of the network.
        //
        // The state of the entry is the state of the system, and not the state
        // the app wants.
        //
        // The question is "is the system calling the provider?", and the
        // system calls it while the entry of the dns proxy is on in the
        // system. The state that the app wants is a different thing: the app
        // may have decided that the entry goes off - the hold of the provider
        // is open - and the write of that decision may not have landed yet,
        // or the chance of the provider may have written the entry on again
        // in the meantime.
        //
        // It was measured on this machine on the thirtieth of November 2026
        // that this difference was the whole of a window of five minutes: the
        // chance of the provider wrote the entry on again at 21:34:21, and
        // the app still believed that the entry was off - the hold of the
        // provider was open - so it never asked the provider whether it
        // answered, and it never learned that the provider was answering
        // while the machine had no name. The clients behind the gateway got
        // an empty answer until 21:39:39, and the extension counted 2524
        // questions and 8 answers in that time.
        //
        // So the state is the one of the system, and it is read at the moment
        // of the check - the moment of the question.
        let entryIsOn = entryIsOnInTheSystem
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // The provider is asked only while the entry of the dns proxy is
            // on.
            //
            // While the entry is off, the system does not call the provider:
            // the questions of the machine go to the resolver of the
            // network, and the refusal of the provider does not come - not
            // because the provider is gone, but because the provider is not
            // called. So the question is not asked then, and its silence is
            // not a silence of the provider: it is what the provider does by
            // definition.
            let finding = DNSProxyProbe.findOut(entryIsOn: entryIsOn, ask: { DNSProxyProbe.isAnswering() })
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch finding {
                case .theProviderAnswers:
                    // The provider is there. If the entry was turned off
                    // because the provider was not there, the way back is
                    // asked about - and the way back is the machine having a
                    // name, not the provider being there.
                    self.theProviderIsThere()
                case .theProviderIsSilent:
                    // The provider does not answer. The machine is asked as
                    // well: a provider that is busy answers late, and only a
                    // machine without a name says that the provider is really
                    // gone.
                    self.theProviderIsNotThere()
                    // The entry is not written again on every question: the
                    // system refuses the configuration while the extension is
                    // waiting for its approval, and that is a state that
                    // passes. Writing it every fifteen seconds would not let
                    // it pass.
                    let now = Date()
                    guard now.timeIntervalSince(self.lastDNSRewriteAt) > self.dnsRewriteInterval else { return }
                    self.lastDNSRewriteAt = now
                    self.addLog("INFO", L10n.t("The DNS proxy was not called by the system. It is being written again, so host names are known again."))
                    self.applyDNSProxy(from: "the rewrite")
                case .theProviderWasNotAsked:
                    // The entry of the dns proxy is off: the provider was not
                    // asked, and its silence is not a silence. The machine is
                    // asked all the same - that question is a real one - and
                    // the hold of the book still opens when the machine has no
                    // name: the hold is what gives the provider another
                    // chance, and the chance is the only way out of the dark.
                    self.theProviderWasNotAsked()
                }
            }
        }
    }

    // The provider of the dns proxy is not answering.
    //
    // It was measured on this machine on the twenty fifth of November 2026
    // that the provider can be taken away under the feet of the app: it was
    // taken away at 23:57:27 and the system brought it back at 23:57:33, and
    // in between the machine asked for a name and nobody answered it - the
    // question did not come back in eight seconds and not one packet left the
    // machine. The entry said "on" the whole time and the app was there the
    // whole time.
    //
    // So the machine is asked as well. The provider that is busy answers
    // late, and a silence on its own is not enough; a machine without a name
    // is enough, and the entry goes off so that the machine asks the resolver
    // of the network again.
    private func theProviderIsNotThere() {
        guard !theMachineIsBeingAsked else { return }
        theMachineIsBeingAsked = true
        // The number of the answers of the provider at the moment the question
        // goes out: an answer that comes in while the question is on its way
        // means that this silence is not a silence in a row with the next one,
        // and the book is told which number it was.
        let answersBeforeTheQuestion = providerBook.answers
        // The generation of the entry of the dns proxy at the moment the
        // question goes out: the answer is compared with it when it comes
        // back.
        let question = DNSTheAnswerOfTheMachine.theQuestionNow(book: self.theBookOfTheEntry)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let cameBack = DNSProxyProbe.whatCameBackFromTheMachine()
            let dark = cameBack.isDark
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.theMachineIsBeingAsked = false
                // An answer that comes back after a write of the entry landed
                // says what the entry was before that write: it is thrown
                // away, and it does not decide what the entry is now.
                guard !self.theAnswerOfTheMachineIsStale(question, from: .theProviderIsNotThere) else { return }
                self.noteHowTheMachineCameBack(cameBack, from: .theProviderIsNotThere)
                let darks = self.noteWhatTheMachineSaid(dark, from: .theProviderIsNotThere)
                self.applyTheProviderDecision(self.providerBook.note(providerAnswers: false,
                                                                     machineHasAName: !dark,
                                                                     darksInARow: darks,
                                                                     answersBeforeTheQuestion: answersBeforeTheQuestion))
            }
        }
    }

    // The provider of the dns proxy was not asked: the entry of the dns proxy
    // is off.
    //
    // The system does not call the provider while the entry is off, so the
    // question of the provider would have been a question about the resolver
    // of the network. Its silence is not a silence of the provider, and it
    // is not counted as one.
    //
    // The machine is asked all the same. That question is a real one whether
    // the entry is on or off: the machine has a name, or it has none. And a
    // machine without a name opens the hold of the book of the provider: the
    // hold is what gives the provider another chance, and the chance is the
    // only way out of the dark.
    //
    // That leg must not be lost while the entry is off. It was measured on
    // this machine on the twenty seventh of November 2026: the entry was off
    // because the provider was not there, the app gave the provider another
    // chance, the provider came back, and the hold was let go.
    private func theProviderWasNotAsked() {
        guard !theMachineIsBeingAsked else { return }
        theMachineIsBeingAsked = true
        // The generation of the entry of the dns proxy at the moment the
        // question goes out: the answer is compared with it when it comes
        // back.
        let question = DNSTheAnswerOfTheMachine.theQuestionNow(book: self.theBookOfTheEntry)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let cameBack = DNSProxyProbe.whatCameBackFromTheMachine()
            let dark = cameBack.isDark
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.theMachineIsBeingAsked = false
                // An answer that comes back after a write of the entry landed
                // says what the entry was before that write: it is thrown
                // away, and it does not decide what the entry is now.
                guard !self.theAnswerOfTheMachineIsStale(question, from: .theEntryIsOff) else { return }
                self.noteHowTheMachineCameBack(cameBack, from: .theEntryIsOff)
                _ = self.noteWhatTheMachineSaid(dark, from: .theEntryIsOff)
                let decision = self.providerBook.noteTheEntryIsOff(machineHasAName: !dark)
                if decision == .turnItOff {
                    // The log of the app says what really happened: the
                    // provider was not asked, and it is the machine that has
                    // no name.
                    AppLog.write("the entry of the dns proxy is off and the machine has no name: the provider is given another chance", level: "ERROR")
                }
                self.applyTheProviderDecision(decision)
            }
        }
    }

    // What the machine said when it was asked for a name.
    //
    // The machine was asked and it had no name, and there are two reasons
    // for that: nobody answered at all, or the provider of this app
    // answered and said that it has no answer of its own. They were one
    // thing until this round - the app said "nobody answered" for both of
    // them - and they are told apart now, because they are two different
    // things and only one of them says that the provider is not there.
    //
    // It was measured on this machine on the twenty eighth of November 2026:
    // the provider answers a name it cannot resolve with the failure (the
    // code is 2) and says why - "the question was not asked of anyone", or
    // "the road was closed a moment ago" (its own failure cache, which
    // lives five seconds).
    //
    // The verdict of the dark does not change: both of them leave the
    // machine without a name, and the books need nothing more than that.
    // What changes is that the log says which of the two it was.
    //
    // The line is said only when the machine is in the dark, and only once
    // for a run of the same reason: a line that is said on every question
    // of the machine is not the line of an event any more.
    private var howTheMachineCameBack: DNSProxyProbe.WhatCameBack?

    private func noteHowTheMachineCameBack(_ cameBack: DNSProxyProbe.WhatCameBack, from road: TheRoadThatAsked) {
        guard cameBack.isDark else {
            // The machine has a name: the reason of the last dark is
            // forgotten, so that the next dark is said out loud again.
            self.howTheMachineCameBack = nil
            return
        }
        guard self.howTheMachineCameBack != cameBack else { return }
        self.howTheMachineCameBack = cameBack
        AppLog.write("the machine is in the dark: \(cameBack.theWords) (the road: \(road.rawValue))", level: "WARN")
    }

    // Which road asked the machine.
    //
    // The log says it, because a dark that one road sees and another road
    // does not is the whole trouble the row of the darks was made for.
    private enum TheRoadThatAsked: String {
        // the check of the provider: the entry is on and the provider is asked
        // whether it answers.
        case theCheckOfTheProvider = "the check of the provider"
        // the chance of the provider: the entry was written on again, and the
        // machine is asked whether it can get a name now.
        case theChanceOfTheProvider = "the chance of the provider"
        // the provider is not there: the entry is on and the provider does not
        // answer.
        case theProviderIsNotThere = "the provider is not there"
        // the entry is off: the system does not call the provider, and the
        // machine is asked through the resolver of the network.
        case theEntryIsOff = "the entry is off"
        // the check of the way out: the app asks the machine now and then
        // whether it can get an answer for a name.
        case theWayOut = "the check of the way out"
    }

    // The row of the darks of the machine.
    //
    // One row, and every road that asks the machine writes in it.
    private var theDarksOfTheMachine = DNSTheDarksOfTheMachine.Book()

    // The one place where the dark of the machine is written down.
    //
    // Every road that asks the machine comes here: the check of the provider,
    // the chance of the provider, and the check of the way out.
    //
    // It was not so before. Each road had a row of its own - the book of the
    // fallback had one and the book of the provider had another - and a dark
    // that one road saw the other road did not. It was measured on this
    // machine on the thirtieth of November 2026: the provider was answering
    // and the machine had no name from 21:34:25 to 21:35:05, and the two
    // darks of that time were seen by two different roads, so that no book
    // reached its two and the entry stayed on. The clients behind the gateway
    // got an empty answer for the whole of that time: the extension counted
    // 2524 questions and 8 answers between 21:34:25 and 21:36:39.
    //
    // The road that saw the dark is written down with it, so that the log
    // says which road it was.
    //
    // What comes back is the number of the row: the number two means that two
    // dark answers in a row were seen just now, and the row starts over then.
    private func noteWhatTheMachineSaid(_ dark: Bool, from road: TheRoadThatAsked) -> Int {
        let darks = self.theDarksOfTheMachine.note(dark: dark, now: Date())
        // The machine that is in the dark is asked more often: the question
        // comes every thirty seconds instead of every minute.
        //
        // It was not so before: the road of the provider wrote this down for
        // itself only, so a machine that the provider road found in the dark
        // was still asked as if nothing had happened.
        self.lastTheMachineWasDark = dark
        if darks >= DNSTheDarksOfTheMachine.Book.darksToCallItDark {
            AppLog.write("two dark answers in a row: the machine has no name (the road: \(road.rawValue))", level: "WARN")
        }
        return darks
    }

    // Is the answer of the machine stale?
    //
    // The question of the machine goes out on a thread of its own and the
    // answer comes back on the main thread, and the entry of the dns proxy can
    // be written in between. An answer that comes back after such a write
    // says what the entry was before that write, and it must not decide what
    // the entry is now: it does not go into the row of the darks, it does not
    // go into the book of the provider, and it does not go through the
    // decision of the provider.
    //
    // The generation of the entry is the number of the writes of the book of
    // the entry, and the log says both of the numbers: they say how far the
    // entry moved while the question was on its way.
    private func theAnswerOfTheMachineIsStale(_ question: DNSTheAnswerOfTheMachine.Question,
                                               from road: TheRoadThatAsked) -> Bool {
        let book = self.theBookOfTheEntry
        guard DNSTheAnswerOfTheMachine.theWorthOfTheAnswer(of: question, book: book) == .itIsNotUsed else { return false }
        AppLog.write(DNSTheAnswerOfTheMachine.theWordsOfTheStaleAnswer(question, book: book, road: road.rawValue), level: "WARN")
        return true
    }

    // The clock of the chance that the provider of the dns proxy is given.
    //
    // The chance is the only way out of the hold of the book of the provider,
    // and the clock of it is the thing that was wrong: a new hold used to
    // wait for the time that was left of the interval of the last chance of
    // the hold before it. See DNSProviderChance.
    private var providerChance = DNSProviderChance()

    // How many chances the app has given the provider in all.
    //
    // It says which step the next chance tries: the steps are tried one
    // after the other, and then the first one is tried again.
    private var providerChances = 0

    // What the app knows about the tunnel.
    //
    // There is no gate of the tunnel any more. The gate of the round 99 was
    // written on the premise that the provider cannot answer while the
    // tunnel is down - its way out is the tunnel - and that premise was
    // measured to be false on the twenty eighth of November 2026 (30.93.2):
    // while the app believed the tunnel to be down, the provider answered,
    // over a door that does not go through the tunnel.
    //
    // The gate was not only useless: it kept the app from putting the entry
    // of the dns proxy back on, so the names of the machine went to the
    // resolver of the network in plain text for as long as the tunnel was
    // down, while the provider was there, answering.
    //
    // What is left is the memory of the tunnel, so that the two events can
    // be said out loud, once each.
    //
    // See DNSWhenTheTunnelIsDown, and the account C11 of the book of the
    // diagnosis.
    private var whenTheTunnelIsDown = DNSWhenTheTunnelIsDown()

    // Is it time to give the provider of the dns proxy another chance?
    //
    // The hold of the provider book is the one that has no way out: it ends
    // when the provider answers, and the provider is only called when the
    // entry is on - and the entry is on only when the hold is not there.
    //
    // So the app gives the provider another chance: the entry is written on
    // again, the system is asked whether the provider answers, and when it
    // does the hold is let go and the names go to the provider again. When
    // it does not, the entry goes off again and the machine asks the
    // resolver of the network.
    private func giveTheProviderAnotherChanceIfItIsDue() {
        guard isDNSEnabled else { return }
        // The chance is only for the hold of the provider book: the hold of
        // the fallback is about the names of the machine, and that one has
        // its own way out (the try of the way out).
        guard providerBook.isHolding() else { return }
        guard providerChance.isDue(now: Date()) else { return }
        giveTheProviderAnotherChance()
    }

    // Gives the provider of the dns proxy another chance.
    //
    // One step per chance: a chance that tried all three of them would keep
    // the machine without its names three times as long.
    private func giveTheProviderAnotherChance() {
        providerChance.aChanceWasGiven(at: Date())
        let step = DNSProviderRevival.step(forChance: providerChances)
        AppLog.write("the provider of the dns proxy is not there: the entry is written on again (\(step))")
        addLog("WARN", L10n.t("The provider of the DNS proxy is not there. The entry is written on again, so the system can call it."))
        DNSProviderRevival.bringItBack(
            extensionIdentifier: extensionIdentifier,
            buildTheProtocol: { [weak self] in self?.dnsProxyProtocol() },
            steps: [step],
            waitForTheProvider: { DNSProxyProbe.waitForTheProvider(timeout: DNSProviderRevival.waitForTheProvider) },
            doTheStep: { [weak self] step, proto, then in
                // The gate is taken for this write too.
                //
                // The chance writes the entry of the dns proxy itself, and it
                // writes it without asking the app: the step is the writing of
                // the entry, and the writing of the entry is what the gate is
                // about. Without the gate the chance and a road of the app can
                // write the entry at the same time, and the system lets the
                // first one win and refuses the other one with
                // "configuration is stale".
                //
                // It was measured on the twenty seventh of November 2026 on
                // this machine: the write of the chance and the write of the
                // provider were one and a half seconds apart, and the write of
                // the check and the write of the provider were two
                // milliseconds apart - the two of them on their way at the same
                // time, one of them eight hundred milliseconds long.
                guard let self = self else { then(false, nil); return }
                guard self.theGateOfTheWrite.wants(attempt: 0) else {
                    // The step is not tried, and the chance is not told that it
                    // was refused: the refusal of the system and the gate of
                    // the write are two different things, and the log of the
                    // app says which one it was. The chance comes again at the
                    // next look of the entry, and the write that is on its way
                    // goes first.
                    AppLog.write("the write of the dns proxy is on its way: the chance of the provider waits for it")
                    return
                }
                let theNumberOfThisWrite = self.theGateOfTheWrite.theNumberOfTheWrite
                // The gate has to let go even when the system does not answer.
                DispatchQueue.main.asyncAfter(deadline: .now() + self.theGateHoldsFor) {
                    guard self.theGateOfTheWrite.isStillOnItsWay(number: theNumberOfThisWrite) else { return }
                    AppLog.write("the system did not answer about the write of the dns proxy of the chance: the gate is let go", level: "WARN")
                    self.theWriteOfTheEntryIsOver()
                }
                DNSProviderRevival.perform(step: step,
                                           manager: NEDNSProxyManager.shared(),
                                           protocolToWrite: proto,
                                           extensionIdentifier: self.extensionIdentifier) { written, words in
                    if written {
                        // The write has landed: the number of the writes of the
                        // entry goes up, and the state of the entry is the
                        // state that was written. The chance writes the entry
                        // of this app on again - it turns it off and on, or it
                        // takes it out and puts it back - and it leaves it on
                        // and ours.
                        self.theBookOfTheEntry.aWriteHasLanded(isOurs: true, isOn: true)
                    }
                    // The write is over: the gate is let go of it, and the write
                    // that somebody wanted while it was on its way goes now.
                    self.theWriteOfTheEntryIsOver()
                    then(written, words)
                }
            },
            done: { [weak self] results, refused, words in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if refused {
                        // The system would not read or write the entry:
                        // nothing was tried, the entry was not touched, and
                        // this is not a failed chance. The wait does not grow
                        // and the step does not change - the chance comes
                        // again at the next look of the entry.
                        let said = words.map { " (the system said: \($0))" } ?? ""
                        AppLog.write("the system would not let the entry of the dns proxy be written on again: the chance comes again at the next look\(said)", level: "WARN")
                        self.addLog("WARN", L10n.t("The system would not let the entry of the DNS proxy be written on again. The chance comes again."))
                        self.providerChance.theChanceCouldNotBeTried()
                        return
                    }
                    self.providerChances += 1
                    if let words {
                        // The system refused something while the step was
                        // tried: the words of the system are written down,
                        // because they are the only sign of what the system
                        // did, and the step can still have worked.
                        AppLog.write("the system said something while the step \(step) was tried: \(words)", level: "WARN")
                    }
                    if results[step]?.theProviderAnswered == true {
                        // The provider is there. But the provider being there
                        // is not enough: the machine has to be able to get an
                        // answer for a name as well, or the entry goes off
                        // again and the machine asks the resolver of the
                        // network. This is the rule of the book, and the chance
                        // does not make an exception of it.
                        self.providerChance.theProviderCameBack()
                        AppLog.write("the provider of the dns proxy is back: the machine is asked whether it can get a name")
                        // The provider being there and the step being the step
                        // that was written down are two things. The system can
                        // refuse one half of the step and take the other one,
                        // and the provider is then there all the same: it was
                        // measured on the twenty sixth of November 2026 on
                        // this machine that the write that turned the entry
                        // off was refused in five chances in a row, and the
                        // provider was back two seconds later. The hold is
                        // let go either way, and the refusal is said out loud
                        // so that nobody reads the log and thinks that the
                        // step was the one that was written down.
                        if let result = results[step], case .theProviderIsBackAfterAHalfWasRefused(let half) = result {
                            AppLog.write("the system refused \(half.whatItIs) of the step \(step): the provider is there all the same", level: "WARN")
                        }
                        self.addLog("INFO", L10n.t("The provider of the DNS proxy is back. The entry is on, and the machine is asked whether it can get a name."))
                        self.askTheMachine(from: .theChanceOfTheProvider) { dark in
                            let darks = self.noteWhatTheMachineSaid(dark, from: .theChanceOfTheProvider)
                            // The provider came back: the row of the silences
                            // starts over, and the number of the answers goes
                            // up, so that a silence that is on its way right
                            // now is not counted over this answer.
                            self.providerBook.noteTheProviderAnswered()
                            self.applyTheProviderDecision(self.providerBook.note(providerAnswers: true,
                                                                                 machineHasAName: !dark,
                                                                                 darksInARow: darks))
                        }
                    } else {
                        // The provider is still not there: the entry goes off
                        // again, and the machine asks the resolver of the
                        // network. The next chance comes later, and it tries
                        // the next step.
                        self.providerChance.theChanceFailed()
                        AppLog.write("the provider of the dns proxy did not come back: the entry goes off again", level: "WARN")
                        self.addLog("WARN", L10n.t("The provider of the DNS proxy did not come back. The entry stays off until it does."))
                        self.applyDNSProxy(from: "the chance")
                    }
                }
            })
    }

    // The provider of the dns proxy is answering.
    //
    // The provider that came back at 23:57:33 answered the question that is
    // not a name at once, and it still answered a real name with "the server
    // failed" twelve seconds later. So the entry is opened again only when
    // the machine itself can get an answer.
    private func theProviderIsThere() {
        // The provider answered: the row of the silences starts over.
        //
        // It is said here, before the question of the machine, and it is said
        // whether the book is holding the entry off or not. The book is asked
        // about the provider only while it holds the entry off - the answer
        // of the provider comes to the book through the question of the
        // machine, and that question is only asked while the entry is off -
        // and so a provider that answered while the entry was on never came
        // to the book at all.
        //
        // It was measured on this machine on the second of December 2026: the
        // provider was silent for a moment while the extension was put back
        // in place and the machine was in the dark, and that silence stayed
        // in the row. The provider was stopped at 16:16:38 and the entry went
        // off on that first silence of the stop - and the rule says two
        // silences in a row.
        //
        // An answer is what breaks the row: a provider that answers is not a
        // provider that is gone.
        self.providerBook.noteTheProviderAnswered()
        guard providerBook.isHolding() else { return }
        guard !theMachineIsBeingAsked else { return }
        theMachineIsBeingAsked = true
        // The generation of the entry of the dns proxy at the moment the
        // question goes out: the answer is compared with it when it comes
        // back.
        let question = DNSTheAnswerOfTheMachine.theQuestionNow(book: self.theBookOfTheEntry)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let cameBack = DNSProxyProbe.whatCameBackFromTheMachine()
            let dark = cameBack.isDark
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.theMachineIsBeingAsked = false
                // An answer that comes back after a write of the entry landed
                // says what the entry was before that write: it is thrown
                // away, and it does not decide what the entry is now.
                guard !self.theAnswerOfTheMachineIsStale(question, from: .theCheckOfTheProvider) else { return }
                self.noteHowTheMachineCameBack(cameBack, from: .theCheckOfTheProvider)
                let darks = self.noteWhatTheMachineSaid(dark, from: .theCheckOfTheProvider)
                self.applyTheProviderDecision(self.providerBook.note(providerAnswers: true,
                                                                     machineHasAName: !dark,
                                                                     darksInARow: darks))
            }
        }
    }

    // What the book of the provider says.
    private func applyTheProviderDecision(_ decision: DNSProviderBook.Decision) {
        switch decision {
        case .none:
            return
        case .turnItOff:
            // The provider is not there and the machine has no name. The
            // entry goes off: the machine asks the resolver of the network
            // again, and it walks in plain text - but it has a name.
            //
            // The hold is a new thing, and the chance of the new hold has
            // not been given yet: the clock of the chance starts over with
            // it. It was measured on this machine on the twenty eighth of
            // November 2026 that a new hold used to wait for the time that
            // was left of the interval of the last chance of the hold
            // before it - three hundred and two seconds of plain text for
            // the names of the machine, while the provider was back and
            // the machine had a way out of the dark.
            providerChance.aNewHoldOpened()
            AppLog.write("the provider of the dns proxy is not there: the chance comes at once, the clock of the last chance is forgotten")
            dnsOnHold = true
            addLog("INFO", L10n.t("The DNS proxy did not answer and this machine has no name. The entry is turned off, so the names come from the network again."))
            AppLog.write("the dns proxy did not answer and the machine had no name: the entry is turned off", level: "ERROR")
            applyDNSProxy(from: "the provider")
        case .turnItOn:
            dnsOnHold = false
            addLog("INFO", L10n.t("The DNS proxy is answering again: the entry is turned on."))
            AppLog.write("the dns proxy is answering again: the entry is turned on", level: "INFO")
            applyDNSProxy(from: "the provider")
        case .turnItOffWhileTheProviderAnswers:
            // The provider answers and the machine has no name.
            //
            // The entry is on, and what it answers is a failure: every client
            // behind the gateway gets an empty answer. The entry in that shape
            // is a door that opens onto nothing, so it goes off, and the
            // machine asks the resolver of the network again.
            //
            // The clock of the chance is NOT forgotten: the hold of the
            // provider is not a new hold - the provider is there - and the
            // chance is the only way out of the hold. Forgetting the clock
            // here would make the chance come at once and again, and the
            // entry would be on and off every thirty seconds.
            //
            // It was measured on this machine on the thirtieth of November
            // 2026: the entry was on from 21:34:25 to 21:36:39 while the
            // provider was answering and the machine had no name, and the
            // extension counted 2524 questions and 8 answers in that time.
            AppLog.write("the provider of the dns proxy answers and the machine has no name: the entry goes off, the clock of the chance is not forgotten", level: "WARN")
            addLog("WARN", L10n.t("The DNS proxy is answering, but this machine has no name. The entry is turned off, so the names are asked of the network again."))
            applyDNSProxy(from: "the provider")
        }
    }

    // when the entry of the dns proxy was written again the last time
    private var lastDNSRewriteAt = Date.distantPast
    // how often the entry of the dns proxy is written again when it does not answer
    private let dnsRewriteInterval: TimeInterval = 60

    // when the entry was looked at the last time, and how often
    private var lastDNSCheckAt = Date.distantPast
    private let dnsCheckInterval: TimeInterval = 30

    // One write of the entry of the dns proxy at a time.
    //
    // The app writes the entry from several places, and two of them can be
    // on their way at the same time: the rewrite and the provider, the check
    // and the chance. The system lets the write that lands first win, and
    // refuses the other one with "configuration is stale" - the app is the
    // one that makes its own copy stale.
    //
    // The gate is held from the reading of the entry to the answer of the
    // system about the write. A request that comes while it is held is not a
    // second write: it is a note that somebody wants the entry written, and
    // it is written after the one that is on its way.
    private var theGateOfTheWrite = EntryWriteGate()

    // The book of the entry of the dns proxy.
    //
    // It is the one place that says what the state of the entry is and how
    // many writes of it have landed. The number of the writes is what tells
    // a half that comes late whether the state it holds is old.
    //
    // The book is one, and not one per reader: the entry of the dns proxy is
    // one slot in the system and the app is one process.
    private let theBookOfTheEntry = DNSEntryBook.shared

    // How long a write of the entry may hold the gate before the gate is
    // let go of it.
    //
    // The system stopped answering about a write of the entry on this
    // machine (the 26th of November 2026), and a gate that is held for ever
    // is an entry that is never written again - the machine walks in plain
    // text. The number is the longest wait that was measured for a write
    // (12.9 seconds), with a wide margin.
    private let theGateHoldsFor: TimeInterval = 30

    // the timer that keeps an eye on the DNS proxy entry
    private var dnsCheckTimer: Timer?

    private func startDNSCheckTimer() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard self.dnsCheckTimer == nil else { return }
            self.dnsCheckTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
                self?.ensureDNSProxyEntry()
                // The provider is asked whether it is answering, whatever the
                // entry says. The entry can be off because the provider was
                // not there, and the way back is the provider answering again
                // - so the question has to be asked even when the entry is
                // off and nothing is written.
                self?.checkTheDNSProxyAnswers()
            }
        }
    }

    private func stopDNSCheckTimer() {
        DispatchQueue.main.async { [weak self] in
            self?.dnsCheckTimer?.invalidate()
            self?.dnsCheckTimer = nil
        }
    }

    // MARK: - the fallback: the machine must not be left in the dark

    // The dns proxy of this app is the way out of the machine to the names of
    // the network: it asks a resolver that speaks tls, and when that road is
    // closed it asks a resolver on the other side of the world.
    //
    // When both roads are closed the extension can only say "the question was
    // not answered", and the machine is left in the dark: no name is known,
    // and nothing that uses a name can be reached. That is what happened on
    // this machine after it woke up on the 22nd of November 2026, and the way
    // out of it was to turn the dns proxy off by hand.
    //
    // So the machine is asked now and then whether it can get an answer, and
    // the dns proxy is turned off for a while when the answer says that it
    // cannot. The switch of the person is not touched: the program turns the
    // entry off for a moment, and it turns it on again by itself.
    private func checkTheWayOutOfTheMachine() {
        guard isDNSEnabled else { return }
        let now = Date()
        if dnsFallback.holding {
            // The entry is off while the hold is on, so the machine is asked
            // through the resolver of the network now - and that answer says
            // nothing about the way out of this app. The way out is tried
            // again instead: the entry is written again and the machine is
            // asked whether it can get an answer now.
            guard dnsFallback.mayTry(now: now) else { return }
            // The try is not made while the hold of the provider is open.
            //
            // The try writes the entry of the dns proxy on and asks the
            // machine whether it can get a name. But the hold of the provider
            // says that the entry is off, and the write of the try is not the
            // one that wins: the entry stays off, and the questions of the try
            // go to the resolver of the network and not to the road of the
            // provider. The try would then measure the network and not the
            // way out of this app.
            //
            // It was measured on this machine on the thirtieth of November
            // 2026: the try of 22:54:47 asked six questions in ninety seconds
            // and the entry was off the whole time - a minute and a half of
            // the machine asking a road that was not there.
            //
            // The way out of the hold of the provider is the chance of the
            // provider, and the chance comes on its own time.
            guard !providerBook.isHolding() else { return }
            // A try that is on its way is left alone. The try asks the road
            // for a minute and a half now, and the check of the machine comes
            // every fifteen seconds: without this the entry of the dns proxy
            // would be written again under the try, and the provider would be
            // stopped and started while the try is asking the road.
            guard !theMachineIsBeingAsked else { return }
            dnsOnHold = false
            applyDNSProxy(from: "the way out")
            askTheMachineAfterTheProxyIsBack { darks in
                let decision = self.dnsFallback.noteTrial(darkAnswers: darks, now: Date())
                self.applyTheDecision(decision)
            }
            return
        }
        // The machine is asked now and then. The question is asked more often
        // when the last answer was a failure: a road can be closed for a
        // moment, and the machine should not stay in the dark for long when it
        // is not.
        let interval = lastTheMachineWasDark ? dnsAlarmInterval : dnsIdleInterval
        guard now.timeIntervalSince(lastTheMachineWasAskedAt) > interval else { return }
        askTheMachineNow()
    }

    // The machine is asked right away.
    private func askTheMachineNow() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isDNSEnabled else { return }
            // The clock of the question only moves when the question is
            // asked.
            //
            // It did not before: the clock moved before the question, and a
            // question that was not asked - another road was asking the
            // machine at that moment - held the next one back for a whole
            // interval. The machine that is in the dark was then asked every
            // minute instead of every thirty seconds, and the window that
            // this round is about was longer than it had to be.
            guard !self.theMachineIsBeingAsked else { return }
            self.lastTheMachineWasAskedAt = Date()
            self.askTheMachine(from: .theWayOut) { dark in
                let darks = self.noteWhatTheMachineSaid(dark, from: .theWayOut)
                let decision = self.dnsFallback.note(darksInARow: darks, now: Date())
                self.applyTheDecision(decision)
            }
        }
    }

    // Asks the machine whether it can get an answer for a name.
    //
    // The question goes to the resolver of the machine, which is the dns proxy
    // of this app while the entry is on. The answer says whether somebody
    // answered at all.
    //
    // Only one question is on its way at a time: the answer of a question that
    // is not there yet is not needed, and two of them at once would say
    // nothing about the road that one of them is about.
    private func askTheMachine(from road: TheRoadThatAsked, _ done: @escaping (Bool) -> Void) {
        guard !theMachineIsBeingAsked else { return }
        theMachineIsBeingAsked = true
        // The generation of the entry of the dns proxy at the moment the
        // question goes out: the answer is compared with it when it comes
        // back.
        let question = DNSTheAnswerOfTheMachine.theQuestionNow(book: self.theBookOfTheEntry)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let cameBack = DNSProxyProbe.whatCameBackFromTheMachine()
            let dark = cameBack.isDark
            DispatchQueue.main.async {
                self?.theMachineIsBeingAsked = false
                // An answer that comes back after a write of the entry landed
                // says what the entry was before that write: it is thrown
                // away whole, and the road that asked it is told that nothing
                // came of it. The road that is not called is the chance of
                // the provider and the check of the way out, and neither of
                // them writes the entry of the dns proxy on a dark answer
                // that is stale.
                if let self = self, self.theAnswerOfTheMachineIsStale(question, from: road) {
                    return
                }
                self?.noteHowTheMachineCameBack(cameBack, from: road)
                done(dark)
            }
        }
    }

    // The try: the entry is written back, and the machine is asked again.
    //
    // The proxy of this app needs a moment to come back after the entry was
    // written: the system took eight and a half seconds to bring the provider
    // back on this machine on the 22nd of November 2026. A question that is
    // asked before the provider is back is a question that nobody answers, and
    // the try would say that the road is closed when it is open - the machine
    // would stay in the dark and the entry would be a door that could be shut
    // but not opened.
    //
    // So the proxy is waited for first, and the road is asked after it.
    //
    // The road is asked more than once, and the number of dark answers in a
    // row is what is judged - the same rule as everywhere else in the
    // program. It was measured on this machine on the 23rd of November 2026:
    // the address of the wi-fi takes about three seconds to come, and a try
    // that asked once while the wi-fi was coming back left the machine in the
    // dark for five more minutes.
    //
    // The try asks five times, fifteen seconds apart, and it gives up only
    // when they are all dark. It was measured on this machine on the 23rd of
    // November 2026: the road of the app was still closed forty four seconds
    // after the network of the machine came back, and the try of 11:12:51
    // gave up twenty eight seconds after it began. Sixteen seconds too early.
    private func askTheMachineAfterTheProxyIsBack(_ done: @escaping (Int) -> Void) {
        guard !theMachineIsBeingAsked else { return }
        theMachineIsBeingAsked = true
        DispatchQueue.global(qos: .utility).async {
            AppLog.write("the try of the way out: waiting for the dns proxy to come back")
            // The road of the extension is watched while the try asks the
            // machine: the machine is in the dark while the entry of the dns
            // proxy is on and that road is not there, and the try does not
            // have to sit out the whole of its interval when the road opens.
            let darks = DNSProxyProbe.countTheDarks(roadOpenedAt: { self.roadOfTheExtension.opened })
            DispatchQueue.main.async {
                self.theMachineIsBeingAsked = false
                AppLog.write("the try of the way out: the road gave \(darks) dark answer(s) in a row")
                done(darks)
            }
        }
    }

    // What the book of the darkness says.
    private func applyTheDecision(_ decision: DNSFallbackBook.Decision) {
        switch decision {
        case .none:
            return
        case .hold:
            holdTheDNSProxy()
        case .release:
            releaseTheDNSProxy()
        }
    }

    // The dns proxy is turned off for a while.
    //
    // The machine is asked through the resolver of the network from now on,
    // and it has a way out to the names again. The names leave the machine in
    // plain text while the hold is on - that is the price of a machine that
    // has a network at all, and it is what the way out of the problem of the
    // 22nd of November 2026 was.
    private func holdTheDNSProxy() {
        dnsOnHold = true
        // The row of the darks is over: the hold opens on two dark answers in
        // a row, and the row starts over then.
        theDarksOfTheMachine.forget()
        // what the extension said about its road is of no use any more: the
        // provider is stopped while the hold is on, and the road of a provider
        // that is not running is not there.
        roadOfTheExtension.forget()
        addLog("WARN", L10n.t("The DNS proxy was turned off: this machine could not get an answer for a name. The names are asked of the network until the way out works again."))
        AppLog.write("the dns proxy was turned off: the machine could not get an answer for a name", level: "ERROR")
        applyDNSProxy(from: "the fallback")
    }

    // The dns proxy is on again: the machine gets an answer for a name again.
    private func releaseTheDNSProxy() {
        dnsOnHold = false
        // The machine sees the light again: the row of the darks is over, and
        // the next dark answer is the first of a new row.
        theDarksOfTheMachine.forget()
        addLog("INFO", L10n.t("The DNS proxy is on again: this machine gets an answer for a name again."))
        AppLog.write("the dns proxy is on again", level: "INFO")
    }

    // The first answer after the entry of the dns proxy was written.
    //
    // The entry is on, and the names of the machine go to the provider of
    // this app from that moment on. If the provider does not answer the
    // machine at all, the machine has no name for anything - and the entry is
    // turned off, so that the machine is asked through the resolver of the
    // network again.
    //
    // It was measured on this machine on the twenty fifth of November 2026:
    // the app wrote the entry at 14:43:32 and the tunnel was up at 14:44:11,
    // and the machine had no name for those thirty eight seconds. The way out
    // of that is not to wait longer - the old way out was the try, six
    // questions fifteen seconds apart, and a minute and three quarters of
    // darkness after every write - but to let the machine go back to the
    // resolver of the network while the way out is being built.
    //
    // The provider is waited for first: it starts because the entry was
    // written, and a question that is asked before the provider is back says
    // that the machine is in the dark when the system is the one that is late.
    //
    // The question is a name that is not a name, and it is a new one every
    // time. It was measured on this machine on the twenty fifth of November
    // 2026 that the answer of the provider comes back in no time at all,
    // while the question that was asked here before this round - a name under
    // .test, which goes out to the resolvers of the other side of the world -
    // cost four hundred and twenty milliseconds in the middle and six
    // thousand three hundred and fifty three at the most, and was not
    // answered at all four times out of thirty. The queue of the provider was
    // the reason, and it said so itself: twenty three thousand six hundred
    // and fifty one questions were too late already.
    private func watchTheFirstAnswer() {
        guard !theFirstAnswerIsBeingWatched else { return }
        theFirstAnswerIsBeingWatched = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let theProviderAnswered = DNSProxyProbe.waitForTheProvider(
                timeout: DNSFirstAnswerWatch.providerWait,
                isAnswering: { DNSProxyProbe.isAnswering(timeout: DNSFirstAnswerWatch.answerWait) })
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.theFirstAnswerIsBeingWatched = false
                let decision = DNSFirstAnswerWatch.decide(theProviderAnswered: theProviderAnswered)
                switch decision {
                case .none:
                    AppLog.write("the dns proxy is answering the machine: the entry is left on")
                case .hold:
                    AppLog.write("the DNS proxy was written and its provider did not come back: the entry is turned off", level: "ERROR")
                    // The row of the darks is over: the machine had no name
                    // right after the write, and the row starts over.
                    self.theDarksOfTheMachine.forget()
                    let book = self.dnsFallback.noteTheWriteLeftTheMachineInTheDark(now: Date())
                    self.applyTheDecision(book)
                }
            }
        }
    }

    // the book of the darkness
    private var dnsFallback = DNSFallbackBook.Book()
    // the book of the provider that is not there
    //
    // It is a book of its own and not a part of the book of the darkness: the
    // provider being gone is a fault of the extension, and the roads being
    // dark is a fault of the network. The two are told apart, so that the one
    // that is not the network can be put right without waiting for the tries
    // of the other.
    private var providerBook = DNSProviderBook.Book()
    // when the road of the extension opened the last time
    //
    // The extension says it in the unified log, and the try of the way out
    // reads it: the machine is in the dark while the entry of the dns proxy
    // is on and that road is not there.
    private let roadOfTheExtension = ExtensionRoadState()
    // when the machine was asked the last time
    private var lastTheMachineWasAskedAt = Date.distantPast
    // was the answer of the machine a failure the last time
    private var lastTheMachineWasDark = false
    // is a question on its way
    private var theMachineIsBeingAsked = false
    // is the first answer after a write being waited for
    //
    // One at a time: the watch asks the machine about the write, and a second
    // watch would ask it about another write while the first one is still
    // waiting.
    private var theFirstAnswerIsBeingWatched = false

    // How often the machine is asked when everything is fine.
    //
    // The question goes out to the road of the resolvers that speak tls and
    // to the road of the other side of the world, and it is written down in
    // the log of the extension every time. A name that is asked now and then
    // keeps that log from growing for nothing.
    //
    // A minute is the wait: the machine is without a way out to the names of
    // the network until the hold comes, and a hold that comes late is a hold
    // that comes too late.
    private let dnsIdleInterval: TimeInterval = 60

    // How often the machine is asked when the last answer was a failure.
    private let dnsAlarmInterval: TimeInterval = 30

    // The timer that asks the machine whether it can get an answer.
    private var dnsFallbackTimer: Timer?

    private func startDNSFallbackTimer() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard self.dnsFallbackTimer == nil else { return }
            self.dnsFallbackTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                self?.checkTheWayOutOfTheMachine()
            }
        }
    }

    // The notice says the tunnel is connected, and it may be the notice of a
    // start that is over.
    //
    // A notice of a start that is not the one of now begins nothing: the
    // attempt of the start of now is known the moment its token is handed out,
    // and the notice of the attempt before must not take the round from the
    // tunnel of the start of now. The object of the session does not tell the
    // attempts apart - the same object may be given to both starts - so the
    // attempt is what is asked.
    //
    // The list of the start is bound to the tunnel only when the round was
    // begun for the attempt of that start. A tunnel that is told to be
    // connected again is the tunnel that is up, and it carries the list it
    // carried: nothing is bound again.
    private func theTunnelCameUp(ofTheSession session: NETunnelProviderSession, token: Int) {
        // What the notice may do is decided in one place, and the notice of a
        // start that is not the one of now begins nothing: the tunnel of the
        // start of now is read again there.
        guard let begun = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsUp(
            ofTheSession: session, token: token,
            theTokens: self.theTokensOfTheStarts,
            theSilence: &self.theSilenceOfTheChannel.theSilence,
            theList: &self.theListThatGoesInWithTheStart,
            theTunnelOfNowIsUp: self.theSessionSaysThatTheTunnelIsUp) else { return }
        // The round may be the one of the tunnel that was read again, and
        // that tunnel is not the one of the notice: everything is done for the
        // session of the round.
        guard let theSessionOfTheRound = begun.session as? NETunnelProviderSession else { return }
        self.theFirstComingUpOfTheTunnel(ofTheSession: theSessionOfTheRound, round: begun.round)
    }

    // Whether the session says that its tunnel is up, asked at this moment.
    private func theSessionSaysThatTheTunnelIsUp(_ session: NSObject) -> Bool {
        return (session as? NETunnelProviderSession)?.status == .connected
    }

    // Everything that belongs to the first coming up of a tunnel, after its
    // round was begun. It is done once per tunnel and only here: a notice
    // that says the tunnel is connected again is about the tunnel that is up,
    // and the configuration and the rules were sent to it already.
    private func theFirstComingUpOfTheTunnel(ofTheSession session: NETunnelProviderSession, round: Int) {
        // The round is the one that was just begun, and everything that
        // belongs to the first coming up of a tunnel follows - once: the
        // handshake, the watch, the configuration, and the list of the start.
        self.setupLogPolling(session: session, round: round)
        self.theTunnelIsUp(session: session)
        self.theListOfTheStartGoesToTheTunnel(session: session)
    }

    // Everything that belongs to the first coming up of a tunnel, after its
    // round was begun. It is done once per tunnel and only here: a notice
    // that says the tunnel is connected again is about the tunnel that is up,
    // and the configuration and the rules were sent to it already.
    private func theTunnelIsUp(session: NETunnelProviderSession) {
        // The tunnel is up: the counter of the repairs goes back to
        // zero, and a repair that is on its way is not needed any more.
        //
        // The tunnel is not coming up any more: it is up.  The marks of a
        // tunnel that is coming up are taken away, so that the person can ask
        // for a restart again.
        theTunnelThatIsComingUp.theTunnelIsNotComingUpAnyMore()
        tunnelRepairAttempts = 0
        tunnelRepairInFlight = false
        // The order of the start is written down here, so that it can
        // be seen afterwards: the log of the agent and the log of the
        // app are the same file, and the agent starts the app at the
        // login. What the person sees in it is when the app was
        // there and when the traffic of the machine was taken over.
        AppLog.write("the tunnel is up, the traffic of the machine is proxied")
        UpstreamWait.appendLoginLog("the tunnel is up, the traffic of the machine is proxied")
        // The list that goes with the start of the tunnel is the one of right
        // now, and the app waits for the line of the extension that says that
        // it is in the table.
        rememberTheListThatHasToBeRunning()
        // The DNS proxy entry is looked at here, and it is not written
        // again unless it is off or it points at another extension.
        //
        // It used to be written again on every start of the tunnel, and
        // that is what broke it: the entry names the extension, and
        // the system stops every provider of an extension whose
        // configuration it writes again - the tunnel as well. The
        // tunnel was down right after it came up, and nothing brought
        // it back.
        ensureDNSProxyEntry()
        if !proxyConfigs.isEmpty {
            sendProxyConfigsToExtension(session: session)
        }
    }

    // The list that goes with the start of the tunnel. It is sent once per
    // tunnel, and only here.
    //
    // It goes into the book of the changes like any other list: the clear
    // that comes with it empties the table of the extension, and a change of
    // the rules window may have put its rules in while this list was on its
    // way.
    //
    // It is not sent when the channel has answered nothing for a row of
    // tunnels: the message would be handed over and never answered.
    //
    // It is not sent only then. The list that went in with the start of this
    // tunnel is the list of the preferences of now, and the two are told
    // apart by their identity: a list that was saved between the ask for the
    // start and the tunnel being up is another list, and a tunnel that the
    // system brought up on its own carries no list of the app at all. Both
    // are sent over the channel like any other list.
    //
    // The handshake of this tunnel has not said anything yet, so the row does
    // not include the tunnel of now, and the first tunnel after the app
    // started always sends.
    private func theListOfTheStartGoesToTheTunnel(session: NETunnelProviderSession) {
        if channelSilence.holdsTheRuleSync,
           theListThatGoesInWithTheStart.theListOfNowIsTheOneThatWentIn(
               identityOfNow: identityOfTheListOfThePreferences()) {
            AppLog.write(channelSilence.theLineOfTheStart(), level: "WARN")
        } else {
            let change = ruleSyncBook.currentChange()
            let gate: RuleSyncGate = { [weak self] body in
                guard let self = self else { return false }
                return self.ruleSyncBook.runIfCurrent(change) { body() }
            }
            RuleManager.loadRulesFromUserDefaults(session: session, gate: gate) { outcome in
                if case .theRulesAreIn(let count) = outcome, count > 0 {
                    self.addLog("INFO", L10n.f("Loaded %@ rule(s) from local storage", "\(count)"))
                }
            }
        }
    }

    // The notice says the tunnel is down.
    //
    // What it may do is decided in one place: the round of the tunnel of this
    // session is ended, the list of the attempt whose tunnel went down is not
    // running any more, and the tunnel of the attempt of now is read again -
    // its own notice was about the tunnel that was up before, and it is not
    // going to come again.
    private func theTunnelWentDown(ofTheSession session: NETunnelProviderSession) {
        guard let begun = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsDown(
            ofTheSession: session,
            theTokens: self.theTokensOfTheStarts,
            theSilence: &self.theSilenceOfTheChannel.theSilence,
            theList: &self.theListThatGoesInWithTheStart,
            theTunnelOfNowIsUp: self.theSessionSaysThatTheTunnelIsUp) else { return }
        guard let theSessionOfTheRound = begun.session as? NETunnelProviderSession else { return }
        self.theFirstComingUpOfTheTunnel(ofTheSession: theSessionOfTheRound, round: begun.round)
    }

    // The tunnel of the attempt of now is read again, and it is said to be up
    // when it is up.
    //
    // This is the one place that asks for it besides the notices: the attempt
    // of now is written on the main queue after the start was asked for, and
    // the tunnel may be up before that.
    private func theTunnelOfTheStartOfNowIsReadAgain() {
        guard let begun = TheNoticesOfTheTunnel.theTunnelOfNowIsReadAgain(
            theTokens: self.theTokensOfTheStarts,
            theSilence: &self.theSilenceOfTheChannel.theSilence,
            theList: &self.theListThatGoesInWithTheStart,
            theTunnelOfNowIsUp: self.theSessionSaysThatTheTunnelIsUp) else { return }
        guard let theSessionOfTheRound = begun.session as? NETunnelProviderSession else { return }
        self.theFirstComingUpOfTheTunnel(ofTheSession: theSessionOfTheRound, round: begun.round)
    }

    private func reloadAndStartTunnel(manager: NETransparentProxyManager) {
        manager.loadFromPreferences { [weak self] loadError in
            guard let self = self else { return }

            if let loadError = loadError {
                self.addLog("ERROR", L10n.f("Failed to reload preferences: %@", loadError.localizedDescription))
                // The start did not go out: the tunnel is not coming up any
                // more, and the person may ask for it again.
                DispatchQueue.main.async { self.theTunnelThatIsComingUp.theTunnelIsNotComingUpAnyMore() }
                return
            }

            guard let session = manager.connection as? NETunnelProviderSession else {
                // There is no session to ask: the start did not go out, and the
                // tunnel is not coming up any more.
                DispatchQueue.main.async { self.theTunnelThatIsComingUp.theTunnelIsNotComingUpAnyMore() }
                return
            }

            // The person stopped the tunnel in the meantime - the app is going
            // away, or the switch was pressed. It is not started again behind
            // their back.
            //
            // The asking of the mark and the start of the tunnel are one thing,
            // under one lock: a stop that comes in between must not let the
            // start go out. The callback of the system comes on a thread of
            // its own, and the stop of the person comes on another one, so
            // without the lock the two could pass each other and the tunnel
            // would come up behind the back of the person who stopped it.
            var theTunnelWasStarted = false
            _ = self.manualStop.runIfNotStoppedByHand {
                theTunnelWasStarted = true

                // This is a new attempt of the start of the tunnel, and the
                // identity of the list that went in with the attempt before
                // is of no use to it.
                //
                // The token of the attempt is handed out here, in the moment
                // the start is asked for: the answer of the system comes
                // late, and a late answer of an attempt that is over must
                // write nothing for the attempt of now.
                let token = self.theTokensOfTheStarts.theStartIsAskedFor(ofTheSession: session)
                DispatchQueue.main.async {
                    self.theListThatGoesInWithTheStart.aStartIsBeingMade(withTheToken: token)
                    // The tunnel of this start may be up already - the start
                    // was asked for on a thread of the system, and the notice
                    // that says it is up comes on the main queue, which may
                    // have got to it before this. A round is not begun for a
                    // tunnel before the attempt is written - the list of the
                    // start could not be bound to it - so the tunnel is read
                    // again here, and this is where it gets its round.
                    self.theTunnelOfTheStartOfNowIsReadAgain()
                }

                // The status of the tunnel is watched from here on.
                //
                // The observer is registered before the start is asked for, so
                // that a tunnel that comes up at once is not missed. It is not
                // taken away when the tunnel comes up: the tunnel goes down
                // and comes up again now and then, and the tunnel of the
                // second time is a tunnel of its own - a new round, a new
                // handshake, and a list that goes over the channel like any
                // other list.
                //
                // The token of the attempt is carried by it: an observer of an
                // attempt that is over writes nothing.
                let observer = NotificationCenter.default.addObserver(
                    forName: .NEVPNStatusDidChange,
                    object: session,
                    queue: .main
                ) { [weak self] _ in
                    guard let self = self else { return }
                    // The tunnel is down. The round of it is over at once, and
                    // the list that went in with it is not running any more.
                    //
                    // The notice of the system comes at once, and the keeper
                    // looks at the tunnel every ten seconds: in the window in
                    // between, a callback of the handshake of the tunnel of
                    // before can still write the state of the channel and the
                    // count of the silent tunnels.
                    //
                    // The round is ended without asking the token. The notice
                    // is about the session, and the status is read now: a
                    // session that is down has no tunnel of the app up,
                    // whatever attempt is the one of now. An observer of an
                    // attempt that is over sees the same session and ends the
                    // round just as well - otherwise a tunnel that goes down
                    // while another start is being asked for would keep its
                    // round, and a callback of its handshake would still
                    // write the count of the silent tunnels.
                    //
                    // The round that is ended is the one of the tunnel of
                    // this session. A session that is not the one of the
                    // tunnel that is up says nothing about it: the tunnel
                    // that is up goes on, and its round is not ended by a
                    // notice of a session that carries no tunnel of the app.
                    if session.status == .disconnected || session.status == .invalid {
                        self.theTunnelWentDown(ofTheSession: session)
                        return
                    }
                    guard session.status == .connected else { return }
                    self.theTunnelCameUp(ofTheSession: session, token: token)
                }
                // The observers of the attempts that are over are taken away,
                // unless the tunnel that is up belongs to their session: the
                // observer of that session is the one that sees the tunnel
                // that is up go down. The session of an attempt is not always
                // the object of the session of the attempt before - the
                // managers are loaded again for every start - so the observer
                // of the attempt before may be the only one that gets the
                // notice of the tunnel that is up.
                DispatchQueue.main.async {
                    let theSessionThatSaidItIsUp = self.channelSilence.theSessionThatSaidItIsUp
                    self.tunnelStatusObservers.removeAll { entry in
                        if self.channelSilence.aTunnelIsUp,
                           ObjectIdentifier(entry.session) == theSessionThatSaidItIsUp { return false }
                        NotificationCenter.default.removeObserver(entry.observer)
                        return true
                    }
                    self.tunnelStatusObservers.append((observer: observer, session: session))
                }

                do {
                    DispatchQueue.main.async { self.watchTunnelStart(session: session, token: token) }
                    // The rules and the proxy list go with the start of the tunnel. The
                    // system hands them to the extension, and they never touch a file:
                    // the provider channel is the normal way, but the system checks that
                    // channel against the app's signature, and a build that is not signed
                    // by a developer never gets a message through. Then the extension has
                    // no rules at all and proxies nothing.
                    let options = self.tunnelStartOptions()
                    // The identity of the list that goes in with this start is read
                    // out of the options themselves, so that it is the identity of
                    // the list that went in with this start.
                    let identityOfTheListThatGoesIn = self.identityOfTheListThatGoesIn(with: options)
                    try session.startTunnel(options: options)
                    // The start went through: the list that went in with it is
                    // remembered, and it is remembered for this start only.
                    //
                    // The token says which start it was: a start that is over
                    // writes nothing, and the list of the attempt of now is
                    // not the list of the attempt before.
                    DispatchQueue.main.async {
                        if self.theListThatGoesInWithTheStart.isTheStartOfNow(token) {
                            self.theListThatGoesInWithTheStart.theStartWentThrough(
                                withTheIdentityOf: identityOfTheListThatGoesIn)
                        }
                    }
                    AppLog.write("rule sync restart: the tunnel was asked to start")
                    DispatchQueue.main.async {
                        self.isProxyActive = true
                        self.addLog("INFO", L10n.t("Proxy tunnel started"))
                    }
                } catch {
                    // The start did not go through: nothing went in with it, and
                    // no tunnel of the app is carrying the list.
                    //
                    // A start that is over writes nothing: the list that went
                    // in with the attempt of now stays what it is.
                    DispatchQueue.main.async {
                        if self.theListThatGoesInWithTheStart.isTheStartOfNow(token) {
                            self.theListThatGoesInWithTheStart.theStartDidNotGoThrough()
                        }
                    }
                    DispatchQueue.main.async {
                        self.tunnelStartPending = false
                        // The start did not go through: the tunnel is not
                        // coming up any more, and the person may ask for it
                        // again.
                        self.theTunnelThatIsComingUp.theTunnelIsNotComingUpAnyMore()
                    }
                    AppLog.write("rule sync restart: the tunnel did not start: \(error.localizedDescription)")
                    self.addLog("ERROR", L10n.f("Failed to start tunnel: %@", error.localizedDescription))
                }
            }
            if !theTunnelWasStarted {
                AppLog.write("rule sync restart: the tunnel was not started: the person stopped it")
                // The person stopped the tunnel in the meantime: it is not
                // coming up any more.
                DispatchQueue.main.async { self.theTunnelThatIsComingUp.theTunnelIsNotComingUpAnyMore() }
            }
        }
    }

    // a start that macOS stops again at once, or that never finishes, is reported with the reason macOS
    // recorded. the first time, the saved network configuration is removed and created again, a bad one
    // is the usual cause. the second time the user gets the steps to do by hand.
    //
    // The token of the attempt is carried by the watch: the watch of an
    // attempt that is over asks nothing, and it fails nothing.
    // Whether the repair of the attempt that failed may go on, asked at the
    // moment of the caller - on the main queue, where the notices of the
    // tunnel come.
    private func theRepairMayStillGoOn(_ theAttemptThatFailed: Int,
                                       theNumberOfTheTunnelWhenItFailed: Int) -> Bool {
        return theTokensOfTheStarts.askUnderTheLock { theLastTokenHandedOut, _ in
            TheAnswerOfAnOlderStart.theRepairMayGoOn(
                theLastTokenHandedOut: theLastTokenHandedOut,
                theAttemptThatFailed: theAttemptThatFailed,
                aTunnelIsUp: channelSilence.aTunnelIsUp,
                theNumberOfTheTunnelWhenItFailed: theNumberOfTheTunnelWhenItFailed,
                theNumberOfTheTunnelThatIsUp: channelSilence.theNumberOfTheTunnelThatIsUp)
        }
    }

    private func watchTunnelStart(session: NETunnelProviderSession, token: Int) {
        tunnelStartPending = true
        // The attempt is begun: the start has thirty seconds to go through,
        // the same limit the watch of the attempt gives it up on.  The mark of
        // a tunnel that is coming up is given that limit again, so that it
        // does not go away while the attempt is still on its way.
        theTunnelThatIsComingUp.aStartIsOnItsWayNow(
            until: Date().addingTimeInterval(TheTunnelThatIsComingUp.theLimitOfTheStart))
        tunnelWatchdog?.cancel()
        if let old = tunnelFailureObserver { NotificationCenter.default.removeObserver(old) }
        var sawConnecting = false
        tunnelFailureObserver = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: session, queue: .main) { [weak self] _ in
            guard let self = self, self.tunnelStartPending else { return }
            switch session.status {
            case .connecting:
                sawConnecting = true
            case .connected:
                self.tunnelStartPending = false
                self.tunnelWatchdog?.cancel()
            case .disconnected, .invalid:
                // The watch of an attempt that is over fails nothing: the
                // list that went in with the attempt of now stays what it
                // is, and the round of the tunnel of now is not the round of
                // the tunnel of before.
                if sawConnecting, self.theListThatGoesInWithTheStart.isTheStartOfNow(token) {
                    self.tunnelStartFailed(session: session, theAttemptThatFailed: token,
                                           why: L10n.t("The tunnel stopped before it was ready"))
                }
            default:
                break
            }
        }
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self = self, self.tunnelStartPending, session.status != .connected else { return }
            AppLog.write("rule sync restart: the tunnel did not start in 30 seconds")
            // The watch of an attempt that is over fails nothing.
            if self.theListThatGoesInWithTheStart.isTheStartOfNow(token) {
                self.tunnelStartFailed(session: session, theAttemptThatFailed: token,
                                       why: L10n.t("The tunnel did not start in 30 seconds"))
            }
        }
        tunnelWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: watchdog)
    }

    //
    // The repair that the failure asks for is bound to the attempt that
    // failed. Its answers come back later, and a start may have been asked
    // for in between - or a tunnel may have come up: the repair takes the
    // saved network configuration out of the system and asks for the
    // extension again, and that stops a tunnel that is up. So it is asked,
    // before every step, whether nothing came after the attempt that failed.
    private func tunnelStartFailed(session: NETunnelProviderSession, theAttemptThatFailed: Int, why: String) {
        guard tunnelStartPending else { return }
        tunnelStartPending = false
        tunnelWatchdog?.cancel()
        // The start was given up on: the tunnel is not coming up any more, and
        // the person may ask for it again.
        theTunnelThatIsComingUp.theTunnelIsNotComingUpAnyMore()
        // The start of the tunnel was given up on: no tunnel of it ever came
        // up, so nothing went in with it. A tunnel that the system brings up
        // later carries no list of the app, and the list is sent to it.
        theListThatGoesInWithTheStart.theStartDidNotGoThrough()
        // The round of the tunnel of before is over as well: a callback of it
        // that comes late is not allowed to write anything. A tunnel that is
        // up is not touched: the start that was given up on says nothing
        // about the tunnel that is up, and the callbacks of the handshake of
        // the tunnel that is up still count.
        channelSilence.theRoundIsOverUnlessATunnelIsUp()
        // The repair that led to this start is over: it did not work, and the
        // keeper is allowed to try again later.
        tunnelRepairInFlight = false
        // Nothing that came after the attempt that failed may be touched by
        // the repair: no start that was asked for since, and no tunnel that
        // came up since. The question and the work are done under the lock of
        // the tokens, so that a start that is asked for in between waits.
        let theNumberOfTheTunnelWhenItFailed = channelSilence.theNumberOfTheTunnelThatIsUp
        // The question is asked with the lock of the tokens held, and the work
        // is done under the same lock: a start that is asked for while the
        // work is going on waits for it, and its token is handed out after.
        func runIfTheRepairMayGoOn(_ work: () -> Void) -> Bool {
            var itWent = false
            theTokensOfTheStarts.runUnderTheLock {
                guard TheAnswerOfAnOlderStart.theRepairMayGoOn(
                    theLastTokenHandedOut: theTokensOfTheStarts.theLastTokenHandedOutByTheHolder,
                    theAttemptThatFailed: theAttemptThatFailed,
                    aTunnelIsUp: channelSilence.aTunnelIsUp,
                    theNumberOfTheTunnelWhenItFailed: theNumberOfTheTunnelWhenItFailed,
                    theNumberOfTheTunnelThatIsUp: channelSilence.theNumberOfTheTunnelThatIsUp) else { return }
                work()
                itWent = true
            }
            return itWent
        }
        guard runIfTheRepairMayGoOn({}) else {
            AppLog.write("rule sync restart: the start did not go through, and a start or a tunnel came after it: the tunnel that is up is watched as it was")
            return
        }
        isProxyActive = false
        TunnelRepair.lastDisconnectReason(session) { [weak self] reason in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // A tunnel may have come up while the reason was asked for. The
                // repair takes the saved network configuration out of the
                // system and asks for the extension again, and that stops a
                // tunnel that is up - so it is asked again here, at the moment
                // the answer came back.
                guard self.theRepairMayStillGoOn(theAttemptThatFailed,
                                                 theNumberOfTheTunnelWhenItFailed: theNumberOfTheTunnelWhenItFailed) else {
                    AppLog.write("rule sync restart: a start or a tunnel came up while the reason of the start that failed was asked for, so the repair does nothing")
                    return
                }
                self.addLog("ERROR", L10n.f("%@. macOS says: %@", why, reason))
                // macOS bound the tunnel to an extension whose app is gone.
                //
                // The saved network configuration carries the signature of the
                // extension of the day it was written, and the record of that
                // extension is on its way out - it was terminated and it goes
                // at the next restart. So the configuration cannot start, no
                // matter how often it is written again: it would be bound to
                // the same record.
                //
                // What can be done without a person and without a password:
                // the configuration is removed and written again, so that it
                // carries the signature of the extension that is installed
                // now. That is what the repair below does, and it is tried
                // first - it needs no root and it works on a machine where
                // the old record is still there.
                //
                // Only when that does not bring the tunnel up is the person
                // asked to take the old record out of the system by hand.
                // The command does not need a password, but the app cannot
                // always run it either.
                if ExtensionDiagnosis.isMissingProviderApp(reason: reason) {
                    if !self.tunnelRepairTried {
                        self.tunnelRepairTried = true
                        // The old records of the extension are taken out of the
                        // system first.
                        //
                        // The tunnel is bound to a record that the system has
                        // terminated. Writing the configuration again does not
                        // help by itself: the system binds it to the same
                        // record. Taking the records out does help, and it does
                        // not need a password: the tool of the system answers
                        // the user who runs it.
                        //
                        // The tool takes out every record of the bundle id, the
                        // one that was in use among them: it cannot take out
                        // one record of a bundle id, only all of them. So the
                        // extension is not in the system any more after this,
                        // and the app installs it again right away - the
                        // records that were taken out go at the next restart of
                        // the machine, which is what the system does with
                        // them, and the proxy comes back without a restart.
                        self.addLog("INFO", L10n.t("The old records of the system extension are taken out of the system."))
                        let cleanup = ExtensionCleanup.removeOldRecords()
                        if cleanup.removed > 0 {
                            self.addLog("INFO", L10n.f("Took %@ record(s) of the system extension out of the system.", "\(cleanup.removed)"))
                        } else if cleanup.failed > 0 {
                            self.addLog("ERROR", L10n.f("The old records of the system extension could not be taken out: %@", cleanup.message))
                        } else {
                            self.addLog("INFO", L10n.t("There was no old record of the system extension to take out."))
                        }
                        // macOS asks whether the extension that is installed may
                        // be replaced. It has just been taken out, so the answer
                        // is yes: the extension goes into the system again.
                        self.extensionCleanedUp = true
                        self.addLog("INFO", L10n.t("The saved network configuration points at an extension that macOS has terminated. It is removed and written again, so that it points at the extension of this build."))
                        // The configurations are taken out only when nothing
                        // came after the attempt that failed. The question is
                        // asked again when they are gone: the records take a
                        // while, and a start or a tunnel may come in between.
                        let theRemovalWasAsked = runIfTheRepairMayGoOn {
                            TunnelRepair.removeSavedConfigurations(
                                extensionIdentifier: self.extensionIdentifier,
                                runIfItMayRemove: { removal in
                                    runIfTheRepairMayGoOn(removal)
                                }) { summary in
                                DispatchQueue.main.async {
                                    guard self.theRepairMayStillGoOn(theAttemptThatFailed,
                                                                     theNumberOfTheTunnelWhenItFailed: theNumberOfTheTunnelWhenItFailed) else {
                                        AppLog.write("rule sync restart: a start or a tunnel came up while the saved configurations were taken out, so the repair does nothing")
                                        return
                                    }
                                    self.addLog("INFO", summary)
                                    // the extension is asked for again: the records that
                                    // were taken out are gone, so the one that is
                                    // installed now is the only one
                                    self.installAndStartProxy()
                                    self.applyDNSProxy(from: "the repair")
                                }
                            }
                        }
                        if !theRemovalWasAsked {
                            AppLog.write("rule sync restart: a start or a tunnel came up before the saved configurations were taken out, so the repair does nothing")
                        }
                        return
                    }
                    self.extensionProblem = ExtensionDiagnosis.missingProviderAppExplanation
                    self.extensionProblemDetails = nil
                    self.extensionProblemIsStanding = false
                    self.extensionProblemAction = .copyRemoveCommand
                    self.addLog("ERROR", ExtensionDiagnosis.missingProviderAppExplanation)
                    self.addLog("ERROR", L10n.f("Command: %@", ExtensionDiagnosis.removeOldExtensionsCommand))
                    return
                }
                if self.tunnelRepairTried {
                    self.addLog("ERROR", L10n.t("Remove the ProxiRoute entries in System Settings, Network, restart the Mac and open ProxiRoute again. If it still fails, report it with the output of: systemextensionsctl list"))
                    return
                }
                self.tunnelRepairTried = true
                self.addLog("INFO", L10n.t("Removing the saved network configuration and creating a new one. macOS may ask you to allow it again"))
                // Bound to the attempt that failed like the repair above: the
                // configurations are taken out only while nothing came after
                // that attempt, and the extension is asked for again only
                // when nothing came while they were taken out.
                let theRemovalWasAsked = runIfTheRepairMayGoOn {
                    TunnelRepair.removeSavedConfigurations(
                        extensionIdentifier: self.extensionIdentifier,
                        runIfItMayRemove: { removal in
                            runIfTheRepairMayGoOn(removal)
                        }) { summary in
                        DispatchQueue.main.async {
                            guard self.theRepairMayStillGoOn(theAttemptThatFailed,
                                                             theNumberOfTheTunnelWhenItFailed: theNumberOfTheTunnelWhenItFailed) else {
                                AppLog.write("rule sync restart: a start or a tunnel came up while the saved configurations were taken out, so the repair does nothing")
                                return
                            }
                            self.addLog("INFO", summary)
                            self.startProxy()
                            self.applyDNSProxy(from: "the repair")
                        }
                    }
                }
                if !theRemovalWasAsked {
                    AppLog.write("rule sync restart: a start or a tunnel came up before the saved configurations were taken out, so the repair does nothing")
                }
            }
        }
    }
    
    // The completion is called when the tunnel is down. A caller that starts a
    // tunnel again waits for it, so the two do not run into each other.
    // The tunnel was stopped by hand: the app is going away, or the person
    // stopped it. A restart that is on its way does not start it again
    // behind the back of the person who stopped it.
    //
    // The mark is in a thing of its own, because it is asked in two places
    // and one of them is right before the start of the tunnel: the asking of
    // it and the start have to be one thing, or a stop that comes in between
    // lets the tunnel start behind the back of the person who stopped it.
    private let manualStop = ManualStop()

    func stopProxy(completion: (() -> Void)? = nil) {
        manualStop.stoppedByHand()
        // The person stopped the tunnel: it is not coming up any more, and the
        // person may ask for it to be started again.
        theTunnelThatIsComingUp.theTunnelIsNotComingUpAnyMore()
        trafficDumpActive = false
        trafficDumpCapturedFlows = []
        stopTheTunnel(completion: { _, _ in completion?() })
    }

    // The same, without the mark: this is the way the tunnel goes down when
    // it is about to come up again, and that is not a stop by hand.
    // The completion is called with true when the tunnel was asked to stop,
    // and with false when the answer of this stop is the answer of something
    // that is over: a start was asked for after it, or a tunnel came up after
    // it. A caller that starts the tunnel again goes on only when the stop
    // was issued.
    //
    // A stop by hand and an automatic stop are told apart. A stop by hand is
    // the person's: it is never overtaken, and it does what it does whatever
    // came after it. An automatic stop - the way the tunnel goes down before
    // it comes up again - is the stop of the tunnel of now only while nothing
    // came after it, and its answer does nothing when something did. The mark
    // of the stop by hand is not what lets an automatic stop through: a stop
    // that was overtaken stays overtaken, whatever the person did since.
    private func stopTheTunnel(clearsTheRules: Bool = true,
                               completion: ((_ theStopWasIssued: Bool, _ theStopThatWasAskedFor: TheStopThatWasAskedFor?) -> Void)? = nil) {
        let theStopIsByHand = manualStop.isStopped
        // What says whether this stop is still the stop of the tunnel of now.
        // The answer of the stop comes later, and a start may have been asked
        // for in between, or a tunnel may have come up in between: the tunnel
        // of that start is not the tunnel that this stop was asked for, and it
        // is not stopped by the answer of this stop. The object of the session
        // does not tell the two apart - the same object may be given to both
        // starts - so what tells them apart is the token, the attempt and the
        // number of the tunnel that is up.
        //
        // A stop by hand is excused from the one mismatch that the asking of
        // it makes itself: the tunnel that is up is the tunnel of the attempt
        // before, because a start of the restart is on its way - its token
        // was handed out, but its tunnel did not come up. The tunnel that is
        // up is the tunnel the person wants down, and the attempt of the
        // start that is on its way is taken away by the stop itself. From
        // everything else the stop by hand is bound to the value like any
        // other stop: a start that was asked for after it, or a tunnel that
        // came up after it, overtakes it.
        //
        // The value is captured once, here, and the same one is what the gate
        // of the stop asks and what the caller that waits for the tunnel to be
        // down asks: a start that was asked for after it overtakes both.
        let theStopThatWasAskedFor = TheStopThatWasAskedFor.ofNow(theTokensOfTheStarts,
                                                                    theNumberOfTheTunnelThatIsUp: {
            self.channelSilence.theNumberOfTheTunnelThatIsUp
        }, theAttemptOfTheTunnelThatIsUp: {
            self.channelSilence.theAttemptOfTheTunnelThatIsUp
        })
        // The session of the tunnel as it is at the asking of the stop is read
        // here, together with the value above and before any gate is asked,
        // and it is this one value that the clearing and the stopping look at:
        // a tunnel that took over later does not change what was read here.
        // The value is the session of now, and it may be no session at all:
        // when a stop was asked for before this one, the stopping of that one
        // cleared it, and this stop finds nothing to ask. That the value is no
        // session does not say that the tunnel is down: the request to stop
        // has gone out under the stop that was asked for first, and whether
        // the tunnel is down is said by its session.
        let theSessionOfTheStop = tunnelSession
        // The question and the work are done under one lock, so that a start
        // that is asked for in between waits for the work.
        //
        // Every gate of the stop asks the same one value that was captured
        // above. A stop by hand is excused from the one mismatch that the
        // asking of it makes itself - the tunnel that is up is the tunnel of
        // the attempt before, because a start of the restart is on its way -
        // and from nothing else: a start that was asked for after it, or a
        // tunnel that came up after it, overtakes it all the same. An
        // automatic stop is bound to the value, and a start or a tunnel that
        // came after it overtakes it.
        //
        // The gate is built by the one maker of gates, theGateOfTheStop of
        // the tokens: it captures the stop's snapshot, the by-hand mark and
        // the two objects - the tokens and the box of the silence - and it
        // never captures the ViewModel. The closures of the clearing outlive
        // this call, and a strong capture of the ViewModel in them would be
        // a capture of memory that is already going: the stop can be asked
        // for from deinit, and a strong reference built while the object
        // deinits does not keep it alive - the trap can come when the deinit
        // returns, before any callback of the clearing ever runs. Under the
        // lock the number is read the way it was read before: the gate of a
        // stop that was asked for is refused by a start or a tunnel that
        // came after it, exactly as before.
        let runIfTheStopIsStillTheStopOfNow = theTokensOfTheStarts.theGateOfTheStop(
            theStop: theStopThatWasAskedFor,
            theStopIsByHand: theStopIsByHand,
            theSilenceBox: theSilenceOfTheChannel)

        // The state of the app that belongs to the stop is written inside the
        // gate, under the same lock as the question - the first gate and the
        // one the clearing and the stopping ask are the same gate: a stop that
        // was overtaken changes nothing at all, and the keeper of the tunnel
        // that took over goes on, and the tunnel that took over is not marked
        // as asked to stop. A stop by hand comes through the gate like any
        // other stop; what it is excused from is said by the gate.
        func theTunnelIsAskedToStop() {
            stopDNSCheckTimer()
            // The tunnel goes down. This is the way the app goes away, so the
            // app does not change what it does for the machine: the entry of
            // the dns proxy stays as it is, and the provider is still asked.
            //
            // Nothing is said about it: the line of the tunnel going down is
            // said where the app sees that the tunnel is down.
            _ = whenTheTunnelIsDown.theTunnelWentDown()
            // The app asked for the tunnel to be stopped, so the keeper must
            // not bring it back.
            tunnelStopRequested = true
            stopTunnelKeeper()
            // The attempt of the register is over, and it may not be written
            // to the list of the start yet: the start is asked for on a thread
            // of the system, and a stop that comes before the main queue wrote
            // the attempt is about the attempt of the register.
            //
            // The attempt that is taken away is the attempt of the register
            // that was captured when the stop was asked for, and not the one
            // that the lock says now: a start that came after the stop is the
            // start of the tunnel that took over, and its attempt is not
            // taken away by the stop of the tunnel that went before it.
            theListThatGoesInWithTheStart.theAttemptOfTheRegisterIsOver(theStopThatWasAskedFor.theLastTokenHandedOut)
        }
        if !runIfTheStopIsStillTheStopOfNow(theTunnelIsAskedToStop) {
            AppLog.write("rule sync restart: a start or a tunnel came after a stop was asked for, so the stop does nothing")
            completion?(false, theStopThatWasAskedFor)
            return
        }

        guard let session = theSessionOfTheStop else {
            // There is no session to ask, so no stop was issued to a tunnel.
            // A caller that starts the tunnel again is told that: it is not
            // started behind the back of a start that came after this stop.
            isProxyActive = false
            logTimer?.invalidate()
            logTimer = nil
            completion?(false, theStopThatWasAskedFor)
            return
        }

        // The tunnel of now is going down: the list that went in with it is
        // not running any more, and the round of it is over. A callback of
        // the handshake of it that comes late is not allowed to write the
        // count or the state of the channel.
        //
        // The round is ended here and the tunnel is not said to be down: the
        // stop is a request, and a tunnel that was asked to stop may be up
        // still. Whether it is down is said by its session, and until then a
        // notice that says the tunnel is connected again is about the tunnel
        // that is up - one tunnel, one handshake.
        if runIfTheStopIsStillTheStopOfNow({
            theListThatGoesInWithTheStart.theTunnelIsGone()
            channelSilence.theRoundIsOver()
        }) == false {
            // A start or a tunnel came after this stop: the stop is the stop
            // of something that is over, and nothing is sent.
            AppLog.write("rule sync restart: a start or a tunnel came after a stop was asked for, so the stop does nothing")
            completion?(false, theStopThatWasAskedFor)
            return
        }

        clearExtensionMemory(session: session, clearsTheRules: clearsTheRules,
                             runIfTheStopIsStillTheStopOfNow: runIfTheStopIsStillTheStopOfNow) { [weak self] in
            guard let self = self else {
                completion?(false, theStopThatWasAskedFor)
                return
            }

            // The tunnel that was captured when the stop was asked for is the
            // one that is stopped - and not the first configuration of the
            // system, which may be the configuration of another tunnel.
            let theStopWasIssued = runIfTheStopIsStillTheStopOfNow({
                session.stopTunnel()
                self.isProxyActive = false
                self.logTimer?.invalidate()
                self.logTimer = nil
                self.tunnelSession = nil
                // The tunnel of the app was asked to stop. The round of it is
                // over, and the list that went in with it is not running any
                // more. That it is down is said by its session, and not by
                // the request.
                self.channelSilence.theRoundIsOver()
                self.theListThatGoesInWithTheStart.theTunnelIsGone()
                self.addLog("INFO", L10n.t("Proxy stopped and extension memory cleared"))
            })
            if !theStopWasIssued {
                AppLog.write("rule sync restart: the answer of a stop that was asked for before: a start or a tunnel came after it, so it does nothing")
            }
            completion?(theStopWasIssued, theStopThatWasAskedFor)
        }
    }

    
    //
    // The clearing is only sent while the stop it belongs to is still the stop
    // of the tunnel of now. The answer of the clearing comes from the
    // extension, and the clearing of the proxies is sent after it: a start may
    // have been asked for in between, and the tunnel of that start is not
    // cleared by the stop of the tunnel before it. The question is asked on
    // the main queue before anything is sent.
    private func clearExtensionMemory(session: NETunnelProviderSession,
                                      clearsTheRules: Bool = true,
                                      runIfTheStopIsStillTheStopOfNow: @escaping (() -> Void) -> Bool,
                                      completion: @escaping () -> Void) {
        // The tunnel has to go down even when the extension does not answer.
        //
        // The system checks the provider channel against the signature of the
        // app, and a build that is not signed by a developer gets no message
        // through it: the message can be handed over and the answer never
        // comes. Waiting for that answer for ever would leave the tunnel up
        // with the rules of before, and the restart that was asked for would
        // never happen.
        //
        // So the wait has two ends: the answer of the extension and the clock
        // that says the answer is not coming. Whichever comes first, the
        // tunnel goes down.
        let once = OneTime()
        // The finish comes back on the main queue and never synchronously: it
        // may be called from inside the gate of the stop, which holds the lock
        // of the tokens, and the work that follows asks that lock again.
        let finish: () -> Void = {
            once.run { DispatchQueue.main.async { completion() } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + clearExtensionMemoryDeadline) { finish() }
        // The rules are cleared when the app is going away, and not when the
        // tunnel is about to come up again.
        //
        // Clearing them fixes #51, where rules stayed active after the app
        // closed. But a clear in between two tunnels empties the table of the
        // extension, and the traffic that arrives while the table is empty
        // matches nothing and goes straight out: the tunnel start brings the
        // rules back in one step, and the gap in between is a gap in which
        // the traffic of the machine goes out in the clear.
        //
        // So the rules are cleared when they would stay, and not when they
        // are coming back.
        guard clearsTheRules else {
            ProxiRouteViewModel.clearTheConfigOfTheStop(session: session, once: once, finish: finish,
                                         runIfTheStopIsStillTheStopOfNow: runIfTheStopIsStillTheStopOfNow)
            return
        }
        // The clearing of the rules is sent inside the gate of the stop, like
        // the clearing of the proxies: a start that is asked for in between
        // waits for the sending.
        DispatchQueue.main.async {
            let itWasSent = runIfTheStopIsStillTheStopOfNow {
                RuleManager.clearRules(session: session) { success, message in
                    // The answer of the extension came after the wait was
                    // over: the tunnel goes down anyway, and the extension is
                    // told nothing more - it is going down with the tunnel.
                    ProxiRouteViewModel.clearTheConfigOfTheStop(session: session, once: once, finish: finish,
                                                  runIfTheStopIsStillTheStopOfNow: runIfTheStopIsStillTheStopOfNow)
                }
            }
            if !itWasSent {
                AppLog.write("rule sync restart: the clearing of the rules is not sent: a start or a tunnel came after the stop it belongs to")
                finish()
            }
        }
    }

    // Sends the clearing of the proxies and the passwords, and the sending is
    // done inside the gate of the stop: the question and the sending are done
    // under one lock, so that a start that is asked for in between waits for
    // the sending - and its tunnel is not cleared by the stop of the tunnel
    // before it.
    //
    // Both cleaners are static, on purpose: they read nothing of the
    // ViewModel, and the closures that carry them outlive the call that
    // builds them - a stop can be asked for from deinit, and a `self.` in
    // one of these closures would be a strong capture of an object whose
    // deinit is already under way. Static keeps the capture table down to
    // the arguments, all of them values or objects that outlive the
    // ViewModel.
    private static func clearTheConfigOfTheStop(session: NETunnelProviderSession,
                                                once: OneTime,
                                                finish: @escaping () -> Void,
                                                runIfTheStopIsStillTheStopOfNow: @escaping (() -> Void) -> Bool) {
        DispatchQueue.main.async {
            // The wait may be over already: the clock of the deadline says
            // that the answer is not coming, and the tunnel goes down anyway.
            guard once.mayRun else { return }
            let itWasSent = runIfTheStopIsStillTheStopOfNow {
                ProxiRouteViewModel.clearTheConfigAndWaitForTheTunnel(session: session, once: once, finish: finish)
            }
            if !itWasSent {
                AppLog.write("rule sync restart: the clearing of the extension is not sent: a start or a tunnel came after the stop it belongs to")
                finish()
            }
        }
    }

    // Takes the proxies and the passwords out of the extension, and lets the
    // caller go on.
    private static func clearTheConfigAndWaitForTheTunnel(session: NETunnelProviderSession,
                                                          once: OneTime,
                                                          finish: @escaping () -> Void) {
        let clearConfigMessage: [String: Any] = [
            "action": "clearConfig"
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: clearConfigMessage) else {
            finish()
            return
        }

        do {
            try session.sendProviderMessage(data) { _ in
                finish()
            }
        } catch {
            // The message could not be sent at all: the system checks this
            // channel against the app's signature, and a build that is not
            // signed by a developer is refused. The tunnel still has to be
            // stopped, so the caller is called either way.
            finish()
        }
    }

    // How long the clearing of the extension is waited for before the tunnel
    // goes down anyway.
    private let clearExtensionMemoryDeadline: TimeInterval = 6
    
    private func setupLogPolling(session: NETunnelProviderSession, round: Int) {
        keepWatchingTheTunnel(session: session)
        // A new tunnel means a new handshake. Until it has said anything the
        // channel is unknown, and unknown is not closed.
        extensionChannel = .unknown
        // The round is the one that the tunnel got when it came up: the
        // handshake of this tunnel carries it, and only the callbacks of this
        // number may write the count of the silent tunnels and the state of
        // the channel. The session of the provider is the same object for
        // every tunnel, so the answer of the tunnel of before can come late,
        // and a late answer must not decide for the tunnel of now.
        handshakeWithExtension(session: session, round: round)
    }

    // The watch of a tunnel that is up: the tunnel of the app, the dns of it,
    // the keeper that brings it back and the table of the extension.
    //
    // It is said apart from the handshake of the tunnel, because a tunnel
    // that stays up does not need a new handshake: the tunnel of the app is
    // the same tunnel, and the handshake of it was asked once already. A
    // second handshake on the same tunnel would be a second round for one
    // tunnel, and a tunnel that answered nothing would be counted twice.
    private func keepWatchingTheTunnel(session: NETunnelProviderSession) {
        tunnelSession = session
        sendTrafficLoggingToExtension(isTrafficLoggingEnabled)
        updatePollingState()
        // the dns proxy entry can be turned off by the system while the tunnel
        // runs, and then no host name is known any more
        startDNSCheckTimer()
        // The tunnel is up again. The app does not change what it does: it
        // keeps looking at the entry of the dns proxy, it keeps asking the
        // machine whether it can get a name, and it keeps writing the entry
        // on and giving the provider its chance. The provider has a door of
        // its own that does not go through the tunnel (it was measured on the
        // twenty eighth of November 2026, 30.93.2).
        //
        // The line is said once, when the tunnel comes back.
        if whenTheTunnelIsDown.theTunnelCameUp() {
            AppLog.write("the tunnel is up again: the app keeps looking at the entry of the dns proxy and the provider")
        }
        // macOS can stop the tunnel while it runs, and the window has to know
        // about it
        startTunnelKeeper()
        // the extension writes what it does to the unified log, and a build
        // that is not signed by a developer reads it back from there
        startUnifiedLogTail()
        // what the extension put in its table is read again: the tail of the
        // log can miss a line that was written while the tunnel was going down
        // and coming up, and the fact about the table must not depend on
        // catching a line in the moment it is written
        readTheTableOfTheExtension()
    }

    // Starts the timer that looks at the state of the tunnel.
    //
    // The tunnel is a provider of macOS, and macOS may stop it at any time:
    // the configuration of the extension is written again, the network of the
    // machine changes, the machine goes to sleep. The app is the only thing
    // that can bring it back, so it watches it for as long as it believes the
    // tunnel to be up.
    private func startTunnelKeeper() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard self.tunnelKeeperTimer == nil else { return }
            self.tunnelKeeperTimer = Timer.scheduledTimer(withTimeInterval: self.tunnelKeeperInterval, repeats: true) { [weak self] _ in
                self?.checkTunnelIsUp()
            }
        }
    }

    private func stopTunnelKeeper() {
        DispatchQueue.main.async { [weak self] in
            self?.tunnelKeeperTimer?.invalidate()
            self?.tunnelKeeperTimer = nil
        }
    }

    // Looks at the state of the tunnel and does something when it is not what
    // the app believes it to be.
    private func checkTunnelIsUp() {
        // The app does not believe the tunnel to be up: there is nothing to
        // keep, and the reason it is not up is said somewhere else.
        guard isProxyActive else { return }
        guard let session = tunnelSession else { return }
        switch session.status {
        case .connected:
            // The tunnel is up: the counter of the repairs goes back to zero.
            tunnelRepairAttempts = 0
            tunnelRepairInFlight = false
        case .disconnected, .invalid:
            theTunnelWentDown(ofTheSession: session)
            // The tunnel of this session went down, and another tunnel took
            // over already - the one of the start that was asked for after
            // this one went down. It is up, and the keeper goes back to
            // looking at it on the next tick: the tunnel is not said to be
            // down, and it is not started again.
            if self.channelSilence.aTunnelIsUp { return }
            // The tunnel is down. The app does not change what it does: the
            // entry of the dns proxy is still looked at, the entry is still
            // written on when it is off, the provider is still given its
            // chance, and the machine is still asked whether it can get a
            // name: the machine must not be left in the dark.
            //
            // The provider has a door of its own that does not go through the
            // tunnel (it was measured on the twenty eighth of November 2026,
            // 30.93.2).
            //
            // The line is said once, when the tunnel goes down, and not on
            // every one of these looks: the keeper looks at the tunnel every
            // ten seconds, and it looks at it for as long as the tunnel is
            // down.
            if whenTheTunnelIsDown.theTunnelWentDown() {
                sayTheTunnelIsDown()
            }
            repairStoppedTunnel()
        default:
            break
        }
    }

    // Starts the tunnel again after macOS stopped it.
    //
    // The repair is tried a few times and not forever: a tunnel that macOS
    // keeps stopping is not something that more tries will fix, and a person
    // has to know that the traffic of the machine is not proxied.
    private func repairStoppedTunnel() {
        // A start that is on its way is left alone: the watchdog of the start
        // already knows what to do with it.
        guard !tunnelStartPending else { return }
        // The app asked for the tunnel to be stopped, so it stays down.
        guard !tunnelStopRequested else { return }
        // A repair is already on its way.
        guard !tunnelRepairInFlight else { return }

        guard tunnelRepairAttempts < tunnelRepairMaxAttempts else {
            // The tunnel does not stay up no matter how often it is started.
            // The window must not say that the traffic is taken over when it
            // is not, so the app says that it is not.
            isProxyActive = false
            addLog("ERROR", L10n.t("macOS keeps stopping the tunnel and it does not come up. The traffic of this machine is not proxied. Open the app again to try once more."))
            return
        }

        let now = Date()
        guard now.timeIntervalSince(lastTunnelRepairAt) >= tunnelRepairMinGap else { return }
        lastTunnelRepairAt = now

        tunnelRepairAttempts += 1
        tunnelRepairInFlight = true
        addLog("WARN", L10n.f("macOS stopped the tunnel. It is started again (try %@ of %@).", "\(tunnelRepairAttempts)", "\(tunnelRepairMaxAttempts)"))
        startProxy()
    }

    // When the tunnel was last started again after macOS stopped it.
    private var lastTunnelRepairAt = Date.distantPast
    
    // Asks the extension that the tunnel is connected to which one it is.
    //
    // macOS keeps every registered version of a system extension under the same
    // bundle id. When an older ProxiRoute is still registered, the system may bind
    // the tunnel to that one instead of this build. The old one speaks an older
    // protocol: it ignores the rules and the proxies, so nothing is proxied and the
    // window shows an empty list without saying why. The handshake is what turns
    // that silence into an explanation.
    private func handshakeWithExtension(session: NETunnelProviderSession, round: Int, attempt: Int = 0) {
        // The round of this handshake is over: it belongs to a tunnel that is
        // not the one of now, and it asks nothing.
        guard self.channelSilence.isFromTheRoundNow(round) else { return }
        let message = ["action": "getInfo"]
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        do {
            try session.sendProviderMessage(data) { [weak self] response in
                self?.handleHandshakeResponse(response, session: session, round: round, attempt: attempt)
            }
        } catch {
            // the message could not even be sent: the tunnel is not up
            scheduleHandshakeRetry(session: session, round: round, attempt: attempt)
        }
    }

    private func handleHandshakeResponse(_ response: Data?, session: NETunnelProviderSession, round: Int, attempt: Int) {
        DispatchQueue.main.async {
            // The answer is of a tunnel that is not the one of now: it came
            // late, and it is not allowed to write anything. The state of the
            // channel is the state of the tunnel of now, and the count of the
            // silent tunnels is about the tunnels of now.
            guard self.channelSilence.isFromTheRoundNow(round) else { return }
            switch ExtensionHandshake.verdict(response: response) {
            case .ok(let api, let version):
                self.extensionChannel = .open
                // The channel carried a message: the row of the tunnels that
                // answered nothing is over, whatever it was.
                self.channelSilence.theHandshakeWasAnswered(round: round)
                self.canTerminateFlows = true
                self.extensionProblem = nil
                self.extensionProblemDetails = nil
                self.extensionProblemIsStanding = false
                self.addLog("INFO", L10n.f("Extension handshake ok (protocol %@, version %@)", "\(api)", "\(version)"))
                // the extension is a program of its own and it stays up when
                // the app goes away, so the configuration of the app is
                // written to it again now that it can be talked to
                self.pushConfigurationToExtension(session: session)
            case .mismatch(let api):
                self.extensionChannel = .mismatch
                // Another build answered, but the channel carried a message.
                // What that build does with the rules is said by the problem
                // of the window, and not by the row of the silent tunnels.
                self.channelSilence.theHandshakeWasAnswered(round: round)
                self.canTerminateFlows = false
                self.reportExtensionMismatch(api: api)
            case .noAnswer:
                // the extension may simply not be ready yet, so try a few more
                // times before calling it a mismatch
                self.scheduleHandshakeRetry(session: session, round: round, attempt: attempt)
            }
        }
    }

    // the extension needs a moment to answer right after the tunnel comes up, so
    // a missing answer is not proof of a mismatch. try again a few times first.
    private func scheduleHandshakeRetry(session: NETunnelProviderSession, round: Int, attempt: Int) {
        // The retry is of a tunnel that is not the one of now: it asks
        // nothing and it counts nothing.
        guard self.channelSilence.isFromTheRoundNow(round) else { return }
        guard attempt < 3 else {
            // Nothing answered at all. That is not the same thing as "another
            // build answered": the system checks the provider channel against the
            // app's signature, and a build that is not signed by a developer gets
            // no message through it. Saying "another extension answered" here
            // sends the person off to delete extensions that are not the problem.
            extensionChannel = .closed
            // The tunnel is one more that ended without an answer. The count
            // is what the rule sync messages are held back by after a row of
            // them; the handshake itself is not changed by it.
            channelSilence.theHandshakeEndedWithoutAnswer(round: round)
            canTerminateFlows = false
            // A build that is signed ad hoc has no provider channel. The
            // loopback bridge is still a way to the extension for the actions
            // that have a fallback there (traffic dump, closing a connection),
            // so those stay available.
            if trafficDumpBridge.isRunning {
                canTerminateFlows = true
            }
            reportExtensionUnreachable()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.handshakeWithExtension(session: session, round: round, attempt: attempt + 1)
        }
    }

    // The tunnel is up, but the extension on the other end is not this build.
    // Only for an answer that says so.
    private func reportExtensionMismatch(api: Int? = nil) {
        let detail = api.map { " (it speaks protocol \($0))" } ?? ""
        extensionProblem = L10n.f("The system bound the tunnel to another, older ProxiRoute extension%@. That one does not understand this version's rules, so nothing is proxied. Take it out with the command below, then switch ProxiRoute on in System Settings > General > Login Items & Extensions > Network Extensions.", detail)
        extensionProblemDetails = nil
        extensionProblemIsStanding = false
        extensionProblemAction = .copyRemoveCommand
        addLog("ERROR", L10n.f("The extension that answered is not this build%@. The rules and the proxies never reach it, so no connection is proxied. Take the older extension out and approve this one.", detail))
    }

    // This build cannot run a network extension at all.
    //
    // The build is signed ad hoc, so it has no team id, and macOS does not
    // answer the network extension APIs of such an app and does not validate
    // the restricted entitlements it needs to run one. Nothing is proxied, and
    // nothing would say so: the window would look ready and the list of the
    // connections would stay empty.
    //
    // The condition is standing - it is true from the first launch of the
    // build until the build is signed - so the notice says what it is in one
    // line, keeps the long form one click away, and is remembered as pushed
    // away. Otherwise it is back on every launch and the person learns to
    // read past it.
    private func reportUnsignedBuild() {
        extensionProblemDetails = ExtensionDiagnosis.unsignedBuildExplanation().joined(separator: " ")
        extensionProblemAction = .none
        extensionProblemIsStanding = true
        standingNoticeKey = Self.unsignedBuildNoticeDismissedKey
        if UserDefaults.standard.bool(forKey: Self.unsignedBuildNoticeDismissedKey) {
            extensionProblem = nil
            extensionProblemDetails = nil
        } else {
            extensionProblem = ExtensionDiagnosis.unsignedBuildSummary()
        }
        addLog("ERROR", L10n.t("The signature of this build has no team id: it is signed ad hoc. macOS asks for the team id for the restricted entitlements of a network extension, so this is the first thing to look at when the tunnel does not come up. The proxy server of the app does not need the extension and works all the same."))
    }

    // The extension did not answer at all. The traffic is proxied, but the window
    // cannot show it, and the reason is the signature - not an extension that has
    // to be deleted. There is no command for that, so the notice has no button.
    private func reportExtensionUnreachable() {
        let signed = ExtensionDiagnosis.hasDeveloperSignature()
        extensionProblemDetails = ExtensionDiagnosis.extensionUnreachableExplanation(hasDeveloperSignature: signed).joined(separator: " ")
        if signed {
            // A build with a team id is refused by nothing, so an extension that
            // does not answer is an extension that is not this build. That one
            // has to be taken out, and there is a command for it.
            extensionProblem = ExtensionDiagnosis.extensionUnreachableSummary(hasDeveloperSignature: true)
            extensionProblemAction = .copyRemoveCommand
            addLog("ERROR", L10n.t("The extension does not answer over the provider channel. The tunnel is up, so the extension on the other end is not this build. Take the older extension out and approve this one."))
        } else {
            // A build that is not signed by a developer never gets a message
            // through, and it never will: this is a standing condition and not
            // something that happened. So the bar says what it is in one line,
            // the rest is one click away, and being pushed away is remembered -
            // otherwise it is back on every launch and the person learns to
            // read past it.
            extensionProblemAction = .none
            extensionProblemIsStanding = true
            standingNoticeKey = Self.standingNoticeDismissedKey
            if UserDefaults.standard.bool(forKey: Self.standingNoticeDismissedKey) {
                extensionProblem = nil
                extensionProblemDetails = nil
            } else {
                extensionProblem = ExtensionDiagnosis.extensionUnreachableSummary(hasDeveloperSignature: false)
            }
            addLog("ERROR", L10n.t("The extension does not answer over the provider channel: this build is not signed by a developer, and macOS does not let it talk to its own system extension. The traffic is proxied all the same, and the connections and their traffic are read from the system log. What is lost: the switches the extension reads while it runs, and closing a connection by hand."))
        }
    }
    
    private func startLogPollingTimer() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            // already running, don't reset the cadence
            guard self.logTimer == nil else { return }
            self.logTimer = Timer.scheduledTimer(
                withTimeInterval: self.logPollingInterval,
                repeats: true
            ) { [weak self] _ in
                self?.pollLogs()
            }
        }
    }
    
    private func pollLogs() {
        // the lists are not refreshed while a menu is drawn - see pollFlows
        guard !StandardMenuLocalizer.isDrawing else { return }
        guard let session = tunnelSession else { return }

        // The message channel is one way to read the log. It only works for a
        // build that is signed by a developer, and asking costs a signature
        // check every second, so it is asked only when it works. A build that
        // is not signed reads the log by following it instead.
        guard providerChannelAvailable else { return }

        let message = ["action": "getLogs"]
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }

        try? session.sendProviderMessage(data) { [weak self] response in
            guard let self = self,
                  let responseData = response,
                  let logs = try? JSONSerialization.jsonObject(with: responseData) as? [[String: String]],
                  !logs.isEmpty else {
                return
            }

            // build the batch first, then touch the published arrays once each
            // so a busy second is one ui update instead of a hundred
            DispatchQueue.main.async {
                var newConnections: [ConnectionLog] = []
                var newActivity: [ActivityLog] = []
                for log in logs {
                    if log["type"] == "connection" {
                        if let c = self.makeConnectionLog(log) { newConnections.append(c) }
                    } else {
                        if let a = self.makeActivityLog(log) { newActivity.append(a) }
                    }
                }
                self.appendConnections(newConnections)
                self.appendActivity(newActivity)
            }
        }
    }

    // The tool that follows the unified log, while the window is open.
    private var unifiedLogTail: UnifiedLogTail?

    // The name of the list of rules that has to be running.
    //
    // The message channel between the app and its own extension is checked
    // against the app's signature, and a build that is not signed by a
    // developer gets no message through it: the answer of the extension is
    // never coming, and waiting for it is waiting for nothing.
    //
    // The log is the way around it. The extension writes what it put in its
    // table down there - the name of the list is in that line - and the app
    // reads it back and compares the name with the name of the list it asked
    // for. The number of the rules cannot say which list it is: two different
    // lists can have the same number of rules.
    // What the app knows about the table of the extension.
    //
    // The verdict is made of the fact of the extension - the line it writes in
    // the unified log when it puts a list in its table - and of nothing else.
    // The answer of a message that did not go through says nothing about the
    // table: the app used to say that the rules were not in while they were.
    private let theVerdictOfTheTable = RuleTableVerdict()

    /// Remembers the list that has to be running, and says what it is.
    ///
    /// The list is the one of the preferences: that is the list the app sends
    /// and the list that goes with the start of the tunnel, so that is the
    /// one the extension is asked about.
    ///
    /// The moment of the ask is remembered with it: a line of the extension
    /// that is older than the ask is about the table of before the ask, and it
    /// settles nothing.
    // The list that has to be running is remembered.
    //
    // It is the list that was given, when one is given: a save of the rules
    // window carries one list, and the identity the extension is asked about
    // is the identity of that list and not of whatever is in the preferences
    // at this moment.
    private func rememberTheListThatHasToBeRunning(theList: [[String: Any]]? = nil) {
        theVerdictOfTheTable.ask(identity: theList.map { RuleListIdentity.identity(of: RuleManager.rulePayload($0)) }
                                    ?? identityOfTheListOfThePreferences(),
                                 at: Date())
    }

    // What the preferences hold right now.
    private func theListOfThePreferences() -> [[String: Any]] {
        return UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
    }

    /// What the extension said about the table of rules.
    ///
    /// The line is the fact about the table, and it comes from the extension
    /// itself. The verdict of the app is made of it, and not of the answer of
    /// a message: on a build that is not signed by a developer there is no
    /// message to wait for.
    private func noteTheTableOfTheExtension(_ table: ExtensionLogReader.RuleTableEvent, at date: Date) {
        switch theVerdictOfTheTable.factArrived(identity: table.identity,
                                                count: table.count,
                                                emptyMs: table.emptyMs,
                                                at: date) {
        case .confirmed(let count, let emptyMs):
            AppLog.write("the extension is running the list that was asked for (\(count) rule(s), the table was empty for \(emptyMs) ms)")
            addLog("INFO", L10n.f("The extension is running the rules that were asked for: %@ rule(s)", "\(count)"))
        case .anotherList(let identity):
            // Another list is running. That is a fact and not a guess, and it
            // does not settle the verdict: the list that was asked for can
            // still go in, and the line that says so is still to come.
            AppLog.write("the extension says that another list of rules is running (\(identity)), and the list that was asked for is \(theVerdictOfTheTable.theListThatHasToBeRunning ?? "?")",
                         level: "ERROR")
            addLog("ERROR", L10n.t("The extension says that another list of rules is running, and not the one that was asked for"))
        case .nothing:
            // The line is older than the ask, or the verdict is settled
            // already. Either way it says nothing that is not said.
            break
        }
    }

    // What the extension said about its table, read again.
    //
    // The tail of the log follows the log from the moment it starts, and a
    // line that was written while the tunnel was going down and coming up can
    // be missed by it: the app would then not know what the extension is
    // running although the extension wrote it down.
    //
    // So the line is read again when the tunnel comes up. The read is narrow
    // - only the lines about the table of the rules - and it is quick.
    //
    // The read waits a little first: the log of the system is written a
    // moment after the extension writes its line, and a read that is too
    // early does not see the line that was just written.
    private func readTheTableOfTheExtension() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            RuleTableBacklog.read(seconds: 30) { facts in
                DispatchQueue.main.async {
                    for (date, table) in facts {
                        self.noteTheTableOfTheExtension(table, at: date)
                    }
                }
            }
        }
    }

    // Starts following the unified log.
    //
    // The extension writes every decision it made there, and a build that is
    // not signed by a developer has no other way to read them back. Following
    // the log is cheap - the tool waits for the entries - and the lines come
    // in as they happen.
    private func startUnifiedLogTail() {
        guard unifiedLogTail == nil else { return }
        let tail = UnifiedLogTail()
        tail.onLines = { [weak self] lines in
            DispatchQueue.main.async {
                self?.append(lines)
            }
        }
        tail.onFailure = { [weak self] reason in
            DispatchQueue.main.async {
                self?.addLog("ERROR", ExtensionLogReader.unreadableReason(reason))
            }
        }
        unifiedLogTail = tail

        // the minute before the tool starts, so the list is not empty when the
        // window opens. The tail follows the log from now on.
        UnifiedLogBacklog.read(seconds: 60) { [weak self] lines in
            DispatchQueue.main.async {
                self?.append(lines)
                self?.unifiedLogTail?.start()
            }
        }
    }

    // Puts the lines of the unified log into the lists.
    private func append(_ lines: [ExtensionLogReader.Line]) {
        guard !lines.isEmpty else { return }
        var newConnections: [ConnectionLog] = []
        var newActivity: [ActivityLog] = []
        var trafficChanged = false
        var ruleHitsChanged = false
        for line in lines {
            // WP04b: the hits of the rules, the fallback for a build that has
            // no provider channel. The line is `RuleHits <json>` and the json
            // is a RuleTelemetry.Batch. It is not a line of the activity log.
            if let batch = RuleHitStore.parseLogLine(line.text) {
                ruleHits.merge(batch)
                ruleHitsChanged = true
                continue
            }
            // The configuration of the dns proxy was removed.
            //
            // The extension says it in the provider's stop callback, and the
            // app reads that line out of the unified log. The app says it out
            // loud in its own log, with the moment of it: the log of the app
            // is then a book of what happened to the entry and not only of
            // what the app did to it. It is the other half of the line the
            // app writes when it takes the entry out itself.
            //
            // The line says what happened and not who asked for it: the app
            // takes the entry out of the system now and then, and the system
            // tells the provider the same thing when it does. The reader can
            // tell that one apart by the other line - the one that says that
            // the app did it.
            //
            // But it is only that one. The app takes the entry out on three
            // paths and two of them leave no mark in the unified log: the
            // command of the app writes in its own output and the repair of
            // the tunnel writes in the window. So the absence of the mark of
            // the app is not the proof that the system did it.
            //
            // The moment that is written down is the moment of the event and
            // not the moment of the notice: the log is read again when the
            // app comes up, and then the two are two different moments.
            if line.theConfigurationWasRemoved {
                AppLog.write("the configuration of the dns proxy was removed: the extension said \"\(line.text)\" at \(ExtensionLogReader.theMoment(of: line.date))")
            }
            // What the extension says about the table of rules.
            //
            // The line is the fact about the table, and it is the only fact
            // there is on a build that is not signed by a developer: the
            // message channel is closed there, and the log is the way around
            // it.
            if let table = ExtensionLogReader.parseRuleTable(line.text) {
                self.noteTheTableOfTheExtension(table, at: line.date)
            }
            if let connection = line.connection {
                if let c = makeConnectionLog(connection, date: line.date, shownTime: line.shownTime) { newConnections.append(c) }
                // every connection that was decided counts towards the proxy it went through
                proxyConnections[proxyName(connection.proxy), default: 0] += 1
                trafficChanged = true
            } else if let flow = line.flowEvent {
                // the traffic of the open flows. the extension counts the bytes of every flow it
                // proxies and writes them to the log, because the channel that used to carry them
                // is closed for a build that is not signed by a developer
                apply(flow, date: line.date)
                trafficChanged = true
            } else if let health = line.chainHealth {
                // the extension says which hop of a chain does not answer, and
                // when it answers again
                chainHealth[healthKey(for: health.label)] = health.alive
                if let ms = health.latencyMs {
                    chainHealthLatency[healthKey(for: health.label)] = ms
                } else {
                    chainHealthLatency.removeValue(forKey: healthKey(for: health.label))
                }
                chainHealthProbedAt[healthKey(for: health.label)] = line.date
            } else if let road = line.roadEvent {
                // the extension says that its road of the resolvers that speak
                // tls opened
                //
                // The try of the way out is watching it: the machine is in the
                // dark while the entry of the dns proxy is on and that road is
                // not there, and the try does not have to sit out the whole of
                // its interval when the road is there.
                if road.open {
                    roadOfTheExtension.noteOpened(at: line.date)
                }
            } else if let totals = line.proxyTotals {
                // the totals the extension counted itself. they are the numbers the table shows
                extensionTotals = totals.map { total in
                    (proxy: proxyName(total.proxy), up: total.up,
                     down: total.down, connections: total.connections)
                }
                trafficChanged = true
            } else {
                if let a = makeActivityLog(line) { newActivity.append(a) }
            }
        }
        // The lines of the log are gathered before they go on the screen: a
        // busy machine writes hundreds of them a second, and every one of them
        // used to rebuild the window.
        if !newConnections.isEmpty {
            pendingConnections.append(contentsOf: newConnections)
            if pendingConnections.count > maxLogEntries {
                pendingConnections.removeFirst(pendingConnections.count - maxLogEntries)
            }
            scheduleConnectionFlush()
        }
        if !newActivity.isEmpty {
            pendingActivity.append(contentsOf: newActivity)
            if pendingActivity.count > maxLogEntries {
                pendingActivity.removeFirst(pendingActivity.count - maxLogEntries)
            }
            scheduleActivityFlush()
        }
        if trafficChanged { publishTraffic() }
        if ruleHitsChanged { publishRuleHits() }
    }

    // WP04b: what the window shows of the rule hits, on the main thread.
    private func publishRuleHits() {
        let summary = ruleHits.summary()
        if ruleHitSummary != summary { ruleHitSummary = summary }
    }

    // WP04b: clears the hits shown in the window, and asks the extension to
    // forget its counts when the provider channel answers. Without the
    // channel the extension counts on and its next line carries its running
    // count again; the window is cleared at once either way.
    func resetRuleHits() {
        ruleHits.reset()
        publishRuleHits()
        guard providerChannelAvailable, let session = tunnelSession else { return }
        let message = ["action": RuleTelemetry.Wire.resetMessage]
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? session.sendProviderMessage(data) { _ in }
    }

    // WP12: one message to the extension, one dictionary answer on the main
    // thread. The provider channel is tried first; when the system has shut
    // it (an ad-hoc signed build), the same message travels through the shared
    // container mailbox and the extension polls it there.
    func sendTrafficDumpMessage(_ message: [String: Any], completion: @escaping ([String: Any]?) -> Void) {
        guard isProxyActive, tunnelSession != nil else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        // Every answer of the dump carries the metadata of the buffer. The
        // reading of the active connections page is fed from here, so the
        // state stays right whatever view sent the message.
        let observed: ([String: Any]?) -> Void = { [weak self] response in
            if let response = response { self?.applyTrafficDumpStatus(response) }
            completion(response)
        }
        if providerChannelAvailable {
            sendTrafficDumpOverProvider(message, completion: observed)
        } else {
            sendExtensionMessageOverBridge(message, completion: observed)
        }
    }

    private func applyTrafficDumpStatus(_ response: [String: Any]) {
        // The dump is polled while it runs, so only a real change may touch
        // an observed object: a publish every second redraws the whole window.
        if let active = response["active"] as? Bool {
            if active && !trafficDumpSettings.enabled {
                var settings = trafficDumpSettings
                settings.enabled = true
                trafficDumpSettings = settings
            }
            if active != trafficDumpActive {
                trafficDumpActive = active
            }
        }
        if let ids = response["capturedFlows"] as? [NSNumber] {
            let flows = Set(ids.map { $0.uint64Value })
            if flows != trafficDumpCapturedFlows { trafficDumpCapturedFlows = flows }
        }
        reconcileTrafficDumpCaptures()
    }

    // Whether the active connections page offers the traffic capture item:
    // while the feature is switched on in the dump card, even before a dump
    // is running, because choosing a connection there starts the dump too.
    var canCaptureTrafficFromConnections: Bool {
        return canTerminateFlows && trafficDumpSettings.enabled
    }

    // Starts capturing one row of the active connections. When the feature
    // is on but no dump is running yet, the dump is started with the settings
    // of the card first, and the row is captured at once.
    func captureTrafficDump(for flow: LiveFlow) {
        guard flow.origin == .machine, trafficDumpSettings.enabled else { return }
        let ids = trafficDumpFlowIDs(of: flow)
        guard !ids.isEmpty else { return }
        let select: () -> Void = { [weak self] in
            guard let self else { return }
            let message: [String: Any] = [
                "action": TrafficDumpWire.startFlowMessage,
                "flowIds": ids.map { NSNumber(value: $0) }
            ]
            self.sendTrafficDumpMessage(message) { _ in }
        }
        if trafficDumpActive {
            select()
            return
        }
        var settings = trafficDumpSettings
        settings.enabled = true
        guard let encoded = TrafficDumpWire.encodeSettings(settings) else { return }
        sendTrafficDumpMessage(["action": TrafficDumpWire.startMessage, "settings": encoded]) { [weak self] response in
            guard response?["status"] as? String == "ok", self?.trafficDumpActive == true else { return }
            select()
        }
    }

    // Stops capturing one row of the active connections. When it was the
    // last captured connection the extension stops the dump itself; when an
    // id of a connection that already ended kept the extension from noticing,
    // the stop is sent here, so the settings page shows the stopped dump and
    // its data can be exported at once. Stopping the whole dump brings up the
    // export prompt.
    func stopTrafficDumpCapture(for flow: LiveFlow) {
        guard flow.origin == .machine, trafficDumpActive else { return }
        let ids = trafficDumpFlowIDs(of: flow)
        stopTrafficDumpFlows(ids, promptWhenStopped: true)
    }

    private func isTrafficDumpCaptured(_ flow: LiveFlow) -> Bool {
        let members = flow.originIds.isEmpty ? [flow.originId] : flow.originIds
        return members.contains { trafficDumpCapturedFlows.contains($0) }
    }

    // A connection that went away has stopped being captured on its own.
    // Its flow id is dropped, and when no captured connection is left the
    // dump is stopped and the export prompt comes up.
    private func reconcileTrafficDumpCaptures() {
        guard trafficDumpActive, !trafficDumpCapturedFlows.isEmpty else { return }
        var liveIDs: Set<UInt64> = []
        for flow in activity.liveFlows where flow.origin == .machine {
            let members = flow.originIds.isEmpty ? [flow.originId] : flow.originIds
            for id in members where id != 0 { liveIDs.insert(id) }
        }
        let lost = trafficDumpCapturedFlows.subtracting(liveIDs).subtracting(trafficDumpLostFlowStops)
        guard !lost.isEmpty else { return }
        let lostIDs = Array(lost)
        trafficDumpLostFlowStops.formUnion(lostIDs)
        stopTrafficDumpFlows(lostIDs, promptWhenStopped: true, clearPending: lostIDs)
    }

    private func stopTrafficDumpFlows(_ ids: [UInt64], promptWhenStopped: Bool, clearPending: [UInt64] = []) {
        guard !ids.isEmpty else { return }
        let message: [String: Any] = [
            "action": TrafficDumpWire.stopFlowMessage,
            "flowIds": ids.map { NSNumber(value: $0) }
        ]
        sendTrafficDumpMessage(message) { [weak self] response in
            guard let self else { return }
            if !clearPending.isEmpty { self.trafficDumpLostFlowStops.subtract(clearPending) }
            guard response != nil else { return }
            if !self.trafficDumpActive {
                if promptWhenStopped { self.presentTrafficDumpExportPrompt(response) }
                return
            }
            let stillCapturing = self.activity.liveFlows.contains { live in
                live.origin == .machine && self.isTrafficDumpCaptured(live)
            }
            if !stillCapturing {
                self.sendTrafficDumpMessage(["action": TrafficDumpWire.stopMessage]) { [weak self] stopResponse in
                    if promptWhenStopped { self?.presentTrafficDumpExportPrompt(stopResponse) }
                }
            }
        }
    }

    private func presentTrafficDumpExportPrompt(_ response: [String: Any]?) {
        guard let response else { return }
        let packets = (response["capturedPackets"] as? NSNumber)?.intValue ?? 0
        let bytes = (response["capturedBytes"] as? NSNumber)?.intValue ?? 0
        guard packets > 0, trafficDumpExportPrompt == nil else { return }
        trafficDumpExportPrompt = TrafficDumpExportPrompt(packets: packets, bytes: bytes)
    }

    // Runs one export of the stopped dump into a file the person chose.
    // The run is kept until it finishes, because its closure is the only
    // owner it has.
    func exportTrafficDump(format: String, to url: URL, completion: @escaping (String?) -> Void) {
        let writer: TrafficDumpExport.Writer
        do {
            writer = try TrafficDumpExport.Writer(destination: url)
        } catch {
            completion(error.localizedDescription)
            return
        }
        let run = TrafficDumpExportRun(format: format, writer: writer,
                                       send: { [weak self] message, finish in
                                           self?.sendTrafficDumpMessage(message, completion: finish)
                                       },
                                       finish: { [weak self] failure in
                                           self?.trafficDumpExportRun = nil
                                           completion(failure)
                                       })
        trafficDumpExportRun = run
        run.start()
    }

    // Asks the extension for the metadata of a running dump, so a dump that
    // stopped at a limit while the connections page was shown is noticed.
    func refreshTrafficDumpStatus() {
        guard trafficDumpActive else { return }
        let message: [String: Any] = ["action": TrafficDumpWire.getMessage,
                                      "format": TrafficDumpWire.formatMeta]
        sendTrafficDumpMessage(message) { _ in }
    }

    private func trafficDumpFlowIDs(of flow: LiveFlow) -> [UInt64] {
        let members = flow.originIds.isEmpty ? [flow.originId] : flow.originIds
        return members.filter { $0 != 0 }
    }

    private func sendTrafficDumpOverProvider(_ message: [String: Any], completion: @escaping ([String: Any]?) -> Void) {
        guard providerChannelAvailable, let session = tunnelSession else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: message) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        do {
            try session.sendProviderMessage(data) { response in
                let reply = response.flatMap {
                    try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
                }
                DispatchQueue.main.async { completion(reply) }
            }
        } catch {
            sendExtensionMessageOverBridge(message, completion: completion)
        }
    }

    // The fallback for a build whose provider channel is closed by the system:
    // the extension connected back to the loopback server of the app during
    // the tunnel start, and the request travels over that connection.
    private let trafficDumpBridge = TrafficDumpBridgeServer()
    private var trafficDumpExportRun: TrafficDumpExportRun?
    // Flow ids whose stop was sent because their connection went away.
    private var trafficDumpLostFlowStops: Set<UInt64> = []

    private func sendExtensionMessageOverBridge(_ message: [String: Any],
                                                completion: @escaping ([String: Any]?) -> Void) {
        trafficDumpBridge.send(message, completion: completion)
    }

    // Sends one message to the extension: over the provider channel when it is
    // open, otherwise over the shared container mailbox. Used by the actions
    // that have a fallback (closing a connection).
    private func sendExtensionMessage(_ message: [String: Any],
                                      completion: @escaping ([String: Any]?) -> Void) {
        guard isProxyActive, tunnelSession != nil else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        if providerChannelAvailable, let session = tunnelSession,
           let data = try? JSONSerialization.data(withJSONObject: message) {
            do {
                try session.sendProviderMessage(data) { response in
                    let reply = response.flatMap {
                        try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
                    }
                    DispatchQueue.main.async { completion(reply) }
                }
                return
            } catch {
                // The provider channel could not be used: fall through to the mailbox.
            }
        }
        sendExtensionMessageOverBridge(message, completion: completion)
    }

    // WP04b: the rule hits over the provider channel, when that channel
    // answers. A build that is not signed by a developer has no channel: the
    // same records come in on the unified log as `RuleHits <json>`.
    private func pollRuleTelemetry(session: NETunnelProviderSession) {
        let message = ["action": RuleTelemetry.Wire.getMessage]
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? session.sendProviderMessage(data) { [weak self] response in
            guard let self = self,
                  let responseData = response,
                  let batch = RuleHitStore.parseProviderResponse(responseData) else { return }
            DispatchQueue.main.async {
                self.ruleHits.merge(batch)
                self.publishRuleHits()
            }
        }
    }

    // The key of the health of a hop of a chain.
    //
    // A line that is written now says which proxy it is about by its id: the
    // address of a remote proxy is not written down in the log, because the log
    // of the machine is read by other people sometimes.  A line that was
    // written before that says it by its address, and the list of the proxies
    // is what says which id that address belongs to.
    private func healthKey(for label: String) -> String {
        if label.hasPrefix("the proxy ") { return label }
        let proxy = proxyConfigs.first { "\($0.type.uppercased()) \($0.host):\($0.port)" == label }
        if let id = proxy?.id { return "the proxy \(id)" }
        return label
    }

    // The name of every proxy, by its id.
    //
    // The extension writes the id of a proxy and not its address, so the id
    // is turned back into the name the window shows.
    private var proxyLabelsById: [String: String] {
        var out: [String: String] = [:]
        for config in proxyConfigs {
            out[config.id] = "\(config.type.uppercased()) \(config.host):\(config.port)"
        }
        return out
    }

    // The name of a proxy as the window shows it.
    //
    // The log says which proxy it is about by its id, and the list of the
    // proxies is what turns the id back into a name.
    private func proxyName(_ label: String) -> String {
        return ProxyLabelText.resolved(label, labels: proxyLabelsById)
    }

    // Takes one line about the traffic of the flows into the books.
    private func apply(_ event: ExtensionLogReader.FlowEvent, date: Date) {
        switch event {
        case .open(let id, let proto, let process, let destination, let port, let proxy):
            // the flow may already be known from the log that was read when the window opened
            let flow = freshFlow(id: id, proto: proto, process: process, destination: destination,
                                 port: port, proxy: proxyName(proxy), known: loggedFlows[id], date: date)
            loggedFlows[id] = flow
            liveFlowIds.insert(id)
        case .bytes(let rows):
            // the extension writes the flows that are open, so this line replaces the list of
            // them: a flow that is not in it any more is gone
            liveFlowIds = Set(rows.map { $0.id })
            for row in rows {
                guard var flow = loggedFlows[row.id] else { continue }
                if row.up != flow.bytesUp || row.down != flow.bytesDown { flow.lastActivity = date }
                flow.bytesUp = row.up
                flow.bytesDown = row.down
                loggedFlows[row.id] = flow
            }
        case .live(let id, let proto, let process, let destination, let port, let proxy, let up, let down):
            // a flow that is open right now, with everything about it.
            //
            // This is the line that makes a flow that was already open when the window was
            // opened show up: the line about the flow opening is long gone from the log by
            // then, and without this one the flow would have no name, no destination and no
            // proxy, and nothing could be shown for it.
            var flow = freshFlow(id: id, proto: proto, process: process, destination: destination,
                                 port: port, proxy: proxyName(proxy), known: loggedFlows[id], date: date)
            if up != flow.bytesUp || down != flow.bytesDown { flow.lastActivity = date }
            flow.bytesUp = up
            flow.bytesDown = down
            loggedFlows[id] = flow
            liveFlowIds.insert(id)
        case .end(let id, let up, let down):
            liveFlowIds.remove(id)
            guard var flow = loggedFlows[id] else { return }
            // the last line of a flow carries the bytes it really moved
            flow.bytesUp = up
            flow.bytesDown = down
            flow.ended = true
            loggedFlows[id] = flow
        }
    }

    // The flow a line is about, with what is known about it.
    //
    // A flow that ended and is back is a new one: the ids start over with every
    // tunnel, so the log can hold a line about an old flow and a line about a new
    // one with the same id. The old one is dropped then, or the new flow would
    // carry the age and the bytes of the old one.
    private func freshFlow(id: UInt64, proto: String, process: String, destination: String,
                           port: String, proxy: String, known: LoggedFlow?, date: Date) -> LoggedFlow {
        if let known, !known.ended { return known }
        return LoggedFlow(id: id, proto: proto, process: process, destination: destination,
                          port: Int(port) ?? 0, proxy: proxy, startedAt: date, lastActivity: date)
    }

    // Builds the table: one row for every proxy the traffic went through.
    @discardableResult
    private func publishTraffic() -> Bool {
        // The window is not redrawn while a menu is drawn.
        //
        // A redraw makes SwiftUI build the menu bar again, and macOS puts its
        // own items into the window menu again, and the menu of a person who
        // is looking at it changes its height. That is the ghost under the
        // dropdown of the window menu. The numbers go out with the next
        // round, a moment later.
        guard !StandardMenuLocalizer.isDrawing else { return false }
        // The window is redrawn from what is published, and the log brings several
        // lines a second. Putting them out as they come would redraw the window
        // for every line of them.
        let now = Date()
        if now.timeIntervalSince(lastTrafficPublish) < Self.trafficPublishInterval {
            // too soon: the numbers go out with the next round
            trafficPublishPending = true
            scheduleTrafficPublish()
            return false
        }
        lastTrafficPublish = now
        trafficPublishPending = false

        var rows: [ProxyTraffic] = []

        if runtimeMode == .server {
            // The traffic of this machine goes through the tunnel, and the
            // traffic of the clients of the network goes through the proxy
            // server. Both leave the machine by the proxies of the rules, and
            // every one of them gets a line of its own: this machine is a
            // client of its own proxy as well, and the clients are told
            // apart by their address.
            rows = mergedTrafficRows()
        } else if runtimeMode == .gateway {
            // The traffic of this machine goes through the tunnel, and the
            // traffic of the terminals of the network goes through the
            // gateway. Both are counted apart, and every source gets a line
            // of its own: the terminals are told apart by their address.
            rows = gatewayTrafficRows()
        } else if !extensionTotals.isEmpty {
            // the numbers the extension counted itself. they are the ones that are right: the
            // app only knows the flows that were in the log, and a flow that ended before the
            // app started is not in it any more
            for total in extensionTotals {
                // a blocked connection moves no traffic and is not a proxy, so it has no row
                guard total.proxy != "BLOCK" else { continue }
                rows.append(ProxyTraffic(
                    source: .machine,
                    id: total.proxy,
                    proxy: total.proxy,
                    connections: total.connections,
                    bytesUp: total.up,
                    bytesDown: total.down,
                    // the bytes of a direct connection are never seen: macOS hands those flows back
                    // to the system, so the extension is not the one carrying them
                    bytesKnown: total.proxy != "Direct"
                ))
            }
        } else {
            // nothing came from the extension yet: the numbers the app counted itself are
            // shown until they do
            var up: [String: Int64] = [:]
            var down: [String: Int64] = [:]
            for flow in loggedFlows.values {
                up[flow.proxy, default: 0] += flow.bytesUp
                down[flow.proxy, default: 0] += flow.bytesDown
            }

            var names = Set(proxyConnections.keys)
            names.formUnion(up.keys)
            for name in names {
                guard name != "BLOCK" else { continue }
                rows.append(ProxyTraffic(
                    source: .machine,
                    id: name,
                    proxy: name,
                    connections: proxyConnections[name] ?? 0,
                    bytesUp: up[name] ?? 0,
                    bytesDown: down[name] ?? 0,
                    bytesKnown: name != "Direct"
                ))
            }
        }
        // The flows that are over are not needed any more: the totals hold what they
        // carried, and a window that is open for days would otherwise hold every flow
        // that ever went through the machine. The table of the local mode is built
        // from the flows themselves until the totals of the extension arrive, so the
        // ended ones are kept only while there are no totals; in the server and the
        // gateway mode the table comes from other totals and the ended flows go at once.
        if runtimeMode != .local || !extensionTotals.isEmpty {
            loggedFlows = loggedFlows.filter { !$0.value.ended || liveFlowIds.contains($0.key) }
        }
        // The machine first, then the clients of the network by address; the
        // busiest proxy of a source on top, the same way Proxifier puts the
        // traffic it moved on top
        var sourceOrder: [TrafficMerge.Source: Int] = [:]
        for (index, source) in TrafficMerge.Source.ordered(rows.map { $0.source }).enumerated() {
            sourceOrder[source] = index
        }
        rows.sort { lhs, rhs in
            let left = sourceOrder[lhs.source] ?? 0
            let right = sourceOrder[rhs.source] ?? 0
            if left != right { return left < right }
            if lhs.connections != rhs.connections { return lhs.connections > rhs.connections }
            let leftBytes = lhs.bytesUp + lhs.bytesDown
            let rightBytes = rhs.bytesUp + rhs.bytesDown
            if leftBytes != rightBytes { return leftBytes > rightBytes }
            return lhs.proxy < rhs.proxy
        }
        setProxyTraffic(rows)
        publishLiveFlows()
        return true
    }

    // Publishes the traffic rows, but only when they really changed.
    //
    // The traffic is counted every second, and a second in which nothing moved
    // hands over the same numbers as the second before. SwiftUI cannot tell
    // that a new array holds the same values as the old one, so it rebuilds the
    // table of the traffic - and every cell of it resolves its text again.
    // The rows are compared here instead, and the table is only touched when a
    // number really moved.
    private func setProxyTraffic(_ rows: [ProxyTraffic]) {
        if activity.proxyTraffic.count == rows.count {
            var same = true
            for (old, new) in zip(activity.proxyTraffic, rows) where !old.sameAs(new) {
                same = false
                break
            }
            if same { return }
        }
        activity.proxyTraffic = rows
    }

    // The rows of the traffic when the proxy server runs: the traffic of this
    // machine, counted by the extension, and the traffic of the clients of the
    // network, counted by the server. Every source gets a line of its own for
    // every proxy it went through.
    //
    // They are the same traffic as far as the way out is concerned: both go
    // through the proxies of the rules. This machine is a client of its own
    // proxy as well, and the table says who carried what.
    private func mergedTrafficRows() -> [ProxyTraffic] {
        // the traffic of this machine, counted by the extension
        let machine = extensionTotals.map { total in
            TrafficMerge.Total(
                source: .machine,
                proxy: total.proxy,
                connections: total.connections,
                bytesUp: total.up,
                bytesDown: total.down,
                // the bytes of a direct connection are never seen: macOS
                // hands those flows back to the system
                bytesKnown: total.proxy != "Direct"
            )
        }
        // the traffic of the clients of the network, counted by the server.
        // the server counts the bytes it relays, and a direct connection is
        // relayed as well
        let clients = serverTotals.map { total in
            TrafficMerge.Total(
                source: .client(total.client),
                proxy: total.proxy,
                connections: total.connections,
                bytesUp: total.bytesUp,
                bytesDown: total.bytesDown
            )
        }

        return TrafficMerge.rows(machine: machine, clients: clients).map { total in
            ProxyTraffic(
                source: total.source,
                id: "\(total.source.key)|\(total.proxy)",
                proxy: total.proxy,
                connections: total.connections,
                bytesUp: total.bytesUp,
                bytesDown: total.bytesDown,
                bytesKnown: total.bytesKnown
            )
        }
    }

    // The rows of the statistics in the gateway mode.
    //
    // The traffic of this machine is counted by the extension, and the
    // traffic of the terminals of the network is counted by the gateway. Both
    // are shown, and every source has a line of its own: a terminal of the
    // network is told apart from the other terminals by its address, and from
    // the traffic of this machine by the column of the source.
    private func gatewayTrafficRows() -> [ProxyTraffic] {
        let machine = extensionTotals.map { total in
            TrafficMerge.Total(
                source: .machine,
                proxy: total.proxy,
                connections: total.connections,
                bytesUp: total.up,
                bytesDown: total.down,
                // the bytes of a direct connection are never seen: macOS
                // hands those flows back to the system
                bytesKnown: total.proxy != "Direct"
            )
        }
        // the traffic of the terminals: the gateway carries the bytes itself,
        // so a direct connection is counted as well
        let terminals = gatewayTotals.map { total in
            TrafficMerge.Total(
                source: .gateway(total.client),
                proxy: total.proxy,
                connections: total.connections,
                bytesUp: total.bytesUp,
                bytesDown: total.bytesDown
            )
        }

        return TrafficMerge.rows(machine: machine, clients: [], gateways: terminals).map { total in
            ProxyTraffic(
                source: total.source,
                id: "\(total.source.key)|\(total.proxy)",
                proxy: total.proxy,
                connections: total.connections,
                bytesUp: total.bytesUp,
                bytesDown: total.bytesDown,
                bytesKnown: total.bytesKnown
            )
        }
    }

    // How often the numbers of the window are put out at the earliest. The log
    // brings lines every second, and a window that is redrawn for every one of
    // them costs more than the reading of the log does.
    private static let trafficPublishInterval: TimeInterval = 0.5
    private var lastTrafficPublish = Date.distantPast
    // whether numbers that came in while the window was redrawing are still to go out
    private var trafficPublishPending = false
    // whether the numbers that are waiting are already booked to go out
    private var trafficPublishScheduled = false

    // Puts out the numbers that had to wait.
    private func scheduleTrafficPublish() {
        guard !trafficPublishScheduled else { return }
        trafficPublishScheduled = true
        let wait = max(0.05, Self.trafficPublishInterval - Date().timeIntervalSince(lastTrafficPublish))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self = self else { return }
            self.trafficPublishScheduled = false
            guard self.trafficPublishPending else { return }
            self.trafficPublishPending = false
            self.publishTraffic()
        }
    }

    // The flows that are open right now.
    private func publishLiveFlows() {
        // The flows of this machine. They are carried by the tunnel, and they
        // are the traffic of the machine that the rules are about.
        let machineFlows = providerFlows.isEmpty ? flowsFromTheLog() : providerFlows
        // The flows that are the same are one row.
        //
        // A program that opens three connections to one place has three
        // flows, and the list showed three lines that said the same thing.
        let machine = LiveFlowRows.rows(of: machineFlows.map { $0.asRowInput })
            .map { LiveFlow(row: $0, origin: .machine) }

        if runtimeMode == .server {
            // The clients of the network are carried by the proxy server, and
            // this machine is carried by the tunnel. Both leave the machine by
            // the proxies of the rules, so they are listed together: this
            // machine is a client of its own proxy as well.
            let now = Date()
            let clients = serverFlows.map { flow in
                LiveFlow(
                    id: LiveFlow.clientTableId(flow.id),
                    originId: flow.id,
                    origin: .client,
                    protocolName: "TCP",
                    // a client on the network has no program, so its address
                    // is what is said about it
                    process: flow.client,
                    destination: flow.destination,
                    port: flow.port,
                    proxy: flow.proxy,
                    bytesUp: flow.bytesUp,
                    bytesDown: flow.bytesDown,
                    age: now.timeIntervalSince(flow.startedAt),
                    idle: now.timeIntervalSince(flow.lastActivity)
                )
            }
            // the flows that are the same are one row
            let clientRows = LiveFlowRows.rows(of: clients.map { $0.asRowInput })
                .map { LiveFlow(row: $0, origin: .client) }
            setLiveFlows(clientRows + machine)
            recordStatisticsSample()
            return
        }

        if runtimeMode == .gateway {
            // The terminals of the network are carried by the gateway, and
            // this machine is carried by the tunnel. Both are listed
            // together, and a terminal has no program: its address is what is
            // said about it.
            //
            // The flows that are the same are one row: a phone that asks a
            // resolver for a name asks with a new port every time, and the
            // row keeps the flows under it, so that the whole row is closed
            // and not only one of the lines under it.
            let now = Date()
            let clientNames = GatewayClientNamesStore.load()
            let terminals = gatewayRows.map { row in
                LiveFlow(
                    id: LiveFlow.gatewayTableId(row.id),
                    originId: row.id,
                    originIds: row.members,
                    origin: .gateway,
                    protocolName: row.protocolName,
                    process: GatewayClientNamesStore.displayName(for: row.client, in: clientNames),
                    destination: row.destination,
                    port: row.port,
                    proxy: row.proxy,
                    bytesUp: row.bytesUp,
                    bytesDown: row.bytesDown,
                    age: now.timeIntervalSince(row.startedAt),
                    idle: now.timeIntervalSince(row.lastActivity),
                    connections: row.connections
                )
            }
            setLiveFlows(terminals + machine)
            recordStatisticsSample()
            return
        }

        setLiveFlows(machine)
        recordStatisticsSample()
    }

    // WP06: records one snapshot of the traffic table and of the open flows
    // into the two timelines, and publishes the windows and the digest.
    //
    // The snapshot is taken from what was just published; the timeline reads
    // nothing itself. At most one sample every half second is kept: the log
    // poll and the flow poll both run once a second and can arrive together,
    // and a second sample of the same moment would only add zeroes.
    private func recordStatisticsSample() {
        let now = Date()
        guard now.timeIntervalSince(lastStatisticsRecordAt) >= 0.5 else { return }
        lastStatisticsRecordAt = now
        let at = now.timeIntervalSince1970
        let traffic = activity.proxyTraffic.map { row in
            StatisticsTimeline.TrafficRow(sourceKey: row.source.key,
                                          proxy: row.proxy,
                                          bytesUp: row.bytesUp,
                                          bytesDown: row.bytesDown,
                                          connections: row.connections,
                                          bytesKnown: row.bytesKnown)
        }
        let flows = activity.liveFlows.map { flow in
            StatisticsTimeline.FlowRow(id: flow.id,
                                       process: flow.origin == .machine
                                           ? (flow.process.isEmpty ? "unknown" : flow.process) : "",
                                       proxy: flow.proxy,
                                       sourceKey: statisticsSourceKey(for: flow),
                                       bytesUp: flow.bytesUp,
                                       bytesDown: flow.bytesDown,
                                       idle: flow.idle,
                                       connections: flow.connections)
        }
        let sample = StatisticsTimeline.Sample(traffic: traffic, flows: flows)
        statisticsTimeline.record(sample, at: at)
        statisticsLongTimeline.record(sample, at: at)
        let one = statisticsTimeline.window(at: at)
        let five = statisticsLongTimeline.window(at: at)
        let digest = StatisticsDigest.build(traffic: traffic, flows: flows,
                                            rules: statisticsRuleRows(),
                                            sourceLabels: statisticsSourceLabels(),
                                            signals: statisticsSignals())
        if activity.statisticsOneSecond != one { activity.statisticsOneSecond = one }
        if activity.statisticsFiveSeconds != five { activity.statisticsFiveSeconds = five }
        if activity.statisticsDigest != digest { activity.statisticsDigest = digest }
        onStatisticsUpdated?()
    }

    // The source key of a live flow, the same shape the traffic table uses.
    private func statisticsSourceKey(for flow: LiveFlow) -> String {
        switch flow.origin {
        case .machine: return "machine"
        case .client: return "client:\(flow.process)"
        case .gateway: return "gateway:\(flow.process)"
        }
    }

    // The labels of the sources, with the name a person gave a client of the
    // gateway or of the proxy server (WP08).
    private func statisticsSourceLabels() -> [String: String] {
        var labels: [String: String] = [:]
        let names = GatewayClientNamesStore.load()
        for row in activity.proxyTraffic {
            let key = row.source.key
            if labels[key] != nil { continue }
            if let address = row.source.clientAddress {
                labels[key] = GatewayClientNamesStore.displayName(for: address, in: names)
            } else {
                labels[key] = L10n.t("This machine")
            }
        }
        return labels
    }

    // The rules that were hit (WP04b), with their names when the list of
    // the preferences has one.
    private func statisticsRuleRows() -> [StatisticsDigest.RuleRow] {
        let dicts = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
        var names: [String: String] = [:]
        for dict in dicts {
            let id = RuleManager.stableRuleID(of: dict)
            guard !id.isEmpty else { continue }
            let name = (dict["name"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { names[id] = name }
        }
        return ruleHitSummary.rules.values.map { rule in
            StatisticsDigest.RuleRow(ruleID: rule.ruleID,
                                     label: names[rule.ruleID] ?? rule.ruleID,
                                     hits: rule.hits,
                                     lastHitAt: rule.lastHitAt)
        }
    }

    // The signals the app already has, and nothing else: no latency is made
    // up for the alerts.
    private func statisticsSignals() -> StatisticsDigest.Signals {
        let proxyAvailable: Bool
        switch runtimeMode {
        case .local, .gateway: proxyAvailable = isProxyActive
        case .server: proxyAvailable = localProxyRunning
        }
        return StatisticsDigest.Signals(proxyAvailable: proxyAvailable,
                                        waitingForUpstream: waitingForUpstream,
                                        hasExtensionProblem: extensionProblem != nil,
                                        chainHealth: chainHealth,
                                        idleThreshold: LiveConnectionFilter.idleThreshold)
    }

    // WP06: the window of the throughput the menu bar reads once a second.
    // The current moment is passed in, so a window that has had no traffic
    // for a while ends in zeroes and does not keep showing the last rate.
    func statisticsWindow(for granularity: StatisticsTimeline.Granularity,
                          at now: TimeInterval = Date().timeIntervalSince1970) -> StatisticsTimeline.Window {
        switch granularity {
        case .oneSecond: return statisticsTimeline.window(at: now)
        case .fiveSeconds: return statisticsLongTimeline.window(at: now)
        }
    }

    // WP06: the export of the statistics page. The file is redacted by
    // default; the proxy addresses and the credentials never go out.
    func exportStatisticsData(format: StatisticsExport.Format,
                              granularity: StatisticsTimeline.Granularity,
                              includeNames: Bool = false) -> Data? {
        let now = Date().timeIntervalSince1970
        return try? StatisticsExport.data(digest: activity.statisticsDigest,
                                           window: statisticsWindow(for: granularity, at: now),
                                           format: format,
                                           generatedAt: now,
                                           options: StatisticsExport.Options(includeNames: includeNames))
    }

    // WP06: forgets the timeline of the chart. The table of the traffic and
    // the hits of the rules are not touched: they belong to the extension.
    func resetStatisticsTimeline() {
        statisticsTimeline.reset()
        statisticsLongTimeline.reset()
        lastStatisticsRecordAt = .distantPast
        activity.statisticsOneSecond = StatisticsTimeline.Window.empty(.oneSecond)
        activity.statisticsFiveSeconds = StatisticsTimeline.Window.empty(.fiveSeconds)
        onStatisticsUpdated?()
    }

    // Publishes the connections, but only when they really changed.
    //
    // The table of the connections is polled every second, and a poll that
    // finds nothing new still hands over a new array. SwiftUI cannot tell that
    // array from the old one: it sees a new value and rebuilds the table, and
    // every cell of it resolves its text again. With a few connections open
    // that is a redraw a second that nobody asked for.
    //
    // So the new list is compared with the one that is on the screen, and the
    // table is only touched when something in it really moved. The idle time
    // of a connection grows every second, so it is compared with a resolution
    // of a second: a connection that has not been touched for a second is
    // counted as the same as the one before.
    private func setLiveFlows(_ flows: [LiveFlow]) {
        if activity.liveFlows.count == flows.count {
            var same = true
            for (old, new) in zip(activity.liveFlows, flows) where !old.sameAs(new) {
                same = false
                break
            }
            if same { return }
        }
        activity.liveFlows = flows
        reconcileTrafficDumpCaptures()
    }

    // The flows that the unified log told about. It is the way out when the
    // provider channel is shut, which it is for a build that is not signed by
    // a developer.
    private func flowsFromTheLog() -> [LiveFlow] {
        let now = Date()
        return liveFlowIds.compactMap { id -> LiveFlow? in
            guard let flow = loggedFlows[id] else { return nil }
            return LiveFlow(
                id: flow.id,
                originId: flow.id,
                origin: .machine,
                protocolName: flow.proto,
                process: flow.process,
                destination: flow.destination,
                port: flow.port,
                proxy: flow.proxy,
                bytesUp: flow.bytesUp,
                bytesDown: flow.bytesDown,
                age: now.timeIntervalSince(flow.startedAt),
                idle: now.timeIntervalSince(flow.lastActivity)
            )
        }
        .sorted { $0.id > $1.id }
    }

    private func startFlowPollingTimer() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            // already running, don't reset the cadence
            guard self.flowTimer == nil else { return }
            self.flowTimer = Timer.scheduledTimer(
                withTimeInterval: self.flowPollingInterval,
                repeats: true
            ) { [weak self] _ in
                self?.pollFlows()
            }
        }
    }

    // Asks the extension which flows are proxied right now. The list is replaced, not merged:
    // a flow that is gone from the extension is gone.
    private func pollFlows() {
        // The lists are not refreshed while a menu is drawn.
        //
        // A refresh makes SwiftUI build the menu bar again, and the menu that
        // is open is built again with fewer items - the menu was tall for a
        // moment and then it was short. The shadow of the tall one stayed on
        // the screen for a moment, and that is what was seen as a ghost under
        // the dropdown of the window menu.
        guard !StandardMenuLocalizer.isDrawing else { return }
        // The list comes over the message channel, and the system checks that
        // channel against the app's signature. A build that is not signed by a
        // developer gets no answer - and asking costs a signature check every
        // second, on the thread that draws the window.
        guard providerChannelAvailable else { return }
        guard let session = tunnelSession else { return }

        // the hits of the rules come over the same channel, when it answers
        pollRuleTelemetry(session: session)

        let message = ["action": "getFlows"]
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }

        try? session.sendProviderMessage(data) { [weak self] response in
            guard let self = self,
                  let responseData = response,
                  let rows = try? JSONSerialization.jsonObject(with: responseData) as? [[String: Any]] else {
                return
            }

            let flows = rows.compactMap { row -> LiveFlow? in
                guard let id = (row["id"] as? NSNumber)?.uint64Value else { return nil }
                return LiveFlow(
                    id: id,
                    originId: id,
                    origin: .machine,
                    protocolName: row["protocol"] as? String ?? "",
                    process: row["process"] as? String ?? "",
                    destination: row["destination"] as? String ?? "",
                    port: (row["port"] as? NSNumber)?.intValue ?? 0,
                    proxy: row["proxy"] as? String ?? "",
                    bytesUp: (row["up"] as? NSNumber)?.int64Value ?? 0,
                    bytesDown: (row["down"] as? NSNumber)?.int64Value ?? 0,
                    age: (row["age"] as? NSNumber)?.doubleValue ?? 0,
                    idle: (row["idle"] as? NSNumber)?.doubleValue ?? 0
                )
            }

            DispatchQueue.main.async {
                // the flows from the channel are the better ones, so they are kept apart and
                // used as soon as there are any
                self.providerFlows = flows
                self.publishLiveFlows()
            }
        }
    }

    // Terminates one live connection: the relay is torn down, so the application sees its
    // connection die instead of waiting for a proxy that stopped answering.
    //
    // A flow of a client of the network is not terminated here: it belongs to
    // the proxy server, and the server does not hold the socket of the client
    // in a way that could be closed from the outside.
    //
    // A flow of a terminal of the network is: the gateway carries it in this
    // program, so its socket is here and it can be shut down.
    func killFlow(id: UInt64) {
        guard let flow = activity.liveFlows.first(where: { $0.id == id }) else { return }
        if flow.origin == .gateway {
            // The traffic of a terminal of the network is carried by this
            // program, so the connection is ended here and not by the
            // extension.
            //
            // A row of the terminal can stand for more than one flow: the
            // flows that are the same are one row, and the whole row is
            // closed, and not only one of the lines under it.
            let members = flow.originIds.isEmpty ? [flow.originId] : flow.originIds
            for member in members {
                gateway.terminate(flow: member)
            }
            DispatchQueue.main.async { [weak self] in
                self?.pollGatewayTraffic()
            }
            return
        }
        guard flow.origin == .machine else { return }
        guard isProxyActive, tunnelSession != nil else { return }

        // A row of this machine can stand for more than one flow: the flows
        // that are the same are one row, and the whole row is closed, and
        // not only one of the lines under it.
        let members = flow.originIds.isEmpty ? [flow.originId] : flow.originIds
        for member in members {
            let message: [String: Any] = ["action": "killFlow", "id": member]
            sendExtensionMessage(message) { [weak self] _ in
                // the flow is gone, so pull a fresh list right away
                DispatchQueue.main.async {
                    self?.pollFlows()
                }
            }
        }
    }

    // Terminates every live connection of one process.
    func killFlows(process: String) {
        for flow in activity.liveFlows where flow.process == process {
            killFlow(id: flow.id)
        }
    }

    private func appendConnections(_ items: [ConnectionLog]) {
        guard !items.isEmpty else { return }
        activity.connections.append(contentsOf: items)
        if activity.connections.count > maxLogEntries {
            activity.connections.removeFirst(activity.connections.count - trimToEntries)
        }
    }

    // The connections that have not been put on the screen yet.
    //
    // The extension writes a line for every connection it decides, so a busy
    // machine produces hundreds of them a second. They are gathered here and
    // go on the screen together, a few times a second - the table of the
    // connections is drawn from them, and drawing it for every single line
    // was the work that the window spent most of its time on.
    private var pendingConnections: [ConnectionLog] = []
    private var connectionFlushScheduled = false

    private static let connectionFlushInterval: TimeInterval = 0.25

    private func scheduleConnectionFlush() {
        guard !connectionFlushScheduled else { return }
        connectionFlushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.connectionFlushInterval) { [weak self] in
            guard let self = self else { return }
            self.connectionFlushScheduled = false
            guard !self.pendingConnections.isEmpty else { return }
            // the lines wait while a menu is drawn - see publishTraffic
            guard !StandardMenuLocalizer.isDrawing else {
                self.scheduleConnectionFlush()
                return
            }
            let items = self.pendingConnections
            self.pendingConnections.removeAll(keepingCapacity: true)
            self.appendConnections(items)
        }
    }

    private func appendActivity(_ items: [ActivityLog]) {
        guard !items.isEmpty else { return }
        activity.activityLogs.append(contentsOf: items)
        if activity.activityLogs.count > maxLogEntries {
            activity.activityLogs.removeFirst(activity.activityLogs.count - trimToEntries)
        }
    }

    // The lines of the log that have not been put on the screen yet.
    //
    // The extension writes a line for every connection it decides and a line
    // for every flow, and a busy machine produces hundreds of them a second.
    // Putting every one of them on the screen as it comes meant that the
    // window was rebuilt hundreds of times a second, and that the log of the
    // window was rebuilt with it.
    //
    // The lines are gathered here instead, and they go on the screen together,
    // a few times a second. The person reading the log sees the same lines in
    // the same order - only the drawing of them is gathered.
    private var pendingActivity: [ActivityLog] = []
    private var activityFlushScheduled = false

    // How often the lines of the log go on the screen.
    private static let activityFlushInterval: TimeInterval = 0.25

    private func scheduleActivityFlush() {
        guard !activityFlushScheduled else { return }
        activityFlushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.activityFlushInterval) { [weak self] in
            guard let self = self else { return }
            self.activityFlushScheduled = false
            guard !self.pendingActivity.isEmpty else { return }
            // the lines wait while a menu is drawn - see publishTraffic
            guard !StandardMenuLocalizer.isDrawing else {
                self.scheduleActivityFlush()
                return
            }
            let items = self.pendingActivity
            self.pendingActivity.removeAll(keepingCapacity: true)
            self.appendActivity(items)
        }
    }

    private func makeConnectionLog(_ log: [String: String]) -> ConnectionLog? {
        guard isTrafficLoggingEnabled else { return nil }

        guard let proto = log["protocol"],
              let process = log["process"],
              let dest = log["destination"],
              let port = log["port"],
              let proxy = log["proxy"] else {
            return nil
        }

        connectionIdCounter &+= 1
        return ConnectionLog(
            id: connectionIdCounter,
            timestamp: getCurrentTimestamp(),
            connectionProtocol: proto,
            process: process,
            destination: dest,
            port: port,
            proxy: proxy
        )
    }

    private func makeActivityLog(_ log: [String: String]) -> ActivityLog? {
        guard let timestamp = log["timestamp"],
              let level = log["level"],
              let message = log["message"] else {
            return nil
        }

        activityIdCounter &+= 1
        return ActivityLog(
            id: activityIdCounter,
            timestamp: timestamp,
            level: level,
            message: message
        )
    }

    // The same, for a line that came out of the unified log.
    private func makeConnectionLog(_ connection: ExtensionLogReader.Connection, date: Date? = nil,
                                   shownTime: String = "") -> ConnectionLog? {
        guard isTrafficLoggingEnabled else { return nil }

        connectionIdCounter &+= 1
        return ConnectionLog(
            id: connectionIdCounter,
            // the line knows when it was written, and a line that came from the
            // backlog says so - the time it was read is not the same thing
            timestamp: !shownTime.isEmpty ? shownTime
                : (date.map { timestampFormatter.string(from: $0) } ?? getCurrentTimestamp()),
            connectionProtocol: connection.proto,
            process: connection.process,
            destination: connection.destination,
            port: connection.port,
            proxy: proxyName(connection.proxy)
        )
    }

    // The same, for a line that came out of the unified log.
    private func makeActivityLog(_ line: ExtensionLogReader.Line) -> ActivityLog? {
        // the state of the dns proxy is not an event. it is written every few
        // seconds, and it has its own place: the dns settings window
        // the state of the dns proxy is not an event. it is written every few
        // seconds, and it has its own place: the dns settings window
        guard !line.text.hasPrefix("DNSStatus ") else { return nil }
        activityIdCounter &+= 1
        return ActivityLog(
            id: activityIdCounter,
            // the line knows when it was written; the words were made once for
            // the second of the line when the line was read
            timestamp: line.shownTime.isEmpty ? timestampFormatter.string(from: line.date) : line.shownTime,
            level: line.level,
            message: line.text
        )
    }

    // The tunnel that was restarted to pick up a change, and the work item that
    // waits before it happens.
    private var pendingRestart: DispatchWorkItem?

    // A change to the rules, the proxies or the chains has to reach the running
    // extension.
    //
    // The message channel is how that is done, and the system checks it against
    // the app's signature: a build that is not signed by a developer gets no
    // message through it, and the change the person made in the window would
    // silently do nothing.
    //
    // The tunnel start options carry the same thing, and the system hands those
    // over without the check. So when the channel is closed the tunnel is
    // restarted instead: the change lands, and the open connections drop.
    private func deliverChangeToExtension() {
        ensureReferencedProxyCredentials()
        refreshUpstreamWaitFile()
        guard let session = tunnelSession else { return }
        if providerChannelAvailable {
            sendProxyConfigsToExtension(session: session)
            // This is a change of its own, and it is a change that carries the
            // rules with it: the table of the extension is written here too.
            //
            // So it goes into the same book as the changes of the rules
            // window. Without that, a change of the proxies that was made
            // before a change of the rules could put the table of the older
            // list back on top of the newer one: the rules that were read
            // from the preferences are the ones of the moment, and the person
            // has changed them since.
            //
            // It does not begin a change of its own: the change of the rules
            // window is the one that has to be running, and a change begun
            // here would take its place and its answer with it.
            let change = ruleSyncBook.currentChange()
            let gate: RuleSyncGate = { [weak self] body in
                guard let self = self else { return false }
                return self.ruleSyncBook.runIfCurrent(change) { body() }
            }
            RuleManager.resyncRules(session: session, gate: gate) { [weak self] outcome in
                guard let self = self else { return }
                // The decision is a plain function, and it is the same one the
                // rules window uses: the answer of an older change asks for
                // nothing, and an answer that refuses the rules does not
                // restart the tunnel.
                switch RuleSyncDecider.decide(outcome: outcome,
                                              isCurrent: self.ruleSyncBook.isCurrent(change)) {
                case .nothingToDo, .theListWasLeftBehind, .notTheChangeThatIsRunning:
                    break
                case .tellThePerson(let reason):
                    // The extension read the rules and refused them. A restart
                    // would have them refused again, so the tunnel is left
                    // alone and the person is told.
                    AppLog.write("rule sync: the extension did not take the rules: \(reason ?? L10n.t("Unknown error"))", level: "ERROR")
                case .restartTheTunnel:
                    // The tunnel is restarted, and the mark of the restart
                    // belongs to the change that is running. This list is not a
                    // change of its own: it borrows the number of the change
                    // that is running, and it must not take the mark away from
                    // the rules window.
                    //
                    // The window asks for the restart in its own right, and it
                    // asks for it when its own answer does not come. So while
                    // the window's change is the one that is running, this
                    // list may not ask for the restart and may not take the
                    // mark: the window decides, and it decides once.
                    guard !self.ruleSyncBook.theRulesWindowIsRunning else { return }
                    guard !self.ruleSyncBook.restartWasStarted else { return }
                    guard self.ruleSyncBook.startRestart() else { return }
                    AppLog.write("rule sync: \(outcome.theWords); the tunnel is restarted so that the rules go in with it", level: "ERROR")
                    self.scheduleTunnelRestart(onlyIfChange: change)
                }
            }
            return
        }
        scheduleTunnelRestart()
    }

    // The rules of the app changed, and the gateway mode is on.
    //
    // The traffic of the terminals of the network goes by the rules of the app,
    // and it goes by the part of the app that is in this process - not by the
    // extension, which carries the traffic of this machine. So the new list is
    // given to the gateway as well, and it is given to it alone: the gateway
    // is not stopped and started for it, because the rule of the filter and
    // the forwarding of the machine do not change when a rule changes.
    //
    // The list is given to the gateway whether the gateway is running or not.
    // The gateway that could not start asks again in a moment, and the way it
    // asks again does not go through the place where the list is put in - so a
    // rule that was changed while the gateway was waiting would be lost, and
    // the traffic of the terminals would go by the rules of before.
    //
    // Only the list of the rules goes in. The proxies, the chains and the
    // switches are not part of this: they are in other places as well - the
    // filter of the machine has to leave the traffic to the proxies alone, and
    // the dns of this app has the ones that can carry a datagram - and changing
    // them in one place alone would leave those places saying something else.
    //
    // The action of a rule is the id of a proxy or of a chain, so a rule
    // depends on the proxies and on the chains it names. When the rule needs a
    // proxy the gateway was not given - a profile was switched, a proxy was
    // added and a rule was pointed at it - the rules alone would be a rule
    // pointing at a proxy that is not there, and the traffic would go straight
    // out instead of through the proxy. So in that case the rules are not
    // given to the gateway now, and nothing is stopped either: the gateway
    // keeps the set it was given, which is one whole set, and the new set goes
    // in when the configuration of the gateway is loaded again.
    //
    // Only the proxies and the chains that the rules really name are looked at.
    // A proxy that was added and that no rule names is not the business of the
    // rules, and it must not make every change of a rule wait for the gateway
    // mode to be switched.
    //
    // The list of the rules goes in whole or not at all. A table where some of
    // the rules are of the new set and some of the old one is a table that
    // says two things at once: the first rule that speaks about a flow
    // decides, so a rule that is missing lets the flow through the rule that
    // comes after it, or straight out.
    //
    // The connections that are open keep the route they were given: a route is
    // decided when the connection is made. The connections that come after
    // this go by the new list.
    // Whether the list of this save is still the list in the preferences.
    private func deliverRulesToTheGateway(theListThatWasWritten written: [[String: Any]]) -> Bool {
        // The preferences are read once, and the list that goes to the gateway
        // and the list the answer is about are the list that was written.
        let dicts = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
        // The list of this save has to be the list that is in the preferences.
        // When it is not, another program wrote in between: the list of this
        // save is gone, and the list that is there now must not be given to
        // the gateway under this save. Nothing is given, and the answer about
        // the gateway is cleared - it was about the list of before.
        guard RuleListClaim.theSameList(written, dicts) else {
            theLastChangeOfTheRulesOfTheGateway = nil
            return false
        }
        let list = EngineRulesFromPreferences.rules(of: written)
        let endpoints = gatewayProxyEndpoints()
        let chainMap = localProxyChains()
        let take = gateway.updateRules(list, currentProxies: endpoints, currentChains: chainMap)
        if take.all {
            // The rules need nothing that the gateway does not have: only the
            // rules go in, and the gateway is not restarted for them.
            //
            // The line is said out loud: a person who changes a rule and does
            // not see the traffic of the terminals change has to be able to see
            // that the rules did go to the gateway.
            //
            // It says that the list was given. It does not say that the
            // traffic went by the new rules: that is what the traffic of the
            // terminals says, and not this line.
            //
            // And it says which of the two it is: a plane that took the list
            // while the gateway is on is a table that is routing by it, and a
            // plane that took the list while the gateway is not on is a table
            // that is waiting. A gateway that says that it is off is not a
            // proof that no traffic was flowing - the port may be waited on
            // while the filter of the machine is not in place - so nothing is
            // said about the traffic here either.
            if take.theGatewayWasOn {
                AppLog.write("rule sync: the rules of the gateway were updated (\(list.count) rule(s))")
            }
            if !take.theGatewayWasOn {
                AppLog.write("rule sync: the plane that carries the traffic took the list (\(list.count) rule(s)), and the gateway was not on at that moment")
            }
        } else {
            // The list goes in whole or not at all, so the table of the plane
            // stays as it is. The line says so: a person who changes two
            // rules and does not see the traffic change has to be able to
            // see that neither of the two changes went in.
            //
            // The two reasons are told apart, and the broken one comes first.
            // A rule that needs something the list of the app does not have,
            // or a chain that cannot work, is broken itself: the list of the
            // app has to be put right first. A rule that needs a proxy the
            // gateway was not given goes in when the configuration of the
            // gateway is loaded again - and that is said after the first
            // thing, because the configuration of the gateway is the list of
            // the app as well: loading it with a broken rule in it would put
            // a rule in that lets the traffic of the network straight out.
            var reasons: [String] = []
            if !take.unknown.isEmpty {
                reasons.append("it needs \(take.unknown.joined(separator: ", ")), which the list of the app does not have or cannot work with - the rule itself is the one that is broken, and it has to be put right first")
            }
            if !take.missing.isEmpty {
                reasons.append("it needs \(take.missing.joined(separator: ", ")), which the gateway was not given - the configuration of the gateway has to be loaded again for them")
            }
            if take.theGatewayWasOn {
                AppLog.write("rule sync: the new list of the rules is not applied - the gateway keeps the list of the rules it is running: \(reasons.joined(separator: "; "))")
            }
            if !take.theGatewayWasOn {
                AppLog.write("rule sync: the new list of the rules is not applied - the gateway was not on at that moment, and the plane that carries the traffic keeps the table it has: \(reasons.joined(separator: "; "))")
            }
        }
        // The snapshot for the next start is a second answer: the plane that
        // carries the traffic and the snapshot are two tables, and a list can
        // go into the one and not into the other.
        //
        // What this says is whether this snapshot was accepted. It does not
        // say which table the next start will route by: the gateway asks the
        // app for its configuration again every time it is about to come up.
        if !take.forTheNextStart.all {
            var names = take.forTheNextStart.unknown
            names.append(contentsOf: take.forTheNextStart.missing)
            AppLog.write("rule sync: the snapshot for the next start of the gateway did not take this list (\(names.joined(separator: ", ")))", level: "ERROR")
        }
        // What became of this list is kept for the rules window, together
        // with the list it is about: the window shows it only while the list
        // in the preferences is that list. A list that another program wrote
        // in between is not the list this answer is about.
        //
        // The window does not read the state of the gateway to say it: a
        // gateway that comes up or goes down afterwards says nothing about
        // this list.
        theLastChangeOfTheRulesOfTheGateway = TheAnswerOfTheGateway(
            change: GatewayRulesChange.of(
                taken: GatewayRulesTake(missing: take.taken.missing, unknown: take.taken.unknown),
                forTheNextStart: GatewayRulesTake(missing: take.forTheNextStart.missing,
                                                  unknown: take.forTheNextStart.unknown),
                theGatewayWasOn: take.theGatewayWasOn,
                theModeWasOn: take.theModeWasOn,
                ruleCount: list.count),
            theListItIsAbout: written)
        return true
    }

    // What the gateway is routing by, and what the preferences say, told in
    // the same way so that the two can be compared.
    //
    // The list of the preferences is read again when this is asked for and
    // turned into the rules of the engine - the same conversion the app makes
    // before it hands a list over to the gateway - so that the two numbers
    // are made out of the same shape of rule and can be compared with each
    // other. The table of the gateway is read out of the plane itself, under
    // the lock that writes it.
    //
    // The three states are told apart: a plane that was never given its whole
    // configuration is not said to hold nothing - it may hold a table that was
    // put in without the whole configuration - a plane that has a
    // configuration while the gateway is off is recorded as not running, and a
    // gateway that is recorded as running is not a proof that the traffic went
    // by the table of the plane.
    //
    // The state is the one the controller records. It is written down when
    // the helper answers, and asking for the table does not ask the helper
    // again: so the state that is told is the recorded one.
    //
    // It says what the two tables are. It does not say that the traffic went
    // by either of them.
    func thePartsOfTheGatewayAndThePreferences() -> [GatewayTableReading.Part] {
        // A list that cannot be read is not a list of zero rules: the two
        // are told apart, or a list that is not there would look like a list
        // that is empty and matches a table that is empty.
        //
        // The key is asked for as the object it is and not as an array: the
        // array of a key that is not there is nothing, and the array of a key
        // that holds something else is nothing too, and the two are not the
        // same thing as an array that is empty.
        let rules = EngineRulesFromPreferences.theRules(in: UserDefaults.standard, key: "proxyRules")
        let table = gateway.theTableOfTheGateway()
        return GatewayTableReading.theParts(isConfigured: table.isConfigured,
                                            isRunning: gateway.isRunning,
                                            tableCount: table.count,
                                            tableIdentity: table.identity,
                                            theRulesOfThePreferences: rules)
    }

    // The rule table of the gateway, asked for and put on the screen.
    //
    // The result is on the screen and not only in the log: the log has a
    // level of its own, and a line that is held back by it would leave the
    // person who asked with nothing.
    //
    // The line goes to the log of the window as well, so that a reader of it
    // has the same sentences. It does not go to the unified log of the
    // machine: the log of the system is read by the app for the lines of the
    // extension, and a line of the app is not a line of the system.
    func queryTheRuleTableOfTheGateway() {
        let lines = thePartsOfTheGatewayAndThePreferences()
            .map { GatewayTableReading.theText(of: $0) }
        theLastTableQuery = GatewayTableQuerySnapshot(when: Date(), lines: lines)
        addLog("INFO", lines.joined(separator: " "))
    }

    // The answer of the last question that was asked of the gateway.
    //
    // It holds the sentences and the moment they were made at. The sentences
    // say what was found and not what the traffic did: a table that is there
    // is not a proof that a connection went by it.
    //
    // It is not the answer of the gateway about a list of rules - that one is
    // TheAnswerOfTheGateway, and it is about a change of the rules.
    struct GatewayTableQuerySnapshot {
        let when: Date
        let lines: [String]
    }

    // The proxies of the app, in the shape the engine reads them.
    private func gatewayProxyEndpoints() -> [ProxyEndpoint] {
        ensureReferencedProxyCredentials()
        return proxyConfigs.map { config in
            ProxyEndpoint(id: config.id, name: config.name, type: config.type,
                          host: config.host, port: config.port,
                          username: config.username, password: config.password,
                          auth: config.auth, authLabel: config.authLabel)
        }
    }

    // The rules were changed in the rules window.
    //
    // The window wrote the list into the preferences itself - the rules do
    // not go through the view model to be saved - so the list is already
    // where the app reads it from. What is left is to get it to the extension.
    //
    // The message channel is the normal way, and the system checks it against
    // the signature of the app: a build that is not signed by a developer gets
    // no answer, and the change the person made in the window silently does
    // nothing.
    //
    // The list goes with the start of the tunnel as well, and the system hands
    // those over without the check. So when the answer does not come, the
    // tunnel is restarted and the rules go in with it.
    //
    // A person who changes three rules in a row gets one restart, and the
    // answer of the first change does not start a restart of its own: the
    // list that has to be running is the last one.
    // What became of this save: whether the list it wrote is still the list
    // in the preferences, and how far it was carried.
    @discardableResult
    func rulesWereChangedInTheWindow(theListThatWasWritten: [[String: Any]]) -> TheFateOfTheSave {
        // The list the window wrote is the list the app works with now, so
        // the next generation begins: another window that still shows the
        // list of before must not write over this one.
        theGenerationsOfTheRules.aListWasTakenIn()
        // A rule that was turned on may name a proxy whose secret the list
        // did not need before. Read it now, and tell the extension about the
        // proxy list as well when a secret was read.
        let readSecretsForNewRules = ensureReferencedProxyCredentials()
        // The traffic of the terminals of the network is not the traffic of
        // this machine, and it does not go through the extension: it goes
        // through the gateway, which is in this process. So the new list is
        // given to the gateway first, and it is given to it whether there is
        // a tunnel or not - the gateway is a service of its own.
        //
        // It says whether the list of this save is still the list in the
        // preferences. When it is not, another program wrote in between, and
        // nothing is carried any further: the list that is there now was not
        // written by this save, and it is not given to the gateway or sent to
        // the extension under it.
        guard deliverRulesToTheGateway(theListThatWasWritten: theListThatWasWritten) else {
            AppLog.write("rule sync: the list of this save is not in the preferences any more; nothing was given to the gateway and nothing was sent to the extension", level: "ERROR")
            return .replacedBeforeTheGateway
        }
        // The list of this save has to be the list in the preferences still.
        // When it is not, another program wrote in between: the gateway was
        // given the list of this save, and nothing is sent to the extension
        // under it - the list that is there now was not written by this save.
        if readSecretsForNewRules, let session = tunnelSession, providerChannelAvailable {
            sendProxyConfigsToExtension(session: session)
        }
        guard RuleListClaim.theSameList(theListThatWasWritten, theListOfThePreferences()) else {
            // What the gateway said is about a list that is not in the
            // preferences any more, so it is cleared: nothing is shown under
            // the list that is there now. The line says what the gateway did
            // with the list of this save, as far as that is known here.
            let whatTheGatewayDid = theLastChangeOfTheRulesOfTheGateway?.change.kind == .theGatewayWasOnAndTookIt
                ? "the gateway took the list of this save"
                : "the list of this save was put to the gateway, and the line above says what came of it"
            theLastChangeOfTheRulesOfTheGateway = nil
            AppLog.write("rule sync: the list in the preferences was replaced right after this save; \(whatTheGatewayDid); nothing was sent to the extension under this save", level: "ERROR")
            return .replacedAfterTheGateway
        }
        // The list that has to be running is remembered before anything else:
        // the extension writes the line about it down in the log when the
        // tunnel comes up with it, and the app reads that line back. A name
        // that is remembered after that line is a name that is remembered too
        // late.
        //
        // It is the identity of the list of this save and not of whatever is
        // in the preferences now.
        self.rememberTheListThatHasToBeRunning(theList: theListThatWasWritten)
        guard let session = tunnelSession else {
            AppLog.write("rule sync: the rules were saved but there is no tunnel to send them to, they go in when the tunnel comes up", level: "WARN")
            return .itWentThrough
        }
        switch extensionChannel {
        case .closed:
            // The channel is closed: the rules cannot go through it, and
            // waiting for an answer that will not come only makes the person
            // wait. The tunnel is restarted and the rules go in with it.
            AppLog.write("rule sync: the extension does not answer over the provider channel; the tunnel is restarted so that the rules go in with it", level: "ERROR")
            let change = ruleSyncBook.beginChange(ofTheRulesWindow: true)
            guard ruleSyncBook.startRestart() else { return .itWentThrough }
            scheduleTunnelRestart(onlyIfChange: change, theListOfTheSave: theListThatWasWritten)
            return .itWentThrough
        case .mismatch:
            // Another build is on the other end of the tunnel: it does not
            // read the rules of this one, and a restart would not change that.
            AppLog.write("rule sync: the tunnel is bound to another build of the extension; the rules go in when the tunnel is bound to this build", level: "ERROR")
            return .itWentThrough
        case .unknown, .open:
            break
        }

        // The channel of this tunnel is unknown, and the tunnels before it
        // answered nothing, a row of them. Unknown on its own is not a reason
        // to hold the list back - that is what the switch above says - but a
        // row of silent tunnels is: this list would be one more message that
        // is handed over and never answered, and the answer that never comes
        // would restart the tunnel anyway. So the restart is asked for at
        // once and the list is not sent; the rules go in with the start of
        // the tunnel, the way that does not use the channel.
        //
        // The channel being open is not in here: an open channel gets the
        // list, whatever the tunnels before it did.
        if extensionChannel == .unknown, channelSilence.holdsTheRuleSync {
            AppLog.write(channelSilence.theLineOfTheWindow(), level: "ERROR")
            let change = ruleSyncBook.beginChange(ofTheRulesWindow: true)
            guard ruleSyncBook.startRestart() else { return .itWentThrough }
            scheduleTunnelRestart(onlyIfChange: change, theListOfTheSave: theListThatWasWritten)
            return .itWentThrough
        }

        let change = ruleSyncBook.beginChange(ofTheRulesWindow: true)

        // The answer that does not come at all is the case that matters: the
        // callback is not called then, and nothing would restart the tunnel.
        // The work item is the other end of that wait: it is called when the
        // answer does not come, and the answer takes it away when it comes.
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self = self, self.ruleSyncBook.isCurrent(change) else { return }
            guard self.ruleSyncBook.startRestart() else { return }
            AppLog.write("rule sync: the extension did not answer; the tunnel is restarted so that the rules go in with it", level: "ERROR")
            self.scheduleTunnelRestart(onlyIfChange: change, theListOfTheSave: theListThatWasWritten)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + ruleSyncAnswerDeadline, execute: watchdog)

        // The gate asks and the message goes out as one thing: the change that
        // is running is the last one, and an older list must not go on
        // changing the table of the extension. A change that begins in between
        // must not let an older message out, so the check and the sending are
        // under one lock.
        let gate: RuleSyncGate = { [weak self] body in
            guard let self = self else { return false }
            return self.ruleSyncBook.runIfCurrent(change) { body() }
        }
        // The list of this save goes to the extension, and not whatever is in
        // the preferences at this moment: the message and the identity the
        // extension is asked about are the same list.
        RuleManager.applyRules(session: session, rules: theListThatWasWritten, from: "the rules window", gate: gate) { [weak self] outcome in
            guard let self = self else { return }
            watchdog.cancel()
            // The decision is a plain function, so that the answer of an older
            // change asks for nothing and the answer that refuses the rules
            // does not restart the tunnel. Both of those are said the same way
            // here and in the other place that waits for an answer.
            switch RuleSyncDecider.decide(outcome: outcome,
                                          isCurrent: self.ruleSyncBook.isCurrent(change)) {
            case .theListWasLeftBehind:
                // A newer change took over. It is not a failure of the
                // transport, and it asks for nothing: the newer change is the
                // one that decides whether the tunnel is restarted.
                AppLog.write("rule sync: a newer change took over, so this list was left behind", level: "INFO")
            case .notTheChangeThatIsRunning:
                // The answer of an older change: the change that is running
                // decides, and it does not need this one to be quiet.
                break
            case .nothingToDo:
                // The line about what came of it was written where the
                // outcome was made: it is the same line for every place that
                // waits for an answer.
                break
            case .tellThePerson(let reason):
                // The extension read the rules and refused them. A restart
                // would have them refused again, so the tunnel is left alone.
                AppLog.write("rule sync: the extension did not take the rules: \(reason ?? L10n.t("Unknown error"))", level: "ERROR")
            case .restartTheTunnel:
                guard self.ruleSyncBook.startRestart() else { return }
                AppLog.write("rule sync: \(outcome.theWords); the tunnel is restarted so that the rules go in with it", level: "ERROR")
                self.scheduleTunnelRestart(onlyIfChange: change, theListOfTheSave: theListThatWasWritten)
            }
        }
        // The list of this save was still the list in the preferences when it
        // was put to the gateway and when the app went on with it.
        //
        // It does not say that the extension is running it: there may be no
        // tunnel, the tunnel may be bound to another build of the extension,
        // and the extension may refuse the list - each of those is said in the
        // lines above. A restart that was asked for here comes up with the
        // rules of the preferences at that moment, and the app asks the
        // extension about that list then.
        return .itWentThrough
    }

    // How long the answer of the extension is waited for before the tunnel is
    // restarted without it.
    //
    // It is longer than the time the system is given to answer a message, so
    // that an answer that is slow is not mistaken for one that does not come.
    private let ruleSyncAnswerDeadline: TimeInterval = 7

    // The book of the changes of the rules: which change is the one that has
    // to be running, and whether the tunnel was already restarted for it.
    private let ruleSyncBook = RuleSyncBook()

    // The restart is a moment of nothing, and a person who edits three rules in
    // a row should not see three tunnels come and go. So the changes are gathered
    // for a moment and the tunnel is restarted once, with all of them in it.
    //
    // A change can be named: the restart is then only done when that change is
    // still the one that has to be running. The answer of an older change
    // must not start a restart of its own.
    // The restart is asked for by a change of the rules, and by a save of the
    // rules window in particular.
    //
    // The list of that save is looked at again before the tunnel is really
    // stopped: another program may have written another list in the
    // preferences since. The tunnel is not stopped for a list that is not the
    // one of the save any more - the rules that are running stay as they are
    // until something is saved again, and the list that is there now was not
    // written by this save.
    private func scheduleTunnelRestart(onlyIfChange change: Int? = nil,
                                       theListOfTheSave: [[String: Any]]? = nil) {
        pendingRestart?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingRestart = nil
            // The change that was to be carried is not the last one any more:
            // the tunnel is not restarted for it.
            if let change, !self.ruleSyncBook.isCurrent(change) { return }
            if let theListOfTheSave,
               !RuleListClaim.theSameList(theListOfTheSave, self.theListOfThePreferences()) {
                AppLog.write("rule sync restart: the list of the save that asked for the restart is not in the preferences any more; the tunnel is not restarted", level: "ERROR")
                return
            }
            self.restartTunnelNow()
        }
        pendingRestart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    // The tunnel is restarted by the person, from the menu bar.
    //
    // The window says that the traffic of this machine is not proxied, and
    // the tunnel of the app is not always the tunnel that takes the traffic
    // over: it may be up while the extension does not answer it.  A start
    // alone would not change that, because the tunnel that is up is the one
    // that does not work.  So the tunnel goes down first, and it comes up
    // again when it says that it is down.
    //
    // The mark of a stop by hand is taken away: the person is asking for the
    // tunnel to be up, and this asking is later than a stop that the person
    // made before.  The restart of the rule sync does not do that: there
    // the person has not asked for anything.
    func restartTheTunnelByHand() {
        addLog("INFO", L10n.t("The tunnel is restarted from the menu bar."))
        AppLog.write("the tunnel is restarted by the person, from the menu bar")
        manualStop.wantedAgain(isARestart: false)
        // The tunnel of the app is coming up, and the question is asked about
        // that: a start of it is on its way, or a restart of it that the
        // person asked for is on its way.  The mark of the start of the
        // attempt is asked as well, because it is set after the attempt is
        // begun - the mark of the app is set before the start is asked of the
        // system, and the mark of the attempt is set in the answer of the
        // loading of the preferences.
        switch TunnelRestartByHand.decide(tunnelIsUp: tunnelSession != nil,
                                          theTunnelIsComingUp: theTunnelThatIsComingUp.isComingUp(at: Date())
                                                           || tunnelStartPending) {
        case .startTheTunnel:
            startProxy()
        case .stopTheTunnelAndStartItAgain:
            // The tunnel is coming up: it goes down and comes up again.  The
            // mark of the restart is set here, so that a second click in the
            // time of the stop and of the wait for the tunnel to be down is
            // answered with nothing to do.
            theTunnelThatIsComingUp.aRestartIsOnItsWayNow(
                until: Date().addingTimeInterval(TheTunnelThatIsComingUp.theLimitOfTheStart))
            stopTheTunnelAndStartItAgain()
        case .nothingToDo:
            addLog("INFO", L10n.t("The tunnel is being started already."))
        }
    }

    // The tunnel goes down, and it comes up again when it says that it is
    // down.
    //
    // The rules are not cleared here: the tunnel comes up again with the
    // list of the rules of right now, and the table of the extension is
    // replaced in one step when it comes up.  A clear in between empties
    // the table of the extension while the tunnel is still up, and the
    // traffic that arrives in that time matches nothing and goes straight
    // out.
    //
    // The start waits for the tunnel to say that it is down: a tunnel that
    // is started while the old one is still going down is a tunnel that
    // stays down.
    private func stopTheTunnelAndStartItAgain() {
        let session = tunnelSession
        stopTheTunnel(clearsTheRules: false) { [weak self] theStopWasIssued, theStopThatWasAskedFor in
            guard let self = self else { return }
            guard theStopWasIssued, let theStopThatWasAskedFor else {
                // The stop did not go out: the tunnel was down already, or a
                // start came after the stop and that start is the one that
                // brings the tunnel up.  The tunnel is started again only
                // when it is down and nobody is starting it.
                //
                // The restart of the person is over - the stop did not go out
                // - so its mark is taken away: the question below is about the
                // tunnel and not about this restart.  The mark of a start is
                // not touched: another start may be on its way.
                self.theTunnelThatIsComingUp.theRestartIsOver()
                if TunnelRestartByHand.theTunnelIsToBeStarted(tunnelIsUp: self.tunnelSession != nil,
                                                             aStartIsOnItsWay: self.theTunnelThatIsComingUp.isAStartOnItsWay(at: Date())) {
                    // The start of a restart: it does not take away the mark
                    // of a stop by hand that came after the asking.
                    self.startProxy(isARestart: true)
                }
                return
            }
            AppLog.write("menu restart: the tunnel was asked to stop, the wait for it to be down begins")
            self.startTheTunnelWhenItIsDown(session: session, theStopThatWasAskedFor: theStopThatWasAskedFor)
        }
    }

    private func restartTunnelNow() {
        // The tunnel was stopped by hand in the meantime - the app is going
        // away, or the person stopped it. It is not started again behind the
        // back of the person who stopped it.
        guard !self.manualStop.isStopped else { return }
        // The tunnel is coming up already: a start or a restart that is on
        // its way is not overtaken by the restart of the rules.  The mark of
        // the restart is the one of the person and of the rules together, so
        // that the restart of the rules and the click of the person do not
        // make two stops and two waits.
        if theTunnelThatIsComingUp.isComingUp(at: Date()) || tunnelStartPending {
            AppLog.write("rule sync restart: the tunnel is coming up already, so the restart is not asked for")
            return
        }
        addLog("INFO", L10n.t("The extension did not answer, so the tunnel is restarted to pick up the change."))
        AppLog.write("rule sync restart: the tunnel is restarted now")
        theTunnelThatIsComingUp.aRestartIsOnItsWayNow(
            until: Date().addingTimeInterval(TheTunnelThatIsComingUp.theLimitOfTheStart))

        // the same path the on/off switch uses: it stops the tunnel, clears what
        // the extension has, and starts it again with the configuration of now.
        // the start waits for the stop to be through: a tunnel that is started
        // while the old one is still going down is a tunnel that stays down.
        let session = tunnelSession
        // The rules are not cleared here.
        //
        // The tunnel comes up again with the list of the rules of right now,
        // and the table of the extension is replaced in one step when it comes
        // up. A clear in between empties the table of the extension while the
        // tunnel is still up: the traffic that arrives in that time matches
        // nothing and goes straight out, which is the thing the table must
        // never do.
        //
        // The clear stays where it belongs: the app is going away, or the
        // person stopped the proxy (see #51).
        stopTheTunnel(clearsTheRules: false) { [weak self] theStopWasIssued, theStopThatWasAskedFor in
            guard let self = self else { return }
            // The answer of this stop is the answer of something that is
            // over: a start was asked for after it, or a tunnel came up after
            // it. That start is not started again by this one.
            guard theStopWasIssued, let theStopThatWasAskedFor else {
                // The stop of the rules did not go out: the restart of the
                // rules is over, and the mark is taken away so that the
                // person can ask for a restart again.
                self.theTunnelThatIsComingUp.theRestartIsOver()
                return
            }
            AppLog.write("rule sync restart: the tunnel was asked to stop, the wait for it to be down begins")
            self.startTheTunnelWhenItIsDown(session: session, theStopThatWasAskedFor: theStopThatWasAskedFor)
        }
    }

    // Starts the tunnel when the old one is really down.
    //
    // The stop is a request, and the request comes back before the tunnel is
    // down. A tunnel that is started while the old one is still going down is
    // a tunnel that stays down, so the wait is for the tunnel to say that it
    // is down.
    //
    // The wait has a limit: a tunnel that never says that it is down must not
    // keep the machine without a proxy for ever. But it is not started
    // anyway: it would come up with the rules of before, or it would not come
    // up at all. The person is told that the rules that are running are the
    // ones from before, and the tunnel is left as it is.
    //
    // And a tunnel that was stopped by hand in the meantime is not started at
    // all.
    private func startTheTunnelWhenItIsDown(session: NETunnelProviderSession?,
                                           theStopThatWasAskedFor: TheStopThatWasAskedFor) {
        let deadline = Date().addingTimeInterval(tunnelDownWaitLimit)
        // The restart is bound to the stop that was asked for, and to the one
        // value that was captured when it was asked for. Every look of the
        // wait asks whether a start was asked for since, or a tunnel came up
        // since, and a restart that was overtaken stops here: it does not
        // start the tunnel, and it does not put the watch of the tunnel before
        // it back either.
        func theWaitWasOvertaken() -> Bool {
            return !theTokensOfTheStarts.runIfTheStopMayGoOn(theStopThatWasAskedFor,
                                                             theStopIsByHand: false,
                                                             theNumberOfTheTunnelThatIsUp: { channelSilence.theNumberOfTheTunnelThatIsUp },
                                                             {})
        }
        func wait() {
            if theWaitWasOvertaken() {
                AppLog.write("rule sync restart: a start or a tunnel came after this restart was asked for, so the restart stops")
                return
            }
            var state = TunnelRestartPlan.State.up
            var stateText = "up"
            if let session {
                switch session.status {
                case .disconnected, .invalid:
                    state = .down
                    stateText = "down"
                    // The tunnel of this session is really down - it was read
                    // here and now, and not taken from a request. So the
                    // tunnel that is up is not up any more, and the next
                    // tunnel that comes up is a tunnel of its own.
                    self.theTunnelWentDown(ofTheSession: session)
                    // Another tunnel took over already - the one of a start
                    // that was asked for while this one was going down. The
                    // tunnel is up, and this restart has nothing left to do:
                    // it is not started a second time.
                    if self.channelSilence.aTunnelIsUp {
                        AppLog.write("rule sync restart: another tunnel is up already, so the tunnel is not started again")
                        return
                    }
                case .disconnecting:
                    state = .goingDown
                    stateText = "going down"
                default:
                    state = .up
                    stateText = "up"
                }
            }
            let decision = TunnelRestartPlan.decide(stoppedByHand: self.manualStop.isStopped,
                                                    state: state,
                                                    pastTheLimit: Date() >= deadline)
            AppLog.write("rule sync restart: the tunnel is \(stateText), the decision is \(decision)")
            switch decision {
            case .startTheTunnel:
                // The mark of a tunnel that the person stopped by hand is not
                // taken away: the person may have stopped it while the
                // restart was on its way.
                self.startProxy(isARestart: true)
            case .keepWaiting:
                // The wait is looked at often in the beginning, when the tunnel
                // is expected to come down in a moment, and less often after
                // that: a tunnel that takes its time is still a tunnel that is
                // on its way down.
                let waited = Date() >= deadline
                DispatchQueue.main.asyncAfter(deadline: .now() + (waited ? 1.0 : 0.2), execute: wait)
            case .giveUp:
                // The person stopped the tunnel: it is not started again behind
                // their back, and there is nothing to say about it.
                //
                // The tunnel is not coming up any more: the restart gave up.
                self.theTunnelThatIsComingUp.theTunnelIsNotComingUpAnyMore()
                guard !self.manualStop.isStopped else { return }
                // The stop did not take and the tunnel is up: the traffic of
                // the machine is proxied as it was. The app watches the tunnel
                // again, so that the rules can be sent to it and so that it
                // comes back if it goes down.
                //
                // Only the tunnel of this session. When another tunnel took
                // over since - the one of a start that was asked for while
                // this one was going down - that tunnel is up and watched
                // already, and the watch is not put back on the old one.
                self.tunnelStopRequested = false
                if let session, state == .up,
                   self.channelSilence.theSessionThatSaidItIsUp == ObjectIdentifier(session) {
                    self.isProxyActive = true
                    // The tunnel of the app is the same tunnel as before: the
                    // stop did not take, and nothing new was started. So the
                    // watch of it is put back, and nothing else.
                    //
                    // A new round and a new handshake would be a second round
                    // for one tunnel, and a tunnel that answered nothing
                    // would be counted twice: the row of the silent tunnels is
                    // a row of tunnels, and this is one tunnel.
                    self.keepWatchingTheTunnel(session: session)
                    // the keeper watches the tunnel again: the app is the only
                    // thing that can bring it back when macOS stops it
                    self.startTunnelKeeper()
                }
                self.addLog("ERROR", L10n.t("The tunnel did not go down in time, so it was not started again; the rules that are running are the ones from before"))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: wait)
    }

    // How long the tunnel is waited for to go down before it is started again.
    private let tunnelDownWaitLimit: TimeInterval = 5

    func sendProxyConfigsToExtension(session: NETunnelProviderSession) {
        ensureReferencedProxyCredentials()
        let configsArray: [[String: Any]] = proxyConfigs.map { config in
            var dict: [String: Any] = [
                "id": config.id,
                "proxyType": config.type,
                "proxyHost": config.host,
                "proxyPort": config.port,
                "sendDomainToProxy": config.sendDomain,
                "sendAppIdToProxy": config.sendAppId
            ]
            if let u = config.username { dict["proxyUsername"] = u }
            if let p = config.password { dict["proxyPassword"] = p }
            // WP10a: the TLS shape travels with an https proxy.
            if config.type.lowercased() == "https" {
                dict["tls"] = (config.tls ?? ProfileSchema.ProxyTLS()).wireObject
            }
            // WP10b: the authentication method travels with the proxy.
            if let auth = config.auth { dict["auth"] = auth.wireObject }
            if let label = config.authLabel { dict["authLabel"] = label }
            return dict
        }
        // the chains go with the proxies: a chain is an ordered list of proxy ids,
        // with its policy when it has one
        let chainsArray: [[String: Any]] = chains.map { $0.wireObject() }
        let message: [String: Any] = ["action": "setProxyConfigs", "configs": configsArray, "chains": chainsArray]
        guard let data = try? JSONSerialization.data(withJSONObject: message) else {
            addLog("ERROR", L10n.t("Failed to encode proxy configs"))
            return
        }
        try? session.sendProviderMessage(data) { [weak self] response in
            if let responseData = response,
               let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
               let status = json["status"] as? String, status == "ok" {
                DispatchQueue.main.async {
                    self?.addLog("INFO", L10n.f("Proxy configs sent: %@ config(s)", "\(self?.proxyConfigs.count ?? 0)"))
                }
            }
        }
    }
    
    // The user pushed the notice away for this session. The problem stays in the
    // activity log, and Settings still has the way to act on it.
    func dismissExtensionProblem() {
        // A standing condition is remembered as pushed away: it is true from
        // the first launch until the app is signed, and a notice that comes
        // back on every launch is a notice the person learns to read past.
        // Every standing notice is remembered under a key of its own, so
        // pushing one of them away does not hide the others.
        if extensionProblemIsStanding, let key = standingNoticeKey {
            UserDefaults.standard.set(true, forKey: key)
        }
        extensionProblem = nil
        extensionProblemDetails = nil
        extensionProblemAction = .none
        extensionProblemIsStanding = false
        standingNoticeKey = nil
        needsExtensionApproval = false
    }
    
    func clearActivityLogs() {
        activity.activityLogs.removeAll()
        // the lines that are waiting to be put on the screen go with them: they
        // were written before the log was cleared, and putting them on the
        // screen now would bring them back
        pendingActivity.removeAll()
        activitySink.clear()
    }
    
    // A line of the activity log that the app writes itself.
    //
    // The proxy server and the gateway helper write their lines from their own
    // threads, and the window of the app is drawn on the main thread only. So
    // the line goes through the sink, which hands it over on the main thread,
    // and it goes on the screen with the other lines that are waiting.
    private func addLog(_ level: String, _ message: String) {
        // The activity log of the app is a log as well, and the level of the
        // log says how much of it is written down: a line that the level
        // holds back is not in the window either.
        //
        // The lines of the extension that come over the channel are held back
        // by the extension itself, and the lines that are read out of the
        // unified log are held back by the log of the system. This is the
        // third place, and it is held back in the same way.
        guard AppLog.level(of: level).isWritten(at: AppLog.theLevel) else { return }
        activitySink.write(level, message)
    }

    // The line, on the main thread.
    private func appendActivityLine(_ level: String, _ message: String) {
        activityIdCounter &+= 1
        let log = ActivityLog(
            id: activityIdCounter,
            timestamp: getCurrentTimestamp(),
            level: level,
            message: message
        )
        pendingActivity.append(log)
        if pendingActivity.count > maxLogEntries {
            pendingActivity.removeFirst(pendingActivity.count - maxLogEntries)
        }
        scheduleActivityFlush()
    }
    
    private func getCurrentTimestamp() -> String {
        return timestampFormatter.string(from: Date())
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        logTimer?.invalidate()
        manualOverrideTimer?.invalidate()
        stopApprovalWatch()
        // the tool that follows the log is a process of its own: it goes when
        // the app goes
        unifiedLogTail?.stop()
        stopProxy()
    }
}

extension ProxiRouteViewModel: OSSystemExtensionRequestDelegate {
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        DispatchQueue.main.async {
            self.addLog("INFO", L10n.t("Extension installed successfully"))
            self.extensionReady = true
            // the switch in System Settings is on now, the notice has nothing to say
            self.needsExtensionApproval = false
            self.stopApprovalWatch()
            // The traffic of this machine is taken over in every mode, so the
            // tunnel starts as soon as the extension is there.
            self.startProxy()
            self.applyDNSProxy(from: "the extension")
        }
    }
    
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        DispatchQueue.main.async {
            // The request was cancelled because the app itself said so: the
            // extension of this build is already installed and in use, so
            // there was nothing to replace. That is not a failure - it is the
            // outcome the app asked for - and the tunnel goes up.
            if let code = (error as NSError).code as Int?,
               code == OSSystemExtensionError.requestCanceled.rawValue {
                self.addLog("INFO", L10n.t("The system extension of this build is already installed. macOS is not asked to install it again."))
                self.extensionReady = true
                self.needsExtensionApproval = false
                self.stopApprovalWatch()
                self.startProxy()
                self.applyDNSProxy(from: "the extension")
                return
            }
            self.addLog("ERROR", L10n.f("Extension failed: %@", error.localizedDescription))
            // The message on its own does not say what to do. An unsigned build has no
            // entitlements at all, and macOS will not install a system extension from
            // such an app, so say that plainly.
            if error.localizedDescription.lowercased().contains("entitlement") {
                self.addLog("ERROR", L10n.t("macOS does not install the system extension from a build that is not signed. Use a signed build, or build from source: the build script signs the app for you."))
            }
        }
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        DispatchQueue.main.async {
            self.needsExtensionApproval = true
            self.addLog("INFO", L10n.t("macOS wants you to approve ProxiRoute once. Open System Settings > General > Login Items & Extensions > Network Extensions (on macOS 26 and later: Network > VPN & Filters) and switch ProxiRoute on. Until that is done, no traffic can be proxied."))
            // The user approves the extension in System Settings, not in this app, so
            // the app cannot know when it happens. Asking again is how it finds out:
            // once the switch is on, the request succeeds and the proxy starts. That
            // way the user does not have to restart the app after approving.
            self.startApprovalWatch()
        }
    }

    // Asks the system again and again whether the extension is approved now. It stops
    // when the request succeeds, or when it has asked often enough.
    private func startApprovalWatch() {
        guard approvalWatchTimer == nil else { return }
        approvalWatchAttempts = 0
        let timer = Timer.scheduledTimer(withTimeInterval: approvalWatchInterval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.approvalWatchAttempts += 1
            if self.approvalWatchAttempts > approvalWatchLimit {
                self.stopApprovalWatch()
                return
            }
            self.submitExtensionActivationRequest()
        }
        approvalWatchTimer = timer
    }

    private func stopApprovalWatch() {
        approvalWatchTimer?.invalidate()
        approvalWatchTimer = nil
    }
    
    // macOS asks whether the extension that is installed may be replaced.
    //
    // With the developer mode of the system turned on, macOS asks this on
    // every request, even when the extension that is installed is exactly the
    // one this build carries. Saying yes every time is what made the records
    // of the extension pile up: every start of the app installed a new copy
    // and marked the previous one as "terminated waiting to uninstall on
    // reboot". The tunnel of the app was then bound to a record that was on
    // its way out, and macOS said "the VPN app used by this configuration is
    // not installed" - so nothing was proxied.
    //
    // So the answer is: replace only when the installed one is not the one
    // this build carries. The extension is told apart by the version of the
    // bundle, which is what macOS itself uses.
    //
    // When the two carry the same version, the one that is installed is this
    // build's - the app asked for it, the system installed it, and the
    // version is the number of this build - so there is nothing to replace.
    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties, withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        // The records of the extension were just taken out of the system, so
        // there is nothing to keep: macOS has to install it again, or the
        // tunnel can never come up.
        if extensionCleanedUp {
            addLog("INFO", L10n.t("The old records were taken out of the system, so the extension goes into it again."))
            extensionCleanedUp = false
            return .replace
        }
        // the extension that is installed and in use is this build's: there is
        // nothing to replace, and saying so keeps the records from piling up
        if existing.bundleVersion == ext.bundleVersion {
            addLog("INFO", L10n.t("The system extension of this build is already installed. macOS is not asked to install it again."))
            return .cancel
        }
        addLog("INFO", L10n.f("The system extension that is installed is version %@ and this build carries version %@. The installed one is replaced.", existing.bundleVersion, ext.bundleVersion))
        return .replace
    }
}

// A row of the table of the connections, as the window shows it.
//
// The row is made of the flows that are the same, and it keeps them under
// it, so that the whole row can be closed and not only one of the lines
// under it.
extension ProxiRouteViewModel.LiveFlow {
    init(row: LiveFlowRows.Row, origin: ProxiRouteViewModel.LiveFlow.Origin) {
        self.id = row.id
        self.originId = row.members.first ?? 0
        self.originIds = row.members
        self.origin = origin
        self.protocolName = row.key.protocolName
        self.process = row.key.process
        self.destination = row.key.destination
        self.port = row.key.port
        self.proxy = row.key.proxy
        self.bytesUp = row.bytesUp
        self.bytesDown = row.bytesDown
        self.age = row.age
        self.idle = row.idle
        self.connections = row.connections
    }
}
