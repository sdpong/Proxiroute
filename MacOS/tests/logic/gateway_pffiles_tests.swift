import Foundation

// The watch of the files the rules of the filter live in.
//
// The filter is a set of rules in the kernel, and the rules come from files.
// A file can be written without the filter being told, and a file can be
// taken away - and neither of the two is seen by the watch of the programs,
// which only says which programs are run.
//
// On this machine six anchor files of a client that was uninstalled a long
// time ago were taken away, and the only trace of it was the time of the
// folder they were in. So the files are watched as well, and this is what
// says what changed and when.
//
// Compiled as main.swift by run.sh.

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

// ---------------------------------------------------------------------------
// The state of one path.
// ---------------------------------------------------------------------------

func state(_ path: String,
           exists: Bool = true,
           isDirectory: Bool = false,
           size: Int = 100,
           modified: Date = Date(timeIntervalSince1970: 1_700_000_000),
           inode: UInt64 = 42,
           children: [String] = []) -> PfFileState {
    return PfFileState(path: path, exists: exists, isDirectory: isDirectory,
                       size: size, modified: modified, inode: inode, children: children)
}

// a file that was written is a change
let before = state("/etc/pf.conf", size: 100)
let after = state("/etc/pf.conf", size: 120)
let written = after.difference(from: before)
check("a file that was written is a change", written != nil)
check("the change says the file was written", written?.contains("was written") == true)
check("the change says how big the file is now", written?.contains("120 bytes") == true)

// a file that was not changed is not a change
check("a file that is the same is not a change", after.difference(from: after) == nil)

// a file that was taken away is a change
let gone = state("/etc/pf.anchors", exists: false)
let taken = gone.difference(from: before)
check("a file that was taken away is a change", taken != nil)
check("the change says it was taken away", taken?.contains("taken away") == true)

// a file that appeared is a change
let appeared = state("/etc/pf.conf").difference(from: state("/etc/pf.conf", exists: false))
check("a file that appeared is a change", appeared?.contains("appeared") == true)

// the first look is not a change
check("the first look of a path is not a change",
      state("/etc/pf.conf").difference(from: nil) == nil)

// a folder that lost a name is a change
let folderBefore = state("/etc/pf.anchors", isDirectory: true,
                         children: ["com.apple", "com.sangfor.app01", "com.sangfor.app02"])
let folderAfter = state("/etc/pf.anchors", isDirectory: true,
                        children: ["com.apple"])
let lost = folderAfter.difference(from: folderBefore)
check("a folder that lost a name is a change", lost != nil)
check("the change says which name was lost", lost?.contains("com.sangfor.app01") == true)
check("the change says that the second one was lost too", lost?.contains("com.sangfor.app02") == true)
check("the change does not say that the one that stayed was lost",
      lost?.contains("lost com.apple") != true)

// a folder that gained a name is a change
let gained = folderBefore.difference(from: folderAfter)
check("a folder that gained a name is a change", gained?.contains("gained") == true)

// the summary says what the path looks like
check("the summary of a file says how big it is", before.summary.contains("100 bytes"))
check("the summary of a folder says what is in it",
      folderBefore.summary.contains("com.sangfor.app01"))
check("the summary of a path that is not there says so",
      gone.summary.contains("not there"))

// ---------------------------------------------------------------------------
// The watch of the files.
// ---------------------------------------------------------------------------

var watch = PfFileWatch()

// the first look says nothing
check("the first look of the watch says nothing",
      watch.note(states: [before, folderBefore]).isEmpty)

// a change is said
let changes = watch.note(states: [after, folderAfter])
check("the watch says what changed", changes.count == 2)
check("the watch says that the file was written",
      changes.contains { $0.contains("/etc/pf.conf") && $0.contains("was written") })
check("the watch says that the folder lost its names",
      changes.contains { $0.contains("/etc/pf.anchors") && $0.contains("lost") })

// nothing changed the second time
check("the watch says nothing when nothing changed",
      watch.note(states: [after, folderAfter]).isEmpty)

// the watch knows what the files looked like
let snapshot = watch.snapshotLines()
check("the watch can say what the files look like", snapshot.count == 2)
check("the snapshot has the file of the machine", snapshot.contains { $0.contains("/etc/pf.conf") })

// ---------------------------------------------------------------------------
// The paths that are watched.
// ---------------------------------------------------------------------------

check("the rules of the machine are watched", PfWatchedFiles.paths.contains("/etc/pf.conf"))
check("the folder of the anchors is watched", PfWatchedFiles.paths.contains("/etc/pf.anchors"))
check("the file of the gateway is watched",
      PfWatchedFiles.paths.contains("/var/run/com.sdpong.proxiroute.pf.rules"))

// the state of a path that is not there says so
let missing = PfWatchedFiles.state(of: "/etc/pf.anchors/com.sangfor.app01")
check("a path that is not there is not there", !missing.exists)
check("a path that is not there has no size", missing.size == 0)

// the folder of the anchors is read as a folder with its names
let anchors = PfWatchedFiles.state(of: "/etc/pf.anchors")
if anchors.exists {
    check("the folder of the anchors is a folder", anchors.isDirectory)
    check("the folder of the anchors has its names in it", anchors.children.contains("com.apple"))
}

// ---------------------------------------------------------------------------
// The ledger of the tools.
// ---------------------------------------------------------------------------

check("the ledger of the tools is in the log of the machine",
      PfToolLedger.path == "/var/log/com.sdpong.proxiroute.pf.tools.log")

// the ledger is a file, and what is in it can be read back
let ledgerPath = NSTemporaryDirectory() + "pr20-ledger-test-\(ProcessInfo.processInfo.processIdentifier).log"
PfToolLedger.append(["first line [ours]"], path: ledgerPath)
PfToolLedger.append(["second line [other]"], path: ledgerPath)
PfToolLedger.append(["third line [other]"], path: ledgerPath)
check("the lines of the ledger can be read back",
      PfToolLedger.recentLines(limit: 10, path: ledgerPath).count == 3)
check("the last lines of the ledger are the ones that were written last",
      PfToolLedger.recentLines(limit: 1, path: ledgerPath) == ["third line [other]"])
check("the lines of somebody else can be read back apart",
      PfToolLedger.recentLinesOfOthers(limit: 10, path: ledgerPath).count == 2)
check("the lines of somebody else do not have ours in them",
      !PfToolLedger.recentLinesOfOthers(limit: 10, path: ledgerPath).contains { $0.contains("[ours]") })
try? FileManager.default.removeItem(atPath: ledgerPath)

// ---------------------------------------------------------------------------
// The watch of the system: only the lines that are about the rules are kept,
// and every one of them is written down as it is seen.
// ---------------------------------------------------------------------------

let toolWatch = PfToolWatch()
var ledgerLines: [String] = []
toolWatch.sink = { line in ledgerLines.append(line) }

toolWatch.record("16:44:44.502275  pfctl.275   [0:d16f3]   exec   /sbin/pfctl -s all")
toolWatch.record("16:44:45.100000  something.9 [0:aa11]   exec   /usr/bin/true")
toolWatch.record("16:44:46.000000  whatever.3 [0:bb22]   open   F=3 (R_____) /dev/pf")
toolWatch.record("16:44:47.000000  editor.4   [0:cc33]   open   F=4 (RW____) /etc/pf.conf")

check("the line about the tool is kept", toolWatch.seenLines().contains { $0.contains("pfctl") })
check("the line about the device of the rules is kept",
      toolWatch.seenLines().contains { $0.contains("/dev/pf") })
check("the line about the file of the rules is kept",
      toolWatch.seenLines().contains { $0.contains("/etc/pf.conf") })
check("the line about an ordinary program is not kept",
      !toolWatch.seenLines().contains { $0.contains("/usr/bin/true") })
check("the line that is about the rules is written down as it is seen",
      ledgerLines.count == 3)
check("the line that was written down is the line about the tool",
      ledgerLines.contains { $0.contains("pfctl") })
check("the line that is not about the rules is not written down",
      !ledgerLines.contains { $0.contains("/usr/bin/true") })

// ---------------------------------------------------------------------------
// The lines of the helper itself are kept apart.
//
// The helper asks the filter about itself four times every five seconds, and
// the watch of the system sees every one of them. The answer to the question
// "who did it" cannot be a question of ours.
// ---------------------------------------------------------------------------

// The line the watch of the system really writes, taken from the ledger of
// the machine.
let realHelperLine = "08:53:25.642012  posix_spawn  /sbin/pfctl  0.000335   com.sdpong.proxi.7961326"
let otherLine = "08:53:25.568133  execve       /sbin/pfctl  0.000815   bash.7971967"
let pythonLine = "08:53:27.662145  execve       /sbin/pfctl  0.000910   Python.7972094"

check("the name of the program that did it is read out of the line",
      PfToolWatch.responsibleName(in: realHelperLine) == "com.sdpong.proxi")
check("the name of the shell that did it is read out too",
      PfToolWatch.responsibleName(in: otherLine) == "bash")
check("the name of the program is read out of a line of a program",
      PfToolWatch.responsibleName(in: pythonLine) == "Python")
check("a line without a name has no name",
      PfToolWatch.responsibleName(in: "   ") == nil)

// the helper knows its own name as the watch of the system writes it
check("the name of the helper is cut the way the watch of the system cuts it",
      PfToolWatch.ownName.count <= 16)
check("the name of the helper is the name of this program",
      PfToolWatch.ownName == String(ProcessInfo.processInfo.processName.prefix(16)))

// the line of this program, written the way the watch of the system writes it
let ourLine = "08:53:25.642012  posix_spawn  /sbin/pfctl  0.000335   \(PfToolWatch.ownName).7961326"

// a line of ours is ours, and a line of somebody else is not
check("the line of this program is ours", PfToolWatch.isOurs(ourLine))
check("the line of a shell is not ours", !PfToolWatch.isOurs(otherLine))
check("the line of a program is not ours", !PfToolWatch.isOurs(pythonLine))
check("the line of ours is marked as ours", PfToolWatch.marked(ourLine).contains("[ours]"))
check("the line of somebody else is marked as not ours",
      PfToolWatch.marked(otherLine).contains("[other]"))

// the line in words
check("the line in words says who did it",
      PfToolWatch.describe(otherLine).contains("bash.7971967"))
check("the line in words says what was run",
      PfToolWatch.describe(otherLine).contains("/sbin/pfctl"))

// the two kinds of lines are kept apart
let mixedWatch = PfToolWatch()
var mixedLedger: [String] = []
mixedWatch.sink = { line in mixedLedger.append(line) }
mixedWatch.record(ourLine)
mixedWatch.record(otherLine)
check("both lines are kept", mixedWatch.seenLines().count == 2)
check("the line of somebody else is kept apart from ours",
      mixedWatch.seenLinesOfOthers() == [otherLine])

// ---------------------------------------------------------------------------
// The programs of the machine, looked at by their name.
//
// The watch of the system says the name of the program, and the name of a
// shell is not the script it is running: so the programs with that name are
// looked up while they are still running.
// ---------------------------------------------------------------------------

check("the name of the program is the last part of the path",
      ProcessWatch.programName(of: "49320 1 root /bin/bash /tmp/x.sh") == "bash")
check("the name of the program of a program without a path is its own name",
      ProcessWatch.programName(of: "49321 1 root Python3 /tmp/y.py") == "Python3")
check("the dash of a login shell is not part of the name",
      ProcessWatch.programName(of: "49322 1 root -zsh") == "zsh")
check("a line that is too short has no program",
      ProcessWatch.programName(of: "49323 1 root") == nil)

// the programs of the machine that have this name are found
let launchd = ProcessWatch.processes(named: "launchd")
check("the programs of the machine with this name are found", !launchd.isEmpty)
check("the program that was found has the name in it",
      launchd.first?.contains("launchd") == true)

// ---------------------------------------------------------------------------
// The wiring: the helper really watches the files and really writes the
// ledger down.
// ---------------------------------------------------------------------------

func callsIt(_ source: String, _ call: String) -> Bool {
    for line in source.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        if trimmed.contains(call) { return true }
    }
    return false
}

let helperSources = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
let helperSource = (try? String(contentsOfFile: helperSources + "/GatewayHelper.swift",
                                 encoding: .utf8)) ?? ""
let watchSource = (try? String(contentsOfFile: helperSources + "/GatewayPfWatch.swift",
                                encoding: .utf8)) ?? ""
let filesSource = (try? String(contentsOfFile: helperSources + "/GatewayPfFiles.swift",
                                encoding: .utf8)) ?? ""
let filterSource = (try? String(contentsOfFile: helperSources + "/GatewayFilter.swift",
                                encoding: .utf8)) ?? ""

// the helper looks at the files of the rules in every look
check("the helper looks at the files of the rules",
      callsIt(helperSource, "noteTheFilesForTheWatch()"))
check("the helper asks the watch of the files what changed",
      callsIt(helperSource, "pfFileWatch.note(states: states)"))

// every eye that looks at the filter feeds the watch
let watchCalls = helperSource.split(separator: "\n").filter { line in
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("//") { return false }
    return trimmed.contains("noteTheRulesForTheWatch(inPlace: inPlace)")
}.count
check("the watch is fed by the questions of the app as well as by the watchdog",
      watchCalls >= 2)
// the ledger is written down
check("the helper writes the lines of the tools down",
      callsIt(helperSource, "PfToolLedger.append("))
check("the helper gives the watch of the tools the place to write to",
      callsIt(helperSource, "pfToolWatch.sink ="))
// the watch of the files is started when something is wrong
check("the helper starts the watch of the files when something is wrong",
      callsIt(helperSource, "pfToolWatch.startBurst(seconds:"))
// the event says more than it said
check("the event says which anchors are in the filter",
      callsIt(helperSource, "GatewayFilter.anchorsSnapshot()"))
check("the event says the rules of the translation",
      callsIt(helperSource, "GatewayFilter.natSnapshot()"))
check("the event says what the files of the rules look like",
      callsIt(helperSource, "fileSnapshotLines()"))
// the watch of the tools has the two modes
check("the watch of the tools watches the programs that are run",
      callsIt(watchSource, "[\"-w\", \"-f\", mode.joined(separator: \",\")]"))
check("the watch of the tools has a watch of the files",
      callsIt(watchSource, "[\"-w\", \"-f\", \"filesys\"]"))
check("the watch of the tools writes the line down as it is seen",
      callsIt(watchSource, "sink?(line)"))
check("the watch of the tools knows the lines that are ours",
      callsIt(watchSource, "name == PfToolWatch.ownName"))
check("the watch of the tools knows the name of the program that did it",
      callsIt(watchSource, "responsibleName(in: line)"))
check("the watch of the tools keeps the lines that are not ours apart",
      callsIt(watchSource, "linesOfOthers"))
check("the helper marks the lines with whose they are",
      callsIt(helperSource, "PfToolWatch.marked(line)"))
check("the helper looks for the programs that had that name",
      callsIt(helperSource, "ProcessWatch.processes(named: name)"))
check("the event package reads the ledger and not the memory",
      callsIt(helperSource, "PfToolLedger.recentLinesOfOthers(limit: 10)"))
// the files that are watched are the three of them
check("the file of the machine is in the list of the files that are watched",
      callsIt(filesSource, "\"/etc/pf.conf\""))
check("the folder of the anchors is in the list of the files that are watched",
      callsIt(filesSource, "\"/etc/pf.anchors\""))
check("the file of the gateway is in the list of the files that are watched",
      callsIt(filesSource, "\"/var/run/com.sdpong.proxiroute.pf.rules\""))
// the filter can be asked for the anchors and for the translation
check("the filter can be asked which anchors it holds",
      callsIt(filterSource, "[\"-s\", \"Anchors\"]"))
check("the filter can be asked for the rules of the translation",
      callsIt(filterSource, "[\"-s\", \"nat\"]"))

if fails == 0 {
    print("gateway pf files tests: ALL PASS")
} else {
    print("gateway pf files tests: \(fails) FAILED")
    exit(1)
}
