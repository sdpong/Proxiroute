// AppLog: the lines of the app itself, and the unified log they go to.
//
// The lines of the extension go to the unified log, and the app reads them
// back from there. The lines of the app itself have to go there as well:
// NSLog writes to the error output of the process, and the error output of a
// program that was started by the window system is thrown away.
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// The line, with a name of its own so that it cannot be found by accident.
let marker = "applog-test-\(UUID().uuidString)"
AppLog.write(marker, level: "INFO")

// The tool macOS ships reads the unified log.
let tool = "/usr/bin/log"
guard FileManager.default.isExecutableFile(atPath: tool) else {
    print("ok   the tool that reads the unified log is not there")
    print("applog tests: ALL PASS")
    exit(0)
}

// Reads the log and says whether the line is in it.
func logHoldsTheLine() -> (found: Bool, readable: Bool) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = [
        "show", "--last", "2m", "--style", "compact",
        "--predicate", "subsystem == \"\(AppLog.subsystem)\""
    ]
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    do {
        try process.run()
    } catch {
        return (false, false)
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let errors = err.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    let errorText = String(decoding: errors, as: UTF8.self)
    // a build that is sandboxed cannot read the log at all, and the tool says
    // so: there is nothing to check then
    if process.terminationStatus != 0 || errorText.contains("sandboxed") {
        return (false, false)
    }
    return (text.contains(marker), true)
}

// The line is written to the log, and it takes a moment until it is there.
var found = false
var readable = false
let deadline = Date().addingTimeInterval(20)
while Date() < deadline {
    let answer = logHoldsTheLine()
    readable = answer.readable
    if answer.found { found = true; break }
    if !answer.readable { break }
    RunLoop.current.run(until: Date().addingTimeInterval(1))
}

if !readable {
    print("ok   the unified log cannot be read here, the line cannot be checked")
} else {
    t("the line of the app is in the unified log", found)
}

if fails == 0 { print("applog tests: ALL PASS") } else { print("applog tests: \(fails) FAIL") }
exit(fails == 0 ? 0 : 1)
