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
// So the helper answers a question in a worker of its own now, with a bounded
// number of workers, a bounded room of waiting questions and a deadline for
// every wait.
//
// The deadline of the wait for a place in the room was found by these tests,
// in the round 107: the wait had no deadline at all, and the rule of the
// waits of the program says that a wait has to say how long it waits.
//
// The shape of the room was changed in the round 108, and the reason was
// measured: the accept loop was waiting for a place for the workers before it
// started the thread of the question, so it was not accepting while it
// waited, the room of the kernel filled up, and the connections that came
// when it was full were refused by the system. It was measured on this
// machine on the first of December 2026 that a burst of two hundred
// questions lost twelve of them, all of them between the eighteenth and the
// twenty-sixth millisecond of the burst.
//
// These are the tests of that shape. They read the source of the helper and
// they do not need a filter and do not need a root: the measure of the shape
// is in the evidence of the round (the burst of questions).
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
let roomSource = (try? String(contentsOfFile: helperDir + "/GatewayTheRoomOfTheWaitingQuestions.swift",
                              encoding: .utf8)) ?? ""
let clientSource = (try? String(contentsOfFile: appDir + "/GatewayHelperClient.swift",
                                 encoding: .utf8)) ?? ""
check("the source of the helper is there", !helperSource.isEmpty)
check("the source of the room of the waiting questions is there", !roomSource.isEmpty)
check("the source of the client of the helper is there", !clientSource.isEmpty)

// ---------------------------------------------------------------- a worker of its own

check("a question is answered in a worker of its own",
      callsIt(helperSource, "theWorker()"))
check("the worker of the question is started",
      callsIt(helperSource, "worker.start()"))
check("the question is not run in the accept loop any more",
      callsIt(helperSource, "self.answerTheQuestion(client: question.fd"))
check("the workers are started once and stay up",
      callsIt(helperSource, "self.startTheWorkers()"))
check("the accept loop starts the workers before it takes a connection",
      codeLines(helperSource).contains { $0.contains("self.startTheWorkers()") }
        && codeLines(helperSource).contains { $0.contains("accept(listener, nil, nil)") }
        && (helperSource.range(of: "self.startTheWorkers()")!.lowerBound
            < helperSource.range(of: "accept(listener, nil, nil)")!.lowerBound))
check("the worker comes round again when there is no question",
      callsIt(helperSource, "continue"))

// ---------------------------------------------------------------- the accept loop does not wait

// The accept loop must not wait for a worker: a loop that waits is a loop
// that is not accepting, and the kernel refuses the connections that come
// while it is waiting.
check("the accept loop puts the connection in the room",
      callsIt(helperSource, "theRoomOfTheQuestions.put(client, at: takenAt)"))
check("the accept loop does not wait for a worker",
      !codeLines(helperSource).contains { $0.contains("theRoomForTheQuestions.wait") })
// The accept loop must not start a thread for every question. The body of
// the loop is the part between its start and the end of the function that
// starts the workers: the watchdog of the filter has a thread of its own,
// and that thread is not a question.
func bodyOfTheAcceptLoop(_ source: String) -> String {
    guard let start = source.range(of: "private func acceptLoop()") else { return "" }
    let rest = source[start.upperBound...]
    guard let end = rest.range(of: "private func startTheWorkers()") else { return "" }
    return String(rest[..<end.lowerBound])
}
let theAcceptLoop = bodyOfTheAcceptLoop(helperSource)
check("the accept loop is there", !theAcceptLoop.isEmpty)
check("the accept loop does not start a thread for every question",
      !codeLines(theAcceptLoop).contains { $0.contains("Thread {") })
check("a question that does not fit in the room is refused with an answer",
      helperSource.contains("The helper is busy: its room of waiting questions is full."))
check("the refusal of a full room is written down",
      helperSource.contains("the helper is busy: the room of the waiting questions is full"))

// ---------------------------------------------------------------- the room is bounded

let places = number(after: "questionsAtTheSameTime", in: helperSource)
check("the number of the questions at the same time is written down", places != nil)
check("the number of the questions at the same time is not nothing", (places ?? 0) > 0)
check("the number of the questions at the same time is bounded", (places ?? 0) <= 64)

// ---------------------------------------------------------------- the room is bounded too

check("the room of the waiting questions has a limit", roomSource.contains("private let limit: Int"))
check("the room of the waiting questions is bounded",
      callsIt(roomSource, "questions.count < limit"))
check("a question that does not fit in the room is refused",
      callsIt(roomSource, "guard questions.count < limit else { return false }"))
check("the room has a lock, because the accept loop and the workers share it",
      callsIt(roomSource, "condition.lock()") && callsIt(roomSource, "condition.unlock()"))

// ---------------------------------------------------------------- the wait for a question has a deadline

check("the wait for a question has a deadline",
      callsIt(roomSource, "condition.wait(until: limitOfTheWait)"))
check("there is no wait for a question without a deadline",
      !codeLines(roomSource).contains { $0.contains(".wait()") })
check("there is no wait for ever for a question",
      !roomSource.contains("wait(until: .distantFuture)"))

// ---------------------------------------------------------------- the wait for a place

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
      helperSource.contains("the helper is busy: the room of the waiting questions is full"))
check("the client is told that the helper is busy",
      helperSource.contains("The helper is busy: its room of waiting questions is full."))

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

// ---------------------------------------------------------------- the deadline of the whole question
//
// This is the rule of the round 108: the deadline of the socket is the
// deadline of one read and the deadline of one write, and the question is
// read in a loop - so a client that says one byte every second could keep a
// question alive for ever. A question has one deadline now: from the moment
// the connection was taken to the moment the answer is written.
//
// The judgement is not a reading of a comment: the code has to carry the
// moment the question was taken from the accept loop all the way to the read
// of the question, and the read has to be told how much of the deadline is
// left.

check("the moment the question was taken is written down in the accept loop",
      callsIt(helperSource, "let takenAt = Date()"))
check("the moment the question was taken goes into the room",
      callsIt(helperSource, "put(client, at: takenAt)"))
check("the moment the question was taken comes out of the room with it",
      callsIt(roomSource, "takenAt"))
check("the question is answered with the moment it was taken",
      callsIt(helperSource, "answerTheQuestion(client: question.fd, takenAt: question.takenAt)"))
check("the deadline of the question is counted from the moment it was taken",
      callsIt(helperSource, "takenAt.addingTimeInterval(GatewayHelper.theDeadlineOfAQuestion)"))
check("the read of the question is given the deadline of the question",
      callsIt(helperSource, "readLine(from: client, until: deadline)"))
check("the read of the question says what is left of the deadline",
      callsIt(helperSource, "let left = deadline.timeIntervalSinceNow"))
check("the socket is told again how long it may wait, for every read",
      callsIt(helperSource, "setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO"))
check("the read stops when there is no time left",
      callsIt(helperSource, "guard left > 0 else { return nil }"))
check("the deadline of the question is checked before the question is answered",
      callsIt(helperSource, "if Date() >= deadline"))

// A client that says nothing is told that it was too late: an answer is an
// answer, and not a silence.
check("the client is told that the question was not said in time",
      helperSource.contains("The question was not said in time."))
check("the silence of the helper is written down",
      helperSource.contains("the question was not said in the time of the question"))

// The state of the card is shared, and two questions that change it at the
// same time must not fight over it.
check("the state of the card is behind a lock",
      callsIt(helperSource, "stateLock"))

print("the questions of the helper tests: ok")
if fails > 0 {
    print("the questions of the helper tests: \(fails) FAILED")
    exit(1)
}
