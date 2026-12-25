import SwiftUI
import NetworkExtension
import UniformTypeIdentifiers
import AppKit

// A message that pops up over the rules list or the rule editor. It only
// tells the user something, it never stops them.
struct RuleNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

// What a change of the rules began in: the list it was made for, and the
// generation of the rules at that moment.
//
// The list alone is not enough. A profile that is switched and switched back
// leaves a list that reads the same, while the app took another list in
// between - so the generation is kept with the list, and a change is written
// only when both are still the ones of now.
struct RuleListBegan {
    let list: [[String: Any]]
    let generation: Int
}

struct ProxyRule: Identifiable, Codable {
    var localId: String
    // WP04b: the stable id a stored rule carries ("id", or the legacy "Id"),
    // when it has one of its own. The hits of a rule are looked up by this
    // id, which is the same one RuleManager.rulePayload sends as `ruleID`;
    // localId is the fallback. It is not encoded into an export, so an
    // imported rule gets a fresh identity the way it gets a fresh localId.
    var ruleID: String?
    var name: String
    let processNames: String
    let targetHosts: String
    let targetPorts: String
    let ruleProtocol: String
    let action: String
    var enabled: Bool
    // WP08: the client conditions of a rule of the gateway or of the proxy
    // server. Nothing means every client; the traffic of this machine
    // ignores them.
    let clientMatch: ProfileSchema.RuleClientMatch?
    // WP13a: the interface the traffic of this rule leaves through. Empty
    // means the rule does not choose one: the global Outgoing Interface
    // setting, or the system route when that is empty too, decides.
    var outboundInterface: String

    // localId is the stable gui side identity, ruleId in the extension is not stable
    var id: String { localId }

    // The key the hits of this rule are counted by.
    var hitKey: String {
        if let ruleID, !ruleID.isEmpty { return ruleID }
        return localId
    }

    enum CodingKeys: String, CodingKey {
        case localId
        case ruleID = "id"
        case name
        case processNames
        case targetHosts
        case targetPorts
        case ruleProtocol = "protocol"
        case action
        case enabled
        case clientMatch
        case outboundInterface
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.localId = try c.decodeIfPresent(String.self, forKey: .localId) ?? UUID().uuidString
        self.ruleID = try c.decodeIfPresent(String.self, forKey: .ruleID)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.processNames = try c.decode(String.self, forKey: .processNames)
        self.targetHosts = try c.decode(String.self, forKey: .targetHosts)
        self.targetPorts = try c.decode(String.self, forKey: .targetPorts)
        self.ruleProtocol = try c.decode(String.self, forKey: .ruleProtocol)
        self.action = try c.decode(String.self, forKey: .action)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.clientMatch = try c.decodeIfPresent(ProfileSchema.RuleClientMatch.self, forKey: .clientMatch)
        self.outboundInterface = try c.decodeIfPresent(String.self, forKey: .outboundInterface) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // drop localId and the stable id on export so imported rules get fresh ids
        try c.encode(name, forKey: .name)
        try c.encode(processNames, forKey: .processNames)
        try c.encode(targetHosts, forKey: .targetHosts)
        try c.encode(targetPorts, forKey: .targetPorts)
        try c.encode(ruleProtocol, forKey: .ruleProtocol)
        try c.encode(action, forKey: .action)
        try c.encode(enabled, forKey: .enabled)
        if let clientMatch, !clientMatch.isEmpty {
            try c.encode(clientMatch, forKey: .clientMatch)
        }
        if !outboundInterface.isEmpty {
            try c.encode(outboundInterface, forKey: .outboundInterface)
        }
    }

    init(localId: String = UUID().uuidString, ruleID: String? = nil, name: String = "", processNames: String, targetHosts: String, targetPorts: String, ruleProtocol: String, action: String, enabled: Bool, clientMatch: ProfileSchema.RuleClientMatch? = nil, outboundInterface: String = "") {
        self.localId = localId
        self.ruleID = ruleID
        self.name = name
        self.processNames = processNames
        self.targetHosts = targetHosts
        self.targetPorts = targetPorts
        self.ruleProtocol = ruleProtocol
        self.action = action
        self.enabled = enabled
        self.clientMatch = clientMatch
        self.outboundInterface = outboundInterface
    }

    // UserDefaults stores rules as plain dictionaries, these bridge to that
    init(dict: [String: Any]) {
        func nonEmpty(_ value: Any?) -> String? {
            guard let text = value as? String, !text.isEmpty else { return nil }
            return text
        }
        let rawID = nonEmpty(dict["id"]) ?? nonEmpty(dict["Id"])
        self.localId = nonEmpty(dict["localId"]) ?? nonEmpty(dict["LocalId"]) ?? rawID ?? UUID().uuidString
        self.ruleID = rawID
        self.name = dict["name"] as? String ?? ""
        self.processNames = dict["processNames"] as? String ?? ""
        self.targetHosts = dict["targetHosts"] as? String ?? ""
        self.targetPorts = dict["targetPorts"] as? String ?? ""
        self.ruleProtocol = dict["protocol"] as? String ?? "BOTH"
        self.action = dict["action"] as? String ?? "DIRECT"
        self.enabled = dict["enabled"] as? Bool ?? true
        self.clientMatch = RuleClientMatchCodec.match(from: dict["clientMatch"])
        self.outboundInterface = RuleInterface.name(dict["outboundInterface"] as? String) ?? ""
    }

    func toDict() -> [String: Any] {
        var out: [String: Any] = [
            "localId": localId,
            "name": name,
            "processNames": processNames,
            "targetHosts": targetHosts,
            "targetPorts": targetPorts,
            "protocol": ruleProtocol,
            "action": action,
            "enabled": enabled
        ]
        if let ruleID, !ruleID.isEmpty { out["id"] = ruleID }
        if let clientMatch = RuleClientMatchCodec.dictionary(clientMatch) {
            out["clientMatch"] = clientMatch
        }
        if let named = RuleInterface.name(outboundInterface) {
            out["outboundInterface"] = named
        }
        return out
    }
}

// A row of the table.
//
// A rule that is opened has a row of its own under it for every column of
// names whose text does not fit in one line: that row reaches over the whole
// width of the table.
enum RuleTableRow: Identifiable {
    case rule(ProxyRule)
    case detail(ProxyRule, RuleDetail)

    var id: String {
        switch self {
        case .rule(let rule): return rule.id
        case .detail(let rule, let detail): return rule.id + "|" + detail.rawValue
        }
    }
}

// Which of the two columns of names a row shows.
enum RuleDetail: String {
    case programs
    case hosts
}

// What a row of the table carries when it is dragged.
//
// The payload of the drop is what moves a rule, and not what the window
// remembered when the drag began. A payload comes back later than the rule
// was let go, and by then the next drag may have begun, so the payload
// carries the id of the rule and the token of the drag, and the window
// compares them when the payload comes back. The token also stands between
// the drop and the list: an item that carries no token of this drag moves
// nothing.
enum RuleDrag {
    // The app's Info.plist is generated (GENERATE_INFOPLIST_FILE), so it
    // declares no custom UTI. A type built with exportedAs: asks for an
    // exported declaration that is not there. The first drag on the machine
    // gave no reaction at any step, and which step failed - the drag itself,
    // the drop accepting, the provider read, the decode, the token guard -
    // is not known from here; changing to the plain data type removes the
    // dependence on a declaration, and the machine will say whether that was
    // the failing step. The drop side checks before it moves anything: the
    // item has to decode as a Payload of this drag's token, so a stray data
    // item dragged in from somewhere else is dropped on the floor. What the
    // data type does not limit is the receiving side: the onDrop of the row
    // takes data from any provider, and the checks above are what stands
    // between it and the list.
    static let type = UTType.data

    // The payload is read back on a thread of the system, so it is a type
    // that belongs to no actor: a type that belongs to the main actor could
    // not be decoded there.
    nonisolated struct Payload: Codable {
        let id: String
        let token: UUID
    }

    // What a row hands out when it is dragged.
    static func provider(of payload: Payload) -> NSItemProvider {
        let provider = NSItemProvider()
        let data = try? JSONEncoder().encode(payload)
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(data, nil)
            return nil
        }
        return provider
    }

    // What a dropped thing carries, when it carries something of this kind.
    // What the drop handed over, told apart by where it failed. A drop that
    // ends in nothing has to say which stage it stopped at: a read that
    // failed and a payload that did not decode are two different answers,
    // and one line that calls them the same names the wrong stage.
    enum PayloadOutcome {
        case loaded(Payload)
        case readFailed
        case undecodable
    }

    static func payload(of provider: NSItemProvider, then: @escaping (PayloadOutcome) -> Void) {
        provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
            if let data {
                let decoded = try? JSONDecoder().decode(Payload.self, from: data)
                then(decoded.map { .loaded($0) } ?? .undecodable)
            } else {
                _ = error
                then(.readFailed)
            }
        }
    }
}

// Where a dragged rule would go if it were let go now.
struct RuleDropMark: Equatable {
    let targetId: String
    // behind the rule of targetId, and not before it
    let below: Bool
}

// What a row does when something is dragged over it.
//
// The row moves nothing itself: it says which rule is under the pointer and
// whether the pointer is in the upper or the lower half of the row, and the
// table does the move once, when the thing is let go. A row of a rule is 24
// points high, so the half is 12 points.
struct RuleRowDropDelegate: DropDelegate {
    let targetId: String
    // the row under a rule that is opened lies under that rule: whatever half
    // of it the pointer is in, the rule would go behind the rule
    let alwaysBelow: Bool
    @Binding var draggingId: String?
    @Binding var mark: RuleDropMark?
    let onDrop: (RuleDrag.Payload, RuleDropMark) -> Void

    private func mark(for info: DropInfo) -> RuleDropMark? {
        guard let draggingId, draggingId != targetId else { return nil }
        return RuleDropMark(targetId: targetId, below: alwaysBelow || info.location.y > 12)
    }

    func dropEntered(info: DropInfo) {
        mark = mark(for: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard let now = mark(for: info) else { return DropProposal(operation: .forbidden) }
        mark = now
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if mark?.targetId == targetId { mark = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let now = mark(for: info)
        let providers = info.itemProviders(for: [RuleDrag.type])
        draggingId = nil
        mark = nil
        // Each line names one stage of the drop and what it led to, so that
        // a drop that ends in nothing on the machine can be traced to the
        // stage that failed. No line names a rule or carries a payload.
        AppLog.write("rule drag: a drop was performed on a row; providers of the drag kind: \(providers.count)")
        guard let now, let provider = providers.first else {
            if now != nil { AppLog.write("rule drag: the drop had a place but no provider of the drag kind") }
            return false
        }
        // What was dropped says what it is. The table is the one that says
        // whether it still belongs to the list of now.
        RuleDrag.payload(of: provider) { outcome in
            DispatchQueue.main.async {
                switch outcome {
                case .loaded(let payload):
                    onDrop(payload, now)
                case .readFailed:
                    AppLog.write("rule drag: the dropped item could not be read as data of the drag kind")
                case .undecodable:
                    AppLog.write("rule drag: the dropped item was read but did not decode as a payload of this app")
                }
            }
        }
        return true
    }
}

struct ProxyRulesView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel
    @State private var rules: [ProxyRule] = []
    @State private var selectedRuleIds: Set<String> = []
    // the rules that are opened: a rule opens when the three dots at the end
    // of one of its names are pressed, and it stays open until they are
    // pressed again
    @State private var openedRules: Set<String> = []
    // The widths the three columns of names ask for.
    //
    // The columns are as wide as the person wants them to be: the handle at
    // the end of them is pulled to the side.
    @State private var nameWanted: CGFloat = 250
    @State private var bundleWanted: CGFloat = 350
    @State private var hostWanted: CGFloat = 370
    // the width a column had when its handle was taken hold of
    @State private var widthAtGrab: CGFloat = 0
    // the width the column that comes after it had at that moment
    @State private var nextAtGrab: CGFloat = 0
    // the rule the pointer is over
    @State private var hoveredRule: String?
    // the rule that is being dragged, and where it would go if it were let go
    @State private var draggingRuleId: String?
    @State private var dropMark: RuleDropMark?
    // the rule a new one is asked to go behind, when the plus of a row is used
    @State private var insertAfterRuleId: String?
    // What the preferences held when the window read them, and what they held
    // when the editor of a new rule was opened, when the editor of a rule was
    // opened and when the drag that is going on began.
    //
    // The window writes the whole list back, so a list that something else has
    // written since would be taken away by that write: the rules of another
    // profile come in, a chain or a proxy that is taken away turns the rules
    // that used it to direct. So the list is compared before anything is
    // written, and nothing is written when it is not the list the change was
    // made for.
    //
    // The lists are compared as they are, with every field and in order: the
    // name of a rule and its id are part of what would be written over.
    //
    // The generation of the rules is kept with every one of them: the app
    // takes a list in at the places where it does that (a profile that is
    // switched, a list that is restored, a list that is rewritten because a
    // proxy or a chain is gone, a list that this window wrote), and a change
    // that began in another generation is not written.
    @State private var preferencesSnapshot: [[String: Any]] = []
    @State private var generationTheWindowRead = 0
    @State private var snapshotWhenAdding: RuleListBegan?
    @State private var snapshotWhenEditing: RuleListBegan?
    @State private var snapshotWhenDragging: RuleListBegan?
    // The number of the drag that is going on. It is a new one for every drag,
    // so that a payload that comes back after the next drag began is not taken
    // for the payload of that drag - and it is not a count, so that two
    // windows cannot make the same one.
    @State private var dragToken = UUID()
    // what the window says when it does not do what was asked
    @State private var refusal: RuleNotice?

    // The widths of the columns that are as wide as their content.
    private let checkWidth: CGFloat = 32
    private let onWidth: CGFloat = 52
    private let buttonsWidth: CGFloat = 88
    private let numberWidth: CGFloat = 32
    private let portsWidth: CGFloat = 100
    private let protocolWidth: CGFloat = 64
    // WP04b: the column of the hits of a rule (count, last hit, top app/host).
    private let hitsWidth: CGFloat = 210

    // The smallest width the three columns of names can have.
    private let nameMinWidth: CGFloat = 90
    private let bundleMinWidth: CGFloat = 160
    private let hostMinWidth: CGFloat = 180
    // The smallest width the last column can have. It is the column that
    // takes the room that is left over, so it is the one that is squeezed
    // when the window is too narrow.
    private let actionMinWidth: CGFloat = 110
    @State private var showAddRule = false
    @State private var showRuleTester = false
    @State private var editingRule: ProxyRule?
    // a rule that was opened after a warning, and the warning itself
    @State private var pendingEdit: ProxyRule?
    @State private var notice: RuleNotice?
    
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.t("Proxy Rules"))
                    .font(.title2)
                    .fontWeight(.semibold)
                
                Spacer()
                
                Button(action: { 
                    if selectedRuleIds.count == rules.count {
                        selectedRuleIds.removeAll()
                    } else {
                        selectedRuleIds = Set(rules.map { $0.id })
                    }
                }) {
                    HStack {
                        Image(systemName: selectedRuleIds.count == rules.count ? "checkmark.square" : "square")
                        Text(selectedRuleIds.count == rules.count ? L10n.t("Deselect All") : L10n.t("Select All"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .disabled(rules.isEmpty)
                
                Button(action: { exportSelectedRules() }) {
                    HStack {
                        Image(systemName: "square.and.arrow.up")
                        Text(L10n.t("Export"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .disabled(selectedRuleIds.isEmpty)
                
                Button(action: { importRulesFromFile() }) {
                    HStack {
                        Image(systemName: "square.and.arrow.down")
                        Text(L10n.t("Import"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                
                Button(action: { showRuleTester = true }) {
                    HStack {
                        Image(systemName: "checklist")
                        Text(L10n.t("Rule Tester"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }

                // WP04b: clears the hit counts of the rules, in the window
                // and in the extension when the provider channel answers.
                Button(action: { viewModel.resetRuleHits() }) {
                    HStack {
                        Image(systemName: "xmark.circle")
                        Text(L10n.t("Clear Hits"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .disabled(viewModel.ruleHitSummary.rules.isEmpty)
                .help(L10n.t("Clear the rule hit counts shown in this window. The hits are kept in memory only and are not part of a profile."))

                Button(action: {
                    insertAfterRuleId = nil
                    snapshotWhenAdding = theListItBeginsIn()
                    showAddRule = true
                }) {
                    HStack {
                        Image(systemName: "plus")
                        Text(L10n.t("Add Rule"))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
            
            if rules.isEmpty {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 48))
                        .foregroundColor(.gray)
                    Text(L10n.t("No rules configured"))
                        .font(.title3)
                        .foregroundColor(.gray)
                    Text(L10n.t("Click 'Add Rule' to create your first rule"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Spacer()
            } else {
                rulesTable
                .padding()

                // What the order of the rows is, and what it is not.
                //
                // The order is the order the rules are read in, and it is not
                // the whole story on this machine: the two things said here
                // are the ones a person who drags a row to the top runs into.
                Text(L10n.t("The rules are read from the top. Drag a row to change the order, and use the plus of a row to put a new rule behind it. The number of a row is its place in the list. On this machine a rule that leaves the program, the host and the port open is only a fallback, and for UDP a rule that names a program is asked before a rule that names everything."))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal)
                    .padding(.bottom, 12)

                // What the rules can match when this machine is the gateway of
                // the network.
                //
                // The traffic of the clients of the network has no program
                // behind it, so a rule that names one is not about that
                // traffic. It is said here because the rules are written for
                // the traffic of this machine, and a person who writes a rule
                // for a program and then watches the traffic of the network
                // go somewhere else should know why.
                //
                // It says "the rules the gateway has taken" and not "these
                // rules": when the gateway does not take a change, the rules
                // in this window are not the table it routes by.
                if viewModel.runtimeMode == .gateway {
                    Text(L10n.t("This machine is the gateway of the network: the traffic of the clients goes by the rules the gateway has taken. A rule naming a program does not apply to that traffic - a client of the network has no program; what such a rule can still match is the host, the port and the protocol. When the gateway does not take a change of the rules, it goes on with the table it had."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal)
                        .padding(.bottom, 12)
                }

                // What became of the list that was given to the gateway the
                // last time the rules changed here.
                //
                // It is said only while the list it is about is the list this
                // window shows and the list that is in the preferences now: a
                // list that another program wrote, or a list that another
                // window wrote, is not the list of that answer.
                if let answer = viewModel.theLastChangeOfTheRulesOfTheGateway,
                   answer.change.theModeWasOn,
                   RuleListClaim.theSameList(answer.theListItIsAbout, preferencesSnapshot),
                   RuleListClaim.theSameList(answer.theListItIsAbout, theListInThePreferences()) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: theMarkOfTheGateway(answer.change))
                            .foregroundColor(theColorOfTheGateway(answer.change))
                        Text(theSayOfTheGateway(answer.change))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 12)
                }
            }
        }
        .frame(minWidth: 1080, minHeight: 500)
        .onAppear {
            loadRules()
        }
        // reload when the active profile changes so an open window isn't stale
        .onChange(of: viewModel.activeProfile) { _ in
            selectedRuleIds.removeAll()
            // a drag that began in the list of the profile before is over
            dragToken = UUID()
            loadRules()
        }
        .sheet(isPresented: $showRuleTester) {
            RuleTesterView()
        }
        .sheet(isPresented: $showAddRule, onDismiss: {
            insertAfterRuleId = nil
            snapshotWhenAdding = nil
        }) {
            RuleEditorView(viewModel: viewModel, otherRules: rules,
                           onCommit: { commitRule($0, behind: insertAfterRuleId) })
        }
        .sheet(item: $editingRule, onDismiss: { snapshotWhenEditing = nil }) { rule in
            RuleEditorView(viewModel: viewModel,
                           existingRule: rule,
                           otherRules: rules.filter { $0.id != rule.id },
                           onCommit: { commitRule($0) })
        }
        .alert(notice?.title ?? "", isPresented: Binding(
            get: { notice != nil },
            set: { if !$0 { notice = nil } }
        )) {
            Button(L10n.t("Open")) {
                if let rule = pendingEdit { editingRule = rule }
                pendingEdit = nil
                notice = nil
            }
            Button(L10n.t("Cancel"), role: .cancel) {
                pendingEdit = nil
                notice = nil
            }
        } message: {
            Text(notice?.message ?? "")
        }
        // What the window says when it does not do what was asked: the new
        // rule is not added, and nothing is written.
        .alert(refusal?.title ?? "", isPresented: Binding(
            get: { refusal != nil },
            set: { if !$0 { refusal = nil } }
        )) {
            Button(L10n.t("OK"), role: .cancel) { refusal = nil }
        } message: {
            Text(refusal?.message ?? "")
        }
    }

    // A rule that is switched off and names the same thing as another rule is
    // worth a warning when it is opened, because the day it is switched on the
    // two rules fight over the same traffic. The warning does not stop the
    // user, the rule still opens.
    private func editRule(_ rule: ProxyRule) {
        // the list this rule is opened for: a change of it is not written over
        // whatever the list has become while the editor is open
        snapshotWhenEditing = theListItBeginsIn()
        guard !rule.enabled else {
            editingRule = rule
            return
        }
        let clashes = clashSummary(for: rule)
        guard !clashes.isEmpty else {
            editingRule = rule
            return
        }
        pendingEdit = rule
        notice = RuleNotice(title: L10n.t("Named twice"), message: clashes)
    }

    // what this rule names that another rule names as well
    private func clashSummary(for rule: ProxyRule) -> String {
        var parts: [String] = []
        for other in rules where other.id != rule.id {
            let programs = sharedEntries(rule.processNames,
                                         other.processNames,
                                         separators: RulePatternValidator.programSeparators,
                                         keepRangesTogether: false,
                                         isHost: false)
            let hosts = sharedEntries(rule.targetHosts,
                                      other.targetHosts,
                                      separators: RulePatternValidator.hostSeparators,
                                      keepRangesTogether: true,
                                      isHost: true)
            if programs.isEmpty && hosts.isEmpty { continue }
            var lines: [String] = []
            if !programs.isEmpty { lines.append(L10n.f("program(s): %@", programs.joined(separator: ", "))) }
            if !hosts.isEmpty { lines.append(L10n.f("host(s): %@", hosts.joined(separator: ", "))) }
            let name = other.name.isEmpty ? L10n.t("another rule") : other.name
            let state = other.enabled ? L10n.t("is in effect") : L10n.t("is switched off too")
            parts.append(L10n.f("The rule \"%@\" %@ and names the same:\n%@", name, state, lines.joined(separator: "\n")))
        }
        return parts.joined(separator: "\n\n")
    }

    // the entries of a and b that name the same thing
    private func sharedEntries(_ a: String,
                                _ b: String,
                                separators: CharacterSet,
                                keepRangesTogether: Bool,
                                isHost: Bool) -> [String] {
        let left = RulePatternValidator.entries(a, separators: separators, keepRangesTogether: keepRangesTogether)
        let right = RulePatternValidator.entries(b, separators: separators, keepRangesTogether: keepRangesTogether)
        var out: [String] = []
        for one in left {
            for two in right {
                let same = isHost
                    ? RulePatternMatch.sameHost(pattern: two.text, entry: one.text)
                    : RulePatternMatch.sameProgram(pattern: two.text, entry: one.text)
                if same && !out.contains(one.text) { out.append(one.text) }
            }
        }
        return out
    }
    
    private func binding(for rule: ProxyRule) -> Binding<Bool> {
        Binding(
            get: { rule.enabled },
            set: { newValue in
                toggleRule(rule, enabled: newValue)
            }
        )
    }
    
    private func actionColor(_ action: String) -> Color {
        switch action {
        case "BLOCK": return .red
        case "DIRECT": return .blue
        default: return .green  // any proxy config UUID
        }
    }

    private func actionDisplayName(_ action: String) -> String {
        switch action {
        case "DIRECT", "BLOCK": return action
        default:
            return viewModel.proxyConfigs.first(where: { $0.id == action })?.displayName ?? action
        }
    }
    
    // rules live in UserDefaults on the gui side, the extension is just a mirror
    private func loadRules() {
        let dicts = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
        // what the window read is what it will write back later, unless it
        // reads again or writes itself
        preferencesSnapshot = dicts
        // The generation of the list the window reads: the app may take
        // another list in after this, and then nothing of this window is
        // written - not even when that list reads the same as this one.
        generationTheWindowRead = viewModel.theGenerationsOfTheRules.now
        rules = dicts.map { ProxyRule(dict: $0) }
        buildIndexes()
    }

    // What the preferences hold right now.
    private func theListInThePreferences() -> [[String: Any]] {
        return UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
    }

    // The list and the generation a change that begins now is made for.
    private func theListItBeginsIn() -> RuleListBegan {
        return RuleListBegan(list: preferencesSnapshot,
                             generation: viewModel.theGenerationsOfTheRules.now)
    }

    // Whether the list in the preferences is the list the change was made for.
    //
    // The preferences are read once, and the list the change began in and the
    // list the window read both have to be that one list, in the generation
    // the change began in. The window writes the whole list, so a list that is
    // not that one would be written over.
    private func theListIsStillTheOne(_ began: RuleListBegan?) -> Bool {
        guard let began else { return false }
        return RuleListClaim.mayBeWritten(generationWhenItBegan: began.generation,
                                          generationTheWindowRead: generationTheWindowRead,
                                          generationNow: viewModel.theGenerationsOfTheRules.now,
                                          listWhenItBegan: began.list,
                                          listTheWindowRead: preferencesSnapshot,
                                          listNow: theListInThePreferences())
    }

    // What the window says about the list that was given to the gateway.
    //
    // It says what became of that one list at the moment it was given. It
    // does not say that the traffic of the terminals of the network went by
    // the new order: that is what the traffic says, and not this line.
    private func theSayOfTheGateway(_ change: GatewayRulesChange) -> String {
        switch change.kind {
        case .theGatewayWasOnAndTookIt:
            return L10n.t("The gateway was on and took the new order: the connections that come next are decided by it, and the connections that are open keep the route they were given.")
        case .theGatewayWasOnAndKeptItsList:
            return L10n.f("The gateway was on and did not take the new order this time: it kept the table it had at that moment. %@", theReasonsOfTheGateway(change))
        case .savedAndTheSnapshotTookIt:
            return L10n.t("The new order is saved and waits to be applied: the gateway was not on at that moment, and it asks the app for its rules again when it comes up.")
        case .savedAndTheSnapshotRefusedIt:
            return L10n.f("The new order is saved, but it was not kept for the next start of the gateway. %@ The gateway asks the app for its rules again when it comes up.", theReasonsOfTheGateway(change))
        }
    }

    // Why the gateway did not take the list: the rules that are broken in the
    // app itself first, the rules that need something the gateway was not
    // given after them.
    private func theReasonsOfTheGateway(_ change: GatewayRulesChange) -> String {
        var reasons: [String] = []
        if !change.unknown.isEmpty {
            reasons.append(L10n.f("A rule names %@, which the list of the app does not have or cannot work with: that rule has to be put right first.", change.unknown.joined(separator: ", ")))
        }
        if !change.missing.isEmpty {
            reasons.append(L10n.f("A rule names %@, which the gateway was not given: the configuration of the gateway has to be loaded again.", change.missing.joined(separator: ", ")))
        }
        return reasons.joined(separator: " ")
    }

    // The mark that goes with the line: a table that was taken, a table that
    // waits, and a table that was not taken.
    private func theMarkOfTheGateway(_ change: GatewayRulesChange) -> String {
        switch change.kind {
        case .theGatewayWasOnAndTookIt: return "checkmark.circle"
        case .savedAndTheSnapshotTookIt: return "clock"
        case .theGatewayWasOnAndKeptItsList, .savedAndTheSnapshotRefusedIt: return "exclamationmark.triangle"
        }
    }

    private func theColorOfTheGateway(_ change: GatewayRulesChange) -> Color {
        switch change.kind {
        case .theGatewayWasOnAndTookIt: return .green
        case .savedAndTheSnapshotTookIt: return .secondary
        case .theGatewayWasOnAndKeptItsList, .savedAndTheSnapshotRefusedIt: return .orange
        }
    }

    // The rows of the table.
    //
    // A rule that is opened has a row of its own under it for every column of
    // names whose text does not fit in one line: that row reaches over the
    // whole width of the table.
    private func rows(widths: ColumnWidths) -> [RuleTableRow] {
        var out: [RuleTableRow] = []
        for rule in rules {
            out.append(.rule(rule))
            if openedRules.contains(rule.id) {
                if isCutOff(rule, isHost: false, width: widths.bundle) {
                    out.append(.detail(rule, .programs))
                }
                if isCutOff(rule, isHost: true, width: widths.host) {
                    out.append(.detail(rule, .hosts))
                }
            }
        }
        return out
    }

    // Whether the names of a rule are cut off in their column.
    //
    // The text of a cell is one line high, and it is cut off with three dots
    // when it is longer than the column. A name that is cut off is shown in a
    // row of its own, and a name that is not cut off is not.
    private func isCutOff(_ rule: ProxyRule, isHost: Bool, width: CGFloat) -> Bool {
        let names = entries(of: rule, isHost: isHost)
        let text = RuleEntryText.width(of: names, overlaps: overlapsOf(rule, isHost: isHost))
        return text + RuleEntryText.buttonSpace > width
    }

    // The numbers of the rules that name the same thing, for the entries of
    // this rule.
    private func overlapsOf(_ rule: ProxyRule, isHost: Bool) -> [[Int]] {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return [] }
        let index2 = isHost ? hostOverlaps : programOverlaps
        return index2.numbers(inRule: index)
    }

    // The three dots at the end of a cell open the rule of it, and they close
    // it again.
    private func toggleRule(_ rule: ProxyRule) {
        if openedRules.contains(rule.id) {
            openedRules.remove(rule.id)
        } else {
            openedRules.insert(rule.id)
        }
    }

    // The names of a rule in one column of the table.
    //
    // The rule itself shows one line, and the row under it shows everything
    // the rule names: the names of the programs are in the row of the
    // programs, and the names of the hosts are in the row of the hosts.
    private func namesCell(_ rule: ProxyRule, isHost: Bool, width: CGFloat) -> some View {
        return RuleNamesCell(stored: isHost ? rule.targetHosts : rule.processNames,
                             separators: isHost ? RulePatternValidator.hostSeparators
                                                : RulePatternValidator.programSeparators,
                             keepRangesTogether: isHost,
                             isHost: isHost,
                             families: isHost ? hostFamilies : programFamilies,
                             overlaps: overlapsOf(rule, isHost: isHost),
                             isCutOff: isCutOff(rule, isHost: isHost, width: width),
                             showsEverything: false,
                             onToggle: { toggleRule(rule) })
    }

    // The number of a rule in the list: the first rule is 1.
    private func number(of rule: ProxyRule) -> Int {
        return (rules.firstIndex(where: { $0.id == rule.id }) ?? 0) + 1
    }

    // WP04b: the hits of a rule, by its stable id.
    private static let hitTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func hitText(for rule: ProxyRule) -> String {
        guard let summary = viewModel.ruleHitSummary.rules[rule.hitKey] else { return "—" }
        var parts = ["\(summary.hits)"]
        if let last = summary.lastHitAt {
            parts.append(ProxyRulesView.hitTimeFormatter.string(from: Date(timeIntervalSince1970: last)))
        }
        if let top = summary.topProcess ?? summary.topHost { parts.append(top) }
        return parts.joined(separator: " · ")
    }

    private func hitHelp(for rule: ProxyRule) -> String {
        guard let summary = viewModel.ruleHitSummary.rules[rule.hitKey] else {
            return L10n.t("No hits recorded for this rule yet")
        }
        let last = summary.lastHitAt.map {
            ProxyRulesView.hitTimeFormatter.string(from: Date(timeIntervalSince1970: $0))
        } ?? "—"
        return L10n.f("Rule hits: %@ · last hit %@ · top app %@ · top host %@",
                      "\(summary.hits)", last, summary.topProcess ?? "—", summary.topHost ?? "—")
    }

    // The widths of the three columns that share the room there is.
    struct ColumnWidths {
        let name: CGFloat
        let bundle: CGFloat
        let host: CGFloat
        // the last column: it is as wide as the room that is left over
        let action: CGFloat
    }

    // The table of the rules.
    //
    // The table is not the table of the system: the row that shows everything
    // a rule names has to reach over the cells that are after it, and a cell
    // of the table of the system cannot do that.
    //
    // The line of the titles is above the rows and not inside them, so it
    // stays where it is when the rows are scrolled.
    private var rulesTable: some View {
        GeometryReader { geo in
            let widths = columnWidths(total: geo.size.width)
            VStack(spacing: 0) {
                headerRow(widths: widths)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        // The rows of a rule that is opened are one group: the
                        // line of a rule that would go behind it is drawn once,
                        // under the last row of the group.
                        let tableRows = rows(widths: widths)
                        ForEach(Array(tableRows.enumerated()), id: \.element.id) { pair in
                            let isLastOfGroup = pair.offset + 1 >= tableRows.count
                                || { if case .rule = tableRows[pair.offset + 1] { return true }
                                      return false }()
                            switch pair.element {
                            case .rule(let rule):
                                ruleRow(rule, index: pair.offset, widths: widths,
                                        total: geo.size.width, isLastOfGroup: isLastOfGroup)
                            case .detail(let rule, let detail):
                                detailRow(rule, detail, widths: widths, total: geo.size.width,
                                          isLastOfGroup: isLastOfGroup)
                            }
                        }
                    }
                }
            }
        }
    }

    // The widths of the columns.
    //
    // The three columns of names are as wide as the person wants them to be:
    // the handle at the end of them is pulled to the side. The last column
    // takes the room that is left over, so that the table is exactly as wide
    // as the window and its right edge is the same as the right edge of the
    // rows that show everything a rule names. When there is not enough room,
    // the three columns of names share what there is.
    private func columnWidths(total: CGFloat) -> ColumnWidths {
        let fixed = checkWidth + onWidth + buttonsWidth + numberWidth
            + hitsWidth + portsWidth + protocolWidth
        let room = max(0, total - fixed)
        let wanted = nameWanted + bundleWanted + hostWanted
        if wanted + actionMinWidth <= room {
            return ColumnWidths(name: nameWanted,
                                bundle: bundleWanted,
                                host: hostWanted,
                                action: room - wanted)
        }
        // there is not enough room: the three columns of names share it
        let share = max(0, room - actionMinWidth)
        var widths = [max(nameMinWidth, nameWanted),
                      max(bundleMinWidth, bundleWanted),
                      max(hostMinWidth, hostWanted)]
        let sum = widths[0] + widths[1] + widths[2]
        if sum > share {
            // even the smallest widths do not fit: they are squeezed into it
            let factor = share / max(1, sum)
            widths = widths.map { $0 * factor }
        }
        return ColumnWidths(name: widths[0], bundle: widths[1], host: widths[2],
                            action: actionMinWidth)
    }

    // The line of the titles of the columns.
    private func headerRow(widths: ColumnWidths) -> some View {
        HStack(spacing: 0) {
            headerCell("", width: checkWidth)
            headerCell(L10n.t("On"), width: onWidth)
            headerCell("", width: buttonsWidth)
            headerCell("SR", width: numberWidth)
            headerCell(L10n.t("Name"), width: widths.name,
                       resize: $nameWanted, next: $bundleWanted, nextMin: bundleMinWidth)
            headerCell(L10n.t("Bundle ID"), width: widths.bundle,
                       resize: $bundleWanted, next: $hostWanted, nextMin: hostMinWidth)
            headerCell(L10n.t("Target Hosts"), width: widths.host,
                       resize: $hostWanted)
            headerCell(L10n.t("Target Ports"), width: portsWidth)
            headerCell(L10n.t("Protocol"), width: protocolWidth)
            headerCell(L10n.t("Hits"), width: hitsWidth)
            headerCell(L10n.t("Action"), width: widths.action)
        }
        .font(.caption)
        .foregroundColor(.secondary)
        .frame(height: 24)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
    }

    // The title of a column, and the handle that makes the column wider or
    // narrower.
    private func headerCell(_ text: String, width: CGFloat,
                            resize: Binding<CGFloat>? = nil,
                            next: Binding<CGFloat>? = nil,
                            nextMin: CGFloat = 0) -> some View {
        HStack(spacing: 0) {
            Text(text)
                .frame(width: max(0, width - 14), alignment: .leading)
                .padding(.leading, 6)
            if let resize {
                grabber(resize, next, nextMin)
            }
        }
        .frame(width: width, alignment: .leading)
        .overlay(alignment: .trailing) {
            // The line between the columns: it says where a column ends, and
            // where it can be pulled to. It does not take the mouse, so that
            // the handle under it still gets it.
            if resize != nil {
                Rectangle()
                    .fill(Color.secondary.opacity(0.35))
                    .frame(width: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    // The handle at the end of a column.
    //
    // A column of names is as wide as the person wants it to be: the handle
    // is taken hold of and pulled to the side. The column follows the pointer,
    // and the column that comes after it gives the room that is needed.
    //
    // The drag is measured in the whole screen and not in the handle: the
    // handle stands at the end of the column, so it moves when the column
    // moves, and a distance measured in it would be half of the real one.
    private func grabber(_ width: Binding<CGFloat>, _ next: Binding<CGFloat>?, _ nextMin: CGFloat) -> some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 12)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.set() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if widthAtGrab == 0 {
                            widthAtGrab = width.wrappedValue
                            nextAtGrab = next?.wrappedValue ?? 0
                        }
                        let wanted = max(60, widthAtGrab + value.translation.width)
                        width.wrappedValue = wanted
                        if let next {
                            // the column that comes after gives the room
                            next.wrappedValue = max(nextMin,
                                                    nextAtGrab - (wanted - widthAtGrab))
                        }
                    }
                    .onEnded { _ in
                        widthAtGrab = 0
                        nextAtGrab = 0
                    }
            )
    }

    // The row of a rule.
    private func ruleRow(_ rule: ProxyRule, index: Int, widths: ColumnWidths, total: CGFloat,
                         isLastOfGroup: Bool) -> some View {
        HStack(spacing: 0) {
            cell(width: checkWidth) {
                Toggle("", isOn: Binding(
                    get: { selectedRuleIds.contains(rule.id) },
                    set: { isSelected in
                        if isSelected {
                            selectedRuleIds.insert(rule.id)
                        } else {
                            selectedRuleIds.remove(rule.id)
                        }
                    }
                ))
                .toggleStyle(.checkbox)
                .labelsHidden()
            }
            cell(width: onWidth) {
                Toggle("", isOn: binding(for: rule))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            cell(width: buttonsWidth) {
                HStack(spacing: 10) {
                    // The plus puts a new rule right behind this one. It is
                    // there only while the pointer is over the row, so that
                    // the rows stay as quiet as they were; the room for it is
                    // always kept, so that the columns do not move.
                    Button(action: { addRuleBelow(rule) }) {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.green)
                    .help(L10n.t("Insert a rule below this one"))
                    .opacity(hoveredRule == rule.id ? 1 : 0)
                    .allowsHitTesting(hoveredRule == rule.id)

                    Button(action: { editRule(rule) }) {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.blue)
                    .help(L10n.t("Edit"))

                    Button(action: { deleteRule(rule) }) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.red)
                    .help(L10n.t("Delete"))
                }
            }
            cell(width: numberWidth) {
                Text(verbatim: "\(number(of: rule))")
            }
            cell(width: widths.name) {
                Text(rule.name.isEmpty ? "=" : rule.name)
                    .foregroundColor(rule.name.isEmpty ? .secondary : .primary)
            }
            cell(width: widths.bundle) {
                namesCell(rule, isHost: false, width: widths.bundle)
            }
            cell(width: widths.host) {
                namesCell(rule, isHost: true, width: widths.host)
            }
            cell(width: portsWidth) {
                Text(rule.targetPorts.isEmpty ? "Any" : rule.targetPorts)
            }
            cell(width: protocolWidth) {
                Text(rule.ruleProtocol)
            }
            cell(width: hitsWidth) {
                Text(hitText(for: rule))
                    .foregroundColor(viewModel.ruleHitSummary.rules[rule.hitKey] == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(hitHelp(for: rule))
            }
            cell(width: widths.action) {
                let named = RuleInterface.name(rule.outboundInterface)
                Text(actionDisplayName(rule.action) + (named.map { " · \($0)" } ?? ""))
                    .foregroundColor(actionColor(rule.action))
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(named.map { L10n.f("Leaves through interface %@", $0) } ?? "")
            }
        }
        .frame(height: 24)
        .background(background(of: rule, index: index))
        .overlay(alignment: .bottom) { Divider().opacity(0.25) }
        .onHover { inside in
            hoveredRule = inside ? rule.id : (hoveredRule == rule.id ? nil : hoveredRule)
        }
        .onDrag {
            dragToken = UUID()
            draggingRuleId = rule.id
            snapshotWhenDragging = theListItBeginsIn()
            // One line per drag, at the moment it begins: if a drag on the
            // machine gives no reaction at all, this line says whether the
            // drag itself ever started. It names nothing of the rule.
            AppLog.write("rule drag: a drag of a rule began (token was handed out)")
            return RuleDrag.provider(of: RuleDrag.Payload(id: rule.id, token: dragToken))
        }
        .onDrop(of: [RuleDrag.type],
                delegate: RuleRowDropDelegate(targetId: rule.id,
                                              alwaysBelow: false,
                                              draggingId: $draggingRuleId,
                                              mark: $dropMark,
                                              onDrop: { dropRule($0, $1) }))
        .overlay(alignment: .top) {
            if dropMark == RuleDropMark(targetId: rule.id, below: false) { insertionLine }
        }
        .overlay(alignment: .bottom) {
            // The line of a rule that is opened is drawn at the end of the
            // rows of that rule, and not under every one of them.
            if isLastOfGroup, dropMark == RuleDropMark(targetId: rule.id, below: true) { insertionLine }
        }
    }

    // The row that shows everything a rule names.
    //
    // The cells after the name are one cell in this row: the text of the row
    // reaches over them, and it goes over as many lines as the row is wide.
    private func detailRow(_ rule: ProxyRule, _ detail: RuleDetail, widths: ColumnWidths, total: CGFloat,
                           isLastOfGroup: Bool) -> some View {
        let isHost = detail == .hosts
        let text = RuleEntryText.make(entries: entries(of: rule, isHost: isHost),
                                      families: isHost ? hostFamilies : programFamilies,
                                      overlaps: overlapsOf(rule, isHost: isHost),
                                      isHost: isHost)
        // The cells that are before the one that is merged.
        //
        // The cells that come after the name are one cell in this row: the
        // row of the programs and the row of the hosts both start right after
        // the name, so that the text has the whole width of the table.
        let before = checkWidth + onWidth + buttonsWidth + numberWidth + widths.name
        // the room that is left in the row is the cell that is merged
        //
        // The padding of the text is counted out of the room, so that the row
        // is as wide as the table and no more.
        let merged = max(120, total - before - 12)
        return HStack(spacing: 0) {
            // The cells that are empty are not an empty view: an empty view has
            // no size at all, so the cell of it would take no room and the row
            // would be moved to the left of the table.
            cell(width: checkWidth) { Color.clear }
            cell(width: onWidth) { Color.clear }
            cell(width: buttonsWidth) { Color.clear }
            cell(width: numberWidth) {
                Text(verbatim: "\(number(of: rule))")
                    .foregroundColor(.secondary)
            }
            cell(width: widths.name) {
                Text(rule.name.isEmpty ? "=" : rule.name)
                    .foregroundColor(.secondary)
            }
            // The cell that is merged: the text of the row reaches over the
            // cells that are after it.
            //
            // The width of the text is the width of the cell, so that the text
            // goes over as many lines as the row is wide. A text that is asked
            // for its own width would make the row wider than the table, and
            // the whole table would be moved to the side.
            Text(text)
                .lineLimit(nil)
                .frame(width: merged, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
        }
        // The row that was not there a moment ago is shown to be there: a
        // light ground under it and a line around it.
        //
        // The ground is under the names and not over them. The names of a
        // rule carry the color of their family, and a color that is put
        // under a translucent layer loses its edge - the row that says what
        // the rule names is the row where the colors are.
        //
        // The line is drawn inside the row (strokeBorder), so that it does
        // not lie on the text either. And it replaces the line that used to
        // be at the bottom of this row: the line around the row is that line
        // now, and it is on all four sides.
        .background(Color.secondary.opacity(0.10))
        .overlay {
            Rectangle()
                .strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1)
        }
        .onDrop(of: [RuleDrag.type],
                delegate: RuleRowDropDelegate(targetId: rule.id,
                                              alwaysBelow: true,
                                              draggingId: $draggingRuleId,
                                              mark: $dropMark,
                                              onDrop: { dropRule($0, $1) }))
        .overlay(alignment: .bottom) {
            if isLastOfGroup, dropMark == RuleDropMark(targetId: rule.id, below: true) { insertionLine }
        }
    }

    // The line that says where a dragged rule would go.
    private var insertionLine: some View {
        Rectangle()
            .fill(Color.accentColor)
            .frame(height: 2)
    }

    // The background of a row.
    //
    // The rows take turns in being a little gray, and the row the pointer is
    // over is a little gray as well: the table of the system does the same.
    private func background(of rule: ProxyRule, index: Int) -> Color {
        if hoveredRule == rule.id { return Color.secondary.opacity(0.10) }
        return index % 2 == 1 ? Color.secondary.opacity(0.04) : Color.clear
    }

    // A cell of a row.
    private func cell<C: View>(width: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(.horizontal, 6)
            .frame(width: width, alignment: .leading)
    }

    // The families of the two columns of names.
    //
    // The index is built over every rule of the column, and not over one rule
    // at a time: a family that is split over two rules is one family, and it
    // has one color in both of them.
    //
    // The indexes are kept and not made again for every cell: a cell of the
    // table asks for the color of its entries, and the index is the work of
    // the whole column.
    @State private var programFamilies = RuleFamilyIndex(entries: [], isHost: false)
    @State private var hostFamilies = RuleFamilyIndex(entries: [], isHost: true)

    // The rules that name the same thing as another rule, for the two columns
    // of names.
    @State private var programOverlaps = RuleOverlapIndex(ruleEntries: [])
    @State private var hostOverlaps = RuleOverlapIndex(ruleEntries: [])

    // The indexes are made again when the rules change.
    private func buildIndexes() {
        let programs = rules.map { entries(of: $0, isHost: false) }
        let hosts = rules.map { entries(of: $0, isHost: true) }
        programFamilies = RuleFamilyIndex(entries: programs, isHost: false)
        hostFamilies = RuleFamilyIndex(entries: hosts, isHost: true)
        programOverlaps = RuleOverlapIndex(ruleEntries: programs)
        hostOverlaps = RuleOverlapIndex(ruleEntries: hosts)
    }

    // The entries of a rule, in the order they are written.
    private func entries(of rule: ProxyRule, isHost: Bool) -> [String] {
        if isHost {
            return RulePatternValidator
                .entries(rule.targetHosts,
                         separators: RulePatternValidator.hostSeparators,
                         keepRangesTogether: true)
                .map { $0.text }
        }
        return RulePatternValidator
            .entries(rule.processNames, separators: RulePatternValidator.programSeparators)
            .map { $0.text }
    }

    // persist the current list and push it to the extension if the tunnel is up
    private func saveAndSync() {
        let written = rules.map { $0.toDict() }
        UserDefaults.standard.set(written, forKey: "proxyRules")
        // the window wrote this list itself, so this is what the preferences
        // hold from now on
        preferencesSnapshot = written
        // The list of what the launch agent waits for is made of the proxies
        // that the rules point to. A rule that was changed here can point at
        // another proxy, so the list has to be written again - the rules do
        // not go through the view model to be saved.
        viewModel.refreshUpstreamWaitFile()
        // The list is written down. Now it has to reach the extension, and the
        // view model is the one that knows how that is done: over the message
        // channel when the channel answers, and with a restart of the tunnel
        // when it does not.
        //
        // Before this line was written down the window sent the rules by
        // itself and only wrote down what came back. A build that is not
        // signed by a developer gets no answer on that channel, so the rules
        // stayed where they were and the person who changed a rule in the
        // window saw a change that did nothing.
        //
        // It says what became of this save. When the list it wrote is not in
        // the preferences any more, another program wrote in between: the
        // window reads the list that is there now and says what happened.
        switch viewModel.rulesWereChangedInTheWindow(theListThatWasWritten: written) {
        case .itWentThrough:
            // The app took this list in, so the generation of the rules moved
            // on: the window is the one that wrote it, and it goes on with
            // the new generation. Another window that still shows the list of
            // before has the old number and writes nothing.
            generationTheWindowRead = viewModel.theGenerationsOfTheRules.now
        case .replacedBeforeTheGateway:
            loadRules()
            refusal = RuleNotice(title: L10n.t("The rules changed"),
                                 message: L10n.t("The list of the rules was written by another program while this change was being saved, so this change was not saved and nothing was sent to the gateway or to the extension. The list was read again."))
        case .replacedAfterTheGateway:
            loadRules()
            refusal = RuleNotice(title: L10n.t("The rules changed"),
                                 message: L10n.t("The list of the rules was written by another program right after this change was saved, so nothing was sent to the extension under this change and the window does not show what the gateway said about it any more. The list was read again."))
        }
    }

    // A new rule is asked to go behind this one.
    private func addRuleBelow(_ rule: ProxyRule) {
        insertAfterRuleId = rule.id
        snapshotWhenAdding = theListItBeginsIn()
        showAddRule = true
    }

    // A rule was let go over another one: it goes before or behind it.
    //
    // The order of the list is the order the rules are read in, so the list is
    // written and given to the gateway and to the extension like any other
    // change of the rules.
    //
    // The payload comes back later than the rule was let go. It is acted on
    // only when it is the payload of the drag that is going on now and when
    // the preferences still hold the list the drag began in: a newer drag, the
    // rules of another profile that came in meanwhile, or a rule that was
    // turned to direct because its proxy is gone, are not moved by it.
    private func dropRule(_ payload: RuleDrag.Payload, _ mark: RuleDropMark) {
        guard payload.token == dragToken else {
            AppLog.write("rule drag: the dropped payload carried a token of another drag, so nothing was moved")
            return
        }
        // The list the drag began in, the list the window read and the list
        // that is in the preferences now have to be one list. When they are
        // not, nothing is written, the window reads the list again - it would
        // go on refusing otherwise - and the person is told.
        guard theListIsStillTheOne(snapshotWhenDragging) else {
            loadRules()
            refusal = RuleNotice(title: L10n.t("The rules changed"),
                                 message: L10n.t("The list of the rules changed while the rule was being moved, so the new order was not saved and the list was read again. Move the rule again."))
            return
        }
        guard let from = rules.firstIndex(where: { $0.id == payload.id }),
              let target = rules.firstIndex(where: { $0.id == mark.targetId }),
              from != target else { return }
        let place = mark.below ? target + 1 : target
        let newRules = RuleOrder.moved(rules, id: payload.id, toPlace: place, idOf: \.id)
        guard newRules.map(\.id) != rules.map(\.id) else { return }
        rules = newRules
        // the numbers of the rules that name the same thing are the numbers of
        // the places, so they are made again
        buildIndexes()
        saveAndSync()
    }

    func commitRule(_ rule: ProxyRule, behind: String? = nil) {
        if let index = rules.firstIndex(where: { $0.localId == rule.localId }) {
            // The list the editor was opened for, the list the window read and
            // the list in the preferences have to be one list. When they are
            // not, nothing is written, the window reads the list again, and
            // the person is told.
            guard theListIsStillTheOne(snapshotWhenEditing) else {
                loadRules()
                refusal = RuleNotice(title: L10n.t("The rules changed"),
                                     message: L10n.t("The list of the rules changed while this rule was being written, so the change was not saved and the list was read again. Open the editor again to make it."))
                return
            }
            rules[index] = rule
        } else {
            // A new rule goes behind the rule that was asked for, and to the
            // end when none was. Nothing is added when the list is not the one
            // the editor was opened for, or when the rule it was to go behind
            // is not there any more: the person is told, instead of getting a
            // rule in a place they did not ask for.
            guard theListIsStillTheOne(snapshotWhenAdding) else {
                loadRules()
                refusal = RuleNotice(title: L10n.t("The rules changed"),
                                     message: L10n.t("The list of the rules changed while this rule was being written, so the new rule was not added and the list was read again. Open the editor again to add it."))
                return
            }
            guard let newRules = RuleOrder.inserted(rules, item: rule, behind: behind, idOf: \.id) else {
                refusal = RuleNotice(title: L10n.t("The rule is gone"),
                                     message: L10n.t("The rule this one was to go behind is not in the list any more, so the new rule was not added. Open the editor again to add it."))
                return
            }
            rules = newRules
        }
        // the names of the rule changed, so the families and the numbers of the
        // rules that name the same thing are made again
        buildIndexes()
        saveAndSync()
    }

    private func deleteRule(_ rule: ProxyRule) {
        rules.removeAll { $0.localId == rule.localId }
        selectedRuleIds.remove(rule.localId)
        // a rule that is gone is not named by any other rule any more
        buildIndexes()
        saveAndSync()
    }

    private func toggleRule(_ rule: ProxyRule, enabled: Bool) {
        guard let index = rules.firstIndex(where: { $0.localId == rule.localId }) else { return }
        rules[index].enabled = enabled
        saveAndSync()
    }
    
    private func getSelectedRules() -> [ProxyRule] {
        return rules.filter { selectedRuleIds.contains($0.id) }
    }
    
    private func exportSelectedRules() {
        guard !selectedRuleIds.isEmpty else { return }
        
        let selectedRules = getSelectedRules()
        
        let savePanel = NSSavePanel()
        savePanel.title = L10n.t("Export Proxy Rules")
        savePanel.message = L10n.t("Choose a location to save the selected rules")
        savePanel.nameFieldStringValue = "ProxiRoute-Rules.json"
        savePanel.allowedContentTypes = [.json]
        savePanel.canCreateDirectories = true
        
        let response = savePanel.runModal()
        guard response == .OK, let url = savePanel.url else { return }
        
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(selectedRules)
            try data.write(to: url)
        } catch {
            print(L10n.f("Export failed: %@", "\(error)"))
        }
    }
    
    private func importRulesFromFile() {
        let openPanel = NSOpenPanel()
        openPanel.title = L10n.t("Import Proxy Rules")
        openPanel.message = L10n.t("Choose a rules file to import")
        openPanel.allowedContentTypes = [.json]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        
        let response = openPanel.runModal()
        guard response == .OK, let url = openPanel.urls.first else { return }
        
        importRules(from: url)
    }
    
    private func importRules(from url: URL) {
        do {
            let data = try Data(contentsOf: url)
            let importedRules = try JSONDecoder().decode([ProxyRule].self, from: data)
            // decode drops localId so each imported rule already has a fresh one
            rules.append(contentsOf: importedRules)
            // the rules that were imported name things that the other rules
            // name as well, so the numbers of them are made again
            buildIndexes()
            saveAndSync()
        } catch {
            print(L10n.f("Failed to import rules: %@", "\(error)"))
        }
    }
}

struct RuleEditorView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel
    var existingRule: ProxyRule?
    // the rules other than the one being edited. the rules list knows them,
    // the editor only needs to know what they name.
    var otherRules: [ProxyRule] = []
    var onCommit: (ProxyRule) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var ruleName: String
    @State private var processNames: String
    @State private var targetHosts: String
    @State private var targetPorts: String
    @State private var selectedProtocol: String
    @State private var selectedAction: String
    @State private var showProcessPicker = false
    @State private var notice: RuleNotice?
    // WP08: the client conditions of the rule, as they are typed
    @State private var clientAddresses: String
    @State private var clientSubnets: String
    @State private var clientMACs: String
    // WP13a: the outbound interface the rule names, as it is typed
    @State private var outboundInterface: String

    private var isEditMode: Bool { existingRule != nil }

    init(viewModel: ProxiRouteViewModel,
         existingRule: ProxyRule? = nil,
         otherRules: [ProxyRule] = [],
         onCommit: @escaping (ProxyRule) -> Void) {
        self.viewModel = viewModel
        self.existingRule = existingRule
        self.otherRules = otherRules
        self.onCommit = onCommit

        _ruleName = State(initialValue: existingRule?.name ?? "")
        // The text of the box is the text of the rule: the names are in one
        // line, separated by "; ", and the box wraps them.
        //
        // The box shows what is in it, and what is in it is what the person
        // wrote: a person who wants the names one per line types the line
        // breaks and the box shows them one per line, and a person who wants
        // them in one line types the semicolons. Both are read the same way
        // when the rule is saved, and the rule that is saved is the one the
        // extension reads.
        _processNames = State(initialValue: existingRule?.processNames ?? "*")
        _targetHosts = State(initialValue: existingRule?.targetHosts ?? "*")
        _targetPorts = State(initialValue: existingRule?.targetPorts ?? "*")
        // A new rule covers both protocols, like the rules of the other platforms.
        // A rule that says "TCP" leaves the udp of the same program to another
        // rule, and a browser that prefers QUIC then sends that traffic around
        // the proxy: the sign-in of a site fails with a cloudflare error while
        // every other request of the same program works.
        _selectedProtocol = State(initialValue: existingRule?.ruleProtocol ?? "BOTH")
        // default to first proxy config if there is one, otherwise direct
        let defaultAction = existingRule?.action ?? viewModel.proxyConfigs.first?.id ?? "DIRECT"
        _selectedAction = State(initialValue: defaultAction)
        _clientAddresses = State(initialValue: RuleClientMatchCodec.text(existingRule?.clientMatch?.addresses ?? []))
        _clientSubnets = State(initialValue: RuleClientMatchCodec.text(existingRule?.clientMatch?.subnets ?? []))
        _clientMACs = State(initialValue: RuleClientMatchCodec.text(existingRule?.clientMatch?.macs ?? []))
        _outboundInterface = State(initialValue: existingRule?.outboundInterface ?? "")
    }

    var body: some View {
        // The two lists are checked once, and the marks of the two boxes are
        // made out of the check.
        //
        // The body of the editor is asked for again every time the app says
        // something - the traffic of the machine is read once a second - and
        // the check of a list of two hundred names is not free. It was made
        // five times for every body, and the editor was not usable while it
        // did it.
        let processEntries = self.processEntries
        let processIndex = self.usedPrograms
        let hostEntries = self.hostEntries
        let hostIndex = self.usedHosts
        return VStack(spacing: 20) {
            Text(isEditMode ? L10n.t("Edit Rule") : L10n.t("Add Rule"))
                .font(.title2)
                .fontWeight(.semibold)

            Form {
                Section {
                    formField(
                        label: L10n.t("Rule Name"),
                        placeholder: L10n.t("Optional, e.g. Work traffic"),
                        text: $ruleName,
                        hint: L10n.t("Shown in the rules list. Leave empty if you don't need one.")
                    )

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L10n.t("Process / Bundle Identifier")).fontWeight(.medium)
                            Spacer()
                            Button {
                                showProcessPicker = true
                            } label: {
                                Label(L10n.t("Choose..."), systemImage: "app.badge")
                            }
                        }
                        PatternTextEditor(text: $processNames,
                                          highlights: problemRanges(processEntries),
                                          notes: usedRanges(processEntries, names: processIndex, isHost: false),
                                          isInvalid: !processEntries.filter({ $0.hasProblem }).isEmpty,
                                          onTextClick: { index in
                                              handleClick(index, entries: processEntries, names: processIndex, isHost: false)
                                          })
                            .frame(height: 96)
                        problemList(processEntries)
                        Text(L10n.t("Matches the bundle id or the process name. Separate the names with a semicolon or a line break. Examples: com.apple.Safari; curl; Google Chrome Helper; *chrome*; *"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("Target hosts")).fontWeight(.medium)
                        PatternTextEditor(text: $targetHosts,
                                          highlights: problemRanges(hostEntries),
                                          notes: usedRanges(hostEntries, names: hostIndex, isHost: true),
                                          isInvalid: !hostEntries.filter({ $0.hasProblem }).isEmpty,
                                          onTextClick: { index in
                                              handleClick(index, entries: hostEntries, names: hostIndex, isHost: true)
                                          })
                            .frame(height: 96)
                        problemList(hostEntries)
                        Text(L10n.t("Separate the names with a semicolon or a line break. IP: 127.0.0.1; 192.168.1.*; 10.0.0.1-10.0.0.254; ::1   Domain: github.com; *.github.com; *google*"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.isDNSEnabled ? "info.circle" : "exclamationmark.triangle.fill")
                            .foregroundColor(viewModel.isDNSEnabled ? .secondary : .orange)
                        Text(viewModel.isDNSEnabled
                             ? L10n.t("Host names only match when Enable DNS is on in the Proxy menu. IP addresses always work.")
                             : L10n.t("Enable DNS is off in the Proxy menu, so host names do not match. IP addresses still work."))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    
                    formField(
                        label: L10n.t("Target ports"),
                        placeholder: "*",
                        text: $targetPorts,
                        hint: L10n.t("Example: 80; 8000-9000; 3128")
                    )

                    HStack(spacing: 4) {
                        Image(systemName: "info.circle").foregroundColor(.secondary)
                        Text(L10n.t("Target hosts and ports only apply to TCP. UDP rules match on the app (bundle id) only."))
                            .font(.caption).foregroundColor(.secondary)
                    }

                    // The gateway mode reads the rules a different way, and
                    // the difference is worth saying where the rule is
                    // written.
                    if viewModel.runtimeMode == .gateway {
                        HStack(spacing: 4) {
                            Image(systemName: "info.circle").foregroundColor(.secondary)
                            Text(L10n.t("In the gateway mode the traffic of the clients of the network has no program, so this rule matches them by the host, the port and the protocol only. The name of the program says nothing about them."))
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }

                    // WP08: who the client of the gateway or of the proxy
                    // server is. The traffic of this machine ignores these.
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("Client Conditions")).fontWeight(.medium)
                        formField(
                            label: L10n.t("Client IP addresses"),
                            placeholder: L10n.t("Example: 192.168.1.10, 192.168.1.20"),
                            text: $clientAddresses,
                            hint: L10n.t("Optional; separate entries with commas. Leave empty to match every client.")
                        )
                        formField(
                            label: L10n.t("Client subnets (CIDR)"),
                            placeholder: L10n.t("Example: 192.168.1.0/24, 10.0.0.0/8"),
                            text: $clientSubnets,
                            hint: L10n.t("Optional; separate entries with commas. Leave empty to match every client.")
                        )
                        formField(
                            label: L10n.t("Client MAC addresses"),
                            placeholder: L10n.t("Example: aa:bb:cc:dd:ee:ff"),
                            text: $clientMACs,
                            hint: L10n.t("Optional; separate entries with commas. Leave empty to match every client.")
                        )
                        Text(L10n.t("Client conditions apply only to traffic from clients of the gateway or the proxy server. The traffic of this machine ignores them."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("Protocol"))
                            .fontWeight(.medium)
                        Picker("", selection: $selectedProtocol) {
                            Text("TCP").tag("TCP")
                            Text("UDP").tag("UDP")
                            Text("BOTH").tag("BOTH")
                        }
                        .pickerStyle(.segmented)
                        if selectedProtocol == "TCP" {
                            HStack(alignment: .top, spacing: 4) {
                                Image(systemName: "info.circle.fill").foregroundColor(.secondary)
                                Text(L10n.t("A rule that says TCP covers the TCP of that program. Its QUIC (UDP/443) is stopped so that the browser uses the TCP and the traffic leaves the machine by the one way the rule named. A rule that says UDP or BOTH lets the QUIC through the proxy."))
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                        if selectedProtocol == "UDP" || selectedProtocol == "BOTH" {
                            HStack(alignment: .top, spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                                Text(L10n.t("UDP only works with a SOCKS5 proxy. Not all SOCKS5 proxies support UDP by default, and SOCKS5 UDP support does not guarantee QUIC or HTTP/3 works - verify your proxy supports these separately."))
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("Action"))
                            .fontWeight(.medium)
                        Picker("", selection: $selectedAction) {
                            Text("DIRECT").tag("DIRECT")
                            Text("BLOCK").tag("BLOCK")
                            if !viewModel.proxyConfigs.isEmpty {
                                Divider()
                                ForEach(viewModel.proxyConfigs) { config in
                                    Text(config.displayName).tag(config.id)
                                }
                            }
                            if !viewModel.chains.isEmpty {
                                Divider()
                                ForEach(viewModel.chains) { chain in
                                    Text(chain.displayName).tag(chain.action)
                                }
                            }
                        }
                        .pickerStyle(.menu)
                        if selectedProtocol == "UDP" || selectedProtocol == "BOTH" {
                            let actionType = viewModel.proxyConfigs.first(where: { $0.id == selectedAction })?.type.lowercased()
                            let isHttp = actionType == "http" || actionType == "https"
                            if isHttp {
                                HStack(spacing: 4) {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                                    Text(L10n.t("UDP only works with SOCKS5 proxy. HTTP and HTTPS proxies do not support UDP."))
                                        .font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                        if viewModel.proxyConfigs.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "info.circle").foregroundColor(.secondary)
                                Text(L10n.t("No proxy servers configured - add one in Proxy Settings."))
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                        // a chain cannot carry udp, say so instead of letting the
                        // traffic go direct without an explanation
                        if let chain = viewModel.chains.first(where: { $0.action == selectedAction }) {
                            HStack(alignment: .top, spacing: 4) {
                                Image(systemName: "info.circle").foregroundColor(.secondary)
                                Text(L10n.f("This rule uses the chain \"%@\". A chain carries TCP only, UDP traffic of this rule goes direct.", chain.displayName))
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }

                    // WP13a: the interface the traffic of this rule leaves
                    // through. Empty means the global setting or the system.
                    VStack(alignment: .leading, spacing: 8) {
                        formField(
                            label: L10n.t("Outbound Interface"),
                            placeholder: L10n.t("Optional, e.g. en0 (empty = system route)"),
                            text: $outboundInterface,
                            hint: L10n.t("Optional; the name of a network interface, for example en0. Leave empty to use the system route or the global Outgoing Interface setting. A rule interface overrides the global setting.")
                        )
                        if !RuleInterface.isValidName(outboundInterface) {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.red)
                                Text(L10n.t("The interface name cannot contain spaces and must be 15 characters or fewer. Example: en0"))
                                    .font(.caption)
                                    .foregroundColor(.red)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            
            HStack {
                Button(L10n.t("Cancel")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button(L10n.t("Save Rule")) {
                    saveRule()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(hasProblems(processEntries: processEntries, hostEntries: hostEntries)
                            || !RuleInterface.isValidName(outboundInterface))
            }
            .padding(.horizontal)

            if hasProblems(processEntries: processEntries, hostEntries: hostEntries) {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.red)
                    Text(L10n.t("The marked entries cannot work. Fix them before saving."))
                        .font(.caption)
                        .foregroundColor(.red)
                }
                .padding(.horizontal)
            }
        }
        .sheet(isPresented: $showProcessPicker) {
            ProcessPickerView(used: processIndex,
                               currentEntries: RuleProgramUsage.exactEntries(processNames)) { values in
                addProcesses(values)
            }
        }
        .alert(notice?.title ?? "", isPresented: Binding(
            get: { notice != nil },
            set: { if !$0 { notice = nil } }
        )) {
            Button(L10n.t("OK"), role: .cancel) { notice = nil }
        } message: {
            Text(notice?.message ?? "")
        }
        .padding()
        .frame(width: 600, height: 720)
    }

    // the entries of the program list the user typed
    private var processEntries: [RulePatternEntry] {
        return RulePatternValidator.checkPrograms(processNames)
    }

    // the entries of the host list the user typed
    private var hostEntries: [RulePatternEntry] {
        return RulePatternValidator.checkHosts(targetHosts)
    }

    // something in the lists cannot work
    //
    // The lists are given to it, and not read again: the check of a list is
    // not free, and the body of the editor asks for it many times.
    private func hasProblems(processEntries: [RulePatternEntry], hostEntries: [RulePatternEntry]) -> Bool {
        return processEntries.contains { $0.hasProblem } || hostEntries.contains { $0.hasProblem }
    }

    // the entries that are marked in the editor
    private func problemRanges(_ entries: [RulePatternEntry]) -> [NSRange] {
        return entries.filter { $0.hasProblem }.map { $0.range }
    }

    // what is wrong with the entries, said out loud under the box
    @ViewBuilder
    private func problemList(_ entries: [RulePatternEntry]) -> some View {
        let broken = entries.filter { $0.hasProblem }
        if !broken.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(broken.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .top, spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        Text("\"\(entry.text)\" \(entry.summary)")
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
            }
        }
    }

    // the programs the other rules name, split by whether the rule is in
    // effect. the picker shows the ones in effect in yellow and warns about
    // the ones that are switched off.
    private var usedPrograms: RuleNameIndex {
        RuleNameIndexBuilder.build(otherRuleSources { $0.processNames },
                                   separators: RulePatternValidator.programSeparators)
    }

    // the hosts the other rules name, the same way
    private var usedHosts: RuleNameIndex {
        RuleNameIndexBuilder.build(otherRuleSources { $0.targetHosts },
                                   separators: RulePatternValidator.hostSeparators,
                                   keepRangesTogether: true)
    }

    // every rule but the one being edited
    private func otherRuleSources(_ entries: (ProxyRule) -> String) -> [RuleNameSource] {
        return otherRules.map {
            RuleNameSource(id: $0.localId, name: $0.name, entries: entries($0), enabled: $0.enabled)
        }
    }

    // the entries another rule that is in effect names. they are marked in
    // yellow: they are not wrong, but they are named twice.
    private func usedRanges(_ entries: [RulePatternEntry], names: RuleNameIndex, isHost: Bool) -> [NSRange] {
        var ranges: [NSRange] = []
        // The order of the patterns is made once, and not once for every
        // entry of the list: the entries of the index are in a set, and the
        // order of a set is made every time it is asked for.
        let patterns = RulePatternMatch.sortedPatterns(names.enabledEntries)
        for entry in entries where !entry.hasProblem {
            let pattern = isHost
                ? RulePatternMatch.hostPattern(host: entry.text, patterns: patterns)
                : RulePatternMatch.programEntryPattern(entry: entry.text, patterns: patterns)
            if pattern != nil { ranges.append(entry.range) }
        }
        return ranges
    }

    // the user clicked in the box. an entry that a rule which is switched off
    // names is worth a word about, but it can still be used here.
    private func handleClick(_ index: Int, entries: [RulePatternEntry], names: RuleNameIndex, isHost: Bool) {
        guard let entry = RuleClickLookup.entry(at: index, in: entries) else { return }
        guard let owner = RuleClickLookup.offOwner(for: entry, names: names, isHost: isHost) else { return }
        notice = RuleNotice(title: L10n.t("Also named by a rule that is off"),
                            message: L10n.f("\"%@\" is also named by the rule \"%@\", which is switched off. It can still be used here.", entry.text, owner))
    }

    @ViewBuilder
    private func formField(label: String, placeholder: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .fontWeight(.medium)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
            Text(hint)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // the picked programs are added to the list the matcher reads, which is
    // separated by ';' or ','. a program that is already in the list is not
    // added twice.
    private func addProcesses(_ values: [String]) {
        guard !values.isEmpty else { return }
        var existing = RulePatternValidator
            .entries(processNames, separators: RulePatternValidator.programSeparators)
            .map { $0.text }
        for value in values where !existing.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
            existing.append(value)
        }
        processNames = existing.joined(separator: "\n")
    }

    private func saveRule() {
        let match = ProfileSchema.RuleClientMatch(
            addresses: RuleClientMatchCodec.parseList(clientAddresses),
            subnets: RuleClientMatchCodec.parseList(clientSubnets),
            macs: RuleClientMatchCodec.parseList(clientMACs))
        let rule = ProxyRule(
            localId: existingRule?.localId ?? UUID().uuidString,
            ruleID: existingRule?.ruleID,
            name: ruleName.trimmingCharacters(in: .whitespaces),
            processNames: RulePatternValidator.storedForm(
                processNames, separators: RulePatternValidator.programSeparators),
            targetHosts: RulePatternValidator.storedForm(
                targetHosts, separators: RulePatternValidator.hostSeparators, keepRangesTogether: true),
            targetPorts: targetPorts,
            ruleProtocol: selectedProtocol,
            action: selectedAction,
            enabled: existingRule?.enabled ?? true,
            clientMatch: match.isEmpty ? nil : match,
            outboundInterface: RuleInterface.name(outboundInterface) ?? ""
        )
        onCommit(rule)
        dismiss()
    }
}

// The entries of a rule in one column of the table.
//
// The entries are in one line, separated by "; ", and the line is cut off with
// three dots when it is longer than the column.
//
// The three dots are a button: the rule of the cell opens, and a row under it
// shows everything the rule names, in one piece.
//
// The entries of one family have one color, so that the names that belong
// together are found at once. An entry that is named by another rule as
// well carries the number of that rule, so that a name that may be said
// twice is found at once.

// The names of a rule in one column of the table.
//
// The names are in one line, separated by "; ", and the line is cut off with
// three dots when it is longer than the column.
//
// The three dots are a button: the rule opens, and a row under it shows
// everything the rule names.
//
// The names of one family have one color, so that the names that belong
// together are found at once. A name that is named by another rule as well
// carries the number of that rule, so that a name that may be said twice is
// found at once.
struct RuleNamesCell: View {
    let stored: String
    let separators: CharacterSet
    let keepRangesTogether: Bool
    let isHost: Bool
    let families: RuleFamilyIndex
    // the numbers of the rules that name the same thing, for every name of
    // this rule, in the order the names are written
    let overlaps: [[Int]]
    // whether the names are cut off in the column
    let isCutOff: Bool
    // whether the cell shows everything the rule names, or only the first
    // line of it
    let showsEverything: Bool
    // what to do when the three dots are pressed
    let onToggle: (() -> Void)?

    var body: some View {
        if stored.isEmpty {
            Text(L10n.t("Any"))
        } else if showsEverything {
            // Everything the rule names, in one piece: the names are in one
            // line, separated by "; ", and the text goes over as many lines as
            // the column is wide.
            Text(text)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ZStack(alignment: .topTrailing) {
                Text(text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.trailing, RuleEntryText.buttonSpace)
                if isCutOff, let onToggle {
                    Button(action: onToggle) {
                        Image(systemName: "ellipsis")
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.secondary)
                    .help(L10n.t("Show every name of this rule"))
                }
            }
        }
    }

    // The text of the names: every name in the color of its family, and the
    // numbers of the rules that name it as well after it.
    private var text: AttributedString {
        return RuleEntryText.make(entries: entries, families: families,
                                  overlaps: overlaps, isHost: isHost)
    }

    private var entries: [String] {
        return RulePatternValidator
            .entries(stored, separators: separators, keepRangesTogether: keepRangesTogether)
            .map { $0.text }
    }
}

struct RulesDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    
    var rules: [ProxyRule]
    
    init(rules: [ProxyRule]) {
        self.rules = rules
    }
    
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decoder = JSONDecoder()
        rules = try decoder.decode([ProxyRule].self, from: data)
    }
    
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(rules)
        return FileWrapper(regularFileWithContents: data)
    }
}
