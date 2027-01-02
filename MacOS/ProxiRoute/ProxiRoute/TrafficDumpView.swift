import SwiftUI
import AppKit
import Combine

// WP12: the traffic dump card.
//
// Off every time the page is opened: nothing is remembered between runs and
// nothing starts on its own. The window only speaks to the extension over the
// provider channel; when the channel is not open (an ad-hoc signed build, or
// a tunnel that is down) the controls say so and are disabled. Nothing here
// uploads a file or sends traffic anywhere: the export is written where the
// person chooses, through TrafficDumpExport.write (atomic, 0600).
struct TrafficDumpView: View {
    @ObservedObject var viewModel: ProxiRouteViewModel
    @ObservedObject private var loc = LocalizationManager.shared

    @State private var settings = TrafficDumpSettings()
    @State private var status: [String: Any] = [:]
    @State private var note = ""
    @State private var capturing = false
    @State private var exporting = false
    @State private var exportRun: TrafficDumpExportRun?

    // canTerminateFlows is set with the channel: true when the handshake was
    // answered, false when the channel is closed or another build answered.
    private var channelOpen: Bool { viewModel.canTerminateFlows }

    var body: some View {
        SettingsCard(icon: "waveform.badge.magnifyingglass", title: L10n.t("Traffic Dump")) {
            Form {
                Section {
                    if !channelOpen {
                        Text(L10n.t("The provider channel is not available in this build. The traffic dump needs the channel to talk to the extension and is disabled until the tunnel is up and the channel answers."))
                            .font(.caption)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Toggle(L10n.t("Enable traffic dump"), isOn: enabledBinding)
                        .disabled(!channelOpen)
                    Toggle(L10n.t("Capture payload bytes (header only when off)"), isOn: $settings.capturePayload)
                        .disabled(!channelOpen || capturing || !settings.enabled)
                    if settings.capturePayload {
                        Stepper(L10n.f("Payload prefix: %@ bytes", "\(settings.payloadPrefixBytes)"),
                                value: $settings.payloadPrefixBytes,
                                in: TrafficDumpSettings.minPayloadPrefixBytes...TrafficDumpSettings.maxPayloadPrefixBytes,
                                step: 16)
                            .disabled(!channelOpen || capturing || !settings.enabled)
                    }
                    Toggle(L10n.t("Redact host names and addresses in the JSONL export"), isOn: $settings.redactHosts)
                        .disabled(!channelOpen || capturing || !settings.enabled)
                } footer: {
                    Text(L10n.t("The dump is kept in memory only and is never uploaded. Header-only mode records no payload bytes at all; payload capture keeps only the first bytes of each chunk. The JSONL metadata is redacted by default: host names and addresses become stable tokens."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    TextField(L10n.t("Application or bundle id (optional)"), text: optionalFilterBinding(\.process))
                    TextField(L10n.t("Host or address (optional)"), text: optionalFilterBinding(\.host))
                    TextField(L10n.t("Port or range (optional)"), text: optionalFilterBinding(\.port))
                    Picker(L10n.t("Protocol"), selection: transportBinding) {
                        Text(L10n.t("TCP and UDP")).tag("BOTH")
                        Text("TCP").tag("TCP")
                        Text("UDP").tag("UDP")
                    }
                } header: {
                    Text(L10n.t("Filter"))
                } footer: {
                    Text(L10n.t("Empty means every flow. Applications and hosts take comma separated patterns, port takes single ports or ranges such as 80,443,8000-9000. The source address and the rule id can be set through the settings payload."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .disabled(!channelOpen || capturing)

                Section {
                    Stepper(L10n.f("Maximum bytes: %@", "\(settings.maxBytes)"),
                            value: $settings.maxBytes,
                            in: TrafficDumpSettings.minMaxBytes...TrafficDumpSettings.maxMaxBytes,
                            step: 262_144)
                    Stepper(L10n.f("Maximum packets: %@", "\(settings.maxPackets)"),
                            value: $settings.maxPackets,
                            in: TrafficDumpSettings.minMaxPackets...TrafficDumpSettings.maxMaxPackets,
                            step: 100)
                    Stepper(L10n.f("Maximum duration: %@ s", "\(Int(settings.maxDuration))"),
                            value: $settings.maxDuration,
                            in: TrafficDumpSettings.minMaxDuration...TrafficDumpSettings.maxMaxDuration,
                            step: 5)
                } header: {
                    Text(L10n.t("Limits"))
                } footer: {
                    Text(L10n.t("The dump stops by itself when a limit is reached and says it was truncated."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .disabled(!channelOpen || capturing)

                Section {
                    HStack {
                        Button(L10n.t("Start")) { startDump() }
                            .disabled(!channelOpen || capturing)
                        Button(L10n.t("Stop")) { stopDump() }
                            .disabled(!channelOpen || !capturing)
                        Button(L10n.t("Clear")) { clearDump() }
                            .disabled(!channelOpen)
                        Button(L10n.t("Refresh Status")) { refreshStatus() }
                            .disabled(!channelOpen)
                    }
                    HStack {
                        Button(L10n.t("Export PCAP...")) { export(format: TrafficDumpWire.formatPcap) }
                            .disabled(!channelOpen || exporting || packetCount == 0)
                        Button(L10n.t("Export JSONL...")) { export(format: TrafficDumpWire.formatJSONL) }
                            .disabled(!channelOpen || exporting || packetCount == 0)
                    }
                    Text(statusLine)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !note.isEmpty {
                        Text(note)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text(L10n.t("Capture"))
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            // The card is rebuilt each time its page opens: put its settings
            // back and ask the extension what the dump really holds, so a
            // capture that was stopped or reached a limit still shows its
            // counts and can be exported.
            settings = viewModel.trafficDumpSettings
            capturing = viewModel.trafficDumpActive
            if channelOpen {
                refreshStatus()
            }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if capturing && channelOpen {
                refreshStatus()
            }
        }
        // Keep the view model's copy of the settings current, so the settings
        // survive a change of page and the active connections page can read
        // them.
        .onChange(of: settings) { newValue in
            viewModel.trafficDumpSettings = newValue
        }
    }

    // MARK: - bindings

    // The feature switch of the dump: switching it on only enables the
    // feature, and the capture starts when Start is pressed or when a
    // connection is chosen in the active connections table. Switching it off
    // while a capture runs stops the capture and keeps the data for export.
    private var enabledBinding: Binding<Bool> {
        Binding(get: { settings.enabled }, set: { isOn in
            settings.enabled = isOn
            viewModel.trafficDumpSettings = settings
            if isOn {
                if !capturing {
                    note = L10n.t("Traffic capture is enabled. Press Start or choose Capture Traffic in the active connections list to begin.")
                }
            } else if capturing {
                stopDump()
            } else {
                note = ""
            }
        })
    }

    private func optionalFilterBinding(_ keyPath: WritableKeyPath<TrafficDumpFilter, String?>) -> Binding<String> {
        Binding(
            get: { settings.filter[keyPath: keyPath] ?? "" },
            set: { settings.filter[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }

    private var transportBinding: Binding<String> {
        Binding(
            get: { settings.filter.transport ?? "BOTH" },
            set: { settings.filter.transport = $0 == "BOTH" ? nil : $0 }
        )
    }

    // MARK: - what the window shows

    private var packetCount: Int {
        (status["capturedPackets"] as? NSNumber)?.intValue ?? 0
    }

    private var statusLine: String {
        guard !status.isEmpty else { return L10n.t("No dump has been started.") }
        let bytes = (status["capturedBytes"] as? NSNumber)?.intValue ?? 0
        let dropped = (status["droppedPackets"] as? NSNumber)?.intValue ?? 0
        let truncated = status["truncated"] as? Bool ?? false
        let active = status["active"] as? Bool ?? false
        let running = active ? L10n.t("capturing") : L10n.t("stopped")
        let truncation = truncated ? L10n.t("truncated") : L10n.t("not truncated")
        return L10n.f("Status: %@, %@ packet(s), %@ byte(s), %@ dropped, %@",
                      running, "\(packetCount)", "\(bytes)", "\(dropped)", truncation)
    }

    private func applyStatus(_ response: [String: Any]) {
        let wasCapturing = capturing
        status = response
        capturing = response["active"] as? Bool ?? false
        if capturing && !settings.enabled {
            settings.enabled = true
            viewModel.trafficDumpSettings = settings
        }
        if wasCapturing && !capturing {
            note = packetCount > 0
                ? L10n.t("Traffic capture stopped. The captured data can be exported below.")
                : L10n.t("Traffic capture stopped.")
        }
    }

    // MARK: - the messages

    private func startDump() {
        guard channelOpen else {
            note = L10n.t("The provider channel is not available.")
            return
        }
        settings.enabled = true
        viewModel.trafficDumpSettings = settings
        guard let settingsObject = TrafficDumpWire.encodeSettings(settings) else {
            note = L10n.t("The settings could not be encoded.")
            return
        }
        // The switch follows the person's hand at once; the answer of the
        // extension either confirms it or puts it back.
        capturing = true
        let message: [String: Any] = ["action": TrafficDumpWire.startMessage, "settings": settingsObject]
        viewModel.sendTrafficDumpMessage(message) { response in
            guard let response = response, response["status"] as? String == "ok" else {
                self.capturing = false
                self.note = L10n.t("The dump could not be started.")
                return
            }
            self.applyStatus(response)
            self.note = L10n.t("Traffic capture started.")
        }
    }

    private func stopDump() {
        guard channelOpen else {
            note = L10n.t("The provider channel is not available.")
            return
        }
        viewModel.sendTrafficDumpMessage(["action": TrafficDumpWire.stopMessage]) { response in
            guard let response = response, response["status"] as? String == "ok" else {
                self.note = L10n.t("The dump could not be stopped.")
                return
            }
            self.applyStatus(response)
        }
    }

    private func clearDump() {
        viewModel.sendTrafficDumpMessage(["action": TrafficDumpWire.clearMessage]) { response in
            guard let response = response, response["status"] as? String == "ok" else {
                self.note = L10n.t("The dump could not be cleared.")
                return
            }
            self.note = ""
            self.applyStatus(response)
        }
    }

    private func refreshStatus() {
        guard channelOpen else { return }
        let message: [String: Any] = ["action": TrafficDumpWire.getMessage, "format": TrafficDumpWire.formatMeta]
        viewModel.sendTrafficDumpMessage(message) { response in
            guard let response = response, response["status"] as? String == "ok" else { return }
            self.applyStatus(response)
        }
    }

    // MARK: - the export

    private func export(format: String) {
        guard channelOpen else {
            note = L10n.t("The provider channel is not available.")
            return
        }
        let panel = NSSavePanel()
        panel.title = format == TrafficDumpWire.formatPcap ? L10n.t("Export PCAP...") : L10n.t("Export JSONL...")
        panel.nameFieldStringValue = format == TrafficDumpWire.formatPcap
            ? "ProxiRoute-Traffic.pcap" : "ProxiRoute-Traffic.jsonl"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporting = true
        note = L10n.t("Preparing the export...")
        let writer: TrafficDumpExport.Writer
        do {
            writer = try TrafficDumpExport.Writer(destination: url)
        } catch {
            exporting = false
            note = L10n.f("The traffic dump could not be saved: %@", error.localizedDescription)
            return
        }
        let run = TrafficDumpExportRun(format: format, writer: writer,
                                       send: { message, finish in
                                           viewModel.sendTrafficDumpMessage(message, completion: finish)
                                       },
                                       finish: { failure in
                                           self.exporting = false
                                           self.exportRun = nil
                                           self.note = failure ?? L10n.t("The traffic dump was saved.")
                                       })
        exportRun = run
        run.start()
    }
}

// One export, run in the background: every chunk is written to the temporary
// file as it comes and is not kept in memory. The request of the next chunk
// goes back through the main thread, because the provider channel is held by
// the view model there; the file write and the decoding of the base64 are
// done on the private queue.
final class TrafficDumpExportRun {
    private let format: String
    private let writer: TrafficDumpExport.Writer
    private let send: ([String: Any], @escaping ([String: Any]?) -> Void) -> Void
    private let finish: (String?) -> Void
    private let queue = DispatchQueue(label: "com.sdpong.proxiroute.trafficdump.export", qos: .userInitiated)
    private var chunks = 0
    private var cancelled = false

    init(format: String,
         writer: TrafficDumpExport.Writer,
         send: @escaping ([String: Any], @escaping ([String: Any]?) -> Void) -> Void,
         finish: @escaping (String?) -> Void) {
        self.format = format
        self.writer = writer
        self.send = send
        self.finish = finish
    }

    func start() {
        request(offset: 0)
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        writer.cancel()
    }

    private func request(offset: Int) {
        guard !cancelled else { return }
        guard chunks < 20_000 else {
            complete(L10n.t("The export was too large."))
            return
        }
        let message: [String: Any] = [
            "action": TrafficDumpWire.getMessage,
            "format": format,
            "offset": offset,
            "limit": TrafficDumpWire.defaultChunkBytes
        ]
        send(message) { [weak self] response in
            guard let self else { return }
            self.queue.async { self.handle(response, offset: offset) }
        }
    }

    private func handle(_ response: [String: Any]?, offset: Int) {
        guard !cancelled else { return }
        guard let response = response, response["status"] as? String == "ok",
              let encoded = response["dataBase64"] as? String,
              let piece = Data(base64Encoded: encoded) else {
            complete(L10n.t("The traffic dump could not be read from the extension."))
            return
        }
        do {
            try writer.write(piece)
        } catch {
            complete(L10n.f("The traffic dump could not be saved: %@", error.localizedDescription))
            return
        }
        chunks += 1
        if response["done"] as? Bool ?? false {
            do {
                try writer.finish()
                complete(nil)
            } catch {
                complete(L10n.f("The traffic dump could not be saved: %@", error.localizedDescription))
            }
            return
        }
        guard !piece.isEmpty else {
            complete(L10n.t("The traffic dump could not be read from the extension."))
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.request(offset: offset + piece.count)
        }
    }

    private func complete(_ failure: String?) {
        guard !cancelled else { return }
        cancelled = true
        if failure != nil { writer.cancel() }
        DispatchQueue.main.async { [weak self] in
            self?.finish(failure)
        }
    }
}

// WP16: the prompt that comes up when a capture stops by a stopped
// connection or a lost one. It offers the two export formats at once, so the
// data of the stopped capture is not left behind.
struct TrafficDumpExportPromptView: View {
    @ObservedObject var viewModel: ProxiRouteViewModel
    let prompt: ProxiRouteViewModel.TrafficDumpExportPrompt
    @ObservedObject private var loc = LocalizationManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("Traffic capture stopped."))
                .font(.headline)
            Text(L10n.f("Captured %@ packet(s), %@ byte(s). Export the capture now?",
                        "\(prompt.packets)", "\(prompt.bytes)"))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L10n.t("Export PCAP...")) { export(format: TrafficDumpWire.formatPcap) }
                Button(L10n.t("Export JSONL...")) { export(format: TrafficDumpWire.formatJSONL) }
                Spacer()
                Button(L10n.t("Later")) { viewModel.trafficDumpExportPrompt = nil }
            }
        }
        .padding(20)
        .frame(minWidth: 420)
    }

    private func export(format: String) {
        viewModel.trafficDumpExportPrompt = nil
        // The sheet has to be gone before the save panel opens.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            let panel = NSSavePanel()
            panel.title = format == TrafficDumpWire.formatPcap ? L10n.t("Export PCAP...") : L10n.t("Export JSONL...")
            panel.nameFieldStringValue = format == TrafficDumpWire.formatPcap
                ? "ProxiRoute-Traffic.pcap" : "ProxiRoute-Traffic.jsonl"
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            viewModel.exportTrafficDump(format: format, to: url) { failure in
                viewModel.trafficDumpNotice = failure ?? L10n.t("The traffic dump was saved.")
            }
        }
    }
}
