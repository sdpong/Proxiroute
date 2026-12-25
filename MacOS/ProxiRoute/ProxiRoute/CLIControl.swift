import Foundation

// WP09: the pure part of the command line automation.
//
// The parsing of the options is in CLIArguments.swift and the socket of the
// controller is in ControlChannel.swift. This file holds what can be tested
// without a tunnel or an extension: which command an option set asks for, the
// report of --check, the JSON of the queries, and the words the terminal sees.

// The query commands, in the order they win when more than one is given.
enum CLIQuery: Equatable {
    case check
    case doctor
    case status
    case flows
    case kill(UInt64)
    case reload
}

enum CLIControl {
    // The command a set of options runs, if it is one of the query commands.
    // The order is the one the help writes down: --check, --doctor, --status,
    // --flows, --kill, --reload.
    static func query(in options: CLIOptions) -> CLIQuery? {
        if options.check { return .check }
        if options.doctor { return .doctor }
        if options.status { return .status }
        if options.flows { return .flows }
        if let id = options.killFlowId { return .kill(id) }
        if options.reload { return .reload }
        return nil
    }

    // One line of JSON, with the keys sorted so the same answer is the same
    // bytes on every run.
    static func jsonLine<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    // One live connection out of the answer of the extension's getFlows.
    // Only the fixed fields travel; the proxy label is replaced by its safe
    // name, so no address of a proxy goes out of the process.
    static func flow(fromExtensionRow row: [String: Any], proxies: [CLIProxy]) -> ControlFlow? {
        guard let id = (row["id"] as? NSNumber)?.uint64Value else { return nil }
        let labels = proxies.map {
            ControlProxyLabel(id: $0.id, name: $0.name, type: $0.type, host: $0.host, port: $0.port)
        }
        let rawProxy = row["proxy"] as? String ?? ""
        return ControlFlow(
            id: id,
            process: CLIText.safe(row["process"] as? String ?? ""),
            destination: CLIText.safe(row["destination"] as? String ?? ""),
            port: (row["port"] as? NSNumber)?.intValue ?? 0,
            protocolName: CLIText.safe(row["protocol"] as? String ?? ""),
            proxy: CLIText.safe(ControlChannel.safeProxy(rawProxy, proxies: labels)),
            bytesUp: (row["up"] as? NSNumber)?.int64Value ?? 0,
            bytesDown: (row["down"] as? NSNumber)?.int64Value ?? 0,
            age: max(0, (row["age"] as? NSNumber)?.doubleValue ?? 0),
            idle: max(0, (row["idle"] as? NSNumber)?.doubleValue ?? 0),
            source: "machine"
        )
    }
}

// The error the command line prints as JSON when --json was given.
struct CLIErrorReport: Codable, Equatable {
    var ok: Bool = false
    let code: String
    let error: String
}

// The answer of --list-profiles --json.
struct CLIProfileList: Codable, Equatable {
    let profiles: [String]
    let active: String?
}

// The answer of --doctor <path> --json (the bundle itself is the answer when
// no path is given).
struct CLIDoctorSummary: Codable, Equatable {
    let written: Bool
    let path: String
    let hasErrors: Bool
    let summary: CLIDoctorCounts
}

struct CLIDoctorCounts: Codable, Equatable {
    let ok: Int
    let warning: Int
    let error: Int
    let unknown: Int
}

// The report of --check. It carries counts and messages, never the contents
// of the profile, so no secret of the profile can be in it.
struct CLICheckReport: Codable, Equatable {
    let ok: Bool
    let profile: String
    let proxies: Int
    let rules: Int
    let errors: [String]
    let warnings: [String]
    let notes: [String]

    static func make(profile: CLIProfile, errors: [String], warnings: [String]) -> CLICheckReport {
        return CLICheckReport(ok: errors.isEmpty, profile: profile.name,
                              proxies: profile.proxies.count, rules: profile.rules.count,
                              errors: errors, warnings: warnings, notes: profile.notes)
    }

    static func failure(profile: String, message: String) -> CLICheckReport {
        return CLICheckReport(ok: false, profile: profile, proxies: 0, rules: 0,
                              errors: [message], warnings: [], notes: [])
    }

    // 0 when there is no error; 1 when there is at least one. A warning does
    // not fail the check.
    var exitCode: Int32 {
        return ok ? CLIText.ExitCode.success.rawValue : CLIText.ExitCode.failure.rawValue
    }

    var textLines: [String] {
        var lines: [String] = []
        let title = ok ? "OK" : "INVALID"
        lines.append("Profile \"\(CLIText.safe(profile))\": \(title) (\(proxies) proxies, \(rules) rules)")
        for note in notes {
            lines.append("note: \(CLIText.safe(note))")
        }
        for warning in warnings {
            lines.append("warning: \(CLIText.safe(warning))")
        }
        for error in errors {
            lines.append("error: \(CLIText.safe(error))")
        }
        return lines
    }
}

// The terminal form of the answers of the queries.
enum CLIControlText {
    static func statusLines(_ status: ControlStatus) -> [String] {
        var lines = [
            "Controller: \(CLIText.safe(status.controller)) (pid \(status.pid))",
            "Running: \(status.running ? "yes" : "no")",
            "Mode: \(CLIText.safe(status.mode))"
        ]
        if let profile = status.profile {
            lines.append("Profile: \(CLIText.safe(profile))")
        }
        if let flows = status.flows {
            lines.append("Flows: \(flows)")
        }
        if let channel = status.providerChannel {
            lines.append("Provider channel: \(CLIText.safe(channel))")
        }
        return lines
    }

    // The age and idle times are printed with a decimal and not turned into
    // an integer: a number from the extension that is too big for an integer
    // must not stop the command.
    static func flowLines(_ flows: [ControlFlow]) -> [String] {
        if flows.isEmpty { return ["No live connections."] }
        return flows.map { flow in
            let age = String(format: "%.1f", max(0, flow.age))
            let idle = String(format: "%.1f", max(0, flow.idle))
            return "\(flow.id) \(CLIText.safe(flow.protocolName)) \(CLIText.safe(flow.process))"
                + " -> \(CLIText.safe(flow.destination)):\(flow.port)"
                + " via \(CLIText.safe(flow.proxy)) [\(CLIText.safe(flow.source))]"
                + " up=\(flow.bytesUp) down=\(flow.bytesDown) age=\(age)s idle=\(idle)s"
        }
    }
}
