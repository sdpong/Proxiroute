import Foundation

// command line options. the app is one executable: no options means the GUI, any
// of these options means the command line mode (see main.swift)
struct CLIOptions: Equatable {
    var help = false
    var version = false
    var update = false
    var listProfiles = false
    var diagnose = false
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
    static let triggers: Set<String> = ["--cli", "--profile", "--verbose", "--version", "--update", "--list-profiles", "--diagnose", "--log", "--take-the-dns-entry-away", "--turn-the-dns-entry-off", "--bring-the-dns-proxy-back", "--dns-proxy-write-with-the-old-copy", "--dns-proxy-write-with-a-fresh-copy", "--dns-proxy-write-every", "--help", "-h", "-?"]

    // true when the process was started for the command line. a normal launch from
    // Finder or the Dock passes none of these, so it stays the GUI
    static func isCLI(_ args: [String]) -> Bool {
        return args.dropFirst().contains { arg in
            triggers.contains(arg) || arg.hasPrefix("--profile=") || arg.hasPrefix("--verbose=")
                || arg.hasPrefix("--dns-proxy-write-every=")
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
        // running needs a profile, the other options stand on their own
        if !(o.help || o.version || o.update || o.listProfiles || o.diagnose || o.followLog
             || o.takeTheDNSEntryAway || o.turnTheDNSEntryOff || o.bringTheDNSProxyBack
             || o.writeTheDNSEntryWithTheOldCopy > 0 || o.writeTheDNSEntryWithAFreshCopy > 0
             || writeEveryGiven) && o.profile == nil {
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

    EXAMPLES:
      proxiroute --list-profiles
      proxiroute --profile Default --verbose 2
      cat ~/work.pbprofile | proxiroute --profile - --verbose 3
      proxiroute --log

    NOTES:
      - Press Ctrl+C to stop. The rules are cleared and the tunnel is stopped.
      - The system extension has to be approved once (System Settings > Privacy & Security).
        The first run waits for that approval.
      - Quit the ProxiRoute app first: only one of them can control the extension.
      - The app is not sandboxed, so a file path cannot be read. Use a saved profile name,
        or pipe the file in with --profile -
    """
}
