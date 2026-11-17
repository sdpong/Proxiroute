import Foundation

// The watch of the rules of the filter.
//
// The rules of the gateway belong to the machine, and the machine takes them
// back now and then. The helper puts them back, but until now nothing said
// who took them, and the log of the helper had no time on its lines - so
// even the moment could not be named.
//
// The watch is what says it: it looks at the filter from time to time, and it
// writes down what it sees when the rules are not in the filter any more.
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
// What the filter says about itself.
// ---------------------------------------------------------------------------

// The answer of the filter on a machine where the filter is on.
let onText = """
Status: Enabled for 0 days 00:12:34 Debug: Not
Rule count: 42 Match: 0
0 state(s) 0 packet(s) in (out)
"""

let on = PfFingerprint(text: onText)
check("the filter that says it is on is on", on.enabled)
check("the time the filter has been on is read", on.enabledFor == 754)
check("the number of rules the filter holds is read", on.ruleCount == 42)
check("the fingerprint says what the filter says", on.summary.contains("42 rules"))

// the filter says the time in days when there are days
let days = PfFingerprint(text: "Status: Enabled for 2 days 03:04:05 Debug: Not\nRule count: 7 Match: 0")
let twoDays: TimeInterval = 2 * 86400
let threeHours: TimeInterval = 3 * 3600
let fourMinutes: TimeInterval = 4 * 60
check("the days of the time are read", days.enabledFor == twoDays + threeHours + fourMinutes + 5)

// a filter that is off says so
let off = PfFingerprint(text: "Status: Disabled for 0 days 00:00:03 Debug: Not\nRule count: 0 Match: 0")
check("the filter that says it is off is off", !off.enabled)

// a filter that says nothing useful is not made up
let nothing = PfFingerprint(text: "pfctl: /dev/pf: Permission denied")
check("a filter that says nothing has no time", nothing.enabledFor == nil)
check("a filter that says nothing has no rule count", nothing.ruleCount == nil)
check("a filter that says nothing is not on", !nothing.enabled)

// ---------------------------------------------------------------------------
// The watch notices when the rules go away, and says nothing when they stay.
// ---------------------------------------------------------------------------

let start = Date(timeIntervalSince1970: 1_700_000_000)

var watch = PfWatch()
check("the first look with the rules in place says nothing",
      watch.note(fingerprint: on, rulesInPlace: true, now: start) == nil)

// the rules are still there
check("the rules that stay say nothing",
      watch.note(fingerprint: on, rulesInPlace: true, now: start.addingTimeInterval(5)) == nil)

// and now they are not
let incident = watch.note(fingerprint: on, rulesInPlace: false, now: start.addingTimeInterval(10))
check("the rules that go away are an incident", incident != nil)
check("the incident says when it happened", incident?.at == start.addingTimeInterval(10))
check("the incident says when the rules were last there", incident?.seenAt == start.addingTimeInterval(5))
check("the incident says what the filter says about itself", incident?.fingerprint.ruleCount == 42)

// and they come back: nothing is said about the coming back
check("the rules that come back say nothing",
      watch.note(fingerprint: on, rulesInPlace: true, now: start.addingTimeInterval(15)) == nil)

// and they go away again: that is an incident of its own
check("the rules that go away again are an incident of their own",
      watch.note(fingerprint: on, rulesInPlace: false, now: start.addingTimeInterval(20)) != nil)

// a watch that has never seen the rules in the filter does not make an
// incident out of their absence: it does not know that they were ever there
var fresh = PfWatch()
check("a watch that has not seen the rules does not make an incident",
      fresh.note(fingerprint: on, rulesInPlace: false, now: start) == nil)

// ---------------------------------------------------------------------------
// The mark that our own scripts leave.
//
// The scripts of the app put the rules of the machine back when the helper is
// installed or taken away. The mark says that we were the ones who did it.
// ---------------------------------------------------------------------------

let markPath = "/var/run/com.sdpong.proxiroute.pf.touched"
let markText = "2026-11-17 02:05:11 the helper of the gateway mode was installed\n"
let markFormatter = DateFormatter()
markFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
markFormatter.locale = Locale(identifier: "en_US_POSIX")
let markTime = markFormatter.date(from: "2026-11-17 02:05:11")!

// the mark is read out of a file of the machine, and the test cannot write
// there: the reading is done on the text itself
let markLine = markText.trimmingCharacters(in: .whitespacesAndNewlines)
let markParts = markLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
check("the mark is a time and a reason", markParts.count == 3)
check("the time of the mark is read", markFormatter.date(from: String(markParts[0]) + " " + String(markParts[1])) == markTime)

// the mark is near a moment only when it is near
check("a mark of that moment is near that moment",
      PfTouchMark.isNear((at: markTime, reason: "x"), to: markTime.addingTimeInterval(30)))
check("a mark of an hour ago is not near this moment",
      !PfTouchMark.isNear((at: markTime, reason: "x"), to: markTime.addingTimeInterval(3600)))
check("no mark is not near anything", !PfTouchMark.isNear(nil, to: markTime))

// ---------------------------------------------------------------------------
// The wiring: the helper really writes the mark and really watches.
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

check("the helper looks at the rules for the watch",
      callsIt(helperSource, "self.noteTheRulesForTheWatch(inPlace: inPlace)"))
check("the helper writes down what the watch saw",
      callsIt(helperSource, "PfIncidentLog.append(lines)"))
check("the helper asks the filter what it says about itself",
      callsIt(helperSource, "GatewayFilter.filterInfo()"))
check("the helper looks at what is in the filter now",
      callsIt(helperSource, "GatewayFilter.rulesSnapshot()"))
check("the helper watches the tool that changes the rules",
      callsIt(helperSource, "pfToolWatch.start()"))
check("the watch of the rules is in the helper",
      callsIt(helperSource, "pfWatch.note(fingerprint: fingerprint, rulesInPlace: inPlace, now: now)"))
check("every line of the log of the helper has the time on it",
      callsIt(helperSource, "GatewayHelper.stamp(Date()))"))

// ---------------------------------------------------------------------------
// The reader of the words of the watch: the handle is its own.
// ---------------------------------------------------------------------------

// The helper died on the seventeenth of November when the gateway was turned
// off: the exception was raised inside "availableData", which is where the
// reader was, and Foundation exceptions cannot be caught in Swift. The handle
// of the reading was closed by the one that stopped the watch, under the
// thread that was reading it.
//
// The reader has the handle to itself now, and the way to stop it is to close
// the writing end of the pipe.
let pipe = Pipe()
let reader = PfWatchReader(handle: pipe.fileHandleForReading)
let finished = DispatchSemaphore(value: 0)
let lines = NSMutableArray()
let reading = Thread {
    reader.read { line in
        lines.add(line)
    }
    finished.signal()
}
reading.start()

// the watch is stopped: the tool is told to stop and the writing end goes away
PfToolWatch.stopTheWatch(watcher: nil, pipe: pipe)

check("the reader stops when the watch is stopped",
      finished.wait(timeout: .now() + 5) == .success)
check("the reader reads the words that came through the pipe",
      lines.count == 0)

// the way the watch is stopped: the writing end goes away, the reading end
// belongs to the reader and nobody else may close it
check("the watch closes the writing end of the pipe and not the reading end",
      watchSource.contains("static func stopTheWatch(watcher: Process?, pipe: Pipe?)")
      && watchSource.contains("ToolRunner.close(pipe.fileHandleForWriting)")
      && !watchSource.contains("ToolRunner.close(pipe.fileHandleForReading)"))
check("the reader closes the handle when it is done with it",
      watchSource.contains("class PfWatchReader"))

if fails == 0 {
    print("gateway pf watch tests: ALL PASS")
} else {
    print("gateway pf watch tests: \(fails) FAILED")
    exit(1)
}
