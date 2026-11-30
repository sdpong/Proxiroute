// The questions of the helper of the gateway mode.
//
// The helper of the gateway mode is a program of root that runs for days. It
// answers the questions of the app: where a connection was going, what the
// filter says, and so on.
//
// It answered one question at a time: the accept loop ran the whole of the
// question before it accepted the next connection, and the room of the socket
// had room for sixteen waiting questions. It was measured on this machine on
// the thirtieth of November 2026: nine datagrams were lost in sixty six
// milliseconds, because the questions that came after the first one found
// the room full and the connections were refused by the system.
//
// So the helper answers a question in a thread of its own now, with a bounded
// number of threads and a deadline for every wait.
//
// These are the tests of that shape. They read the source of the helper and
// they do not need a filter and do not need a root: the measure of the shape
// is in the evidence of the round (the burst of questions).
//
// The deadline of the wait for a place in the room was found by these tests,
// in the round 107: the wait had no deadline at all, and the rule of the
// waits of the program says that a wait has to say how long it waits.
//
// Compiled as main.swift by run.sh.

import Foundation

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

// A line of code, and not a line that talks about it.
func codeLines(_ source: String) -> [String] {
    return source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.hasPrefix("//") && !$0.isEmpty }
}

func callsIt(_ source: String, _ call: String) -> Bool {
    return codeLines(source).contains { $0.contains(call) }
}

// The number that is written down after a name.
func number(after name: String, in source: String) -> Double? {
    let escaped = NSRegularExpression.escapedPattern(for: name)
    let pattern = escaped + "[^=\\n]*=\\s*([0-9]+(?:\\.[0-9]+)?)"
    guard let found = try? NSRegularExpression(pattern: pattern).firstMatch(
        in: source, range: NSRange(location: 0, length: source.count)) else { return nil }
    guard let range = Range(found.range(at: 1), in: source) else { return nil }
    return Double(source[range])
}

print("the questions of the helper tests:")

let helperDir = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
let helperSource = (try? String(contentsOfFile: helperDir + "/GatewayHelper.swift",
                                encoding: .utf8)) ?? ""
let clientSource = (try? String(contentsOfFile: appDir + "/GatewayHelperClient.swift",
                                 encoding: .utf8)) ?? ""
check("the source of the helper is there", !helperSource.isEmpty)
check("the source of the client of the helper is there", !clientSource.isEmpty)

// ---------------------------------------------------------------- a thread of its own

check("a question is answered in a thread of its own",
      callsIt(helperSource, "Thread {"))
check("the thread of the question is started",
      callsIt(helperSource, "thread.start()"))
check("the question is not run in the accept loop any more",
      callsIt(helperSource, "self.answerTheQuestion(client: client)"))

// ---------------------------------------------------------------- the room is bounded

let places = number(after: "questionsAtTheSameTime", in: helperSource)
check("the number of the questions at the same time is written down", places != nil)
check("the number of the questions at the same time is not nothing", (places ?? 0) > 0)
check("the number of the questions at the same time is bounded", (places ?? 0) <= 64)
check("the place in the room is given back when the question is done",
      callsIt(helperSource, "theRoomForTheQuestions.signal()"))

// ---------------------------------------------------------------- the wait for a place

check("the wait for a place in the room has a deadline",
      callsIt(helperSource, "wait(timeout: .now() + GatewayHelper.theDeadlineOfTheRoom)"))
check("there is no wait for a place in the room without a deadline",
      !codeLines(helperSource).contains { $0.contains(".wait()") })
check("there is no wait for ever for a place in the room",
      !helperSource.contains("wait(timeout: .distantFuture)"))

let deadlineOfTheRoom = number(after: "theDeadlineOfTheRoom", in: helperSource)
check("the deadline of the room is written down", deadlineOfTheRoom != nil)
check("the deadline of the room is not nothing", (deadlineOfTheRoom ?? 0) > 0)

// The app gives up after five seconds, and a question that waited longer
// than that would be answered to a client that is gone.
let patienceOfTheApp = number(after: "timeout: TimeInterval", in: clientSource)
check("the patience of the app is written down", patienceOfTheApp != nil)
check("the deadline of the room is shorter than the patience of the app",
      (deadlineOfTheRoom ?? 99) < (patienceOfTheApp ?? 0))

// ---------------------------------------------------------------- the busy helper says so

check("the helper says that it is busy",
      helperSource.contains("the helper is busy: the question waits for a thread of its own"))
check("the helper says that it did not get a thread of its own",
      helperSource.contains("the helper is busy: the question waited for a thread of its own and there was none"))
check("the client is told that the helper is busy",
      helperSource.contains("The helper is busy: it has no thread of its own for this question."))

// ---------------------------------------------------------------- the room of the socket

let roomOfTheSocket = number(after: "theRoomOfTheWaitingQuestions", in: helperSource)
check("the room of the socket is written down", roomOfTheSocket != nil)
check("the room of the socket is bigger than it was", (roomOfTheSocket ?? 0) >= 256)

// ---------------------------------------------------------------- the question itself

let deadlineOfAQuestion = number(after: "theDeadlineOfAQuestion", in: helperSource)
check("the deadline of a question is written down", deadlineOfAQuestion != nil)
check("the deadline of a question is not nothing", (deadlineOfAQuestion ?? 0) > 0)
check("the question has a deadline on the socket",
      callsIt(helperSource, "SO_RCVTIMEO") && callsIt(helperSource, "SO_SNDTIMEO"))

// The state of the card is shared, and two questions that change it at the
// same time must not fight over it.
check("the state of the card is behind a lock",
      callsIt(helperSource, "stateLock"))

print("the questions of the helper tests: ok")
if fails > 0 {
    print("the questions of the helper tests: \(fails) FAILED")
    exit(1)
}
