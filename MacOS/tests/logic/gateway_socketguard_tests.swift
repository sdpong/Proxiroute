import Foundation

// The socket of the machine belongs to the helper of the system.
//
// The helper of the gateway mode is a program of root. The app asks its
// questions over a socket, and the socket of the machine is where it asks
// them.
//
// A helper that is run as somebody else may not take that socket. The file
// of the socket is open to everybody and the folder of /var/run is open to
// the group of the daemon, so a helper of the user of the console *can*
// remove the socket of the helper that is and bind one of its own there.
// The app then asks that one, and it answers with the answers of a program
// that cannot open /dev/pf.
//
// It happened on the nineteenth of November: a helper of a test was run
// without being told where its socket was, it took the socket of the
// machine, and the app was told "Permission denied" every twelve seconds
// for forty seconds.
//
// So a helper that is not root has to be told where its socket is, and the
// path of the machine is not a path it may take.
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

// A line of code, and not a line that talks about it.
func codeLines(_ source: String) -> [String] {
    return source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.hasPrefix("//") && !$0.isEmpty }
}

func callsIt(_ source: String, _ call: String) -> Bool {
    return codeLines(source).contains { $0.contains(call) }
}

// Where something is in a piece of text.
func place(of needle: String, in text: String) -> Int? {
    guard let range = text.range(of: needle) else { return nil }
    return text.distance(from: text.startIndex, to: range.lowerBound)
}

// The body of one function of the source.
//
// The function may be a static one or not: the helper has both kinds, and
// the one that is looked for here is an ordinary method.
func body(of source: String, named name: String) -> String {
    for marker in ["private static func ", "private func "] {
        let pieces = source.components(separatedBy: marker)
        for piece in pieces {
            if piece.hasPrefix(name + "(") {
                return piece
            }
        }
    }
    return ""
}

print("gateway socket guard tests:")

// ---------------------------------------------------------------------------
// The socket of the machine is for the helper of the system.
// ---------------------------------------------------------------------------

check("the helper of the system may take the socket of the machine",
      GatewayProtocol.socketPathIsAllowed(path: "/var/run/com.sdpong.proxiroute.helper.sock",
                                         isRoot: true))

check("the helper of the system may take a socket of its own",
      GatewayProtocol.socketPathIsAllowed(path: "/tmp/pr29_test.sock", isRoot: true))

check("a helper that is not root may not take the socket of the machine",
      !GatewayProtocol.socketPathIsAllowed(path: "/var/run/com.sdpong.proxiroute.helper.sock",
                                          isRoot: false))

check("a helper that is not root may take a socket of its own",
      GatewayProtocol.socketPathIsAllowed(path: "/tmp/pr29_test.sock", isRoot: false))

// The path of the machine is the one that is really in use.
check("the socket of the machine is the path that is really there",
      GatewayProtocol.socketPath == "/var/run/com.sdpong.proxiroute.helper.sock")

// ---------------------------------------------------------------------------
// The reason says what to do about it.
// ---------------------------------------------------------------------------

let reason = GatewayProtocol.reasonTheSocketIsNotAllowed(
    path: "/var/run/com.sdpong.proxiroute.helper.sock")
check("the reason says that the helper is not root",
      reason.contains("not root"))
check("the reason says which socket it is about",
      reason.contains("/var/run/com.sdpong.proxiroute.helper.sock"))
check("the reason says how to do it instead",
      reason.contains(GatewayProtocol.socketPathVariable))
check("the reason is a whole sentence and not a word",
      reason.count > 80)

// ---------------------------------------------------------------------------
// The helper really asks before it takes anything away.
// ---------------------------------------------------------------------------

let helperDir = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
let helperSource = (try? String(contentsOfFile: helperDir + "/GatewayHelper.swift",
                                 encoding: .utf8)) ?? ""
check("the source of the helper is there", !helperSource.isEmpty)

check("the helper asks whether it may take the socket",
      callsIt(helperSource, "GatewayProtocol.socketPathIsAllowed("))
check("the helper says why it may not",
      callsIt(helperSource, "GatewayProtocol.reasonTheSocketIsNotAllowed("))

// The order matters more than anything else here: the check has to be
// before the socket of the machine is taken away, and not after.
let listen = body(of: helperSource, named: "listen")
check("the body of the listen is there", !listen.isEmpty)
let theCheck = place(of: "socketPathIsAllowed(", in: listen)
let theRemoval = place(of: "unlink(path)", in: listen)
check("the check is made before the socket of the machine is taken away",
      theCheck != nil && theRemoval != nil && theCheck! < theRemoval!)
check("the socket is not even made before the check",
      theCheck != nil && place(of: "socket(AF_UNIX", in: listen).map { $0 > theCheck! } ?? false)

if fails > 0 {
    print("gateway socket guard tests: \(fails) FAIL")
    exit(1)
}
print("gateway socket guard tests: all pass")
