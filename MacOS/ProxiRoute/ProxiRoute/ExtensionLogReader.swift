import Foundation

// What the system extension wrote, read back from the unified log.
//
// The app and the extension are two processes, and the message channel between
// them is checked against the app's signature: a build that is not signed by a
// developer gets no message through it, so the window stays empty even though
// the traffic is proxied.
//
// The unified log is the way around it. The extension writes every decision
// there - "Connection TCP ... via SOCKS5 (rule 3)" is one of those lines - and
// a process that is not sandboxed can read them back.
//
// The App Sandbox is what stands in the way. logd does not serve the system
// scope to a sandboxed process, and /usr/bin/log says the same thing
// ("Cannot run while sandboxed"). So this only works in a build without the
// sandbox - which is what a build that is not going to the App Store wants.
//
// The log is read with the tool macOS ships for it, and not with OSLogStore.
// A store is a snapshot: it shows the log as it was when the store was made,
// and a store that is kept shows the log as of that moment forever. The tool
// follows the log as it grows, and it waits for the entries instead of walking
// the log over and over, so following it costs about a tenth of a percent of
// a core.
enum ExtensionLogReader {
    /// The subsystem the extension writes its lines under.
    static let subsystem = "com.sdpong.proxiroute.extension"

    /// The tool that reads the log. It is in every macOS.
    static let toolPath = "/usr/bin/log"

    /// Whether this build can read the unified log at all.
    ///
    /// The tool says it when it cannot: in a build that is sandboxed it
    /// refuses to run at all ("log: Cannot run while sandboxed"). So the
    /// question is put to the tool.
    static func canRead() -> Bool {
        let arguments = ExtensionLogReader.showArguments(last: "1s")
        // The tool says why it cannot run on its error output, and in a
        // sandboxed build that is the whole answer: "Cannot run while
        // sandboxed". So the error output is the one that is kept.
        guard let answer = ToolRunner.run(toolPath, arguments, capture: .error) else {
            return false
        }
        if answer.text.contains("sandboxed") { return false }
        return answer.status == 0
    }

    /// The reason the unified log cannot be read, in words.
    ///
    /// The tool says why it will not run, and the one reason that matters is
    /// the sandbox: a build that is sandboxed can not read the log at all, and
    /// no setting of the app changes that.
    static func unreadableReason(_ raw: String) -> String {
        if raw.lowercased().contains("sandboxed") {
            return L10n.t("This build cannot read the unified log. The App Sandbox is what stops it: logd does not serve the system scope to a sandboxed process, and /usr/bin/log refuses to run in one at all. A build that is not sandboxed reads it without trouble.")
        }
        return L10n.f("The unified log cannot be read: %@", raw)
    }

    /// One line the extension wrote.
    struct Line {
        let date: Date
        let text: String
        /// The connection this line describes, when it describes one.
        let connection: Connection?
        /// What this line says about the traffic of the open flows, when it says anything.
        let flowEvent: FlowEvent?
        /// The totals of every proxy, when the line carries them.
        let proxyTotals: [(proxy: String, up: Int64, down: Int64, connections: Int)]?
        /// What the extension said about the health of a proxy of a chain, when it says anything.
        var chainHealth: ChainHealthEvent? = nil
        /// What the extension said about the road of the resolvers that speak tls, when it says anything.
        ///
        /// The extension writes it down when the road opens and when it is
        /// found closed again, and the app lets the machine go as soon as the
        /// road is there.
        var roadEvent: RoadEvent? = nil
        /// "ERROR" when the extension wrote it as an error, "INFO" otherwise.
        let level: String
        /// The time of the line as the window shows it ("HH:mm:ss"), put
        /// together once when the line is read instead of once for every line
        /// on the main thread.
        var shownTime: String = ""

        /// true when the extension said that the configuration of the dns
        /// proxy was removed.
        ///
        /// The extension writes it in the provider's stop callback:
        ///
        ///   DNS proxy stopping: the configuration was removed (10)
        ///
        /// and the reason 10 is NEProviderStopReasonConfigurationRemoved ("the
        /// associated configuration was deleted").
        ///
        /// It is not the same as the other stops. A configuration that was
        /// disabled (9) is still in the system, and the app can turn it on
        /// again; a configuration that was removed is gone, and the app has to
        /// write it into the system again before the machine has its names.
        ///
        /// The line does not say who asked for it: the app takes the entry
        /// out of the system itself now and then, and the system tells the
        /// provider the same thing when it does. **The line of the app that
        /// takes the entry out itself is the one that says that the app did
        /// it** - "the entry of the dns proxy was taken out of the system for
        /// the chance" - and a reader of the two lines can tell that one
        /// apart from the rest.
        ///
        /// **But it is only that one.** The app takes the entry out of the
        /// system on three paths, and they leave three different marks: the
        /// chance of the provider writes in the unified log, the command of
        /// the app writes in its own output, and the repair of the tunnel
        /// writes in the window of the app. **The last two leave no mark in
        /// the unified log at all.** So "there is no line that says that the
        /// app did it" does not mean "the system did it": it means that the
        /// path which did it is not the one that writes.
        ///
        /// The night of the twenty sixth of November 2026 is what this is
        /// for: the system took the configuration away at twenty three hours
        /// and seven minutes, the app's write was refused a hundred and
        /// thirty nine milliseconds later, and **nothing in the log of the app
        /// said that the configuration was gone**. The line the app writes
        /// when it takes the entry out itself is the other half of this one.
        var theConfigurationWasRemoved: Bool {
            text.hasPrefix("DNS proxy stopping: the configuration was removed")
        }
    }

    /// What the extension said about its road.
    struct RoadEvent {
        /// whether the road is open
        let open: Bool
    }

    /// What the extension said about the health of a proxy of a chain.
    ///
    /// The extension probes the hops of the chains every ten minutes and writes
    /// a line when the answer of a hop changes.
    struct ChainHealthEvent {
        /// the proxy the line is about, e.g. "the proxy 125"
        let label: String
        /// whether the proxy answers
        let alive: Bool
        /// how long the probe took in milliseconds, when the line says it
        let latencyMs: Double?
    }

    /// A connection the extension reported.
    struct Connection {
        let proto: String
        let process: String
        let destination: String
        let port: String
        let proxy: String
        /// The number of the rule that decided it, when the line says so.
        let rule: Int?
    }

    /// What the extension wrote about the flows it carries.
    ///
    /// The extension counts the bytes of every flow it proxies. It used to report them
    /// over the message channel only, and that channel is closed for a build that is not
    /// signed by a developer - so the traffic was counted and never seen. It now writes
    /// it to the unified log as well, where the app reads it like everything else.
    enum FlowEvent {
        /// A flow was opened: what it is, where it goes and which proxy it goes through.
        case open(id: UInt64, proto: String, process: String, destination: String, port: String, proxy: String)
        /// The flows that are open right now, with the bytes each one carried.
        case bytes([(id: UInt64, up: Int64, down: Int64)])
        /// A flow that is open, with everything about it and the bytes it carried.
        ///
        /// This is what the line about the flow opening cannot do: an app that starts
        /// later never sees that line, and a flow that was already open when the app
        /// started would stay invisible to it forever.
        case live(id: UInt64, proto: String, process: String, destination: String, port: String, proxy: String, up: Int64, down: Int64)
        /// A flow was closed, with the bytes it carried while it was open.
        case end(id: UInt64, up: Int64, down: Int64)
    }

    // Reads a connection out of one of the extension's lines.
    //
    // The extension writes:
    //   Connection TCP MiniMax Code Helper -> agent.minimax.cn:443 via Direct (rule 26)
    //   Connection TCP WeChat -> 240e:978:d04:3001::1d:80 via SOCKS5 127.0.0.1:9991 (rule 3)
    static func parse(_ text: String) -> Connection? {
        guard text.hasPrefix("Connection ") else { return nil }
        let body = String(text.dropFirst("Connection ".count))
        guard let arrow = body.range(of: " -> ") else { return nil }
        let left = String(body[body.startIndex..<arrow.lowerBound])
        let right = String(body[arrow.upperBound...])

        // the protocol is the first word and the process name is the rest: it
        // can have spaces in it ("MiniMax Code Helper")
        let leftParts = left.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard leftParts.count == 2, !leftParts[1].isEmpty else { return nil }
        let proto = String(leftParts[0])
        let process = String(leftParts[1])

        // the host and the port, and the host can be an ipv6 address, which
        // has colons in it: the port is after the last one
        guard let via = right.range(of: " via ", options: .backwards) else { return nil }
        let hostAndPort = String(right[right.startIndex..<via.lowerBound])
        var proxy = String(right[via.upperBound...])

        // the rule number sits in brackets at the end of the proxy name
        var rule: Int?
        if proxy.hasSuffix(")"), let open = proxy.lastIndex(of: "(") {
            let inside = String(proxy[proxy.index(after: open)..<proxy.index(before: proxy.endIndex)])
            if inside.hasPrefix("rule "), let number = Int(inside.dropFirst("rule ".count)) {
                rule = number
                proxy = String(proxy[proxy.startIndex..<open]).trimmingCharacters(in: .whitespaces)
            }
        }

        guard let colon = hostAndPort.lastIndex(of: ":") else { return nil }
        let destination = String(hostAndPort[hostAndPort.startIndex..<colon])
        let port = String(hostAndPort[hostAndPort.index(after: colon)...])
        guard !destination.isEmpty, !port.isEmpty else { return nil }

        return Connection(proto: proto, process: process, destination: destination, port: port, proxy: proxy, rule: rule)
    }

    // Reads the traffic of the flows out of one of the extension's lines.
    //
    // The extension writes:
    //   FlowOpen 42 TCP curl -> api.github.com:443 via SOCKS5 127.0.0.1:19998
    //   Flows 42:1234:5678 43:10:20
    //   FlowLive 42 TCP curl -> api.github.com:443 via SOCKS5 127.0.0.1:19998 1234 5678
    //   FlowEnd 42 9876 65432
    static func parseFlow(_ text: String) -> FlowEvent? {
        if text.hasPrefix("FlowOpen ") { return parseFlowOpen(text) }
        if text.hasPrefix("Flows ") { return parseFlowBytes(text) }
        if text.hasPrefix("FlowLive ") { return parseFlowLive(text) }
        if text.hasPrefix("FlowEnd ") { return parseFlowEnd(text) }
        return nil
    }

    // The head of a flow line: <id> <proto> <process> -> <host>:<port> via <proxy>
    struct FlowHead {
        let id: UInt64
        let proto: String
        let process: String
        let destination: String
        let port: String
        let proxy: String
    }

    // Reads the head of a flow line.
    //
    // The process name can have spaces in it ("MiniMax Code Helper"), so the protocol is
    // the first word and the process is the rest of the left side of the arrow.
    private static func parseFlowHead(_ text: String, allowEmptyDestination: Bool = false) -> FlowHead? {
        let parts = text.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let id = UInt64(parts[0]) else { return nil }
        let rest = String(parts[1])
        guard let arrow = rest.range(of: " -> ") else { return nil }
        let left = String(rest[rest.startIndex..<arrow.lowerBound])
        let right = String(rest[arrow.upperBound...])

        let leftParts = left.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard leftParts.count == 2, !leftParts[1].isEmpty else { return nil }
        let proto = String(leftParts[0])
        let process = String(leftParts[1])

        guard let via = right.range(of: " via ") else { return nil }
        let hostAndPort = String(right[right.startIndex..<via.lowerBound])
        let proxy = String(right[via.upperBound...])

        // the host can be an ipv6 address, which has colons in it: the port is after the last one
        guard let colon = hostAndPort.lastIndex(of: ":") else { return nil }
        let destination = String(hostAndPort[hostAndPort.startIndex..<colon])
        let port = String(hostAndPort[hostAndPort.index(after: colon)...])
        guard !port.isEmpty else { return nil }
        // the destination of a udp flow is only known once its first datagram arrives, so it
        // can be empty
        if !allowEmptyDestination && destination.isEmpty { return nil }

        return FlowHead(id: id, proto: proto, process: process, destination: destination,
                        port: port, proxy: proxy)
    }

    private static func parseFlowOpen(_ text: String) -> FlowEvent? {
        let body = String(text.dropFirst("FlowOpen ".count))
        guard let head = parseFlowHead(body) else { return nil }
        return .open(id: head.id, proto: head.proto, process: head.process,
                     destination: head.destination, port: head.port, proxy: head.proxy)
    }

    // Reads a line about a flow that is open right now.
    //
    // The bytes are the last two words of the line, so the name of the proxy can be as
    // long as it likes - it has a space in it ("SOCKS5 127.0.0.1:9991").
    private static func parseFlowLive(_ text: String) -> FlowEvent? {
        let body = String(text.dropFirst("FlowLive ".count))
        let words = body.split(separator: " ")
        guard words.count >= 3,
              let up = Int64(words[words.count - 2]),
              let down = Int64(words[words.count - 1]) else { return nil }
        let head = words.dropLast(2).joined(separator: " ")
        guard let parsed = parseFlowHead(head, allowEmptyDestination: true) else { return nil }
        return .live(id: parsed.id, proto: parsed.proto, process: parsed.process,
                     destination: parsed.destination, port: parsed.port, proxy: parsed.proxy,
                     up: up, down: down)
    }

    private static func parseFlowBytes(_ text: String) -> FlowEvent? {
        let body = String(text.dropFirst("Flows ".count))
        var rows: [(id: UInt64, up: Int64, down: Int64)] = []
        for piece in body.split(separator: " ") {
            let parts = piece.split(separator: ":")
            guard parts.count == 3,
                  let id = UInt64(parts[0]),
                  let up = Int64(parts[1]),
                  let down = Int64(parts[2]) else { continue }
            rows.append((id: id, up: up, down: down))
        }
        guard !rows.isEmpty else { return nil }
        return .bytes(rows)
    }

    private static func parseFlowEnd(_ text: String) -> FlowEvent? {
        let parts = text.dropFirst("FlowEnd ".count).split(separator: " ")
        guard parts.count == 3,
              let id = UInt64(parts[0]),
              let up = Int64(parts[1]),
              let down = Int64(parts[2]) else { return nil }
        return .end(id: id, up: up, down: down)
    }

    // Reads the totals of every proxy out of one of the extension's lines.
    //
    // The extension writes:
    //   ProxyTotals SOCKS5 127.0.0.1:9991|827000|7080000|292;Direct|0|0|820
    //
    // The name of a proxy can have a space in it, so it is the last field of its record
    // and the numbers are the ones before it.
    static func parseProxyTotals(_ text: String) -> [(proxy: String, up: Int64, down: Int64, connections: Int)]? {
        guard text.hasPrefix("ProxyTotals ") else { return nil }
        let body = String(text.dropFirst("ProxyTotals ".count))
        var rows: [(proxy: String, up: Int64, down: Int64, connections: Int)] = []
        for record in body.split(separator: ";") {
            let parts = record.split(separator: "|", maxSplits: 3)
            guard parts.count == 4,
                  let up = Int64(parts[1]),
                  let down = Int64(parts[2]),
                  let connections = Int(parts[3]) else { continue }
            rows.append((proxy: String(parts[0]), up: up, down: down, connections: connections))
        }
        return rows.isEmpty ? nil : rows
    }

    // One line of "log stream --style compact":
    //
    //   2026-11-07 15:54:32.627 Df com.sdpong.proxiroute.extension[32915:5e4ee] [com.sdpong.proxiroute.extension:provider] Connection UDP ...
    //
    // The header has six parts and the message is the sixth, whatever the
    // message holds. The two lines the tool writes before the first entry do
    // not have six parts and are not lines of the log.
    static func parseCompact(_ raw: String) -> Line? {
        let parts = raw.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
        guard parts.count == 6 else { return nil }
        guard let moment = momentOfTheLine(parts[0], parts[1]) else { return nil }
        // the tool writes the level in two letters: "Ee" is an error, the rest
        // is what the extension writes its notes as
        let level = ExtensionLogReader.levelText(String(parts[2]))
        let text = String(parts[5])
        return Line(date: moment.date, text: text, connection: parse(text), flowEvent: parseFlow(text),
                    proxyTotals: parseProxyTotals(text), chainHealth: parseChainHealth(text),
                    roadEvent: parseRoad(text), level: level, shownTime: moment.shown)
    }

    // The moment of one compact line, and the time the window shows for it.
    //
    // The moment is "yyyy-MM-dd HH:mm:ss.SSS" in the time zone of the machine.
    // A busy minute of the log has many lines in the same second, and parsing
    // the whole stamp for every one of them was the expensive part of reading
    // the log. The whole second is parsed once and kept in a one-place cache,
    // and the milliseconds of the line are added to it; the words the window
    // shows ("HH:mm:ss") are made at the same time, once for that second, and
    // not again for every line on the main thread.
    //
    // A line whose stamp does not have the shape of the compact tool
    // ("2026-11-07 15:54:32.627") is given to the old parser, so the lines
    // that are not lines of the log are still refused the same way.
    private static func momentOfTheLine(_ day: Substring, _ time: Substring)
        -> (date: Date, shown: String)? {
        // The bytes of the two parts. The fast way is taken only when every
        // separator and every digit is where the shape of the stamp puts it;
        // anything else is handed to the old parser below.
        let dayBytes = Array(day.utf8)
        let timeBytes = Array(time.utf8)
        var fastMilliseconds: Int? = nil
        if dayBytes.count == 10, timeBytes.count == 12,
           dayBytes[4] == 45, dayBytes[7] == 45,
           timeBytes[2] == 58, timeBytes[5] == 58, timeBytes[8] == 46 {
            var digitsOnly = true
            for i in 0..<10 where i != 4 && i != 7 {
                if dayBytes[i] < 48 || dayBytes[i] > 57 { digitsOnly = false; break }
            }
            if digitsOnly {
                for i in 0..<12 where i != 2 && i != 5 && i != 8 {
                    if timeBytes[i] < 48 || timeBytes[i] > 57 { digitsOnly = false; break }
                }
            }
            if digitsOnly {
                fastMilliseconds = Int(timeBytes[9] - 48) * 100
                    + Int(timeBytes[10] - 48) * 10 + Int(timeBytes[11] - 48)
            }
        }
        if let milliseconds = fastMilliseconds {
            let key = "\(day) \(time.prefix(8))"
            momentLock.lock()
            if key == lastSecondKey, let base = lastSecondDate {
                let shown = lastShownTime
                momentLock.unlock()
                return (base.addingTimeInterval(Double(milliseconds) / 1000.0), shown)
            }
            if let base = secondFormatter.date(from: key) {
                let shown = clockFormatter.string(from: base)
                lastSecondKey = key
                lastSecondDate = base
                lastShownTime = shown
                momentLock.unlock()
                return (base.addingTimeInterval(Double(milliseconds) / 1000.0), shown)
            }
            momentLock.unlock()
        }
        momentLock.lock()
        let date = compactFormatter.date(from: "\(day) \(time)")
        let shown = date.map { clockFormatter.string(from: $0) } ?? ""
        momentLock.unlock()
        guard let date = date else { return nil }
        return (date, shown)
    }

    /// The arguments that ask the tool of the system for the lines.
    ///
    /// The kinds of the lines are asked for as well: the tool of the system
    /// leaves out the lines of the info and of the debug kind unless it is
    /// told to show them, and the extension writes lines of both kinds.
    static func showArguments(last: String) -> [String] {
        return [
            "show",
            "--last", last,
            "--style", "compact",
            "--info", "--debug",
            "--predicate", "subsystem == \"\(subsystem)\""
        ]
    }

    /// The arguments that ask for the lines about the table of rules only.
    ///
    /// The log of the extension is full of the lines of the traffic, and
    /// reading all of it takes seconds on a busy machine. The line about the
    /// table is one line out of thousands, and it is the one the app needs
    /// when the tunnel comes up.
    static func ruleTableArguments(last: String) -> [String] {
        return [
            "show",
            "--last", last,
            "--style", "compact",
            "--info", "--debug",
            "--predicate", "subsystem == \"\(subsystem)\" AND eventMessage BEGINSWITH \"Rules: \""
        ]
    }

    /// The arguments that follow the lines as they are written.
    static func streamArguments() -> [String] {
        return [
            "stream",
            "--style", "compact",
            "--info", "--debug",
            "--predicate", "subsystem == \"\(subsystem)\""
        ]
    }

    /// The kind of a line in the log of the system.
    ///
    /// The tool writes it in two letters: "Ee" is an error, "Ft" is a fault
    /// (a warning), "Db" is a debug line, and "Df" is the rest.
    static func levelText(_ kind: String) -> String {
        switch kind {
        case "Ee": return "ERROR"
        case "Ft": return "WARN"
        case "Db": return "DEBUG"
        default: return "INFO"
        }
    }

    /// What the extension said about the table of rules.
    ///
    /// The line is the fact about the table of the extension, and it is the
    /// only fact there is on a build that is not signed by a developer: the
    /// message channel is closed there, and the log is the way around it.
    struct RuleTableEvent {
        /// How many rules are in the table.
        let count: Int
        /// The identity of the list that is in the table.
        ///
        /// The number of the rules cannot say which list it is: two different
        /// lists can have the same number of rules. The name can.
        let identity: String
        /// How long the table was empty before that list went in.
        ///
        /// Zero means that the table was never empty: the list replaced the
        /// old one in one step.
        let emptyMs: Int
        /// Whether the list went in with the start of the tunnel.
        let fromTheStartOfTheTunnel: Bool
    }

    /// Reads what the extension said about the table of rules out of one of
    /// its lines.
    ///
    // The extension writes:
    //   Rules: 26 applied, 0 rejected [with the start of the tunnel] (the table was empty for 0 ms) [the list is 3f2a]
    //   Rules: 26 applied, 0 rejected [request r7, the first rule is now number 27] (the table was empty for 0 ms) [the list is 3f2a]
    static func parseRuleTable(_ text: String) -> RuleTableEvent? {
        guard text.hasPrefix("Rules: ") else { return nil }
        guard let count = firstNumber(in: text, after: "Rules: ", before: " applied"),
              let identity = firstWord(in: text, after: "the list is ", upTo: "]"),
              let emptyMs = firstNumber(in: text, after: "the table was empty for ", before: " ms") else {
            return nil
        }
        return RuleTableEvent(count: count,
                               identity: identity,
                               emptyMs: emptyMs,
                               fromTheStartOfTheTunnel: text.contains("[with the start of the tunnel]"))
    }

    /// The number that is written down between two pieces of text.
    private static func firstNumber(in text: String, after start: String, before end: String) -> Int? {
        guard let from = text.range(of: start) else { return nil }
        let rest = text[from.upperBound...]
        guard let to = rest.range(of: end) else { return nil }
        let digits = rest[rest.startIndex..<to.lowerBound].trimmingCharacters(in: .whitespaces)
        return Int(digits)
    }

    /// The word that is written down between two pieces of text.
    private static func firstWord(in text: String, after start: String, upTo end: String) -> String? {
        guard let from = text.range(of: start) else { return nil }
        let rest = text[from.upperBound...]
        guard let to = rest.range(of: end) else { return nil }
        let word = rest[rest.startIndex..<to.lowerBound].trimmingCharacters(in: .whitespaces)
        return word.isEmpty ? nil : word
    }

    /// Reads the state of the road of the resolvers that speak tls out of one
    /// of the extension's lines.
    //
    // The extension writes:
    //   DNS road: light
    //   DNS road: dark
    static func parseRoad(_ text: String) -> RoadEvent? {
        guard text.hasPrefix("DNS road: ") else { return nil }
        let body = String(text.dropFirst("DNS road: ".count))
        if body == "light" { return RoadEvent(open: true) }
        if body == "dark" { return RoadEvent(open: false) }
        return nil
    }

    // Reads the health of a proxy of a chain out of one of the extension's lines.
    //
    //   Chain health: the proxy 125 does not answer, it is skipped until it does
    //   Chain health: the proxy 125 answers, it is back in its chain
    //
    // A line that was written before the change named the proxy by its
    // address; it is read as well, and the list of the proxies of the app is
    // what says which proxy that address belongs to.
    static func parseChainHealth(_ text: String) -> ChainHealthEvent? {
        guard text.hasPrefix("Chain health: ") else { return nil }
        var body = String(text.dropFirst("Chain health: ".count))
        // a line written now ends with the time the probe took, ", 42 ms"
        var latencyMs: Double? = nil
        if body.hasSuffix(" ms"), let comma = body.range(of: ", ", options: .backwards) {
            let number = body[comma.upperBound..<body.index(body.endIndex, offsetBy: -3)]
            if let ms = Double(number) {
                latencyMs = ms
                body = String(body[..<comma.lowerBound])
            }
        }
        // a change is said in words, a steady state is not
        let downChange = ", it is skipped until it does"
        if body.hasSuffix(downChange) {
            body = String(body.dropLast(downChange.count))
            return ChainHealthEvent(label: String(body.dropLast(" does not answer".count)), alive: false, latencyMs: latencyMs)
        }
        let upChange = ", it is back in its chain"
        if body.hasSuffix(upChange) {
            body = String(body.dropLast(upChange.count))
            return ChainHealthEvent(label: String(body.dropLast(" answers".count)), alive: true, latencyMs: latencyMs)
        }
        if body.hasSuffix(" does not answer") {
            return ChainHealthEvent(label: String(body.dropLast(" does not answer".count)), alive: false, latencyMs: latencyMs)
        }
        if body.hasSuffix(" answers") {
            return ChainHealthEvent(label: String(body.dropLast(" answers".count)), alive: true, latencyMs: latencyMs)
        }
        return nil
    }

    // The stamp of a compact line. It is read on one thread at a time - the
    // thread that reads the tool's output - and it is never changed.
    private static let compactFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        return f
    }()

    // The same stamp without the milliseconds, and the words the window
    // shows for a line. They are used once for every second of the log and
    // the results are kept in the one-place cache below; the lock that
    // guards the cache guards the two formatters as well.
    private static let secondFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        return f
    }()

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let momentLock = NSLock()
    private static var lastSecondKey = ""
    private static var lastSecondDate: Date?
    private static var lastShownTime = ""

    /// The moment of a line, in the words the log itself uses.
    ///
    /// The moment of an event and the moment it is noticed are two different
    /// moments: the log is read again when the app comes up, and then a line
    /// of an hour ago is read now. So the moment of the event is put in the
    /// words of the event, and the two can be told apart.
    static func theMoment(of date: Date) -> String {
        momentLock.lock()
        defer { momentLock.unlock() }
        return compactFormatter.string(from: date)
    }
}

// Follows the unified log and hands over the lines as they come.
//
// The tool is started once and left running: it waits for the entries and
// costs almost nothing that way. Reading the log by walking it over and over
// instead costs about half a second every time and shows a stale picture.
final class UnifiedLogTail {
    private let process = Process()
    private let output = Pipe()
    private let errors = Pipe()
    private var buffer = Data()
    private var stopped = false

    /// The line that was read.
    var onLine: ((ExtensionLogReader.Line) -> Void)?

    /// The lines that were read, in one go.
    ///
    /// A batch is what the window wants: the log comes in bursts, and handing over
    /// every line on its own makes the window redraw once per line.
    var onLines: (([ExtensionLogReader.Line]) -> Void)?

    /// The tool could not run, or it stopped.
    var onFailure: ((String) -> Void)?

    /// Starts following the log.
    func start() {
        process.executableURL = URL(fileURLWithPath: ExtensionLogReader.toolPath)
        process.arguments = ExtensionLogReader.streamArguments()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice

        process.terminationHandler = { [weak self] finished in
            guard let self = self else { return }
            if !self.stopped {
                self.onFailure?(L10n.f("The tool that reads the unified log stopped (status %@).", "\(finished.terminationStatus)"))
            }
        }

        do {
            try process.run()
        } catch {
            ToolRunner.close(output.fileHandleForReading)
            ToolRunner.close(output.fileHandleForWriting)
            ToolRunner.close(errors.fileHandleForReading)
            ToolRunner.close(errors.fileHandleForWriting)
            onFailure?(L10n.f("The tool that reads the unified log could not be started: %@", error.localizedDescription))
            return
        }

        // The writing ends of the pipes are closed here.
        //
        // The tool has a copy of them of its own, and a pipe that nobody
        // writes to any more says that the end of the tool has come. A pipe
        // that is left open keeps its two descriptors for ever, and the tail
        // is started again every time the window of the log is opened.
        ToolRunner.close(output.fileHandleForWriting)
        ToolRunner.close(errors.fileHandleForWriting)

        // the tool writes why it cannot run to its error output, and in a
        // sandboxed build that is the whole answer: "Cannot run while sandboxed"
        //
        // The thread starts after the tool does: a thread that reads a pipe
        // that is being closed under it is a thread that reads a handle that
        // is not there any more.
        let errorPipe = errors.fileHandleForReading
        Thread.detachNewThread {
            // The reading end is closed when the thread is done with it.
            defer { ToolRunner.close(errorPipe) }
            // A thread of Foundation has no pool of its own: what the system
            // hands over is given back when a pool is emptied, and a thread
            // without a pool never empties one. The round runs inside a pool
            // of its own, so what it read is given back when the round is over.
            autoreleasepool {
                let text = errorPipe.readDataToEndOfFile()
                let message = String(decoding: text, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !message.isEmpty { self.onFailure?(message) }
            }
        }

        // the output is read on a thread of its own: a read that waits for
        // the next line must not wait on the thread that draws the window
        let pipe = output.fileHandleForReading
        Thread.detachNewThread {
            // The reading end is closed when the thread is done with it.
            defer { ToolRunner.close(pipe) }
            while true {
                // A thread of Foundation has no pool of its own: what the
                // system hands over is given back when a pool is emptied, and
                // a thread without a pool never empties one.
                //
                // Every read of the pipe hands over a buffer of sixteen
                // kilobytes, and a thread without a pool keeps every one of
                // them: the app then grows by about ten megabytes a minute
                // for as long as it runs, and the longer it has been up the
                // more it has grown. So the round runs inside a pool of its
                // own, and the pool is emptied when the round is over.
                var finished = false
                autoreleasepool {
                    // What is there, not a fixed number of bytes.
                    //
                    // A read that asks for a fixed amount waits until it has that
                    // much, and the pipe holds less than that: the tool fills the
                    // pipe and waits for the reader, the reader waits for bytes
                    // that can no longer fit into it, and neither side moves
                    // again. The window then never sees a line that comes after
                    // the tool started, and the list of the live connections stays
                    // empty for good.
                    let data = pipe.availableData
                    if data.isEmpty {
                        // nothing came: the tool is gone
                        if !self.process.isRunning { finished = true; return }
                        Thread.sleep(forTimeInterval: 0.05)
                        return
                    }
                    self.consume(data)
                }
                if finished { break }
            }
        }
    }

    /// Stops following the log.
    func stop() {
        stopped = true
        if process.isRunning { process.terminate() }
    }

    /// The biggest a half line may be.
    ///
    /// A line that does not end yet is kept until it does, and a tool that
    /// says something without a newline in it would make the buffer grow
    /// without a bound. A line of the log is a few hundred bytes, so a
    /// megabyte is already a thousand times more than a line can be.
    private static let maxBufferBytes = 1 << 20

    private func consume(_ data: Data) {
        buffer.append(data)
        // The lines are taken out of the buffer one by one, and only the half
        // line that is left at the end stays in it.
        //
        // The buffer is not cut into pieces with split(): that copies every
        // line into a buffer of its own, and a busy machine writes hundreds
        // of lines a second.
        var lines: [ExtensionLogReader.Line] = []
        var start = buffer.startIndex
        while let index = buffer[start...].firstIndex(of: 0x0A) {
            let raw = String(decoding: buffer[start..<index], as: UTF8.self)
            if let line = ExtensionLogReader.parseCompact(raw) { lines.append(line) }
            start = buffer.index(after: index)
        }
        if start != buffer.startIndex {
            buffer = Data(buffer[start...])
        }
        // A half line that never ends is thrown away: it is not a line, and
        // keeping it would make the buffer grow for ever.
        if buffer.count > Self.maxBufferBytes {
            buffer.removeLast(buffer.count - Self.maxBufferBytes)
        }
        guard !lines.isEmpty else { return }
        if let onLines {
            onLines(lines)
        } else {
            for line in lines { onLine?(line) }
        }
    }
}

// Reads the lines of the last while-seconds, once.
//
// The tail starts with the log as it is now, so a window that opens shows
// nothing until the next connection. This is what fills it with the minute
// before, so the list starts with something in it.
enum UnifiedLogBacklog {
    static func read(seconds: Int, completion: @escaping ([ExtensionLogReader.Line]) -> Void) {
        let arguments = ExtensionLogReader.showArguments(last: "\(seconds)s")

        // The tool is run on a queue of its own: it takes about half a
        // second, and the window should not wait for it.
        DispatchQueue.global(qos: .userInitiated).async {
            let answer = ToolRunner.run(ExtensionLogReader.toolPath, arguments, capture: .output)
            let text = answer?.text ?? ""
            let lines = text.split(separator: "\n").compactMap { ExtensionLogReader.parseCompact(String($0)) }
            completion(lines)
        }
    }
}

// Reads what the extension said about its table of rules, once.
//
// The read is narrow on purpose: only the lines about the table are asked
// for, and they are few. The whole log of the extension is full of the lines
// of the traffic, and reading it all takes seconds on a busy machine.
//
// The app reads this when the tunnel comes up. The tail of the log follows
// the log from the moment it starts, and a line that was written while the
// tunnel was going down and coming up can be missed by it. The fact about
// the table must not depend on catching a line in the moment it is written.
enum RuleTableBacklog {
    static func read(seconds: Int, completion: @escaping ([(date: Date, table: ExtensionLogReader.RuleTableEvent)]) -> Void) {
        let arguments = ExtensionLogReader.ruleTableArguments(last: "\(seconds)s")

        DispatchQueue.global(qos: .userInitiated).async {
            let answer = ToolRunner.run(ExtensionLogReader.toolPath, arguments, capture: .output)
            let text = answer?.text ?? ""
            var facts: [(Date, ExtensionLogReader.RuleTableEvent)] = []
            for raw in text.split(separator: "\n") {
                guard let line = ExtensionLogReader.parseCompact(String(raw)),
                      let table = ExtensionLogReader.parseRuleTable(line.text) else { continue }
                facts.append((line.date, table))
            }
            completion(facts)
        }
    }
}
