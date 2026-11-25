import Foundation

// The tests of the going away of the app.
//
// The entry of the dns proxy is a thing of the system, and the system keeps it
// when the app that wrote it is gone. It was measured on this machine on the
// twenty fifth of November 2026: the app was taken away with the signal that
// macOS uses when it reclaims a menu bar app that has no window, and the entry
// was still turned on a second later.
//
// The entry being on means that the names of this machine go to the provider
// of this app. The app is the one that knows whether the machine can get a
// name at all, and when it is gone nobody is watching.
//
// So the entry goes off when the app goes away, and these tests keep three
// things that are easy to break:
//   - the decision itself: only our own entry is touched, and only when it is
//     on,
//   - the app: it turns the entry off when it is told that it is going away,
//     and it catches the signals that a person sends by hand,
//   - the launch agent: it is the only part of the app that is still there
//     when macOS takes the app away with a signal that nothing can catch,
//     and it turns the entry off before it starts the app again.

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

print("the exit of the app tests:")

// ---------------------------------------------------------------- the decision

// The entry is not there: there is nothing to do.
check(DNSExitBook.decide(entryIsThere: false, entryIsOn: false) == .nothing,
      "an entry that is not there is left alone")
check(DNSExitBook.decide(entryIsThere: false, entryIsOn: true) == .nothing,
      "an entry that is not there is left alone even when it says it is on")

// The entry is there and it is off: it is left off.
check(DNSExitBook.decide(entryIsThere: true, entryIsOn: false) == .nothing,
      "an entry that is already off is left off")

// The entry is there and it is on: it goes off.
check(DNSExitBook.decide(entryIsThere: true, entryIsOn: true) == .turnItOff,
      "an entry of ours that is on goes off when the app goes away")

// The wait of the write is bounded: an app that is going away cannot wait
// for ever, and the system does not always answer about the entry.
check(DNSExitBook.writeWait > 0 && DNSExitBook.writeWait <= 10,
      "the wait of the write is short and it is there")

// ---------------------------------------------------------------- the app

// The source of the app, for the shape of the going away.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
func sourceOfTheApp(_ name: String) -> String {
    let path = appDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}

let gui = sourceOfTheApp("ProxiRouteGUI.swift")

// The app is told that it is going away: the entry goes off before the app
// goes, and the app waits for the write.
check(gui.contains("DNSExitBook.turnItOff"),
      "the app turns the entry of the dns proxy off when it is going away")
check(gui.contains("applicationShouldTerminate"),
      "the going away of the app is handled where the app can still wait for the write")

// The order of the two matters: the entry goes off first, and the app waits
// for the answer of the system before it says that it is going.
//
// The mark of the function is the whole of its name: the name of the other
// one - the question about the last window - begins with it, and a split on
// the short name would take the wrong half of the file.
let shouldTerminate = gui.components(separatedBy: "func applicationShouldTerminate(_ sender: NSApplication)")
check(shouldTerminate.count > 1, "the going away of the app is in the source")
if shouldTerminate.count > 1 {
    let body = shouldTerminate[1]
    let turnOff = body.range(of: "DNSExitBook.turnItOff")
    let reply = body.range(of: "reply(toApplicationShouldTerminate: true)")
    check(turnOff != nil && reply != nil, "the app waits for the system before it goes")
    if let turnOff = turnOff, let reply = reply {
        check(turnOff.lowerBound < reply.lowerBound,
              "the entry goes off before the app says that it is going")
    }
}

// The signals that a person sends by hand are caught.
check(gui.contains("AppExit.catchTheSignals"),
      "the app catches the signals that mean that it is going away")

// The signals are the three that can be caught: SIGTERM, SIGINT and SIGHUP.
//
// SIGKILL comes first, because it is the one that matters most: it is the
// signal that macOS uses when it reclaims a menu bar app, and nothing can
// catch it. A program that caught it would be a program that believes it can
// clean up after itself when it cannot.
let exitBook = sourceOfTheApp("DNSExitBook.swift")
check(exitBook.contains("SIGTERM") && exitBook.contains("SIGINT") && exitBook.contains("SIGHUP"),
      "the three signals that a person sends are caught")
check(!AppExit.signals.contains(SIGKILL),
      "SIGKILL is not caught: nothing can catch it, and the agent is the one that does the work")
check(AppExit.signals.count == 3, "three signals are caught")
check(AppExit.signals.contains(SIGTERM), "SIGTERM is caught")
check(AppExit.signals.contains(SIGINT), "SIGINT is caught")
check(AppExit.signals.contains(SIGHUP), "SIGHUP is caught")

// ---------------------------------------------------------------- the agent

// The script of the agent: it is the only part of the app that is still there
// when macOS takes the app away with a signal that nothing can catch.
let script = UpstreamWait.scriptText(home: URL(fileURLWithPath: NSTemporaryDirectory()),
                                     appPath: "/Applications/ProxiRoute.app")

check(script.contains("--turn-the-dns-entry-off"),
      "the agent turns the entry of the dns proxy off")

// The agent watches the app: it is the only part of the app that is still
// there when macOS takes the app away with a signal that nothing can catch.
check(script.contains("watch_the_app"), "the agent watches the app")

// The path that is taken every twenty seconds while the app is up: the agent
// has to stay there and watch, and not go away at once.
//
// The window is the one path, from the words that start it to the words that
// start the next one: a wider window would hold the watch of the next path
// as well, and the check would pass even when this one is broken.
let alreadyRunning = script.range(of: "The app is already running.")
let nextPath = script.range(of: "The person closed the app in this session.")
check(alreadyRunning != nil && nextPath != nil, "the script knows that the app can already be running")
if let alreadyRunning = alreadyRunning, let nextPath = nextPath {
    let block = String(script[alreadyRunning.upperBound..<nextPath.lowerBound])
    // The mark of the call is the name of it at the end of its line: the
    // comment above the call says "See watch_the_app", and a comment is not
    // a call.
    if let watch = block.range(of: "watch_the_app\n"), let go = block.range(of: "exit 0") {
        check(watch.lowerBound < go.lowerBound,
              "the agent watches the app before it goes away")
    } else {
        check(false, "the agent watches the app before it goes away")
    }
}

// The order matters: the entry goes off before the app is started again.
let turnOff = script.range(of: "--turn-the-dns-entry-off")
let startTheApp = script.range(of: "the app is started now")
check(turnOff != nil && startTheApp != nil, "the agent starts the app again")
if let turnOff = turnOff, let startTheApp = startTheApp {
    check(turnOff.lowerBound < startTheApp.lowerBound,
          "the entry goes off before the app is started again")
}

// The agent does not start the app that the person closed: the marker says
// so, and the marker is looked at before the app is started.
//
// The agent does turn the entry off when a closed app goes away, and that is
// harmless: the app turned the entry off when it went, and the book of the
// exit leaves an entry that is already off alone.
let quitCheck = script.range(of: "|quit")
check(quitCheck != nil, "the agent leaves a closed app alone")
if let quitCheck = quitCheck, let startTheApp = startTheApp {
    check(quitCheck.lowerBound < startTheApp.lowerBound,
          "the agent does not start the app that the person closed")
}

// ---------------------------------------------------------------- the command line

// The command line of the app is the same program, with the same rights, and
// it is what the agent calls.
let options = CLIArguments.parse(["ProxiRoute", "--turn-the-dns-entry-off"])
switch options {
case .run(let o):
    check(o.turnTheDNSEntryOff, "the command line turns the entry of the dns proxy off")
    check(o.profile == nil, "the command needs no profile")
case .failure(let message):
    check(false, "the command line understands --turn-the-dns-entry-off (\(message))")
}

// The option has to be a trigger, or the binary would come up as the app
// instead of as the command line.
check(CLIArguments.isCLI(["ProxiRoute", "--turn-the-dns-entry-off"]),
      "the option makes the binary run as the command line")
check(CLIArguments.isCLI(["ProxiRoute", "--take-the-dns-entry-away"]),
      "the old option still makes the binary run as the command line")

// The entry of another app is never touched: the bundle id of the extension
// is how ours is told apart from the one of another app.
check(NetworkConfigOwner.extensionIdentifier == "com.sdpong.proxiroute.extension",
      "the bundle id of the extension is the one of this app")

// The command line uses the same bundle id and not one of its own: the
// entry of the dns proxy of another app must never be touched.
let cli = sourceOfTheApp("CLIRunner.swift")
check(cli.contains("static let extensionIdentifier = NetworkConfigOwner.extensionIdentifier"),
      "the command line uses the bundle id of the app and not one of its own")
check(cli.contains("DNSExitBook.turnItOff"),
      "the command line turns the entry of the dns proxy off through the book of the exit")
