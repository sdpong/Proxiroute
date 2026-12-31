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

// The command line and the state file of the Reloc2 relay.
//
// Reloc2 runs with its UI/control listener disabled (-ui ""); the target is
// handed over through its -state file and the relay reloads it when the
// process is started.
enum WLocRelocProtocol {

    nonisolated static func arguments(lanIP: String,
                                      proxyPort: Int,
                                      statePath: String) -> [String] {
        return [
            "-addr", "\(lanIP):\(proxyPort)",
            "-ui", "",
            "-state", statePath,
            "-lan-ip", lanIP
        ]
    }

    // The JSON body of the Reloc2 state file. An empty object is the
    // passthrough mode of the relay.
    nonisolated static func stateData(for target: WLocRelocTarget?) -> Data? {
        var object: [String: Any] = [:]
        if let target {
            object["longitude"] = target.longitude
            object["latitude"] = target.latitude
            object["accuracy"] = target.accuracy
            object["randomRadius"] = target.randomRadius
        }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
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
// given by the WLOC settings, no control listener is opened, and the state
// file lives in the application support directory of the app.
@MainActor
final class WLocRelocEngine {

    var logHandler: ((String, String) -> Void)?
    var stateHandler: ((WLocRelocState) -> Void)?

    private(set) var state: WLocRelocState = .stopped
    private(set) var proxyAddress = ""

    private var process: Process?
    private var outputPipe: Pipe?
    private var logFileHandle: FileHandle?
    private var readyTask: Task<Void, Never>?
    private var generation = 0
    private var shouldRun = false
    private var restartCount = 0
    private var lastLanIP = ""
    private var lastProxyPort = 0
    private var currentTarget: WLocRelocTarget?
    private var hasCurrentTarget = false
    private static let maxRestarts = 3

    deinit {
        readyTask?.cancel()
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

    nonisolated static func statePath() -> String {
        return applicationSupportDirectory().appendingPathComponent("reloc-state.json").path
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

    func start(lanIP: String, proxyPort: Int, target: WLocRelocTarget?) {
        cleanupCurrentProcess(removePID: true)
        shouldRun = true
        restartCount = 0
        lastLanIP = lanIP
        lastProxyPort = proxyPort
        guard writeState(target) else {
            shouldRun = false
            logHandler?("The Reloc2 state file could not be written", "ERROR")
            setState(.failed("The Reloc2 state file could not be written."))
            return
        }
        currentTarget = target
        hasCurrentTarget = true
        launch(lanIP: lanIP, proxyPort: proxyPort)
    }

    func stop() {
        shouldRun = false
        generation += 1
        cleanupCurrentProcess(removePID: true)
        setState(.stopped)
    }

    // Writes the target file. When the relay is running or starting, it is
    // restarted so Reloc2 reads the new state at startup.
    @discardableResult
    func updateTarget(_ target: WLocRelocTarget?) -> Bool {
        if hasCurrentTarget, currentTarget == target { return true }
        guard writeState(target) else {
            logHandler?("The Reloc2 state file could not be written", "ERROR")
            return false
        }
        currentTarget = target
        hasCurrentTarget = true
        guard shouldRun, !lastLanIP.isEmpty else { return true }
        let active: Bool
        switch state {
        case .starting, .running:
            active = true
        case .stopped, .failed:
            active = false
        }
        if active {
            cleanupCurrentProcess(removePID: false)
            launch(lanIP: lastLanIP, proxyPort: lastProxyPort)
        }
        return true
    }

    private func writeState(_ target: WLocRelocTarget?) -> Bool {
        guard let data = WLocRelocProtocol.stateData(for: target) else { return false }
        let url = URL(fileURLWithPath: WLocRelocEngine.statePath())
        do {
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                   ofItemAtPath: url.path)
            return true
        } catch {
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
        let arguments = WLocRelocProtocol.arguments(lanIP: lanIP,
                                                     proxyPort: proxyPort,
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
        try? "\(child.processIdentifier)".write(to: pidPath, atomically: true, encoding: .utf8)
        installLogReader(pipe: pipe, logHandle: logHandle)
        logHandler?("The Reloc2 relay process started on \(proxyAddress)", "INFO")
        setState(.starting)
        startReadyPolling(generation: currentGeneration)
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

    private func startReadyPolling(generation expected: Int) {
        readyTask?.cancel()
        readyTask = Task { [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(6)
            while !Task.isCancelled && Date() < deadline {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if Task.isCancelled || self.generation != expected { return }
                if WLocRelocEngine.isListening(host: self.lastLanIP, port: self.lastProxyPort),
                   let child = self.process, child.isRunning {
                    self.restartCount = 0
                    self.setHealthRunning()
                    return
                }
            }
            if self.generation == expected {
                self.healthTimedOut(generation: expected)
            }
        }
    }

    // Checks whether the relay listens on its proxy port. No control port or
    // health endpoint is opened by the relay.
    nonisolated static func isListening(host: String, port: Int,
                                        timeout: TimeInterval = 0.4) -> Bool {
        guard (1...65535).contains(port) else { return false }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                connect(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&descriptor, 1, SocketTimeout.milliseconds(timeout))
        guard ready > 0 else { return false }
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 else { return false }
        return error == 0
    }

    private func setHealthRunning() {
        if state != .running {
            setState(.running)
        }
    }

    private func healthTimedOut(generation expected: Int) {
        guard generation == expected else { return }
        shouldRun = false
        readyTask?.cancel()
        readyTask = nil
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
        readyTask?.cancel()
        readyTask = nil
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
