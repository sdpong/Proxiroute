import Foundation
import Darwin

// The target of the Reloc2 relay, or nil when the real location passes
// through unchanged.
struct WLocRelocTarget: Equatable {
    let latitude: Double
    let longitude: Double
    let accuracy: Int
    let randomRadius: Double
}

// The command line and the small HTTP API of the Reloc2 relay.
enum WLocRelocProtocol {

    nonisolated static func arguments(lanIP: String,
                                      proxyPort: Int,
                                      controlPort: Int,
                                      statePath: String) -> [String] {
        return [
            "-addr", "\(lanIP):\(proxyPort)",
            "-ui", "127.0.0.1:\(controlPort)",
            "-state", statePath,
            "-lan-ip", lanIP
        ]
    }

    nonisolated static func healthURL(controlPort: Int) -> URL? {
        guard (1...65535).contains(controlPort) else { return nil }
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = controlPort
        components.path = "/healthz"
        return components.url
    }

    nonisolated static func settingsURL(controlPort: Int, target: WLocRelocTarget?) -> URL? {
        guard (1...65535).contains(controlPort) else { return nil }
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = controlPort
        components.path = "/reloc-settings/save"
        if let target {
            let posix = Locale(identifier: "en_US_POSIX")
            components.queryItems = [
                URLQueryItem(name: "lat",
                             value: String(format: "%.7f", locale: posix, target.latitude)),
                URLQueryItem(name: "lon",
                             value: String(format: "%.7f", locale: posix, target.longitude)),
                URLQueryItem(name: "acc", value: "\(target.accuracy)"),
                URLQueryItem(name: "randomRadius",
                             value: String(format: "%.3f", locale: posix, target.randomRadius))
            ]
        } else {
            components.queryItems = [URLQueryItem(name: "action", value: "clear")]
        }
        return components.url
    }

    nonisolated static func isSuccessResponse(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let success = object["success"] as? Bool else {
            return false
        }
        return success
    }
}

enum WLocRelocState: Equatable {
    case stopped
    case starting
    case running
    case failed(String)
}

// The Reloc2 relay that runs as a child process of the app.
//
// It is a plain user program and does not need the helper. The proxy port is
// given by the WLOC settings, the control port is chosen on the loopback, and
// the state file lives in the application support directory of the app.
@MainActor
final class WLocRelocEngine {

    var logHandler: ((String, String) -> Void)?
    var stateHandler: ((WLocRelocState) -> Void)?

    private(set) var state: WLocRelocState = .stopped
    private(set) var proxyAddress = ""
    private(set) var controlPort = 0

    private var process: Process?
    private var outputPipe: Pipe?
    private var logFileHandle: FileHandle?
    private var healthTask: Task<Void, Never>?
    private var generation = 0
    private var shouldRun = false
    private var restartCount = 0
    private var lastLanIP = ""
    private var lastProxyPort = 0
    private static let maxRestarts = 3

    deinit {
        healthTask?.cancel()
        if let process, process.isRunning {
            process.terminate()
        }
    }

    // The directory of the WLOC runtime files.
    nonisolated static func applicationSupportDirectory() -> URL {
        let fileManager = FileManager.default
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let directory = base
            .appendingPathComponent("ProxiRoute", isDirectory: true)
            .appendingPathComponent("WLoc", isDirectory: true)
        try? fileManager.createDirectory(at: directory,
                                         withIntermediateDirectories: true,
                                         attributes: [.posixPermissions: 0o700])
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        return directory
    }

    // The places where the relay program is looked for, in order.
    nonisolated static func executableCandidates() -> [String] {
        var paths: [String] = []
        if let override = ProcessInfo.processInfo.environment["PROXIROUTE_RELOC_EXECUTABLE"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            paths.append(override)
        }
        paths.append(Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/reloc-revived").path)
        paths.append(applicationSupportDirectory().appendingPathComponent("reloc-revived").path)
        paths.append("/usr/local/bin/reloc-revived")
        paths.append("/opt/homebrew/bin/reloc-revived")
        return paths
    }

    nonisolated static func locateExecutable() -> String? {
        for path in executableCandidates()
        where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    // Chooses a free loopback port for the Reloc2 settings API.
    nonisolated static func chooseControlPort(start: Int = 8464, count: Int = 40) -> Int {
        for port in start..<(start + count) {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(UInt16(port).bigEndian)
            address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            Darwin.close(fd)
            if bound == 0 { return port }
        }
        return start
    }

    func start(lanIP: String, proxyPort: Int) {
        cleanupCurrentProcess(removePID: true)
        shouldRun = true
        restartCount = 0
        lastLanIP = lanIP
        lastProxyPort = proxyPort
        launch(lanIP: lanIP, proxyPort: proxyPort)
    }

    func stop() {
        shouldRun = false
        generation += 1
        cleanupCurrentProcess(removePID: true)
        setState(.stopped)
    }

    // Sends the target to the running relay, or clears it when target is nil.
    func apply(_ target: WLocRelocTarget?) async -> Bool {
        guard state == .running, controlPort > 0,
              let url = WLocRelocProtocol.settingsURL(controlPort: controlPort, target: target) else {
            return false
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 4
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 3
        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ok = code == 200 && WLocRelocProtocol.isSuccessResponse(data)
            if !ok {
                logHandler?("The Reloc2 settings request failed (status \(code))", "ERROR")
            }
            return ok
        } catch {
            logHandler?("The Reloc2 settings request failed: \(error.localizedDescription)", "ERROR")
            return false
        }
    }

    // MARK: - the process

    private func launch(lanIP: String, proxyPort: Int) {
        lastLanIP = lanIP
        lastProxyPort = proxyPort
        guard let executable = WLocRelocEngine.locateExecutable() else {
            logHandler?("The reloc-revived program was not found in the app bundle or on this Mac", "ERROR")
            setState(.failed("The reloc-revived program was not found."))
            return
        }
        let directory = WLocRelocEngine.applicationSupportDirectory()
        let statePath = directory.appendingPathComponent("reloc-state.json").path
        let pidPath = directory.appendingPathComponent("reloc-revived.pid")
        WLocRelocEngine.cleanStaleProcess(pidFile: pidPath)
        let control = WLocRelocEngine.chooseControlPort()
        let arguments = WLocRelocProtocol.arguments(lanIP: lanIP,
                                                     proxyPort: proxyPort,
                                                     controlPort: control,
                                                     statePath: statePath)
        let logPath = directory.appendingPathComponent("reloc-revived.log")
        if !FileManager.default.fileExists(atPath: logPath.path) {
            FileManager.default.createFile(atPath: logPath.path, contents: nil,
                                           attributes: [.posixPermissions: 0o600])
        }
        let logHandle = try? FileHandle(forWritingTo: logPath)
        _ = try? logHandle?.seekToEnd()

        let pipe = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = arguments
        child.currentDirectoryURL = directory
        child.standardOutput = pipe
        child.standardError = pipe

        generation += 1
        let currentGeneration = generation
        child.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.processExited(generation: currentGeneration)
            }
        }

        do {
            try child.run()
        } catch {
            try? logHandle?.close()
            logHandler?("The reloc-revived process could not start: \(error.localizedDescription)", "ERROR")
            setState(.failed(error.localizedDescription))
            return
        }

        process = child
        outputPipe = pipe
        logFileHandle = logHandle
        proxyAddress = "\(lanIP):\(proxyPort)"
        controlPort = control
        try? "\(child.processIdentifier)".write(to: pidPath, atomically: true, encoding: .utf8)
        installLogReader(pipe: pipe, logHandle: logHandle)
        logHandler?("The Reloc2 relay started on \(proxyAddress) (control 127.0.0.1:\(control))", "INFO")
        setState(.starting)
        startHealthPolling(generation: currentGeneration)
    }

    private func installLogReader(pipe: Pipe, logHandle: FileHandle?) {
        let queue = DispatchQueue(label: "com.sdpong.proxiroute.reloc-log")
        var pending = Data()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            queue.async {
                logHandle?.write(chunk)
                pending.append(chunk)
                while let newline = pending.firstIndex(of: 0x0A) {
                    let lineData = pending.subdata(in: pending.startIndex..<newline)
                    pending.removeSubrange(pending.startIndex...newline)
                    let line = String(decoding: lineData, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !line.isEmpty {
                        DispatchQueue.main.async { [weak self] in
                            self?.logHandler?(line, "INFO")
                        }
                    }
                }
            }
        }
    }

    private func startHealthPolling(generation expected: Int) {
        healthTask?.cancel()
        healthTask = Task { [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(6)
            while !Task.isCancelled && Date() < deadline {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if Task.isCancelled || self.generation != expected { return }
                if await self.checkHealth() {
                    if self.generation == expected, let child = self.process, child.isRunning {
                        self.restartCount = 0
                        self.setHealthRunning()
                    }
                    return
                }
            }
            if self.generation == expected {
                self.healthTimedOut(generation: expected)
            }
        }
    }

    private func checkHealth() async -> Bool {
        guard let url = WLocRelocProtocol.healthURL(controlPort: controlPort) else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1
        configuration.timeoutIntervalForResource = 1
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (_, response) = try await session.data(from: url)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    private func setHealthRunning() {
        if state != .running {
            setState(.running)
        }
    }

    private func healthTimedOut(generation expected: Int) {
        guard generation == expected else { return }
        shouldRun = false
        healthTask?.cancel()
        healthTask = nil
        logHandler?("The Reloc2 relay did not become ready in time", "ERROR")
        cleanupCurrentProcess(removePID: true)
        setState(.failed("The Reloc2 relay did not become ready."))
    }

    private func processExited(generation expected: Int) {
        guard generation == expected else { return }
        cleanupCurrentProcess(removePID: true)
        guard shouldRun else {
            setState(.stopped)
            return
        }
        guard restartCount < WLocRelocEngine.maxRestarts else {
            shouldRun = false
            logHandler?("The Reloc2 relay stopped repeatedly", "ERROR")
            setState(.failed("The Reloc2 relay stopped repeatedly."))
            return
        }
        restartCount += 1
        let attempt = restartCount
        logHandler?("The Reloc2 relay exited; restarting (\(attempt)/\(WLocRelocEngine.maxRestarts))", "WARN")
        setState(.starting)
        let lan = lastLanIP
        let port = lastProxyPort
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, self.shouldRun, self.generation == expected else { return }
            self.launch(lanIP: lan, proxyPort: port)
        }
    }

    private func cleanupCurrentProcess(removePID: Bool) {
        healthTask?.cancel()
        healthTask = nil
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        if let child = process {
            process = nil
            child.terminationHandler = nil
            if child.isRunning {
                child.terminate()
                let pid = child.processIdentifier
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) {
                    if kill(pid, 0) == 0 {
                        kill(pid, SIGKILL)
                    }
                }
            }
        }
        try? outputPipe?.fileHandleForReading.close()
        outputPipe = nil
        try? logFileHandle?.close()
        logFileHandle = nil
        if removePID {
            let directory = WLocRelocEngine.applicationSupportDirectory()
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("reloc-revived.pid"))
        }
    }

    private func setState(_ newState: WLocRelocState) {
        state = newState
        stateHandler?(newState)
    }

    // Kills a relay left behind by a previous run of the app.
    nonisolated static func cleanStaleProcess(pidFile: URL) {
        let fileManager = FileManager.default
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 1 else {
            try? fileManager.removeItem(at: pidFile)
            return
        }
        if kill(pid, 0) == 0, processCommand(pid: pid)?.contains("reloc-revived") == true {
            kill(pid, SIGTERM)
            usleep(200_000)
            if kill(pid, 0) == 0 {
                kill(pid, SIGKILL)
            }
        }
        try? fileManager.removeItem(at: pidFile)
    }

    nonisolated private static func processCommand(pid: pid_t) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-p", "\(pid)", "-o", "command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
