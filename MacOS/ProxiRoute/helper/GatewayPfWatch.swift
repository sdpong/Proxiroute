import Foundation

// The watch of the rules of the filter.
//
// The rules of the gateway belong to the machine, and the machine takes them
// back now and then: something tells the filter to read its own rules again,
// and the rules of the gateway go with them. The helper puts them back, but
// until now nothing said who took them.
//
// The watch is what says it. It looks at the filter from time to time, and
// when the rules of the gateway are not in it any more, it writes down
// everything that can be known about that moment:
//
//   - what the filter says about itself: how long it has been on, and how
//     many rules it holds. Those two numbers are the fingerprint of the
//     ruleset - when the ruleset is replaced, they are the ones of the rules
//     that replaced it.
//   - what is in the filter now: the rules of somebody else, or nothing at
//     all. That is what says whose rules took the place of ours.
//   - when the files were last written.
//   - and who ran the tool that changes the rules.
//
// The last one is the one that answers the question that has been open since
// the twelfth round: who took the rules of the gateway away.
//
// The watch is a value with no door to the machine in it, so that it can be
// looked at and tried without a filter and without root.

// What the filter says about itself.
//
// The filter is asked with "pfctl -s info", and it answers with how long it
// has been on and how many rules it holds.
struct PfFingerprint: Equatable {
    // whether the filter is on
    let enabled: Bool
    // how long the filter has been on, when it says so
    let enabledFor: TimeInterval?
    // how many rules the filter holds, when it says so
    let ruleCount: Int?
    // what the filter said
    let text: String

    init(text: String) {
        self.text = text
        self.enabled = text.contains("Status: Enabled")
        self.enabledFor = PfFingerprint.seconds(in: text)
        self.ruleCount = PfFingerprint.count(in: text)
    }

    // How long the filter has been on.
    //
    // The filter says it like this: "Status: Enabled for 0 days 00:12:34
    // Debug: Not". The days are there only when there are any, the number of
    // them is a word of its own, and the clock is there always.
    static func seconds(in text: String) -> TimeInterval? {
        guard let mark = text.range(of: "Enabled for ") else { return nil }
        let rest = text[mark.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = rest.split(separator: " ").map(String.init)
        var days: TimeInterval = 0
        var clock: TimeInterval?
        for (index, token) in tokens.enumerated() {
            if token.hasSuffix("day") || token.hasSuffix("days") {
                // the number of the days is the word in front of it: "2 days"
                if index > 0, let number = Double(tokens[index - 1]) {
                    days = number
                } else {
                    let number = token.hasSuffix("days") ? token.dropLast(4) : token.dropLast(3)
                    days = Double(number) ?? 0
                }
            } else if token.contains(":") {
                let parts = token.split(separator: ":")
                if parts.count == 3,
                   let hours = Double(parts[0]), let minutes = Double(parts[1]), let seconds = Double(parts[2]) {
                    clock = hours * 3600 + minutes * 60 + seconds
                }
            }
        }
        guard let clock else { return nil }
        return days * 86400 + clock
    }

    // How many rules the filter holds.
    //
    // The filter says it like this: "Rule count: 42 Match: 0".
    static func count(in text: String) -> Int? {
        guard let mark = text.range(of: "Rule count:") else { return nil }
        let rest = text[mark.upperBound...].trimmingCharacters(in: .whitespaces)
        let digits = rest.prefix(while: { $0.isNumber })
        return Int(digits)
    }

    // What the watch says about the fingerprint, in one line.
    var summary: String {
        var parts: [String] = []
        parts.append(self.enabled ? "the filter is on" : "the filter is off")
        if let enabledFor = enabledFor {
            parts.append("it has been on for \(Int(enabledFor)) seconds")
        }
        if let ruleCount = ruleCount {
            parts.append("it holds \(ruleCount) rules")
        }
        return parts.joined(separator: ", ")
    }
}

// The watch of the rules.
//
// It remembers what it saw last, and it says something when the rules of the
// gateway are not in the filter any more.
struct PfWatch {

    // The fingerprint of the last look.
    private(set) var lastFingerprint: PfFingerprint?

    // Whether the rules of the gateway were in the filter the last time.
    private(set) var lastRulesInPlace: Bool?

    // When the rules of the gateway were last seen in the filter.
    private(set) var lastSeenAt: Date?

    // What happened when the rules went away.
    struct Incident: Equatable {
        // when the watch saw it
        let at: Date
        // when the rules were last seen in the filter
        let seenAt: Date?
        // what the filter says about itself now
        let fingerprint: PfFingerprint
    }

    // What the watch saw, and what it has to say about it.
    //
    // Nothing is said while the rules stay where they are. Something is said
    // when they are not in the filter any more and they were in it a moment
    // ago: that is the moment that nobody wrote down until now.
    mutating func note(fingerprint: PfFingerprint, rulesInPlace: Bool, now: Date) -> Incident? {
        let wasThere = lastRulesInPlace
        let seenAt = lastSeenAt
        lastFingerprint = fingerprint
        lastRulesInPlace = rulesInPlace
        if rulesInPlace {
            lastSeenAt = now
            return nil
        }
        // the first look is not an incident: the watch does not know yet
        // whether the rules were ever in the filter
        guard wasThere == true else { return nil }
        return Incident(at: now, seenAt: seenAt, fingerprint: fingerprint)
    }
}

// The mark that our own scripts leave.
//
// The scripts of the app change the rules of the filter as well: they put the
// rules of the machine back when the helper is installed or taken away. They
// leave a mark with the time of it, so that a watch which sees the rules go
// away can say "we did it" instead of looking for somebody else.
//
// The mark is a file in /var/run, and it is written by a program of root.
enum PfTouchMark {

    // where the mark is
    static let path = "/var/run/com.sdpong.proxiroute.pf.touched"

    // The time of the mark, in a form that can be read back.
    static let stampFormat = "yyyy-MM-dd HH:mm:ss"

    // A mark that says who touched the rules and when.
    static func write(_ reason: String, now: Date = Date()) {
        let formatter = DateFormatter()
        formatter.dateFormat = stampFormat
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let text = "\(formatter.string(from: now)) \(reason)\n"
        let url = URL(fileURLWithPath: path)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        } catch {
            // a mark that could not be written is not a reason to stop the
            // machine: the watch simply does not know that we did it
        }
    }

    // The mark that is there, when there is one.
    static func read(now: Date = Date()) -> (at: Date, reason: String)? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = stampFormat
        formatter.locale = Locale(identifier: "en_US_POSIX")
        guard let at = formatter.date(from: String(parts[0]) + " " + String(parts[1])) else { return nil }
        let reason = parts.count > 2 ? String(parts[2]) : ""
        return (at: at, reason: reason)
    }

    // Whether a mark is about this moment.
    //
    // The mark is only about the moment when it is near enough: a mark of
    // yesterday says nothing about what happened a minute ago.
    static func isNear(_ mark: (at: Date, reason: String)?, to now: Date, within: TimeInterval = 120) -> Bool {
        guard let mark else { return false }
        return abs(now.timeIntervalSince(mark.at)) <= within
    }
}

// Where the incidents are written.
//
// The file is written by the helper, which is a program of root, and it is
// left readable: the person in front of the machine has to be able to read
// what the machine said about itself.
enum PfIncidentLog {

    // where the incidents are
    static let path = "/var/log/com.sdpong.proxiroute.pf.incidents.log"

    // Adds lines to the file of the incidents.
    static func append(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil,
                                           attributes: [.posixPermissions: 0o644])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    }
}

// The watch of the tool that changes the rules.
//
// The rules of the filter are changed with one tool: pfctl. The tool that
// watches the system says which programs are run, and the lines that mention
// that tool are kept.
//
// It is the way the question "who took the rules of the gateway away" gets
// an answer: the line says which program ran the tool, and which program ran
// that one.
//
// Two things were missing, and both of them are fixed here.
//
// The first one: the watch of the programs says which programs are *run*, and
// nothing else. A program that writes the rules of the filter itself - that
// opens /dev/pf and puts the rules in - is not seen at all by it. The watch
// of the files is the one that sees it, and it is started for a short while
// when something goes wrong, so that the one that is wrong is caught in the
// act the second time it does it.
//
// The second one: the lines were kept in the memory of the helper, and the
// memory is gone when the helper is restarted. Every line is written down as
// it is seen now, so the question "who ran the tool on this machine lately"
// has an answer even on a day when nothing went wrong.
//
// The watch is quiet when it cannot be started. A machine that does not let
// the helper watch the system is a machine where the question stays open, and
// that is said once and not every few seconds.
final class PfToolWatch {

    // how many lines are kept
    static let limit = 40

    // the lines that mention the tool, the oldest first
    private(set) var lines: [String] = []

    // the lines that mention the tool and are not about a process of ours
    //
    // The helper asks the filter about itself four times every five seconds,
    // and the watch of the system sees every one of them. Those are ours, and
    // they are kept apart: the question is who did it, and the answer cannot
    // be a question of ours.
    private(set) var linesOfOthers: [String] = []

    // the tool that watches the system
    private var process: Process?

    // The pipe the words of the watch come through.
    //
    // It is kept and not the reading end of it: the reading end belongs to
    // the thread that reads it, and nobody else may close it.
    private var watchPipe: Pipe?

    // the short watch of the files, which is started when something is wrong
    private var burstProcess: Process?
    private var burstWatchPipe: Pipe?

    // whether the watch of the programs is wanted, and the mode it watches
    private var watching = false
    private var watchMode: [String] = []

    // How long one fs_usage instance is allowed to live.
    //
    // fs_usage keeps growing in memory while it runs on this system, so the
    // watch is made of short instances that are replaced one after another
    // while the watch is wanted. The memory of the watch stays bounded.
    static let instanceSeconds = 60

    private let lock = NSLock()

    // where the lines go as they are seen
    //
    // It is the ledger of the tools, and it is a file: the lines are written
    // down as they come in, and not only when something goes wrong.
    var sink: ((String) -> Void)?

    // Starts the watch.
    //
    // The watch of the system is a program of root, and the helper is one.
    func start() {
        self.startWatching(mode: ["exec"])
    }

    // Starts the watch with a mode of its own.
    //
    // The mode "exec" says which programs are run, and the mode "filesys"
    // says which files are opened and written. The second one says much more,
    // and it costs much more: it is the watch of the whole machine.
    func startWatching(mode: [String]) {
        lock.lock()
        defer { lock.unlock() }
        guard !watching else { return }

        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/fs_usage") else {
            lines.append("the tool that watches the system is not there")
            return
        }
        watching = true
        watchMode = mode
        launchWatchLocked(mode: mode)
        let monitor = Thread { [weak self] in self?.monitorWatch() }
        monitor.start()
    }

    // Starts one bounded instance of fs_usage. The lock is held by the caller.
    private func launchWatchLocked(mode: [String]) {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/fs_usage") else {
            lines.append("the tool that watches the system is not there")
            watching = false
            return
        }

        let watcher = Process()
        watcher.executableURL = URL(fileURLWithPath: "/usr/bin/fs_usage")
        // only the programs that are run: the tool is asked for the events of
        // the programs and not for the events of the files, or it would say
        // what every program of the machine reads and writes
        watcher.arguments = ["-w", "-f", mode.joined(separator: ",")]
        watcher.arguments?.append(contentsOf: ["-t", "\(PfToolWatch.instanceSeconds)"])
        watcher.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        watcher.standardOutput = pipe
        watcher.standardError = pipe

        do {
            try watcher.run()
        } catch {
            lines.append("the watch of the system could not be started: \(error.localizedDescription)")
            watching = false
            return
        }

        process = watcher
        // The writing end of the pipe is kept, and not the reading end.
        //
        // The reading end belongs to the thread that reads it, and nobody
        // else may close it: a handle that is closed under a thread that is
        // reading it raises an exception in Foundation that Swift cannot
        // catch, and the helper goes down in the middle of turning the
        // gateway off.
        watchPipe = pipe

        let reader = PfWatchReader(handle: pipe.fileHandleForReading)
        let thread = Thread { [weak self] in reader.read { line in self?.record(line) } }
        thread.start()
    }

    // Replaces the instance when its short life is over, while the watch is
    // still wanted. The lock is not held while the tool is waited for.
    private func monitorWatch() {
        while true {
            lock.lock()
            let active = watching
            let current = process
            let mode = watchMode
            lock.unlock()
            guard active, let current else { return }
            current.waitUntilExit()
            lock.lock()
            if !watching || process !== current {
                lock.unlock()
                return
            }
            if let pipe = watchPipe {
                ToolRunner.close(pipe.fileHandleForWriting)
            }
            process = nil
            watchPipe = nil
            launchWatchLocked(mode: mode)
            lock.unlock()
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    // Watches the files of the machine for a short while.
    //
    // It is the watch that sees a program that writes the rules of the filter
    // itself instead of running the tool that writes them. It is heavy, so it
    // is not left running: it is started when something goes wrong, and it is
    // stopped by itself after the time it was given.
    func startBurst(seconds: Int) {
        lock.lock()
        defer { lock.unlock() }
        // one at a time: the burst is the second watch, not a third one
        if burstProcess != nil { return }

        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/fs_usage") else { return }

        let watcher = Process()
        watcher.executableURL = URL(fileURLWithPath: "/usr/bin/fs_usage")
        watcher.arguments = ["-w", "-f", "filesys"]
        watcher.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        watcher.standardOutput = pipe
        watcher.standardError = pipe

        do {
            try watcher.run()
        } catch {
            lines.append("the watch of the files could not be started: \(error.localizedDescription)")
            return
        }

        burstProcess = watcher
        burstWatchPipe = pipe

        let reader = PfWatchReader(handle: pipe.fileHandleForReading)
        let thread = Thread { [weak self] in reader.read { line in self?.record(line) } }
        thread.start()

        // the burst ends by itself
        let stopper = Thread { [weak self] in
            for _ in 0..<max(1, seconds) {
                Thread.sleep(forTimeInterval: 1.0)
            }
            self?.stopBurst()
        }
        stopper.start()
    }

    // Stops the short watch of the files.
    func stopBurst() {
        lock.lock()
        let watcher = burstProcess
        let pipe = burstWatchPipe
        burstProcess = nil
        burstWatchPipe = nil
        lock.unlock()

        PfToolWatch.stopTheWatch(watcher: watcher, pipe: pipe)
    }

    // Stops the watch.
    func stop() {
        lock.lock()
        let watcher = process
        let pipe = watchPipe
        process = nil
        watchPipe = nil
        watching = false
        lock.unlock()

        PfToolWatch.stopTheWatch(watcher: watcher, pipe: pipe)
        self.stopBurst()
    }

    // Stops a watch of the system.
    //
    // The tool is told to stop, and the writing end of the pipe is closed.
    //
    // The reading end is not touched: it belongs to the thread that reads
    // it, and a handle that is closed under a thread that is reading it
    // raises an exception in Foundation that Swift cannot catch. The
    // exception goes straight through the helper: the helper of the gateway
    // mode goes down in the middle of turning the gateway off, the system
    // brings it back, and the gateway is on again with a helper that knows
    // nothing about it.
    //
    // The reader sees the end of the pipe when the writing end is closed,
    // and it closes the reading end on its way out - which is the only one
    // that may close it.
    static func stopTheWatch(watcher: Process?, pipe: Pipe?) {
        watcher?.terminate()
        if let pipe = pipe {
            // the writing end of the pipe goes away, and the reader sees the
            // end of the words
            ToolRunner.close(pipe.fileHandleForWriting)
        }
    }

    // The lines that were seen, the newest last.
    func seenLines() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    // The lines that were seen and that are not about a process of ours.
    func seenLinesOfOthers() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return linesOfOthers
    }

    // The name of the program that is responsible for the line.
    //
    // The watch of the system writes the line like this:
    //
    //     08:53:25.568133  execve       /sbin/pfctl   0.000815   bash.7971967
    //
    // The name of the program that did the thing is the last word, and the
    // number behind it is the number of the thread that did it - not the
    // number of the process: the shell above had the number 49320 and the
    // thread 7971967. So the name is what says who did it.
    //
    // The name is cut to sixteen characters by the watch of the system, and
    // the name of the helper is longer than that.
    static func responsibleName(in line: String) -> String? {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard let last = parts.last.map(String.init) else { return nil }
        // the name and the number of the thread are in the same word
        guard let dot = last.lastIndex(of: ".") else { return last }
        let number = last[last.index(after: dot)...]
        // a name that ends in a number is a name and a number; a name that
        // does not is a name and nothing else
        if !number.isEmpty, number.allSatisfy({ $0.isNumber }) {
            let name = String(last[..<dot])
            return name.isEmpty ? nil : name
        }
        return last
    }

    // The name of this program as the watch of the system writes it.
    //
    // The name is cut to sixteen characters by the watch of the system, and
    // the name of the helper is longer than that: so it is cut here in the
    // same way, or the helper would not recognise its own voice.
    static let ownName: String = {
        let name = ProcessInfo.processInfo.processName
        return name.count > 16 ? String(name.prefix(16)) : name
    }()

    // Whether the line is about a program of ours.
    static func isOurs(_ line: String) -> Bool {
        guard let name = PfToolWatch.responsibleName(in: line) else { return false }
        return name == PfToolWatch.ownName
    }

    // The line as it is written down, with the mark of whose it is.
    static func marked(_ line: String) -> String {
        return PfToolWatch.isOurs(line) ? "[ours] \(line)" : "[other] \(line)"
    }

    // The line in words: who did it, and what did they run.
    static func describe(_ line: String) -> String {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        let responsible = parts.last.map(String.init) ?? "somebody"
        let event = parts.count >= 2 ? String(parts[1]) : "?"
        let path = parts.count >= 3 ? String(parts[2]) : "?"
        return "\(responsible) ran \(path) (\(event))"
    }

    // Keeps a line when it is about the rules.
    //
    // The watch of the system says everything the machine does, and only the
    // lines that are about the rules are kept: the tool that changes the
    // rules, the device the rules are put in, and the files the rules come
    // from.
    func record(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return }
        if trimmed.contains("pfctl") || trimmed.contains("/dev/pf")
            || trimmed.contains("/etc/pf.conf") || trimmed.contains("/etc/pf.anchors") {
            keep(trimmed)
        }
    }

    // Keeps one line, and lets the oldest ones go.
    private func keep(_ line: String) {
        lock.lock()
        lines.append(line)
        if lines.count > PfToolWatch.limit {
            lines.removeFirst(lines.count - PfToolWatch.limit)
        }
        if !PfToolWatch.isOurs(line) {
            linesOfOthers.append(line)
            if linesOfOthers.count > PfToolWatch.limit {
                linesOfOthers.removeFirst(linesOfOthers.count - PfToolWatch.limit)
            }
        }
        let sink = self.sink
        lock.unlock()

        // The line is written down as it is seen.
        //
        // The memory of the helper is gone when the helper is restarted, and
        // the one that changed the rules may do it once and never again: the
        // line has to be in a file to be of any use the next day.
        sink?(line)
    }
}

// The reader of the words of the watch of the system.
//
// The handle of the reading belongs to the reader and to nobody else.
//
// A handle that is closed while a thread is reading it raises an exception in
// Foundation that Swift cannot catch, and the exception goes straight through
// the helper: the helper of the gateway mode goes down in the middle of
// turning the gateway off, the system brings it back, and the gateway is on
// again with a helper that knows nothing about it.
//
// That is not a guess. It is what happened on the seventeenth of November,
// when the gateway was turned off for the first time in a long time: the
// helper died with "libc++abi: terminating due to uncaught exception of type
// NSException", and the stack of the crash said that the exception was
// raised inside "availableData" - which is where the reader was.
//
// So the reader closes the handle when it is done with it, and everybody else
// leaves it alone. The way to make the reader stop is to close the writing
// end of the pipe: the reader then sees the end of the words and goes.
final class PfWatchReader {

    // The handle of the reading.
    private let handle: FileHandle

    init(handle: FileHandle) {
        self.handle = handle
    }

    // Reads what the watch of the system says, until there is nothing more.
    //
    // Every line is given to the closure as it is read.
    func read(_ onLine: (String) -> Void) {
        while true {
            let data = handle.availableData
            if data.isEmpty { break }
            // The bytes are read as they are: one byte that is not utf-8 does
            // not make the whole of the reading go away.
            //
            // It did on this machine on the thirtieth of November 2026: the
            // watch of the rules read one line with a byte that is not utf-8
            // in it, and the reading of that moment was empty - and the watch
            // of the rules is the watch that puts the rules of the gateway
            // back when the machine takes them away.
            let text = String(decoding: data, as: UTF8.self)
            for line in text.split(separator: "\n") {
                onLine(String(line))
            }
        }
        // The handle is closed here and nowhere else: this is the thread that
        // was reading it, and it is the only one that may close it.
        ToolRunner.close(handle)
    }
}
