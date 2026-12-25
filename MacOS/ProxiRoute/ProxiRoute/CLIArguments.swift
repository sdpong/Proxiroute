import Foundation

// command line options. the app is one executable: no options means the GUI, any
// of these options means the command line mode (see main.swift)
struct CLIOptions: Equatable {
    var help = false
    var version = false
    var update = false
    var listProfiles = false
    var diagnose = false
    // WP03: the read-only diagnosis that writes a redacted bundle. It stands
    // on its own, starts no tunnel and changes no setting. doctorPath is the
    // file it writes; nil means standard output.
    var doctor = false
    var doctorPath: String?
    // WP09: the read-only queries and the local control commands. None of
    // them starts a tunnel or takes control of the extension away from a
    // running controller.
    var check = false
    var json = false
    var status = false
    var flows = false
    var killFlowId: UInt64?
    var reload = false
    var followLog = false
    var takeTheDNSEntryAway = false
    var turnTheDNSEntryOff = false
    var bringTheDNSProxyBack = false
    var writeTheDNSEntryWithTheOldCopy = 0
    var writeTheDNSEntryWithAFreshCopy = 0
    // How many seconds between two writes of the two commands above.
    //
    // It is five seconds by default, and it was measured to be too coarse for
    // the question "where is the edge of the refusal": the refusal
    // "configuration is stale" is one write wide - the write that lands while
    // another writer changes the configuration is refused, and the write
    // after it is taken - and the window that the round 91 measured (5.18
    // seconds) was that step and not the system. The number is a number of
    // seconds and it may be a fraction of one.
    var writeEvery = 5.0
    var profile: String?    // a saved profile name, or "-" for standard input
    var verbose = 0         // 0 silent, 1 log messages, 2 connections, 3 both
}

enum CLIParseResult: Equatable {
    case run(CLIOptions)
    case failure(String)
}

enum CLIArguments {
    static let triggers: Set<String> = ["--cli", "--profile", "--verbose", "--version", "--update", "--list-profiles", "--diagnose", "--doctor", "--check", "--json", "--status", "--flows", "--kill", "--reload", "--log", "--take-the-dns-entry-away", "--turn-the-dns-entry-off", "--bring-the-dns-proxy-back", "--dns-proxy-write-with-the-old-copy", "--dns-proxy-write-with-a-fresh-copy", "--dns-proxy-write-every", "--help", "-h", "-?"]

    // true when the process was started for the command line. a normal launch from
    // Finder or the Dock passes none of these, so it stays the GUI
    static func isCLI(_ args: [String]) -> Bool {
        return args.dropFirst().contains { arg in
            triggers.contains(arg) || arg.hasPrefix("--profile=") || arg.hasPrefix("--verbose=")
                || arg.hasPrefix("--dns-proxy-write-every=") || arg.hasPrefix("--doctor=")
                || arg.hasPrefix("--kill=")
        }
    }

    static func parse(_ args: [String]) -> CLIParseResult {
        var o = CLIOptions()
        var writeEveryGiven = false
        var i = 1
        while i < args.count {
            var arg = args[i]
            var inline: String?
            if arg.hasPrefix("--"), let eq = arg.firstIndex(of: "=") {
                inline = String(arg[arg.index(after: eq)...])
                arg = String(arg[..<eq])
            }
            switch arg {
            case "--cli": break
            case "--help", "-h", "-?": o.help = true
            case "--version": o.version = true
            case "--update": o.update = true
            case "--list-profiles": o.listProfiles = true
            case "--diagnose": o.diagnose = true
            case "--doctor":
                o.doctor = true
                if let inline = inline {
                    guard !inline.isEmpty else { return .failure("--doctor needs a file path after '=', or no value to print the report. Use --help.") }
                    o.doctorPath = inline
                } else if i + 1 < args.count, !(args[i + 1].hasPrefix("--")) {
                    i += 1
                    o.doctorPath = args[i]
                }
            case "--check": o.check = true
            case "--json": o.json = true
            case "--status": o.status = true
            case "--flows": o.flows = true
            case "--kill":
                let value: String
                if let inline = inline {
                    value = inline
                } else if i + 1 < args.count, !(args[i + 1].hasPrefix("--")) {
                    i += 1
                    value = args[i]
                } else {
                    return .failure("--kill requires a flow id. Use --flows to list the live connections.")
                }
                guard let id = UInt64(value), id > 0 else {
                    return .failure("--kill needs a flow id: a positive number. Use --flows to list the live connections.")
                }
                o.killFlowId = id
            case "--reload": o.reload = true
            case "--log": o.followLog = true
            case "--take-the-dns-entry-away": o.takeTheDNSEntryAway = true
            case "--turn-the-dns-entry-off": o.turnTheDNSEntryOff = true
            case "--bring-the-dns-proxy-back": o.bringTheDNSProxyBack = true
            case "--dns-proxy-write-with-the-old-copy", "--dns-proxy-write-with-a-fresh-copy":
                let value: String
                if let inline = inline {
                    value = inline
                } else if i + 1 < args.count, !(args[i + 1].hasPrefix("--")) {
                    i += 1
                    value = args[i]
                } else {
                    return .failure("\(arg) requires a value: the number of seconds. Use --help.")
                }
                guard let seconds = Int(value), seconds > 0, seconds <= 600 else {
                    return .failure("\(arg) needs a number of seconds between 1 and 600.")
                }
                if arg == "--dns-proxy-write-with-the-old-copy" {
                    o.writeTheDNSEntryWithTheOldCopy = seconds
                } else {
                    o.writeTheDNSEntryWithAFreshCopy = seconds
                }
            case "--dns-proxy-write-every":
                let value: String
                if let inline = inline {
                    value = inline
                } else if i + 1 < args.count, !(args[i + 1].hasPrefix("--")) {
                    i += 1
                    value = args[i]
                } else {
                    return .failure("\(arg) requires a value: the number of seconds. Use --help.")
                }
                // A fraction of a second is allowed: the refusal is one
                // write wide, and the question where its edge is cannot be
                // answered with a step of five seconds.
                guard let every = Double(value), every >= 0.05, every <= 60 else {
                    return .failure("\(arg) needs a number of seconds between 0.05 and 60.")
                }
                o.writeEvery = every
                writeEveryGiven = true
            case "--profile", "--verbose":
                let value: String
                if let inline = inline {
                    value = inline
                } else if i + 1 < args.count, !(args[i + 1].hasPrefix("--")) {
                    i += 1
                    value = args[i]
                } else {
                    return .failure("\(arg) requires a value. Use --help.")
                }
                if arg == "--profile" {
                    guard !value.isEmpty else { return .failure("--profile requires a profile name, or - to read from standard input.") }
                    o.profile = value
                } else {
                    guard let level = Int(value), (0...3).contains(level) else { return .failure("--verbose level must be 0-3.") }
                    o.verbose = level
                }
            default:
                return .failure("Unknown option '\(args[i])'. Use --help.")
            }
            i += 1
        }
        // WP09: --check checks a profile, so it needs one like running does.
        if o.check && o.profile == nil {
            return .failure("--check needs a profile: use --profile <name>, --profile -, or --profile <file>. Use --help.")
        }
        // --json belongs to the commands that can answer with JSON. --help
        // still prints the help.
        let jsonCommands = o.listProfiles || o.check || o.doctor || o.status || o.flows
            || o.killFlowId != nil || o.reload
        if o.json && !jsonCommands && !o.help {
            return .failure("--json can only be used with --list-profiles, --check, --doctor, --status, --flows, --kill or --reload. Use --help.")
        }
        // running needs a profile, the other options stand on their own
        if !(o.help || o.version || o.update || o.listProfiles || o.diagnose || o.doctor || o.followLog
             || o.takeTheDNSEntryAway || o.turnTheDNSEntryOff || o.bringTheDNSProxyBack
             || o.writeTheDNSEntryWithTheOldCopy > 0 || o.writeTheDNSEntryWithAFreshCopy > 0
             || writeEveryGiven || o.check || o.status || o.flows || o.killFlowId != nil || o.reload)
            && o.profile == nil {
            return .failure("--profile is required. Use --help.")
        }
        return .run(o)
    }

    static let usage = """
    ProxiRoute CLI - run a ProxiRoute profile without the window.

    USAGE:
      proxiroute --profile <name | -> [options]

    OPTIONS:
      --profile <name>   Run a profile saved in the ProxiRoute app (see --list-profiles)
      --profile -        Read a profile (.pbprofile, exported from the app, or a Proxifier
                         .ppx) from standard input
      --list-profiles    List the saved profiles and exit
      --diagnose         Say whether the app can reach the extension, and why not
                         when it cannot. No profile is needed.
      --doctor [path]    Run the read-only diagnosis and write the redacted bundle as
                         JSON to the given file, or to standard output when no path is
                         given. No profile is needed; the tunnel is not started and no
                         setting is changed. The exit code is 0 when no error was found
                         and 1 when there is at least one error.
      --check            Check the profile named by --profile (a saved name, - for
                         standard input, or a profile file) and print its errors and
                         warnings. No tunnel is started and no setting is changed.
                         With --profile and --json the report is one JSON object.
                         Exit code 0 when the profile has no error, 1 when it has
                         at least one error. A warning does not fail the check.
      --json             Print the answer of --list-profiles, --check, --doctor,
                         --status, --flows, --kill or --reload as one JSON object
                         on standard output. Errors are JSON too, and nothing else
                         is written to standard output. The text output without
                         --json is not changed.
      --status           Ask the running app or the foreground CLI for its state.
                         No profile is needed and no tunnel is started.
      --flows            List the live connections of the running controller. Only
                         the fields id, process, destination, port, protocol, proxy,
                         bytesUp, bytesDown, age, idle and source are printed; no
                         secret and no address of a proxy is in the answer. No
                         profile is needed and no tunnel is started.
      --kill <flow-id>   Close one live connection listed by --flows. Only the
                         connection is closed; no process is killed. Exit code 0
                         when the controller closed it, 1 when it was not found or
                         no controller is running.
      --reload           Ask the running controller to reload its current profile
                         and apply it again. The profile is read again from where
                         the controller got it (a saved profile name or a file); a
                         profile read from standard input cannot be reloaded.
                         No profile is needed and no tunnel is started.
      --log              Print what the system extension writes, and keep printing the
                         new lines. Press Ctrl+C to stop. No profile is needed.
      --take-the-dns-entry-away
                         Take the entry of the dns proxy out of the system and exit.
                         The app writes it again by itself. It is the way to see what
                         happens when the system takes the entry away, and the way
                         out of a machine whose entry is broken. The tunnel is not
                         touched, so the app may be running at the same time.
      --turn-the-dns-entry-off
                         Turn the entry of the dns proxy off and exit. The entry stays
                         in the system, it is only switched off: the machine asks the
                         resolver of the network for its names again. The app turns the
                         entry on again when it comes up. It is what the launch agent
                         does when the app is not there, because the entry of the dns
                         proxy must not be left on with nobody watching it.
      --bring-the-dns-proxy-back
                         Give the provider of the dns proxy another chance: the entry is
                         written on again and the system is asked whether the provider
                         answers. It is the way out of a machine whose provider is not
                         called any more - the entry says on, the system does not call
                         the provider, and the names of the machine go nowhere. The app
                         does this by itself every few minutes; the command does it now.
                         The tunnel is not touched, so the app may be running at the same
                         time.
      --dns-proxy-write-with-the-old-copy <seconds>
                         Read the entry of the dns proxy, hold that copy for the number of
                         seconds, and write it again - the copy that was read, not a copy
                         that is read again. The system says what it says. It is how the
                         refusal "configuration is stale" is seen: the system replaces its
                         configuration when the network changes, and a copy that is not
                         the current one is refused while the system is in that state.
                         The window of it was measured at about five seconds, and the
                         very same copy is taken again when the system puts its
                         configuration back - so the copy in hand is not stale for ever.
      --dns-proxy-write-with-a-fresh-copy <seconds>
                         The same, but the entry is read again just before every write.
                         The two commands are the two halves of one comparison: what the
                         system says to the copy that is not the current one, and what it
                         says to the one that is.
      --dns-proxy-write-every <seconds>
                         How many seconds between two writes of the two commands above.
                         It is five seconds by default, and it may be a fraction of one:
                         the refusal "configuration is stale" is one write wide - the
                         write that lands while another writer changes the configuration
                         is refused, and the write after it is taken - and the question
                         where its edge is cannot be answered with a step of five
                         seconds. No profile is needed.
      --verbose <0-3>    Logging: 0 silent (default), 1 log messages, 2 connections, 3 both
      --update           Check for updates
      --version          Show the version
      -h, --help         Show this help

    QUERY AND CONTROL:
      --status, --flows, --kill and --reload talk to the controller that is
      running (the app, or a foreground CLI) over a local unix socket in
      ~/Library/Application Support/ProxiRoute. The folder is 0700, the socket
      and its token file are 0600, and only the same user is answered. These
      commands never start a tunnel or take control of the extension: when no
      controller is running they fail with exit code 1 (and a JSON error with
      --json). --check and --list-profiles do not need a controller.

    EXIT CODES:
      0  success. For --check: no error in the profile (warnings do not fail).
      1  runtime failure: an invalid or unreadable profile, no controller
         running, a flow that was not found, a reload that failed, or an error
         found by --doctor.
      2  argument error: an unknown option, a missing value, or a combination
         that is not allowed.

    EXAMPLES:
      proxiroute --list-profiles
      proxiroute --list-profiles --json
      proxiroute --profile Default --verbose 2
      proxiroute --check --profile Default
      proxiroute --check --profile Default --json
      cat ~/work.pbprofile | proxiroute --profile - --verbose 3
      proxiroute --status --json
      proxiroute --flows
      proxiroute --kill 42
      proxiroute --reload
      proxiroute --log
      proxiroute --doctor
      proxiroute --doctor ~/proxiroute-diagnostics.json

    NOTES:
      - Press Ctrl+C to stop. The rules are cleared and the tunnel is stopped.
      - The system extension has to be approved once (System Settings > Privacy & Security).
        The first run waits for that approval.
      - Quit the ProxiRoute app first: only one of them can control the extension.
      - The app is not sandboxed, so a file path cannot be read. Use a saved profile name,
        or pipe the file in with --profile -
      - When more than one command is given, the first one in this order is used:
        --help, --version, --list-profiles, --check, --doctor, --status, --flows,
        --kill, --reload, --update, the DNS commands, --log, --diagnose, and then
        running the profile.
    """
}
