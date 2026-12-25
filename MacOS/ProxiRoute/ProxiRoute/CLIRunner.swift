import Foundation
import AppKit
import NetworkExtension
import SystemExtensions

// the command line mode of the app: the same executable as the GUI, started with options
// (see main.swift). it does what the GUI does to get traffic redirected, without a window:
// activate the system extension, set up the tunnel, send the profile, and clean up on exit.
enum CLI {
    static let bundleIdentifier = "com.sdpong.ProxiRoute"
    static let extensionIdentifier = NetworkConfigOwner.extensionIdentifier
    static let maxProfileBytes = 4 * 1024 * 1024
    static var runner: CLIRunner?
    private static var lockDescriptor: Int32 = -1
    private static var outputClosed = false

    // prints a line. when the reader of our output went away (piped into `head`, closed
    // terminal) we stop cleanly instead of dying on SIGPIPE with the rules still active
    static func say(_ text: String) {
        guard !outputClosed else { return }
        if fputs(text + "\n", stdout) == EOF || fflush(stdout) != 0 {
            outputClosed = true
            runner?.stopFromOutside(reason: nil)
        }
    }

    static func warn(_ text: String) {
        FileHandle.standardError.write(Data(("warning: " + text + "\n").utf8))
    }

    static func fail(_ text: String, code: Int32 = CLIText.ExitCode.failure.rawValue) -> Never {
        FileHandle.standardError.write(Data(("ERROR: " + CLIText.lines(text) + "\n").utf8))
        exit(code)
    }

    // Prints what the system extension writes, and keeps printing the new lines.
    //
    // The extension writes its decisions to the unified log. Reading them back
    // needs a build that is not sandboxed: logd does not serve the system scope
    // to a sandboxed process, and the /usr/bin/log tool refuses to run in one
    // at all ("Cannot run while sandboxed").
    private static func followExtensionLog() -> Never {
        say("Reading what the system extension writes (\(ExtensionLogReader.subsystem)). Press Ctrl+C to stop.")
        say("")
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")

        // the minute before, so a run that starts while traffic is flowing
        // shows something, and then the tool follows the log as it grows
        UnifiedLogBacklog.read(seconds: 60) { lines in
            for line in lines {
                // the lines about the traffic of the flows are the bookkeeping of the app and
                // the extension, not something to read: they come every second
                guard line.flowEvent == nil, line.proxyTotals == nil else { continue }
                say("[\(formatter.string(from: line.date))] \(CLIText.safe(line.text))")
            }
            let tail = UnifiedLogTail()
            tail.onLines = { lines in
                for line in lines {
                    // the lines about the traffic of the flows are the bookkeeping of the app
                    // and the extension, not something to read: they come every second
                    guard line.flowEvent == nil, line.proxyTotals == nil else { continue }
                    say("[\(formatter.string(from: line.date))] \(CLIText.safe(line.text))")
                }
            }
            tail.onFailure = { reason in
                CLI.warn(ExtensionLogReader.unreadableReason(reason))
            }
            tail.start()
        }
        // the tail runs until the process is stopped
        dispatchMain()
    }

    // WP03: the read-only diagnosis of the command line.
    //
    // It collects the same facts the app reads - the extension, the helper,
    // the DNS proxy entry, the local listener, the active profile check, the
    // signature and the update channel - turns them into checks, and writes
    // the redacted bundle to the path given, or to standard output when no
    // path is given. The exit code is 0 when no check is an error and 1 when
    // there is at least one. Nothing here writes a preference or touches the
    // system: the only write is the bundle file the caller named.
    private static func runDoctor(path: String?, json: Bool) -> Never {
        var facts = DiagnosticsFacts()
        facts.appVersion = version()
        facts.appBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        facts.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        facts.launchOrigin = "by the command line"
        facts.developerSigned = ExtensionDiagnosis.hasDeveloperSignature()
        facts.sharedContainerReachable = ExtensionDiagnosis.sharedContainerReachable()
        facts.unifiedLogReadable = ExtensionLogReader.canRead()

        if let info = readInstalledExtension() {
            facts.extensionInstalled = info.recordCount > 0
            if info.recordCount == 0 {
                facts.extensionApproved = false
            } else if info.isCurrent {
                facts.extensionApproved = true
            }
            facts.extensionVersion = info.installedVersion
            facts.bundledExtensionVersion = info.thisBuildVersion ?? InstalledExtension.bundledExtensionVersion()
            facts.staleExtensionRecords = info.hasStaleRecord ? max(1, info.recordCount - 1) : 0
        }

        let helper = GatewayInstaller.state()
        facts.helperInstalled = helper != .notInstalled
        facts.helperRunning = helper == .running
        facts.gatewayEnabled = CLIProfileLoader.appReader("gatewayEnabled") as? Bool ?? false

        let settings = LocalProxySettings.load()
        let storedMode = CLIProfileLoader.appReader(RuntimeModeStore.storageKey) as? String
        let mode: RuntimeMode
        if let raw = storedMode, let known = RuntimeMode(rawValue: raw) {
            mode = known
        } else if storedMode == "off" {
            mode = .local
        } else if storedMode == "route" {
            mode = .gateway
        } else {
            mode = settings.enabled ? .server : .local
        }
        facts.runtimeMode = mode.rawValue
        let serverOn = settings.enabled || mode == .server
        facts.localProxyServerEnabled = serverOn
        if serverOn {
            let owner = PortOwner.listener(ofPort: settings.port)
            facts.localProxyPortInUse = owner != nil && !(owner?.contains("ProxiRoute") ?? false)
        } else {
            facts.localProxyPortInUse = false
        }

        facts.dnsEntry = readDNSProxyEntryState()

        let (names, active) = CLIProfileLoader.savedNames(read: CLIProfileLoader.appReader)
        if let active = active, names.contains(active),
           let profile = try? CLIProfileLoader.saved(named: active, read: CLIProfileLoader.appReader) {
            facts.profileReadable = true
            facts.dnsProxyEnabled = profile.dnsEnabled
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

        // UpdateService fetches its manifest over HTTPS; the doctor does not
        // make a network request, so only the scheme is stated here.
        facts.updateChannelSecure = true

        let report = DiagnosticsDoctor.evaluate(facts)
        let hasErrors = report.summary.error > 0
        if let target = path {
            let expanded = (target as NSString).expandingTildeInPath
            do {
                try DiagnosticsBundle.write(report: report, to: URL(fileURLWithPath: expanded))
            } catch {
                if json {
                    say(CLIControl.jsonLine(CLIErrorReport(code: "doctor_write_failed",
                                                           error: "Could not write the diagnostics to \(target): \(error.localizedDescription)")))
                    exit(CLIText.ExitCode.failure.rawValue)
                }
                fail("Could not write the diagnostics to \(target): \(error.localizedDescription)")
            }
            if json {
                let counts = CLIDoctorCounts(ok: report.summary.ok, warning: report.summary.warning,
                                             error: report.summary.error, unknown: report.summary.unknown)
                say(CLIControl.jsonLine(CLIDoctorSummary(written: true, path: expanded,
                                                         hasErrors: hasErrors, summary: counts)))
            } else {
                say("Diagnostics written to \(CLIText.safe(target))")
                say("Summary: \(report.summary.ok) ok, \(report.summary.warning) warning(s), \(report.summary.error) error(s), \(report.summary.unknown) unknown.")
            }
        } else {
            do {
                let data = try DiagnosticsBundle.encode(report: report)
                say(String(data: data, encoding: .utf8) ?? "{}")
            } catch {
                if json {
                    say(CLIControl.jsonLine(CLIErrorReport(code: "doctor_encode_failed",
                                                           error: "Could not encode the diagnostics: \(error.localizedDescription)")))
                    exit(CLIText.ExitCode.failure.rawValue)
                }
                fail("Could not encode the diagnostics: \(error.localizedDescription)")
            }
        }
        exit(hasErrors ? 1 : 0)
    }

    // Reads what macOS has for the extension of this build, waiting a bounded
    // time for the answer. The request only asks for properties; it installs
    // and replaces nothing.
    private static func readInstalledExtension(wait seconds: TimeInterval = 3) -> InstalledExtension.Information? {
        var answer: InstalledExtension.Information?
        InstalledExtension.query { information in answer = information }
        let deadline = Date().addingTimeInterval(seconds)
        while answer == nil && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        return answer
    }

    // Reads the DNS proxy slot of the system without writing it. The wait is
    // bounded: a system that does not answer is "unknown", not a hang.
    private static func readDNSProxyEntryState(wait seconds: TimeInterval = 3) -> DNSProxyEntry {
        let manager = NEDNSProxyManager.shared()
        var answer: DNSProxyEntry?
        manager.loadFromPreferences { error in
            DispatchQueue.main.async {
                if error != nil { answer = .unknown; return }
                let provider = manager.providerProtocol?.providerBundleIdentifier
                if provider == extensionIdentifier {
                    answer = manager.isEnabled ? .oursOn : .oursOff
                } else if let provider = provider, !provider.isEmpty {
                    answer = .otherApp
                } else {
                    answer = .oursOff
                }
            }
        }
        let deadline = Date().addingTimeInterval(seconds)
        while answer == nil && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        return answer ?? .unknown
    }

    // the version of the app this executable belongs to. falls back to the bundle that
    // holds the real executable in case the process was started through a link
    static func version() -> String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String { return v }
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let plist = exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
            if let d = NSDictionary(contentsOf: plist), let v = d["CFBundleShortVersionString"] as? String { return v }
        }
        return "unknown"
    }

    static func run(arguments: [String]) -> Never {
        // a closed pipe must not kill us: we want to clean up first (see say)
        signal(SIGPIPE, SIG_IGN)

        let options: CLIOptions
        switch CLIArguments.parse(arguments) {
        case .failure(let message):
            // With --json an argument error is a JSON object on standard
            // output too, so a script parses one shape for every answer.
            let wantsJSON = arguments.dropFirst().contains { $0 == "--json" || $0.hasPrefix("--json=") }
            if wantsJSON {
                say(CLIControl.jsonLine(CLIErrorReport(code: "invalid_arguments", error: message)))
                exit(CLIText.ExitCode.usage.rawValue)
            }
            fail(message, code: CLIText.ExitCode.usage.rawValue)
        case .run(let o): options = o
        }

        if options.help { say(CLIArguments.usage); exit(0) }
        if options.version { say("ProxiRoute CLI \(version())"); exit(0) }
        if options.listProfiles { listProfiles(json: options.json); exit(0) }
        // WP09 and WP03: the read-only queries stand on their own. They start
        // no tunnel, take no lock and change no setting, so they can run
        // while the app is open. --status, --flows, --kill and --reload talk
        // to the controller that is running and never become a controller.
        if let query = CLIControl.query(in: options) {
            switch query {
            case .check:
                guard let spec = options.profile else {
                    fail("--check needs a profile. Use --help.", code: CLIText.ExitCode.usage.rawValue)
                }
                runCheck(spec: spec, json: options.json)
            case .doctor:
                runDoctor(path: options.doctorPath, json: options.json)
            case .status:
                runControl(command: "status", json: options.json)
            case .flows:
                runControl(command: "flows", json: options.json)
            case .kill(let id):
                runControl(command: "kill", flowId: id, json: options.json)
            case .reload:
                runControl(command: "reload", json: options.json)
            }
        }
        if options.update { checkForUpdates() }

        // The entry of the dns proxy can be taken away while the app is
        // running. The entry is a thing of the system and not of the tunnel,
        // so nothing is taken away from the app that is running: the app
        // watches the entry and writes it again when it is gone.
        //
        // It is the way to see what happens when the system takes the entry
        // away - which it does when the signature of the extension does not
        // fit the configuration any more - and the way out of a machine whose
        // entry is broken.
        if options.takeTheDNSEntryAway {
            takeTheDNSEntryAway()
            // The run loop has to keep going: the system answers in its own
            // time, and the work is done in the answer.
            //
            // The wait has a limit. The system answers in about a second when
            // it answers at all, and ten seconds is long enough for it. A
            // command that hangs is worse than a command that says that it
            // could not do it.
            RunLoop.main.run(until: Date().addingTimeInterval(10))
            // The run loop is over and nothing was said: the system did not
            // answer in the time that was given to it.
            say("The system did not answer about the DNS proxy entry in ten seconds.")
            exit(1)
        }

        // The entry of the dns proxy is turned off and stays in the system.
        //
        // This is what the launch agent of the app does when the app is not
        // there: macOS reclaims a menu bar app that has no window, and it
        // does that with a signal that nothing can catch, so the app cannot
        // turn the entry off by itself when it goes. The entry must not be
        // left on with nobody watching - the names of this machine would go
        // to the provider of this app, and nobody would ask whether the
        // provider can answer.
        //
        // The app turns the entry on again when it comes up.
        if options.turnTheDNSEntryOff {
            turnTheDNSEntryOff()
            // The wait has a limit: the system does not always answer about
            // the entry, and a command that hangs is worse than a command that
            // says that it could not do it.
            RunLoop.main.run(until: Date().addingTimeInterval(10))
            say("The system did not answer about the DNS proxy entry in ten seconds.")
            exit(1)
        }

        // The provider of the dns proxy is not called by the system any more,
        // and the entry of the dns proxy is off because of it: the entry says
        // on, the system does not call the provider, and the names of the
        // machine go nowhere.
        //
        // This is the way out of it by hand. The app does the same thing by
        // itself every few minutes, and this command does it now, and says
        // what it tried and what came of it.
        if options.bringTheDNSProxyBack {
            bringTheDNSProxyBack()
            // The run loop has to keep going: the system answers in its own
            // time, and the work is done in the answer.
            RunLoop.main.run(until: Date().addingTimeInterval(150))
            exit(0)
        }

        // The entry of the dns proxy is written with a copy that is read now,
        // and the system is asked what it says. The two commands are the two
        // halves of one comparison: the copy that is held, and the copy that
        // is read again just before the write.
        if options.writeTheDNSEntryWithTheOldCopy > 0 {
            writeTheDNSEntryAfter(seconds: options.writeTheDNSEntryWithTheOldCopy, fresh: false, every: options.writeEvery)
            RunLoop.main.run(until: Date().addingTimeInterval(650))
            exit(0)
        }
        if options.writeTheDNSEntryWithAFreshCopy > 0 {
            writeTheDNSEntryAfter(seconds: options.writeTheDNSEntryWithAFreshCopy, fresh: true, every: options.writeEvery)
            RunLoop.main.run(until: Date().addingTimeInterval(650))
            exit(0)
        }

        // the log view only reads: it does not control the extension, so it does
        // not have to wait for the app to be closed
        if options.followLog {
            followExtensionLog()
        }

        // only one controller at a time: the GUI and the CLI would fight over the same tunnel
        if guiIsRunning() { fail("The ProxiRoute app is running. Quit it first, only one of them can control the extension at a time.") }
        guard takeLock() else { fail("Another ProxiRoute CLI is already running.") }

        // the diagnosis stands on its own: it needs the tunnel, not a profile
        if options.diagnose {
            let r = CLIRunner(profile: nil, verbose: 0, diagnoseOnly: true)
            runner = r
            r.start()
            // It waits for ever on purpose: the run loop of the command line
            // has to keep going until the work is done.
            RunLoop.main.run()
            exit(0)
        }

        guard let spec = options.profile else { fail("--profile is required. Use --help.", code: 2) }
        let profile: CLIProfile
        do { profile = try loadProfile(spec) } catch let e as CLIProfileError { fail(e.message) } catch { fail(error.localizedDescription) }

        let errors = CLIProfileLoader.errors(for: profile)
        if !errors.isEmpty { fail("The profile can't be used:\n  - " + errors.map { CLIText.safe($0) }.joined(separator: "\n  - ")) }

        for note in profile.notes { CLI.warn(CLIText.safe(note)) }
        for w in CLIProfileLoader.warnings(for: profile) { warn(CLIText.safe(w)) }
        let r = CLIRunner(profile: profile, verbose: options.verbose, profileSpec: spec)
        runner = r
        r.start()
        // It waits for ever on purpose: the run loop of the command line has
        // to keep going until the work is done.
        RunLoop.main.run()
        exit(0)
    }

    // Takes the entry of the dns proxy out of the system and says what happened.
    //
    // Only the entry of this app is ever touched: the entry of another app
    // carries another provider bundle id, and it is left alone.
    //
    // The work is done in the answer of the system, and the answer comes in
    // its own time: the command leaves the answer alone and lets the run loop
    // wait for it. When the answer does not come, the wait is over and the
    // command says so.
    private static func takeTheDNSEntryAway() {
        let manager = NEDNSProxyManager.shared()
        manager.loadFromPreferences { error in
            if let error = error {
                say("The DNS proxy entry could not be read: \(CLIText.safe(error.localizedDescription))")
                exit(1)
            }
            guard manager.providerProtocol?.providerBundleIdentifier == extensionIdentifier else {
                say("The DNS proxy entry of ProxiRoute is not in the system.")
                exit(0)
            }
            manager.removeFromPreferences { error in
                if let error = error {
                    say("The DNS proxy entry could not be taken away: \(CLIText.safe(error.localizedDescription)) [\(AppLog.theDomainAndTheCode(of: error))]")
                    exit(1)
                }
                say("The DNS proxy entry was taken away. The app writes it again by itself.")
                exit(0)
            }
        }
    }

    // Turns the entry of the dns proxy off, and says what happened.
    //
    // The entry stays in the system - only the switch of it goes off - so
    // that the app can turn it on again by itself when it comes up. Only the
    // entry of this app is ever touched: the entry of another app carries
    // another provider bundle id.
    //
    // The work is done in the answer of the system, and the answer comes in
    // its own time: the command leaves the answer alone and lets the run
    // loop wait for it.
    private static func turnTheDNSEntryOff() {
        DNSExitBook.turnItOff(extensionIdentifier: extensionIdentifier) { turnedOff in
            // The card of the machine is given the resolvers it had.
            //
            // The ipv6 resolver of the card is taken away while the entry of
            // the dns proxy is on: the questions that go to it would go out
            // in plain text, with the names in them. The entry goes off here
            // - the agent of the app does it when the app is gone - so the
            // resolvers go back with it. A machine that is left without its
            // ipv6 resolver is a machine that asks its names over ipv4 only,
            // and the person in front of it did not ask for that.
            let result = GatewayHelperClient.resolvers(mode: "entry-off")
            if result.ok {
                say("The IPv6 resolver of the router is offered to this Mac again.")
            }
            if turnedOff {
                say("The DNS proxy entry was turned off. The app turns it on again when it comes up.")
            } else {
                say("The DNS proxy entry of ProxiRoute is not on, or it is not in the system.")
            }
            exit(0)
        }
    }

    // Gives the provider of the dns proxy another chance, and says what
    // happened.
    //
    // The steps are tried one after the other: the entry is written on, the
    // entry is written off and on again, and the entry is taken out of the
    // system and written into it again. The first one that brings the
    // provider back is the end of it.
    private static func bringTheDNSProxyBack() {
        DNSProviderRevival.bringItBack(
            extensionIdentifier: extensionIdentifier,
            buildTheProtocol: { nil },
            waitForTheProvider: { DNSProxyProbe.waitForTheProvider(timeout: DNSProviderRevival.waitForTheProvider) },
            writeOff: {
                // The provider is not there: the entry goes off again, and
                // the machine asks the resolver of the network.
                let manager = NEDNSProxyManager.shared()
                manager.loadFromPreferences { _ in
                    manager.isEnabled = false
                    manager.saveToPreferences { _ in }
                }
            },
            done: { results, refused, words in
                if refused {
                    say("The system would not read or write the entry of the DNS proxy: nothing was tried.")
                }
                // The words of the system are said whatever came of the
                // chance: a step can work and still have been refused in its
                // first half, and that refusal has to be said.
                if let words {
                    say("  what the system said: \(words)")
                }
                for step in [DNSProviderRevival.Step.writeTheEntryOn,
                             .turnItOffAndOn,
                             .takeItOutAndPutItBack] {
                    guard let result = results[step] else { continue }
                    // The words of the answer of the step are said by the
                    // step itself.
                    //
                    // A step that was refused in one of its halves is not the
                    // step that was written down, and saying that it brought
                    // the provider back without saying that is not true: it
                    // was measured on the twenty sixth of November 2026 on
                    // this machine that the write that turned the entry off
                    // was refused in five chances in a row, and the provider
                    // was back two seconds later all the same. The words are
                    // in one place, so that the caller cannot say them
                    // wrongly.
                    say("The step \"\(step)\" \(result.whatItIs).")
                }
                if results.isEmpty {
                    say("The entry of the dns proxy could not be read from the system.")
                }
                exit(0)
            })
    }

    // Writes the entry of the dns proxy with the copy that is read now, and
    // says what the system said.
    //
    //   --dns-proxy-write-with-the-old-copy <seconds>
    //   --dns-proxy-write-with-a-fresh-copy <seconds>
    //
    // The entry is read once, the copy is held for the number of seconds,
    // and the entry is written again - every five seconds, so that the moment
    // when the system starts to refuse is seen.
    //
    // The two commands are the two halves of one comparison. The first one
    // writes the copy that was read at the beginning, the second one reads
    // the entry again just before every write. The system replaces its
    // configuration when the network of the machine changes, and a copy that
    // is not the current one is refused with "configuration is stale" - but
    // not for ever: the window of that refusal was measured at about five
    // seconds, and the very same copy is taken again when the system puts
    // its configuration back.
    //
    // It was measured on the twenty sixth of November 2026 on this machine:
    // the old copy was refused, the fresh copy was taken, in the same
    // seconds, with the network of the machine changed in between.
    private static func writeTheDNSEntryAfter(seconds: Int, fresh: Bool, every: Double = 5) {
        let manager = NEDNSProxyManager.shared()
        let deadline = Date().addingTimeInterval(TimeInterval(seconds))
        var attempts = 0
        var accepted = 0
        // The copy that is held. In the first command this is the one that is
        // written again and again; in the second one it is only the copy that
        // says what the system had at the beginning.
        var heldCopy: NEDNSProxyProviderProtocol?
        // When the copy that is held was read. The age of the copy that is
        // written is said with every write: it is the number that says
        // whether the copy that is written is the one the system has now.
        var heldAt = Date()

        func stamp() -> String {
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss.SSS"
            return f.string(from: Date())
        }

        // Everything happens on the main queue: the waits are waits of the
        // main queue, and the counters are the counters of the main queue.
        func step() {
            if Date() >= deadline {
                say("Done: \(attempts) write(s), \(accepted) taken, \(attempts - accepted) refused.")
                exit(0)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + every) {
                attempts += 1
                let moment = stamp()
                let write: (NEDNSProxyProviderProtocol?, TimeInterval) -> Void = { proto, age in
                    guard let proto else {
                        say("  [\(moment)] There is no protocol to write.")
                        exit(1)
                    }
                    manager.providerProtocol = proto
                    manager.isEnabled = true
                    // The four moments of the write, read with the clock
                    // that only goes forward.
                    //
                    // The time that the system took and the time until the
                    // app got round to the answer are not the same: the queue
                    // of the main thread can be busy. The question of the
                    // account C22 is how long the system takes, so the two
                    // are said apart.
                    let handedOverAt = AppLog.MonotonicClock.now()
                    manager.saveToPreferences { error in
                        // The moment the answer of the system came in.
                        let answeredAt = AppLog.MonotonicClock.now()
                        // Whether the answer came on the main thread.
                        let theCallbackWasOnTheMainThread = Thread.isMainThread
                        // The moment the answer was given to the main queue.
                        let dispatchedAt = AppLog.MonotonicClock.now()
                        DispatchQueue.main.async {
                            // The moment the main queue came round to it.
                            let inTheMainBlockAt = AppLog.MonotonicClock.now()
                            let timing = AppLog.WriteTiming(handedOverAt: handedOverAt,
                                                            answeredAt: answeredAt,
                                                            dispatchedAt: dispatchedAt,
                                                            inTheMainBlockAt: inTheMainBlockAt,
                                                            theCallbackWasOnTheMainThread: theCallbackWasOnTheMainThread)
                            let old = String(format: "%.0f", age * 1000)
                            if let error {
                                say("  [\(moment)] the copy was \(old) ms old: \(timing.theLine(of: "on", from: "the write of the tool", theError: DNSProviderRevival.whatTheSystemSaid(error)))")
                            } else {
                                accepted += 1
                                say("  [\(moment)] the copy was \(old) ms old: \(timing.theLine(of: "on", from: "the write of the tool", theError: nil))")
                            }
                            step()
                        }
                    }
                }
                if fresh {
                    manager.loadFromPreferences { error in
                        DispatchQueue.main.async {
                            let readAt = Date()
                            if let error {
                                say("  [\(moment)] The entry could not be read again: \(DNSProviderRevival.whatTheSystemSaid(error))")
                                step()
                                return
                            }
                            // The copy that is written is the one that was
                            // read a moment ago: how old it is when it is
                            // written is the gap between the read and the
                            // write, and the gap is what the app has too.
                            write(manager.providerProtocol, Date().timeIntervalSince(readAt))
                        }
                    }
                } else {
                    write(heldCopy, Date().timeIntervalSince(heldAt))
                }
            }
        }

        manager.loadFromPreferences { error in
            DispatchQueue.main.async {
                if let error {
                    say("The entry of the DNS proxy could not be read: \(DNSProviderRevival.whatTheSystemSaid(error))")
                    exit(1)
                }
                heldCopy = manager.providerProtocol
                heldAt = Date()
                say("The entry of the DNS proxy was read at \(stamp()). The copy is held for \(seconds) second(s).")
                say("The writes are \(every) second(s) apart.")
                say(fresh
                    ? "The entry is read again before every write."
                    : "The copy that was read is written again and again.")
                step()
            }
        }
    }

    private static func listProfiles(json: Bool) {
        let (names, active) = CLIProfileLoader.savedNames(read: CLIProfileLoader.appReader)
        if json {
            say(CLIControl.jsonLine(CLIProfileList(profiles: names, active: active)))
            return
        }
        if names.isEmpty { say("No saved profiles. Open the ProxiRoute app once to create the default one."); return }
        for n in names { say((n == active ? "* " : "  ") + CLIText.safe(n)) }
        say("(* = the profile the app currently uses)")
    }

    // WP09: --check reads the profile the same way a run does (including the
    // credential backfill of WP01) and only reports its errors and warnings.
    // It takes no lock, starts no tunnel and changes nothing.
    private static func runCheck(spec: String, json: Bool) -> Never {
        let profile: CLIProfile
        do {
            profile = try loadProfile(spec)
        } catch let error as CLIProfileError {
            if json {
                say(CLIControl.jsonLine(CLICheckReport.failure(profile: spec, message: error.message)))
                exit(CLIText.ExitCode.failure.rawValue)
            }
            fail(error.message, code: CLIText.ExitCode.failure.rawValue)
        } catch {
            if json {
                say(CLIControl.jsonLine(CLICheckReport.failure(profile: spec, message: error.localizedDescription)))
                exit(CLIText.ExitCode.failure.rawValue)
            }
            fail(error.localizedDescription, code: CLIText.ExitCode.failure.rawValue)
        }
        let report = CLICheckReport.make(profile: profile,
                                         errors: CLIProfileLoader.errors(for: profile),
                                         warnings: CLIProfileLoader.warnings(for: profile))
        if json {
            say(CLIControl.jsonLine(report))
        } else {
            for line in report.textLines { say(line) }
        }
        exit(report.exitCode)
    }

    // WP09: the client side of the local control channel. It only asks the
    // controller that is running: no lock is taken and no tunnel is started.
    private static func runControl(command: String, flowId: UInt64? = nil, json: Bool) -> Never {
        do {
            let response = try ControlChannelClient.request(command: command, flowId: flowId)
            if !response.ok {
                if json {
                    say(CLIControl.jsonLine(response))
                } else {
                    fail(response.error ?? "The controller refused the command.", code: CLIText.ExitCode.failure.rawValue)
                }
                exit(CLIText.ExitCode.failure.rawValue)
            }
            switch command {
            case "status":
                guard let status = response.status else {
                    controlFailure(code: "bad_response",
                                   message: "The controller answered without its state.", json: json)
                }
                if json {
                    say(CLIControl.jsonLine(response))
                } else {
                    for line in CLIControlText.statusLines(status) { say(line) }
                }
            case "flows":
                if json {
                    say(CLIControl.jsonLine(response))
                } else {
                    for line in CLIControlText.flowLines(response.flows ?? []) { say(line) }
                }
            case "kill":
                if json {
                    say(CLIControl.jsonLine(response))
                } else if let id = flowId {
                    say("Closed connection \(id).")
                } else {
                    say(response.message ?? "Connection closed.")
                }
            case "reload":
                if json {
                    say(CLIControl.jsonLine(response))
                } else {
                    say(response.message ?? "Profile reloaded.")
                }
            default:
                controlFailure(code: "unknown_command", message: "Unknown control command.", json: json)
            }
            exit(CLIText.ExitCode.success.rawValue)
        } catch let error as ControlChannelError {
            controlFailure(code: error.code, message: error.message, json: json)
        } catch {
            controlFailure(code: "control_error", message: error.localizedDescription, json: json)
        }
    }

    private static func controlFailure(code: String, message: String, json: Bool) -> Never {
        if json {
            say(CLIControl.jsonLine(CLIErrorReport(code: code, error: message)))
        } else {
            fail(message, code: CLIText.ExitCode.failure.rawValue)
        }
        exit(CLIText.ExitCode.failure.rawValue)
    }

    // standard input, with a limit so a huge or endless input can't use all the memory
    private static func readStandardInput() throws -> Data {
        if isatty(STDIN_FILENO) != 0 {
            throw CLIProfileError.invalid("--profile - reads the profile from standard input, but standard input is the terminal. Pipe a file in: cat file.pbprofile | proxiroute --profile -")
        }
        var data = Data()
        while true {
            let chunk = FileHandle.standardInput.availableData
            if chunk.isEmpty { return data }
            data.append(chunk)
            if data.count > maxProfileBytes { throw CLIProfileError.invalid("The profile is larger than \(maxProfileBytes / 1024 / 1024) MB.") }
        }
    }

    fileprivate static func loadProfile(_ spec: String) throws -> CLIProfile {
        var profile: CLIProfile
        if spec == "-" {
            profile = try CLIProfileLoader.parse(json: readStandardInput())
        } else if spec.contains("/") || spec.hasSuffix(".pbprofile") || spec.hasSuffix(".ppx") {
            // the app is sandboxed, so it can only read files that are in its own container
            let path = (spec as NSString).expandingTildeInPath
            guard let data = FileManager.default.contents(atPath: path), data.count <= maxProfileBytes else {
                throw CLIProfileError.invalid("Can't read '\(spec)'. The app is sandboxed and can't open files elsewhere. Use a saved profile name, or pipe the file in: cat \(spec) | proxiroute --profile -")
            }
            profile = try CLIProfileLoader.parse(json: data)
        } else {
            // WP01: move any old plaintext password of the preferences to the
            // Keychain before the saved profile is read.
            _ = ProxyCredentialVault.migrateSnapshots(defaults: .standard, store: KeychainCredentialStore.shared)
            profile = try CLIProfileLoader.saved(named: spec, read: CLIProfileLoader.appReader)
        }
        return withCredentialPasswords(profile)
    }

    // Reads the proxy passwords that the saved profile only references from
    // the Keychain. A legacy profile read from standard input may still carry
    // a plaintext password; it is used in memory and never written anywhere.
    private static func withCredentialPasswords(_ profile: CLIProfile) -> CLIProfile {
        var out = profile
        let store = KeychainCredentialStore.shared
        for i in out.proxies.indices {
            if out.proxies[i].password == nil,
               let ref = out.proxies[i].credentialRef, ref.isValid {
                if let password = try? store.password(for: ref) {
                    out.proxies[i].password = password
                } else {
                    CLI.warn("A proxy has a credential reference whose password is not in the Keychain; it is used without a password.")
                }
            }
        }
        return out
    }

    private static func checkForUpdates() -> Never {
        Task {
            let info = await UpdateService().checkForUpdates()
            if let error = info.error { fail(error) }
            say("Installed: \(info.currentVersion)")
            say("Latest:    \(info.latestVersion)")
            if info.isUpdateAvailable {
                say("An update is available: \(CLIText.safe(info.downloadUrl ?? "see https://github.com/sdpong/ProxyBridge/releases"))")
                if let notes = info.releaseNotesUrl { say("Release notes: \(CLIText.safe(notes))") }
            } else {
                say("You are up to date.")
            }
            exit(0)
        }
        // It waits for ever on purpose: the run loop of the command line has
        // to keep going until the work is done.
        RunLoop.main.run()
        exit(0)
    }

    private static func guiIsRunning() -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).contains { $0.processIdentifier != getpid() }
    }

    // a second CLI would clear the first one's rules when it stops
    private static func takeLock() -> Bool {
        let path = NSTemporaryDirectory() + "proxiroute-cli.lock"
        lockDescriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        return lockDescriptor >= 0 && flock(lockDescriptor, LOCK_EX | LOCK_NB) == 0
    }
}

final class CLIRunner: NSObject, OSSystemExtensionRequestDelegate {
    // WP09: the profile is replaced when the control channel asks for a reload.
    private var profile: CLIProfile?
    // Where the profile came from, so that a reload reads it again from the
    // same place. "-" cannot be read a second time.
    private let profileSpec: String?
    // WP09: the local control channel of this foreground controller.
    private var controlServer: ControlChannelServer?
    private let verbose: Int
    // --diagnose: no profile, no rules. the tunnel comes up and the app says whether
    // it can reach the extension at all, and why not when it cannot.
    private let diagnoseOnly: Bool
    private var manager: NETransparentProxyManager?
    private var session: NETunnelProviderSession?
    private var statusObserver: NSObjectProtocol?
    private var logTimer: Timer?
    private var polling = false
    private var signalSources: [DispatchSourceSignal] = []
    private var extensionActive = false
    private var started = false
    private var stopping = false

    // whether the extension answers over the provider channel. the system checks
    // that channel against the app's signature, so a build that is not signed by a
    // developer gets no message through it - and the log is read instead.
    private var providerChannelAvailable = false

    // The tool that follows the unified log, and the flag that says it runs.
    private var unifiedLogTail: UnifiedLogTail?
    private var unifiedLogStarted = false

    private lazy var timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    // a tunnel start that macOS stops again at once (#282) is retried once with a fresh configuration
    private var startAttempt = 0
    private var startFailureHandled = false
    private var repairTried = false
    // The old records of the system extension were taken out of the system, so
    // the extension is not there any more and macOS has to install it again.
    private var extensionCleanedUp = false
    private let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    init(profile: CLIProfile?, verbose: Int, diagnoseOnly: Bool = false, profileSpec: String? = nil) {
        self.profile = profile
        self.profileSpec = profileSpec
        self.verbose = verbose
        self.diagnoseOnly = diagnoseOnly
        super.init()
    }

    func start() {
        installSignalHandlers()
        CLI.say("ProxiRoute CLI \(CLI.version())")
        self.activateExtension()
        // the first run can wait for a person to approve the extension, but not forever
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
            if let self = self, !self.extensionActive { self.fail("Timed out waiting for the extension. Approve it in System Settings > Privacy & Security and run the command again.") }
        }
    }

    // Asks macOS for the extension.
    //
    // The request is made by the app itself, not by a script that runs with
    // more rights, so it can be made again after the old records have been
    // taken out of the system.
    private func activateExtension() {
        CLI.say("Extension: activating...")
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: CLI.extensionIdentifier, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    // MARK: - extension

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        DispatchQueue.main.async {
            // an update that macOS finishes after a restart is not running yet
            if result == .willCompleteAfterReboot {
                self.fail("macOS will finish activating the system extension after a restart. Restart your Mac and run the command again.")
                return
            }
            self.extensionActive = true
            CLI.say("Extension: active")
            // the DNS entry is set up now, not after the tunnel is up. when the tunnel never starts, a DNS
            // proxy that was meant to be off must not stay on
            CLI.say(self.profile?.dnsEnabled == true ? "DNS proxy: on" : "DNS proxy: off (host name rules and send hostname do not work)")
            // the diagnosis has no profile, so it must not touch the DNS entry of the
            // profile that is in use
            if !self.diagnoseOnly {
                self.applyDNSProxy()
            }
            self.configureTunnel()
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        DispatchQueue.main.async {
            // The request was cancelled because the command itself said so:
            // the extension of this build is already installed and in use, so
            // there was nothing to replace. That is not a failure - it is the
            // outcome the command asked for - and the tunnel goes up.
            if let code = (error as NSError).code as Int?,
               code == OSSystemExtensionError.requestCanceled.rawValue {
                self.extensionActive = true
                CLI.say("Extension: active (the one that is installed is this build's, macOS was not asked to install it again)")
                if !self.diagnoseOnly {
                    self.applyDNSProxy()
                }
                self.configureTunnel()
                return
            }
            self.fail("The system extension could not be activated: \(error.localizedDescription)")
        }
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        CLI.say("Extension: waiting for your approval. Open System Settings > Privacy & Security and click Allow, then enter your password. This is needed once.")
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
    // not installed".
    //
    // So the answer is: replace only when the installed one is not the one
    // this build carries.
    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties, withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        // The records of the extension were just taken out of the system, so
        // there is nothing to keep: macOS has to install it again, or the
        // tunnel can never come up.
        if self.extensionCleanedUp {
            self.extensionCleanedUp = false
            CLI.say("Extension: the old records were taken out of the system, so the extension goes into it again.")
            return .replace
        }
        if existing.bundleVersion == ext.bundleVersion {
            CLI.say("Extension: the one that is installed is this build's, macOS is not asked to install it again.")
            return .cancel
        }
        CLI.say("Extension: the one that is installed is version \(existing.bundleVersion) and this build carries version \(ext.bundleVersion). The installed one is replaced.")
        return .replace
    }

    // MARK: - tunnel

    private func configureTunnel() {
        CLI.say("Network configuration: setting up (macOS asks you to allow it the first time)...")
        NETransparentProxyManager.loadAllFromPreferences { [weak self] managers, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error { self.fail("Could not load the network configuration: \(error.localizedDescription)"); return }
                // only this app's own configuration is reused or changed: the other ones in
                // the list belong to other builds of ProxiRoute and to other proxy apps.
                let ours = NetworkConfigOwner.ourManagers(managers ?? [])
                if ours.count > 1 {
                    // more than one configuration of this app is in the system: an earlier
                    // build wrote one under a different app bundle id and it was never
                    // removed. The one that belongs to an app that is not installed can
                    // never start, and macOS shows them all with the same name. All of
                    // them go and one new one is written, which also gives the new one the
                    // code signature of the extension that is installed now.
                    CLI.say("Found \(ours.count) saved network configurations of this app. Removing the old ones and writing a single new one.")
                    NetworkConfigOwner.clearAll(ours) { self.writeTunnelConfiguration() }
                    return
                }
                self.writeTunnelConfiguration(managers: ours)
            }
        }
    }

    private func writeTunnelConfiguration(managers: [NETransparentProxyManager] = []) {
        let manager = managers.first ?? NETransparentProxyManager()
        manager.localizedDescription = NetworkConfigOwner.configDescription
        manager.isEnabled = true
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = CLI.extensionIdentifier
        proto.serverAddress = "ProxiRoute"
        NetworkConfigOwner.mark(proto)
        manager.protocolConfiguration = proto
        manager.saveToPreferences { saveError in
            DispatchQueue.main.async {
                if let saveError = saveError { self.fail("Could not save the network configuration: \(saveError.localizedDescription)"); return }
                manager.loadFromPreferences { loadError in
                    DispatchQueue.main.async {
                        if let loadError = loadError { self.fail("Could not reload the network configuration: \(loadError.localizedDescription)"); return }
                        self.startTunnel(manager)
                    }
                }
            }
        }
    }

    private func startTunnel(_ manager: NETransparentProxyManager) {
        self.manager = manager
        guard let session = manager.connection as? NETunnelProviderSession else { fail("The tunnel session is not available."); return }
        self.session = session
        if let old = statusObserver { NotificationCenter.default.removeObserver(old) }
        startAttempt += 1
        let attempt = startAttempt
        startFailureHandled = false
        var sawConnecting = false

        // watch the tunnel for as long as we run: it connects once, and if something else stops it
        // later (the app being opened, the extension crashing) nothing is redirected any more and
        // the user has to be told instead of being left with a CLI that looks fine
        statusObserver = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: session, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            switch session.status {
            case .connecting:
                sawConnecting = true
            case .connected:
                if !self.started { self.tunnelIsUp() }
            case .disconnected, .invalid:
                if self.started && !self.stopping {
                    self.fail("The tunnel was stopped by something else (is the ProxiRoute app running?). Nothing is being redirected any more.")
                } else if !self.started && sawConnecting {
                    self.startFailed(attempt: attempt, why: "The tunnel stopped before it was ready")
                }
            default: break
            }
        }

        if session.status == .connected { tunnelIsUp(); return }
        // The rules and the proxy list go with the start of the tunnel. The system
        // hands them to the extension, and they never touch a file: the provider
        // channel is the normal way, but the system checks that channel against the
        // app's signature, and a build that is not signed by a developer never gets a
        // message through. Then the extension has no rules at all and proxies nothing.
        do { try session.startTunnel(options: startOptions()) } catch { fail("Could not start the tunnel: \(error.localizedDescription)"); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            self?.startFailed(attempt: attempt, why: "The tunnel did not start in 30 seconds")
        }
    }

    // the tunnel did not come up. say why (macOS keeps the reason of the last stop), then remove the saved
    // network configuration and try once more with a fresh one. a bad saved configuration is the usual cause.
    private func startFailed(attempt: Int, why: String) {
        guard attempt == startAttempt, !started, !stopping, !startFailureHandled, let session = session else { return }
        startFailureHandled = true
        TunnelRepair.lastDisconnectReason(session) { reason in
            DispatchQueue.main.async {
                CLI.warn("\(why). macOS says: \(CLIText.safe(reason))")
                // macOS bound the tunnel to an extension whose app is gone.
                //
                // The saved network configuration carries the signature of the
                // extension of the day it was written, and the record of that
                // extension is on its way out. Writing the configuration again
                // on its own does not help: the system binds it to the same
                // record.
                //
                // What does help is taking the old records out of the system
                // and writing the configuration again, and neither needs a
                // password: "systemextensionsctl uninstall" answers the user
                // who runs it.
                if ExtensionDiagnosis.isMissingProviderApp(reason: reason) {
                    if !self.repairTried {
                        self.repairTried = true
                        CLI.say("The old records of the system extension are taken out of the system.")
                        let cleanup = ExtensionCleanup.removeOldRecords()
                        if cleanup.removed > 0 {
                            CLI.say("Took \(cleanup.removed) record(s) of the system extension out of the system.")
                        } else if cleanup.failed > 0 {
                            CLI.warn("The old records of the system extension could not be taken out: \(CLIText.safe(cleanup.message))")
                        } else {
                            CLI.say("There was no old record of the system extension to take out.")
                        }
                        // the tool takes out every record of the bundle id, the
                        // one that was in use among them, so the extension is
                        // not in the system any more and macOS has to install
                        // it again
                        self.extensionCleanedUp = true
                        CLI.say("Removing the saved network configuration and creating a new one. macOS may ask you to allow it again.")
                        TunnelRepair.removeSavedConfigurations(extensionIdentifier: CLI.extensionIdentifier) { summary in
                            DispatchQueue.main.async {
                                CLI.say(CLIText.safe(summary))
                                // the extension is asked for again: the records that were
                                // taken out are gone, so the one that is installed now
                                // is the only one
                                self.activateExtension()
                            }
                        }
                        return
                    }
                    self.fail("The tunnel is still bound to a system extension that macOS has terminated. Run: \(ExtensionDiagnosis.removeOldExtensionsCommand) and then run the command again.")
                    return
                }
                if self.repairTried {
                    self.fail("The tunnel still does not start. Remove the ProxiRoute entries in System Settings, Network, restart the Mac and run the command again. If it keeps failing, report it with the output of: systemextensionsctl list")
                    return
                }
                self.repairTried = true
                CLI.say("Removing the saved network configuration and creating a new one. macOS may ask you to allow it again.")
                TunnelRepair.removeSavedConfigurations(extensionIdentifier: CLI.extensionIdentifier) { summary in
                    DispatchQueue.main.async {
                        CLI.say(CLIText.safe(summary))
                        self.applyDNSProxy()
                        self.configureTunnel()
                    }
                }
            }
        }
    }

    // MARK: - profile

    // The rules and the proxy list, in the shape the extension reads them. They are
    // handed over when the tunnel starts, so they arrive even when the provider
    // channel does not open.
    private func startOptions() -> [String: Any]? {
        guard let profile = profile else { return nil }
        var payload: [String: Any] = [
            "version": 1,
            "proxies": proxyMessages(profile),
            "chains": chainMessages(profile),
            "rules": RuleManager.rulePayload(profile.rules)
        ]
        // the DNS policy as well: the rules that name a host need the map that the
        // DNS proxy builds with it, and the policy is what tells the DNS proxy how
        if let policy = profile.dnsPolicy, !policy.isEmpty { payload["dnsPolicy"] = policy }
        // the switches above the rules. they are a property of the machine and
        // not of the profile, so the command line uses the ones that are stored
        payload["routeOptions"] = RouteSettings.load().toDictionary()
        return ["proxiroute": payload]
    }

    // the tunnel is up. either the profile goes to the extension, or the app says
    // whether it can reach the extension at all (--diagnose)
    private func tunnelIsUp() {
        if diagnoseOnly {
            runDiagnosis()
            return
        }
        applyProfile()
    }

    // Says what is between the app and the extension.
    //
    // The rules and the proxy list travel to the extension in two ways: over the
    // provider channel, and with the configuration the tunnel is started with.
    // The system checks the provider channel against the app's signature. When
    // the app is not signed by a developer the system drops the message without
    // a word: the tunnel is up, the extension runs and proxies the traffic, but
    // the app cannot read the connection list back.
    //
    // This is the report that says so out loud, with the two things that can be
    // checked: the signature of the app, and whether the app group it declares can
    // be used at all.
    private func runDiagnosis() {
        CLI.say("")
        CLI.say("ProxiRoute diagnosis")
        CLI.say("  app: \(CLI.bundleIdentifier)")
        CLI.say("  extension: \(CLI.extensionIdentifier)")
        CLI.say("  signature: " + (ExtensionDiagnosis.hasDeveloperSignature()
            ? "signed by a developer (team id present)"
            : "ad-hoc (no team id) - the system refuses what is tied to a team"))
        CLI.say("  shared container: " + (ExtensionDiagnosis.sharedContainerReachable()
            ? "reachable"
            : "refused by the system (the app group needs the team id of the signature)"))
        CLI.say("  unified log: " + (ExtensionLogReader.canRead()
            ? "readable (the extension's decisions are read from there)"
            : "refused by the system (the app sandbox keeps logd from serving it)"))

        guard let session = session else {
            CLI.say("  extension channel: no tunnel to talk over")
            self.stop(code: 1)
            return
        }

        handshake(session: session, attempt: 0) { ok in
            if ok {
                CLI.say("  extension channel: the extension answers")
                CLI.say("")
                CLI.say("The app and the extension can talk to each other: the rules and the")
                CLI.say("proxy list will arrive, and the window shows the connections.")
            } else {
                CLI.say("  extension channel: the extension does not answer")
                CLI.say("")
                // the same explanation the window shows, from the same place
                let paragraphs = ExtensionDiagnosis.extensionUnreachableExplanation(
                    hasDeveloperSignature: ExtensionDiagnosis.hasDeveloperSignature())
                for paragraph in paragraphs {
                    for line in CLIText.wrap(paragraph) { CLI.say(line) }
                    CLI.say("")
                }
            }
            self.stop(code: ok ? 0 : 1)
        }
    }

    private func applyProfile() {
        guard let profile = profile else { return }
        guard !started, !stopping, let session = session else { return }
        started = true
        startControlServer()

        // first: who is on the other end of this tunnel? a tunnel can be up while the
        // extension behind it is another build, or does not answer at all. then every
        // rule and every proxy is dropped in silence and nothing is proxied. the
        // answer is what turns that silence into a reason.
        handshake(session: session) { ok in
            self.providerChannelAvailable = ok
            if !ok {
                // not fatal: the rules and the proxy list went with the start of
                // the tunnel, and the system hands those over without the check
                // that shuts the provider channel for a build that is not signed
                // by a developer
                CLI.warn("The extension does not answer over the provider channel. The rules and the proxy list went with the start of the tunnel instead.")
            }
            self.sendProfile(session: session, profile: profile, providerChannel: ok)
        }
    }

    private func sendProfile(session: NETunnelProviderSession, profile: CLIProfile, providerChannel: Bool) {
        // same messages, same order as the GUI: logging, proxies, the DNS policy, then the rules in one step
        send(["action": "setTrafficLogging", "enabled": verbose >= 2]) { _ in
            self.send(["action": "setProxyConfigs", "configs": self.proxyMessages(profile), "chains": self.chainMessages(profile)]) { _ in
                self.sendDNSPolicy(profile) { _ in
                    RuleManager.applyRulesReporting(session: session, rules: profile.rules) { outcome in
                        if providerChannel {
                            switch outcome {
                            case .theRulesAreIn(let count):
                                CLI.say("Profile \"\(CLIText.safe(profile.name))\": \(profile.proxies.count) proxies, \(count) rules applied")
                            case .theRulesWereRefused(let count, let skipped, let reason):
                                CLI.say("Profile \"\(CLIText.safe(profile.name))\": \(profile.proxies.count) proxies, \(count) rules applied")
                                // the extension skips a rule it can't read, don't let that pass silently
                                CLI.warn("\(skipped) rule(s) were rejected by the extension" + (reason.map { ": \($0)" } ?? ""))
                            case .theTableRunsAnotherList:
                                // The extension was asked what is in its table
                                // and it said: it is another list. That is a
                                // fact and not a guess.
                                CLI.warn("the extension says that another list of rules is running, and not the one that was asked for")
                            case .unconfirmed:
                                // The message did not go through, so it says
                                // nothing about the table of the extension. The
                                // command line does not guess.
                                CLI.warn("the message did not go through, so it says nothing about the table of the extension")
                            case .theRulesWereLeftBehind:
                                // The command line runs on its own and it is
                                // the only one that writes the table while it
                                // runs: there is no change of the rules window
                                // to take over, so the list cannot be left
                                // behind here. The case is here so that the
                                // switch is complete.
                                break
                            }
                        } else {
                            // the extension never answered, so it cannot say how many
                            // rules it took. the rules went through the container, and
                            // the extension counts them there.
                            CLI.say("Profile \"\(CLIText.safe(profile.name))\": \(profile.proxies.count) proxies, \(profile.rules.count) rules handed to the extension with the start of the tunnel")
                        }
                        CLI.say("Redirecting traffic. Press Ctrl+C to stop.")
                        if self.verbose > 0 { self.startLogPolling() }
                    }
                }
            }
        }
    }

    // Asks the extension that the tunnel is connected to which one it is.
    //
    // macOS keeps every registered version of a system extension under the same bundle
    // id. An older one may answer, or answer with another protocol, and then the rules
    // and the proxies are ignored without a word. Same check the window does, so the
    // command line says the same thing the window says.
    private func handshake(session: NETunnelProviderSession, attempt: Int = 0, completion: @escaping (Bool) -> Void) {
        guard let data = try? JSONSerialization.data(withJSONObject: ["action": "getInfo"]) else { completion(false); return }
        do {
            try session.sendProviderMessage(data) { response in
                DispatchQueue.main.async {
                    switch ExtensionHandshake.verdict(response: response) {
                    case .ok(let api, let version):
                        CLI.say("Extension: protocol \(api), version \(version)")
                        completion(true)
                    case .mismatch(let api):
                        CLI.warn("The extension speaks protocol \(api), this build speaks \(ExtensionHandshake.protocolAPI). It is another build of ProxiRoute.")
                        completion(false)
                    case .noAnswer:
                        // the extension needs a moment to answer after the tunnel comes up
                        self.retryHandshake(session: session, attempt: attempt, completion: completion)
                    }
                }
            }
        } catch {
            DispatchQueue.main.async { self.retryHandshake(session: session, attempt: attempt, completion: completion) }
        }
    }

    private func retryHandshake(session: NETunnelProviderSession, attempt: Int, completion: @escaping (Bool) -> Void) {
        guard attempt < 10, !stopping else { completion(false); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self else { completion(false); return }
            self.handshake(session: session, attempt: attempt + 1, completion: completion)
        }
    }

    // the chains go with the proxies: a chain is an ordered list of proxy ids,
    // with its policy when it has one. the hops may sit under either key: a
    // profile saved by the app and one that came from Proxifier spell them
    // differently, so the chain is read through the decoder first.
    private func chainMessages(_ profile: CLIProfile) -> [[String: Any]] {
        return profile.chains.map { chain in
            ProxyChain.from(wire: chain).chain.wireObject()
        }
    }

    private func proxyMessages(_ profile: CLIProfile) -> [[String: Any]] {
        profile.proxies.map { p in
            var dict: [String: Any] = ["id": p.id, "proxyType": p.type, "proxyHost": p.host, "proxyPort": p.port, "sendDomainToProxy": p.sendDomain, "sendAppIdToProxy": p.sendAppId]
            if let u = p.username { dict["proxyUsername"] = u }
            if let pw = p.password { dict["proxyPassword"] = pw }
            // WP10a: the TLS shape travels with an https proxy. Without one
            // the extension still verifies the system trust of the host.
            if p.type.lowercased() == "https" {
                dict["tls"] = (p.tls ?? ProfileSchema.ProxyTLS()).wireObject
            }
            return dict
        }
    }

    // The DNS provider is what makes domain rules and host names work, the GUI turns it on
    // too, and the profile's Enable DNS setting decides. Only our own entry is ever
    // switched off.
    //
    // The entry is written again on every start, even when it already says what we want.
    // macOS records the code signature of the extension in the saved configuration, and
    // an ad-hoc build gets a new signature every time it is made. A configuration that
    // still points at an older build is silently ignored: the system never starts the
    // dns proxy provider, no ip -> name map is built, and every host name rule misses.
    // Writing it again is what makes macOS look at the extension that is installed now.
    private func applyDNSProxy(attempt: Int = 0) {
        let dns = NEDNSProxyManager.shared()
        let wanted = profile?.dnsEnabled ?? false
        dns.loadFromPreferences { loadError in
            let ours = dns.providerProtocol?.providerBundleIdentifier == CLI.extensionIdentifier
            if !wanted {
                guard loadError == nil, ours, dns.isEnabled else { return }
                dns.isEnabled = false
                dns.saveToPreferences { error in
                    if let error = error { CLI.warn("Could not switch the DNS proxy off: \(error.localizedDescription)") }
                }
                return
            }
            let proto = NEDNSProxyProviderProtocol()
            proto.providerBundleIdentifier = CLI.extensionIdentifier
            dns.providerProtocol = proto
            dns.localizedDescription = "ProxiRoute DNS"
            dns.isEnabled = true
            dns.saveToPreferences { error in
                if let error = error {
                    // The system refuses the configuration while the extension is
                    // still waiting for its approval, and it says so with a bare
                    // "permission denied". It is a state that passes, so it is
                    // worth a few tries: without the dns proxy there is no ip ->
                    // name map, and every rule that names a host misses.
                    if attempt < 5 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            self.applyDNSProxy(attempt: attempt + 1)
                        }
                        return
                    }
                    CLI.warn("DNS proxy setup failed: \(error.localizedDescription). Host name rules and send hostname will not work.")
                }
            }
        }
    }

    // the DNS policy reaches the DNS proxy provider through the shared container,
    // the same way the GUI does it. a profile without a policy leaves the
    // extension on its default, so nothing is sent.
    private func sendDNSPolicy(_ profile: CLIProfile, completion: @escaping ([String: Any]?) -> Void) {
        guard let policy = profile.dnsPolicy, !policy.isEmpty else {
            completion(nil)
            return
        }
        send(["action": "setDNSPolicy", "policy": policy], completion: completion)
    }

    private func send(_ message: [String: Any], completion: (([String: Any]?) -> Void)? = nil) {
        guard let session = session, let data = try? JSONSerialization.data(withJSONObject: message) else { completion?(nil); return }
        let action = message["action"] as? String ?? "?"
        do {
            try session.sendProviderMessage(data) { response in
                let object = response.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                DispatchQueue.main.async {
                    // an answer that says "error" is worth saying out loud: the
                    // extension understood the message and could not do it
                    if let status = object?["status"] as? String, status != "ok" {
                        CLI.warn("The extension could not \(action): \(object?["message"] as? String ?? "unknown reason")")
                    }
                    completion?(object)
                }
            }
        } catch {
            // the message could not even be sent: the tunnel is not really up
            CLI.warn("Could not send \"\(action)\" to the extension: \(error.localizedDescription)")
            DispatchQueue.main.async { completion?(nil) }
        }
    }

    // MARK: - control channel (WP09)

    private func startControlServer() {
        guard controlServer == nil else { return }
        let server = ControlChannelServer { [weak self] request in
            guard let self = self else {
                return ControlResponse.failure(code: "unavailable", message: "The controller is stopping.")
            }
            return self.handleControl(request)
        }
        do {
            try server.start()
            controlServer = server
        } catch let error as ControlChannelError {
            CLI.warn("The local control channel could not start: \(error.message)")
        } catch {
            CLI.warn("The local control channel could not start: \(error.localizedDescription)")
        }
    }

    // Asks the extension over the provider channel from the control thread.
    // The send is put on the main loop and the answer is waited for with a
    // bounded wait: a channel that does not answer must not hold the control
    // server for ever.
    private func controlProviderResponse(_ message: [String: Any], timeout: TimeInterval = 2) -> Any? {
        let session: NETunnelProviderSession? = DispatchQueue.main.sync {
            guard self.started, !self.stopping, self.providerChannelAvailable else { return nil }
            return self.session
        }
        guard let session = session,
              let data = try? JSONSerialization.data(withJSONObject: message) else { return nil }
        var answer: Any?
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            do {
                try session.sendProviderMessage(data) { response in
                    if let response = response {
                        answer = try? JSONSerialization.jsonObject(with: response)
                    }
                    done.signal()
                }
            } catch {
                done.signal()
            }
        }
        if done.wait(timeout: .now() + timeout) == .timedOut { return nil }
        return answer
    }

    private func handleControl(_ request: ControlRequest) -> ControlResponse {
        switch request.command ?? "" {
        case "status":
            let state = DispatchQueue.main.sync { () -> (up: Bool, name: String?, channel: Bool) in
                let up = self.started && !self.stopping && self.session != nil
                return (up, self.profile?.name, self.providerChannelAvailable)
            }
            guard state.up else {
                return ControlResponse.failure(code: "unavailable", message: "The tunnel is not up.")
            }
            let status = ControlStatus(controller: "cli", running: true, mode: "tunnel",
                                       profile: state.name, pid: getpid(), flows: nil,
                                       providerChannel: state.channel ? "open" : "closed")
            return ControlResponse(ok: true, status: status)
        case "flows":
            let state = DispatchQueue.main.sync { () -> (ready: Bool, proxies: [CLIProxy]) in
                let ready = self.started && !self.stopping && self.session != nil && self.providerChannelAvailable
                return (ready, self.profile?.proxies ?? [])
            }
            guard state.ready else {
                return ControlResponse.failure(code: "unavailable",
                                               message: "The extension does not answer over the provider channel; the live connections cannot be listed.")
            }
            guard let rows = controlProviderResponse(["action": "getFlows"]) as? [[String: Any]] else {
                return ControlResponse.failure(code: "unavailable",
                                               message: "The extension did not answer with the list of live connections.")
            }
            let flows = rows.compactMap { CLIControl.flow(fromExtensionRow: $0, proxies: state.proxies) }
            return ControlResponse(ok: true, flows: flows)
        case "kill":
            guard let id = request.id, id > 0 else {
                return ControlResponse.failure(code: "bad_request", message: "kill needs a flow id.")
            }
            guard let answer = controlProviderResponse(["action": "killFlow", "id": id]) as? [String: Any] else {
                return ControlResponse.failure(code: "unavailable",
                                               message: "The extension does not answer over the provider channel; the connection cannot be closed.")
            }
            let killed = (answer["killed"] as? Bool) ?? false
            if killed { return ControlResponse(ok: true, killed: true) }
            return ControlResponse(ok: false, code: "not_found", error: "No live connection with id \(id).", killed: false)
        case "reload":
            guard let spec = profileSpec else {
                return ControlResponse.failure(code: "unavailable",
                                               message: "The profile of this controller is not known, so it cannot be reloaded.")
            }
            guard spec != "-" else {
                return ControlResponse.failure(code: "unavailable",
                                               message: "The profile was read from standard input and cannot be reloaded.")
            }
            let reloaded: CLIProfile
            do {
                reloaded = try CLI.loadProfile(spec)
            } catch let error as CLIProfileError {
                return ControlResponse.failure(code: "reload_failed", message: error.message)
            } catch {
                return ControlResponse.failure(code: "reload_failed", message: error.localizedDescription)
            }
            let errors = CLIProfileLoader.errors(for: reloaded)
            if !errors.isEmpty {
                return ControlResponse.failure(code: "reload_failed",
                                               message: "The profile can't be used:\n  - " + errors.map { CLIText.safe($0) }.joined(separator: "\n  - "))
            }
            var sent = false
            DispatchQueue.main.sync {
                self.profile = reloaded
                if self.started, !self.stopping, let session = self.session {
                    self.applyDNSProxy()
                    self.sendProfile(session: session, profile: reloaded, providerChannel: self.providerChannelAvailable)
                    sent = true
                }
            }
            guard sent else {
                return ControlResponse.failure(code: "unavailable", message: "The tunnel is not up.")
            }
            return ControlResponse(ok: true, reloaded: true, message: "Profile reloaded.")
        default:
            return ControlResponse.failure(code: "unknown_command", message: "Unknown command.")
        }
    }

    // MARK: - logs

    private func startLogPolling() {
        logTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.pollLogs() }
    }

    // the extension answers with at most 100 entries and keeps 500, so when a burst fills an
    // answer, ask again straight away instead of waiting a second and losing the oldest lines.
    // never two requests at once.
    private func pollLogs() {
        // The extension writes every decision it made to the unified log, and a
        // build that is not signed by a developer cannot read it back over the
        // message channel. So the log is followed there instead.
        if !providerChannelAvailable {
            followUnifiedLog()
            return
        }
        guard !polling, !stopping, let session = session, let data = try? JSONSerialization.data(withJSONObject: ["action": "getLogs"]) else { return }
        polling = true
        do {
            try session.sendProviderMessage(data) { response in
                DispatchQueue.main.async {
                    self.polling = false
                    guard let response = response, let logs = (try? JSONSerialization.jsonObject(with: response)) as? [[String: String]] else { return }
                    self.print(logs)
                    if logs.count >= 100 { self.pollLogs() }
                }
            }
        } catch {
            polling = false
        }
    }

    // Follows the unified log and prints what the extension writes.
    //
    // The message channel is how a build that is signed by a developer reads
    // the log. A build that is not signed follows the unified log instead: the
    // extension writes every decision it made there.
    private func followUnifiedLog() {
        guard !stopping else { return }
        // the poll runs every second: the tool is started once and left alone
        guard !unifiedLogStarted else { return }
        unifiedLogStarted = true
        let show: (ExtensionLogReader.Line) -> Void = { [weak self] line in
            guard let self = self else { return }
            // the lines about the traffic of the flows are the bookkeeping of the app and the
            // extension, not something to read: they come every second
            guard line.flowEvent == nil, line.proxyTotals == nil else { return }
            let stamp = self.timestampFormatter.string(from: line.date)
            // the same split the message channel uses: the connections need the
            // loudest level, the rest is for the level that wants everything but
            // is too noisy for the one in between
            if line.connection != nil {
                guard self.verbose >= 2 else { return }
                CLI.say("[\(stamp)] " + CLIText.safe(line.text))
            } else {
                guard self.verbose == 1 || self.verbose == 3 else { return }
                CLI.say("[\(stamp)] [\(line.level)] " + CLIText.safe(line.text))
            }
        }

        // the minute before, so a run that starts while traffic is flowing
        // shows something, and then the tool follows the log as it grows
        UnifiedLogBacklog.read(seconds: 60) { [weak self] lines in
            guard let self = self, !self.stopping else { return }
            for line in lines { show(line) }
            let tail = UnifiedLogTail()
            tail.onLines = { lines in
                for line in lines { show(line) }
            }
            tail.onFailure = { reason in
                CLI.warn(ExtensionLogReader.unreadableReason(reason))
            }
            self.unifiedLogTail = tail
            tail.start()
        }
    }

    // one write per answer, not one per line. everything in an entry came from outside (process
    // names, DNS names, a proxy's reply), so it is made safe to show in a terminal first
    private func print(_ logs: [[String: String]]) {
        let now = clock.string(from: Date())
        var lines: [String] = []
        for log in logs {
            if log["type"] == "connection" {
                guard verbose >= 2 else { continue }
                lines.append("[\(now)] \(CLIText.safe(log["protocol"] ?? "?")) \(CLIText.safe(log["process"] ?? "?")) -> \(CLIText.safe(log["destination"] ?? "?")):\(CLIText.safe(log["port"] ?? "?")) via \(CLIText.safe(log["proxy"] ?? "?"))")
            } else {
                guard verbose == 1 || verbose == 3 else { continue }
                lines.append("[\(now)] [\(CLIText.safe(log["level"] ?? "INFO"))] \(CLIText.safe(log["message"] ?? ""))")
            }
        }
        if !lines.isEmpty { CLI.say(lines.joined(separator: "\n")) }
    }

    // MARK: - stopping

    // Ctrl+C, kill, and closing the Terminal window (SIGHUP) all clean up. SIGKILL can't be caught
    private func installSignalHandlers() {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in self?.stop(code: 0) }
            source.resume()
            signalSources.append(source)
        }
    }

    // called when our output went away
    func stopFromOutside(reason: String?) {
        DispatchQueue.main.async { self.stop(code: 0) }
    }

    private func fail(_ message: String) {
        FileHandle.standardError.write(Data(("ERROR: " + CLIText.lines(message) + "\n").utf8))
        stop(code: 1)
    }

    // clear the rules and the proxies (so nothing keeps redirecting to a stopped tool), then stop the tunnel
    private func stop(code: Int32) {
        guard !stopping else { return }
        stopping = true
        controlServer?.stop()
        controlServer = nil
        logTimer?.invalidate()
        // the tool that follows the log is a process of its own: it goes with
        // the command
        unifiedLogTail?.stop()
        guard let session = session else { exit(code) }
        if !started {
            // stopped while still starting: the tunnel may be up already, don't leave it running
            session.stopTunnel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(code) }
            return
        }
        CLI.say("Stopping...")
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(code) }   // never hang if the extension doesn't answer
        RuleManager.clearRules(session: session) { _, _ in
            self.send(["action": "clearConfig"]) { _ in
                session.stopTunnel()
                CLI.say("Rules cleared, tunnel stopped.")
                exit(code)
            }
        }
    }
}
