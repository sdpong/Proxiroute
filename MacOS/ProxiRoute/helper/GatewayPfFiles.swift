import Foundation
#if canImport(Darwin)
import Darwin
#endif

// The watch of the files the rules of the filter live in.
//
// The filter is not a file: it is a set of rules in the kernel. The rules come
// from files, and a file can be changed without the filter being told - the
// filter is told by a tool, and the tool is run by somebody.
//
// Two things can happen to the files of the rules, and the watch of the system
// sees neither of them:
//
//   - a file is written: the rules of the machine, the anchors of the machine,
//     or the file of the gateway are changed.
//   - a file is taken away: an anchor of somebody else is removed from the
//     folder the anchors live in.
//
// Both of them happened on this machine and neither of them was written down.
// Six anchor files of a client that was uninstalled a long time ago were taken
// away at 02:05 on the seventeenth of November, and the only trace of it is
// the time of the folder they were in - the folder says when it changed, and
// it does not say who changed it.
//
// So the files are watched as well. The watch is cheap: the state of three
// paths is asked for every five seconds, and a change is written down. The
// time of the change is not the time of the look - it is the time the file
// itself says it was written at, which is the exact moment of the act.

// The state of one path on the disk.
struct PfFileState: Equatable {
    // the path that was looked at
    let path: String
    // whether the path is there at all
    let exists: Bool
    // whether it is a folder
    let isDirectory: Bool
    // how big it is
    let size: Int
    // when it was written last
    let modified: Date?
    // which file it is
    let inode: UInt64
    // the names in it, when it is a folder
    let children: [String]

    // A line that says what this path looks like.
    var summary: String {
        guard self.exists else { return "\(self.path): not there" }
        if self.isDirectory {
            let names = self.children.isEmpty ? "empty" : self.children.joined(separator: ", ")
            return "\(self.path): a folder with \(names)"
        }
        let when = self.modified.map { PfFileWatch.stamp($0) } ?? "an unknown time"
        return "\(self.path): \(self.size) bytes, written at \(when)"
    }

    // What changed between this state and an earlier one.
    //
    // It is what is written down, and it says what happened in words: a file
    // was written, a file was taken away, a folder lost a name or gained one.
    // The first look is not a change: the watch does not know yet what the
    // files looked like before, and a file that was always there is not news.
    func difference(from earlier: PfFileState?) -> String? {
        guard let earlier = earlier else { return nil }
        if earlier.exists != self.exists {
            if self.exists {
                return "\(self.path) appeared: \(self.summary)"
            }
            return "\(self.path) was taken away (it was \(earlier.summary))"
        }
        guard self.exists else { return nil }

        if self.isDirectory {
            let gone = earlier.children.filter { !self.children.contains($0) }
            let new = self.children.filter { !earlier.children.contains($0) }
            if !gone.isEmpty || !new.isEmpty {
                var parts: [String] = []
                if !gone.isEmpty { parts.append("lost \(gone.joined(separator: ", "))") }
                if !new.isEmpty { parts.append("gained \(new.joined(separator: ", "))") }
                return "\(self.path) changed its names: \(parts.joined(separator: "; "))"
            }
            if earlier.modified != self.modified {
                return "\(self.path) was written: \(self.summary)"
            }
            return nil
        }

        if earlier.size != self.size || earlier.modified != self.modified || earlier.inode != self.inode {
            return "\(self.path) was written: \(self.summary)"
        }
        return nil
    }
}

// The paths that are watched.
//
// The first one is the file the system itself reads, the second one is the
// folder the anchors of everybody are in, the third one is the file the
// rules of the gateway are in while they are in place - in the old place, in
// the rules of the machine - and the fourth one is the file the rules of the
// gateway are in when they are in an anchor of their own.
enum PfWatchedFiles {
    static let paths = [
        "/etc/pf.conf",
        "/etc/pf.anchors",
        "/var/run/com.sdpong.proxiroute.pf.rules",
        GatewayAnchor.rulesPath,
    ]

    // The state of one path.
    static func state(of path: String) -> PfFileState {
        var info = stat()
        guard stat(path, &info) == 0 else {
            return PfFileState(path: path, exists: false, isDirectory: false,
                               size: 0, modified: nil, inode: 0, children: [])
        }
        let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
        var children: [String] = []
        if isDirectory {
            children = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
        }
        return PfFileState(path: path,
                           exists: true,
                           isDirectory: isDirectory,
                           size: Int(info.st_size),
                           modified: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)),
                           inode: UInt64(info.st_ino),
                           children: children)
    }

    // The state of every watched path.
    static func allStates() -> [PfFileState] {
        return PfWatchedFiles.paths.map { PfWatchedFiles.state(of: $0) }
    }
}

// The watch of the files of the rules.
//
// It remembers what the files looked like the last time, and it says something
// when they do not look the same any more.
struct PfFileWatch {

    // what was seen last
    private(set) var lastStates: [String: PfFileState] = [:]

    // The changes since the last look.
    //
    // Nothing is said on the first look: the watch does not know yet what the
    // files looked like before, and it must not call every file of the machine
    // a change.
    mutating func note(states: [PfFileState]) -> [String] {
        var changes: [String] = []
        for state in states {
            if let difference = state.difference(from: self.lastStates[state.path]) {
                changes.append(difference)
            }
        }
        self.lastStates = Dictionary(uniqueKeysWithValues: states.map { ($0.path, $0) })
        return changes
    }

    // The state of every watched path, as lines.
    func snapshotLines() -> [String] {
        return self.lastStates.keys.sorted().compactMap { self.lastStates[$0]?.summary }
    }

    // The time, in a form that a person can read.
    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }
}

// The processes of the machine, looked at by their name.
//
// The watch of the system says which program did the thing, and it says it
// with the name of the program: "bash.7971967". The name of a program is not
// the whole of it - a shell is called bash and it may be running a script of
// the night, and a daemon is called by a short name and lives in a folder
// somewhere. The number behind the name is the number of the thread and not
// the number of the process, so the process has to be looked for by its name.
//
// It is looked for while it is still running: a program that is done is not
// in the list any more, and the question "which one was it" would have no
// answer left.
enum ProcessWatch {

    // The programs with this name, as they are right now.
    //
    // Every one of them is written down with the whole of its command: the
    // name of the program is the last part of the path, and the path is what
    // says which copy of the program it is.
    static func processes(named name: String) -> [String] {
        guard let result = ToolRunner.run("/bin/ps", ["-axo", "pid=,ppid=,user=,command="]) else {
            return []
        }
        var found: [String] = []
        for line in result.text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard ProcessWatch.programName(of: trimmed) == name else { continue }
            found.append(trimmed)
        }
        return found
    }

    // The name of the program a line of "ps" is about.
    //
    // The line is like this: "49320     1 root     /bin/bash /tmp/x.sh". The
    // program is the first word of it, and its name is the last part of its
    // path - and a shell that was started as a login shell has a dash in
    // front of its name.
    static func programName(of line: String) -> String? {
        let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard fields.count >= 4 else { return nil }
        let command = String(fields[3])
        guard let first = command.split(separator: " ").first.map(String.init) else { return nil }
        var name = first
        if let slash = name.lastIndex(of: "/") {
            name = String(name[name.index(after: slash)...])
        }
        if name.hasPrefix("-") { name = String(name.dropFirst()) }
        return name.isEmpty ? nil : name
    }
}

// The ledger of the tools that change the rules.
// The watch of the system keeps the lines it saw in its memory, and the memory
// is gone when the helper is restarted. The ledger is a file: every line that
// mentions the tool is written down as it is seen, so the question "who ran
// pfctl on this machine lately" has an answer even when nothing went wrong.
//
// It is written by a program of root and it is left readable: the person in
// front of the machine has to be able to read what the machine said about
// itself.
enum PfToolLedger {

    // where the ledger is
    static let path = "/var/log/com.sdpong.proxiroute.pf.tools.log"

    // how big the ledger may be before it is turned over
    //
    // The helper runs for days, and the ledger grows with every question the
    // helper asks the filter: four of them every five seconds. A file that
    // grows for ever is a file that fills the disk of the machine one day.
    static let limit = 4 * 1024 * 1024

    // Adds lines to the ledger.
    static func append(_ lines: [String], path: String = PfToolLedger.path) {
        guard !lines.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil,
                                           attributes: [.posixPermissions: 0o644])
        }
        // the ledger is turned over before it is written to, so that it never
        // grows past the limit
        PfToolLedger.turnOverIfItIsTooBig(path: path)
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    // The last lines of the ledger, the oldest first.
    //
    // It is the ledger and not the memory of the helper that says who did it:
    // the ledger has the programs that had that name at that moment, and the
    // memory has only the name.
    static func recentLines(limit: Int, path: String = PfToolLedger.path) -> [String] {
        guard let text = try? String(contentsOf: URL(fileURLWithPath: path),
                                      encoding: .utf8) else { return [] }
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.count > limit else { return lines }
        return Array(lines.suffix(limit))
    }

    // The lines of the ledger that are about somebody else.
    static func recentLinesOfOthers(limit: Int, path: String = PfToolLedger.path) -> [String] {
        let others = PfToolLedger.recentLines(limit: limit * 4, path: path).filter { $0.contains("[other]") }
        guard others.count > limit else { return others }
        return Array(others.suffix(limit))
    }

    // Turns the ledger over when it is too big.
    private static func turnOverIfItIsTooBig(path: String) {
        let url = URL(fileURLWithPath: path)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? Int, size > PfToolLedger.limit else { return }
        let old = URL(fileURLWithPath: path + ".1")
        try? FileManager.default.removeItem(atPath: old.path)
        try? FileManager.default.moveItem(atPath: path, toPath: old.path)
        FileManager.default.createFile(atPath: path, contents: nil,
                                       attributes: [.posixPermissions: 0o644])
    }
}
