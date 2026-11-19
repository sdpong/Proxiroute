import Foundation

// The helper must not die when the app goes away.
//
// The app talks to the helper over a socket, and it can go away while the
// helper is writing the answer to it. The write then goes into a pipe that
// has no reader any more, and the machine answers that with SIGPIPE.
//
// It was measured on the machine: every time the app went away, the helper
// died a moment later with SIGPIPE, and the system put a new one in its
// place. The new one knows nothing: it thinks the gateway is off, it leaves
// the rules of the filter where they are, and the traffic of the clients
// keeps being sent to a port where nobody waits.
//
// These are the parts of it that can be checked without a filter and
// without a root.
//
// Compiled as main.swift by run.sh.

import Darwin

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

func countOf(_ source: String, _ call: String) -> Int {
    return codeLines(source).filter { $0.contains(call) }.count
}

print("gateway sigpipe tests:")

// ---------------------------------------------------------------------------
// The live proof: a write to a socket whose other end is gone.
// ---------------------------------------------------------------------------

// A pair of sockets that talk to each other.
var pair: [Int32] = [0, 0]
let made = socketpair(AF_UNIX, SOCK_STREAM, 0, &pair)
check("a pair of sockets is made", made == 0)

if made == 0 {
    // The other end is gone: the app closed its socket.
    Darwin.close(pair[1])

    // The write that used to kill the helper. The flag is what turns the
    // signal into a plain error: without it the program that writes is gone
    // before the line that follows is run.
    var broken = false
    for _ in 0..<4 {
        let n = Darwin.send(pair[0], "answer", 6, MSG_NOSIGNAL)
        if n < 0 && errno == EPIPE {
            broken = true
            break
        }
        // a write that was taken is not a proof of anything yet
        if n < 0 && errno != EINTR { break }
    }

    check("the write to a socket that is gone says that the other end is gone",
          broken)
    // The proof that the program is still here is this line: without the
    // flag the program would have died on the write above, and nothing that
    // follows would ever be printed.
    check("the program that wrote to a socket that is gone is still alive",
          Darwin.send(pair[0], "alive", 5, MSG_NOSIGNAL) < 0)
    Darwin.close(pair[0])
}

// ---------------------------------------------------------------------------
// The helper really has the three guards.
// ---------------------------------------------------------------------------

let helperDir = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
let helperSource = (try? String(contentsOfFile: helperDir + "/GatewayHelper.swift",
                                 encoding: .utf8)) ?? ""
check("the source of the helper is there", !helperSource.isEmpty)

check("the helper tells the machine that it does not want SIGPIPE",
      callsIt(helperSource, "signal(SIGPIPE, SIG_IGN)"))

// The answer of the helper and the refusal of the helper: both are written
// to a socket that can be gone.
check("the answer is written without a signal",
      callsIt(helperSource, "raw.count - sent, MSG_NOSIGNAL"))
check("the refusal is written without a signal",
      callsIt(helperSource, "raw.baseAddress, raw.count, MSG_NOSIGNAL"))
check("both writes are safe", countOf(helperSource, "MSG_NOSIGNAL") >= 2)

// The socket of the client itself is told not to raise a signal.
check("the socket of the client is told not to raise a signal",
      callsIt(helperSource, "SOL_SOCKET, SO_NOSIGPIPE"))

// The helper must not be quiet about the app that went away: the moment is
// worth writing down, it is the moment the helper used to die in.
check("the helper writes down that the app is gone",
      callsIt(helperSource, "log(\"The app is gone"))

// ---------------------------------------------------------------------------
// The helper does not ignore the signals it means to ignore, and no other.
// ---------------------------------------------------------------------------

check("the helper still ignores SIGTERM",
      callsIt(helperSource, "signal(SIGTERM, SIG_IGN)"))
check("the helper still ignores SIGINT",
      callsIt(helperSource, "signal(SIGINT, SIG_IGN)"))

if fails > 0 {
    print("gateway sigpipe tests: \(fails) FAIL")
    exit(1)
}
print("gateway sigpipe tests: all pass")
