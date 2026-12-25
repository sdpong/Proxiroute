import SwiftUI

// The proxy chains: the proxies a connection walks through, in order.
//
// A chain lets a rule send its traffic through several proxies one after the
// other, which is what Proxifier calls a proxy chain.
struct ProxyChainsView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var showAddChain = false
    @State private var editingChain: ProxyChain?
    @State private var deletingChain: ProxyChain?
    @State private var testingChain: ProxyChain?
    @State private var affectedRulesCount = 0

    var body: some View {
        VStack(spacing: 0) {
            headerView
            Divider()
            listContent
            Divider()
            footerButtons
        }
        .frame(minWidth: 720, idealWidth: 720, maxWidth: .infinity, minHeight: 420, idealHeight: 460, maxHeight: .infinity)
        .alert(L10n.t("Delete Chain?"), isPresented: Binding(
            get: { deletingChain != nil },
            set: { if !$0 { deletingChain = nil } }
        )) {
            Button(L10n.t("Delete"), role: .destructive) {
                if let c = deletingChain { viewModel.removeChain(c) }
                deletingChain = nil
            }
            Button(L10n.t("Cancel"), role: .cancel) { deletingChain = nil }
        } message: {
            if affectedRulesCount > 0 {
                Text(L10n.f("%@ rule(s) use this chain and will be set to Direct.", "\(affectedRulesCount)"))
            } else {
                Text(L10n.t("This chain will be permanently removed."))
            }
        }
        .sheet(isPresented: $showAddChain) {
            ProxyChainEditorView(viewModel: viewModel, existing: nil)
        }
        .sheet(item: $editingChain) { chain in
            ProxyChainEditorView(viewModel: viewModel, existing: chain)
        }
        .sheet(item: $testingChain) { chain in
            ProxyChainTesterView(chain: chain, hops: hopConfigs(of: chain))
        }
    }

    private var headerView: some View {
        HStack {
            Image(systemName: "link")
                .font(.title2)
                .foregroundColor(.accentColor)
            Text(L10n.t("Proxy Chains"))
                .font(.title2)
                .fontWeight(.semibold)
            Spacer()
            Button(action: { showAddChain = true }) {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                    Text(L10n.t("Add"))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .background(Color(NSColor.controlBackgroundColor))
    }

    @ViewBuilder
    private var listContent: some View {
        if viewModel.chains.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "link.circle")
                    .font(.system(size: 40))
                    .foregroundColor(.secondary)
                Text(L10n.t("No proxy chains yet."))
                    .font(.headline)
                Text(L10n.t("A chain sends a rule's traffic through several proxies, one after the other. Add one, then pick it as the action of a rule."))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(viewModel.chains) { chain in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(chain.displayName)
                                .font(.body)
                                .fontWeight(.medium)
                            Text("\(proxySummary(chain)) · \(policySummary(chain))")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer()
                        if !chain.problems(proxyTypes: viewModel.proxyTypesById).isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                                .help(chain.problems(proxyTypes: viewModel.proxyTypesById).joined(separator: " "))
                        }
                        if !downHops(of: chain).isEmpty {
                            Image(systemName: "wifi.exclamationmark")
                                .foregroundColor(.red)
                                .help(L10n.t("Does not answer: ") + downHops(of: chain).joined(separator: ", "))
                        }
                        Button(action: { testingChain = chain }) {
                            Image(systemName: "bolt.horizontal")
                        }
                        .buttonStyle(.borderless)
                        .help(L10n.t("Test the chain"))
                        Button(action: { editingChain = chain }) {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        Button(action: {
                            affectedRulesCount = viewModel.rulesUsingChain(id: chain.id)
                            deletingChain = chain
                        }) {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var footerButtons: some View {
        HStack {
            Text(L10n.t("A rule that uses a chain sends its traffic through every proxy of the chain, in order."))
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Button(L10n.t("Done")) { dismiss() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }

    // The proxies of a chain, in the order the chain walks through them.
    private func hopConfigs(of chain: ProxyChain) -> [ProxiRouteViewModel.ProxyConfig] {
        return chain.proxyIds.compactMap { id in
            viewModel.proxyConfigs.first { $0.id == id }
        }
    }

    // The hops of a chain the extension found to be down.
    private func downHops(of chain: ProxyChain) -> [String] {
        return hopConfigs(of: chain).compactMap { config in
            // the key is the id of the proxy: the extension does not write the
            // address of a remote proxy down
            if viewModel.chainHealth["the proxy \(config.id)"] == false {
                return "\(config.type.uppercased()) \(config.host):\(config.port)"
            }
            return nil
        }
    }

    private func proxySummary(_ chain: ProxyChain) -> String {
        let names = chain.proxyIds.compactMap { id -> String? in
            guard let config = viewModel.proxyConfigs.first(where: { $0.id == id }) else { return nil }
            return hopName(config)
        }
        return names.isEmpty ? L10n.t("No proxy in this chain") : names.joined(separator: " -> ")
    }

    // WP10b: a hop with the authentication method and the custom label of its
    // proxy, so the chain list shows how each hop authenticates.
    private func hopName(_ config: ProxiRouteViewModel.ProxyConfig) -> String {
        var text = config.displayName
        if let auth = config.auth {
            text += " [\(auth.method.rawValue)]"
        }
        if let label = config.authLabel, !label.isEmpty {
            text += " (\(label))"
        }
        return text
    }

    // What the chain does with its hops, as the list shows it.
    private func policySummary(_ chain: ProxyChain) -> String {
        let policy = chain.policy ?? ChainPolicy()
        if policy.strategy == .loadbalance, policy.sticky != .none {
            return "\(policy.strategyTitle) · \(policy.stickyTitle)"
        }
        return policy.strategyTitle
    }
}

// The chain editor: the name and the ordered list of proxies.
struct ProxyChainEditorView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var viewModel: ProxiRouteViewModel
    var existing: ProxyChain?

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var proxyIds: [String]
    // how the chain chooses its way out
    @State private var policy: ChainPolicy
    // the probe interval and timeout as they are typed; empty is the default
    @State private var probeIntervalText: String
    @State private var probeTimeoutText: String
    @State private var pickerChoice: String = ""
    @State private var validationError: String = ""

    private var isEditMode: Bool { existing != nil }

    init(viewModel: ProxiRouteViewModel, existing: ProxyChain? = nil) {
        self.viewModel = viewModel
        self.existing = existing
        let initialPolicy = existing?.policy ?? ChainPolicy()
        _name = State(initialValue: existing?.name ?? "")
        _proxyIds = State(initialValue: existing?.proxyIds ?? [])
        _policy = State(initialValue: initialPolicy)
        _probeIntervalText = State(initialValue: ProxyChainEditorView.secondsText(initialPolicy.probeInterval))
        _probeTimeoutText = State(initialValue: ProxyChainEditorView.secondsText(initialPolicy.probeTimeout))
    }

    // A time in seconds as it is written in a field: empty for the default.
    private static func secondsText(_ value: TimeInterval?) -> String {
        guard let value else { return "" }
        return value == value.rounded() ? String(Int(value)) : String(value)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "link")
                    .font(.title2)
                    .foregroundColor(.accentColor)
                Text(isEditMode ? L10n.t("Edit Chain") : L10n.t("Add Chain"))
                    .font(.title2)
                    .fontWeight(.semibold)
                Spacer()
            }
            .padding()
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("Name")).fontWeight(.medium)
                        TextField(L10n.t("Optional, e.g. Home via work"), text: $name)
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(.vertical, 8)
                }

                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.t("Strategy")).fontWeight(.medium)
                        Picker(L10n.t("Strategy"), selection: $policy.strategy) {
                            ForEach(ChainPolicy.Strategy.allCases, id: \.rawValue) { strategy in
                                Text(strategy.title).tag(strategy)
                            }
                        }
                        .labelsHidden()
                        Text(L10n.t("Ordered chain: the proxies are walked one after the other. Failover picks the first proxy that answers, and load balancing shares the connections between the proxies that answer."))
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Text(L10n.t("Sticky")).fontWeight(.medium)
                        Picker(L10n.t("Sticky"), selection: $policy.sticky) {
                            ForEach(ChainPolicy.Sticky.allCases, id: \.rawValue) { sticky in
                                Text(sticky.title).tag(sticky)
                            }
                        }
                        .labelsHidden()
                        .disabled(policy.strategy != .loadbalance)
                        Text(L10n.t("With load balancing, a sticky choice keeps the same process or the same destination on the same proxy while it answers."))
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Text(L10n.t("When every proxy is unreachable")).fontWeight(.medium)
                        Picker(L10n.t("When every proxy is unreachable"), selection: $policy.onAllUnhealthy) {
                            ForEach(ChainPolicy.UnhealthyFallback.allCases, id: \.rawValue) { fallback in
                                Text(fallback.title).tag(fallback)
                            }
                        }
                        .labelsHidden()

                        HStack(spacing: 10) {
                            Text(L10n.t("Probe interval (seconds)")).fontWeight(.medium)
                            TextField(L10n.t("Default: 600"), text: $probeIntervalText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 90)
                            Text(L10n.t("Probe timeout (seconds)")).fontWeight(.medium)
                            TextField(L10n.t("Default: 8"), text: $probeTimeoutText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 70)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("Proxies, in order")).fontWeight(.medium)
                        Text(L10n.t("The first proxy is asked to open a tunnel to the second one, and so on. The last proxy is the one that reaches the destination."))
                            .font(.caption)
                            .foregroundColor(.secondary)

                        if proxyIds.isEmpty {
                            Text(L10n.t("No proxy in this chain yet."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .padding(.vertical, 6)
                        }

                        ForEach(Array(proxyIds.enumerated()), id: \.offset) { index, id in
                            HStack(spacing: 8) {
                                Text("\(index + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                                    .frame(width: 20, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(proxyName(id))
                                        .font(.body)
                                    if policy.strategy == .loadbalance {
                                        Stepper(L10n.f("Weight: %@", "\(policy.weight(forProxyId: id))"),
                                                value: weightBinding(id), in: 1...20)
                                            .font(.caption)
                                            .controlSize(.small)
                                    }
                                }
                                Spacer()
                                if let alive = health(of: id) {
                                    HStack(spacing: 4) {
                                        Image(systemName: alive ? "checkmark.circle.fill" : "xmark.circle.fill")
                                            .foregroundColor(alive ? .green : .red)
                                        if let ms = viewModel.chainHealthLatency["the proxy \(id)"] {
                                            Text(L10n.f("%@ ms", "\(Int(ms.rounded()))"))
                                                .font(.caption.monospacedDigit())
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .help(healthHelp(of: id, alive: alive))
                                }
                                Button {
                                    move(index, to: index - 1)
                                } label: {
                                    Image(systemName: "chevron.up")
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == 0)
                                Button {
                                    move(index, to: index + 1)
                                } label: {
                                    Image(systemName: "chevron.down")
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == proxyIds.count - 1)
                                Button {
                                    proxyIds.remove(at: index)
                                    validate()
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                            }
                        }

                        HStack(spacing: 8) {
                            Picker("", selection: $pickerChoice) {
                                Text(L10n.t("Add a proxy...")).tag("")
                                ForEach(viewModel.proxyConfigs) { config in
                                    Text(config.displayName).tag(config.id)
                                }
                            }
                            .pickerStyle(.menu)
                            Button(L10n.t("Add")) {
                                addPicked()
                            }
                            .disabled(pickerChoice.isEmpty)
                        }
                        .padding(.top, 4)
                    }
                    .padding(.vertical, 4)

                    if !validationError.isEmpty {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                            Text(validationError).font(.caption).foregroundColor(.orange)
                        }
                        .padding(.top, 4)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack(spacing: 12) {
                Button(L10n.t("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.t("Save")) { save(); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .frame(minWidth: 560, idealWidth: 560, maxWidth: .infinity, minHeight: 460, idealHeight: 500, maxHeight: .infinity)
        .onAppear(perform: validate)
    }

    private func proxyName(_ id: String) -> String {
        return viewModel.proxyConfigs.first { $0.id == id }?.displayName ?? "a proxy that no longer exists"
    }

    // What the extension last heard about a proxy: nil when it has not heard
    // anything yet.
    private func health(of id: String) -> Bool? {
        // the key is the id of the proxy: the extension does not write the
        // address of a remote proxy down
        return viewModel.chainHealth["the proxy \(id)"]
    }

    // The health of a hop in words, with how long its last probe took and
    // when it was, when the extension has said.
    private func healthHelp(of id: String, alive: Bool) -> String {
        let key = "the proxy \(id)"
        var parts: [String] = [alive ? L10n.t("The proxy answers") : L10n.t("The proxy does not answer, the chain is walked without it")]
        if let ms = viewModel.chainHealthLatency[key] {
            parts.append(L10n.f("Latency: %@ ms", "\(Int(ms.rounded()))"))
        }
        if let at = viewModel.chainHealthProbedAt[key] {
            let formatter = DateFormatter()
            formatter.timeStyle = .medium
            formatter.dateStyle = .none
            parts.append(L10n.f("Last probe: %@", formatter.string(from: at)))
        }
        return parts.joined(separator: " · ")
    }

    // The weight of a hop in the rotation of load balancing.
    private func weightBinding(_ id: String) -> Binding<Int> {
        Binding(get: { policy.weight(forProxyId: id) },
                set: { policy.weights[id] = max(1, $0) })
    }

    private func addPicked() {
        guard !pickerChoice.isEmpty else { return }
        proxyIds.append(pickerChoice)
        pickerChoice = ""
        validate()
    }

    private func move(_ index: Int, to target: Int) {
        guard target >= 0, target < proxyIds.count else { return }
        let item = proxyIds.remove(at: index)
        proxyIds.insert(item, at: target)
        validate()
    }

    private func validate() {
        // only the contents matter here, the id does not
        let problems = ProxyChain(name: name, proxyIds: proxyIds)
            .problems(proxyTypes: viewModel.proxyTypesById)
        validationError = problems.joined(separator: " ")
    }

    private func save() {
        var saved = policy
        // only the weights of the proxies that are still in the chain are kept
        saved.weights = saved.weights.filter { proxyIds.contains($0.key) }
        let intervalText = probeIntervalText.trimmingCharacters(in: .whitespaces)
        saved.probeInterval = intervalText.isEmpty ? nil : Double(intervalText).flatMap { $0 > 0 ? $0 : nil }
        let timeoutText = probeTimeoutText.trimmingCharacters(in: .whitespaces)
        saved.probeTimeout = timeoutText.isEmpty ? nil : Double(timeoutText).flatMap { $0 > 0 ? $0 : nil }
        // a chain that had no policy and was left as the ordered chain keeps
        // having none, so the shape of an old chain is unchanged
        let storedPolicy: ChainPolicy? = (existing?.policy == nil && saved == ChainPolicy()) ? nil : saved
        let chain = ProxyChain(id: existing?.id ?? UUID().uuidString,
                               name: name.trimmingCharacters(in: .whitespaces),
                               proxyIds: proxyIds,
                               policy: storedPolicy)
        if existing != nil {
            viewModel.updateChain(chain)
        } else {
            viewModel.addChain(chain)
        }
    }
}
