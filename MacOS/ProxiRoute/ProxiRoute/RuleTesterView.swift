import SwiftUI

// WP04a: the window that tests a rule against one flow.
//
// It reads the rules of the preferences, the settings above them and the
// proxies and the chains, and asks RuleDryRun what would happen to the flow
// that was typed in. Nothing is written and no traffic is sent.
struct RuleTesterView: View {
    // the language of the app: the strings are read through it, so a change of
    // the language redraws the window
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var bundleId = ""
    @State private var processName = ""
    @State private var processPath = ""
    @State private var host = ""
    @State private var address = ""
    @State private var portText = "443"
    @State private var transportRaw = "TCP"
    @State private var hasProgramIdentity = true
    @State private var clientAddress = ""
    @State private var clientMAC = ""
    @State private var rules: [RuleDryRunRule] = []
    @State private var proxies: [ProxyEndpoint] = []
    @State private var chains: [String: [String]] = [:]
    @State private var settings = RouteSettings()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            inputs
            Divider()
            result
            Spacer(minLength: 0)
        }
        .padding()
        .frame(minWidth: 720, minHeight: 520)
        .onAppear { reload() }
    }

    private var header: some View {
        HStack {
            Text(L10n.t("Rule Tester"))
                .font(.title2)
                .fontWeight(.semibold)
            Spacer()
            Button(L10n.t("Reload Rules")) { reload() }
            Button(L10n.t("Close")) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    private var inputs: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(L10n.t("Bundle ID"), text: $bundleId)
                TextField(L10n.t("Process Name"), text: $processName)
            }
            HStack {
                TextField(L10n.t("Process Path"), text: $processPath)
                TextField(L10n.t("Host or IP"), text: $host)
            }
            HStack {
                TextField(L10n.t("Resolved IP (optional)"), text: $address)
                TextField(L10n.t("Port"), text: $portText)
                    .frame(width: 80)
                Picker(L10n.t("Protocol"), selection: $transportRaw) {
                    Text("TCP").tag("TCP")
                    Text("UDP").tag("UDP")
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }
            Toggle(L10n.t("Traffic has a program identity"), isOn: $hasProgramIdentity)
            HStack {
                TextField(L10n.t("Client IP (optional)"), text: $clientAddress)
                TextField(L10n.t("Client MAC (optional)"), text: $clientMAC)
            }
            .disabled(hasProgramIdentity)
            Text(L10n.f("Loaded rules: %@", "\(rules.count)"))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder
    private var result: some View {
        if let parsedPort = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
           (0...65535).contains(parsedPort) {
            let input = RuleDryRunInput(
                bundleId: bundleId.trimmingCharacters(in: .whitespacesAndNewlines),
                processName: processName.isEmpty ? nil : processName,
                processPath: processPath.isEmpty ? nil : processPath,
                host: host,
                address: address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : address,
                port: parsedPort,
                transport: transportRaw == "UDP" ? .udp : .tcp,
                hasProgramIdentity: hasProgramIdentity,
                clientAddress: clientAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : clientAddress,
                clientMAC: clientMAC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : clientMAC)
            let outcome = RuleDryRun.evaluate(input: input, rules: rules, settings: settings,
                                              proxies: proxies, chains: chains)
            outcomeText(outcome)
        } else {
            Text(L10n.t("Enter a port from 0 to 65535."))
                .foregroundColor(.red)
        }
    }

    @ViewBuilder
    private func outcomeText(_ outcome: RuleDryRunResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let index = outcome.matchedIndex, index < rules.count {
                let rule = rules[index]
                Text(L10n.f("Matched rule #%@: %@", "\(index + 1)", outcome.matchedRuleName ?? ""))
                    .font(.headline)
                if let ruleId = outcome.matchedRuleID {
                    Text(L10n.f("Rule ID: %@", ruleId))
                }
                if let action = outcome.matchedAction {
                    Text(L10n.f("Rule action: %@", action))
                }
                Text(L10n.f("Programs: %@  Hosts: %@  Ports: %@  Protocol: %@",
                            rule.processNames, rule.targetHosts, rule.targetPorts, rule.protocolMode))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(L10n.f("Matched by: %@", outcome.matchedOn.map { reasonLabel($0) }.joined(separator: ", ")))
            } else {
                Text(L10n.t("No rule matched"))
                    .font(.headline)
            }
            Text(L10n.f("Final action: %@", outcome.finalAction))
                .font(.title3)
                .fontWeight(.semibold)
            if let outboundInterface = outcome.outboundInterface {
                Text(L10n.f("Outbound interface: %@", outboundInterface))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Text(L10n.f("Reason: %@", reasonLabel(outcome.reason)))
            if let defaultReason = outcome.defaultReason {
                Text(L10n.f("Default action: %@", reasonLabel(defaultReason)))
            }
            if outcome.isDefault {
                Text(L10n.t("The final action comes from the default, not from a rule."))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if let chainId = outcome.chainId {
                Text(L10n.f("Chain %@: %@", chainId, outcome.chainHops.joined(separator: " -> ")))
            }
            if outcome.udpFallback {
                Text(L10n.t("The UDP traffic follows the TCP rule of the program."))
                    .font(.caption)
            }
            if !outcome.skippedDisabled.isEmpty {
                Text(L10n.f("Disabled rules skipped: %@",
                            outcome.skippedDisabled.map { "#\($0 + 1)" }.joined(separator: ", ")))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if !outcome.skippedNoProgram.isEmpty {
                Text(L10n.f("Rules naming a program skipped (no program identity): %@",
                            outcome.skippedNoProgram.map { "#\($0 + 1)" }.joined(separator: ", ")))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if let note = outcome.note {
                Text(note)
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
        .textSelection(.enabled)
    }

    private func reasonLabel(_ reason: RuleDryRunReason) -> String {
        switch reason {
        case .matchedProcess: return L10n.t("Matched process")
        case .matchedHost: return L10n.t("Matched host")
        case .matchedIP: return L10n.t("Matched IP")
        case .matchedPort: return L10n.t("Matched port")
        case .matchedAll: return L10n.t("Matched all conditions")
        case .disabled: return L10n.t("Disabled rule skipped")
        case .noMatch: return L10n.t("No matching rule")
        case .defaultGlobal: return L10n.t("Global mode default")
        case .defaultDirect: return L10n.t("Direct default")
        case .noProgramRuleSkipped: return L10n.t("Program rule skipped (no program identity)")
        }
    }

    private func reload() {
        rules = RuleDryRunStore.rules(in: .standard)
        proxies = RuleDryRunStore.proxies(in: .standard)
        chains = RuleDryRunStore.chains(in: .standard)
        settings = RouteSettings.load()
    }
}
