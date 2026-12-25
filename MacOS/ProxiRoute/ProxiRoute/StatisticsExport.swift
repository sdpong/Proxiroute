import Foundation

// WP06: the CSV and JSON export of the statistics page.
//
// The file that leaves the machine is redacted by default. What a real proxy
// is - its host, its port, its user and its password - is never written: a
// proxy is a safe alias ("proxy-1", or "direct" for a direct connection). A
// source is "this-machine", "client-1", "gateway-1"; a client address and
// the label a person gave it stay on the machine. An application is
// "app-1" and a rule is "rule-1" unless the caller asks for the names, and a
// destination is never written at all.
//
// The aliases are given to the raw names in sorted order, so the same input
// gives the same file on every run. The JSON is written with sorted keys for
// the same reason.
//
// The file is written with one atomic write, the same way as the bundle of
// the doctor (WP03): a reader never sees half a file.
enum StatisticsExport {

    enum Format: String, CaseIterable, Equatable {
        case csv
        case json

        var fileExtension: String { rawValue }
    }

    // Whether the application and rule names go into the file. The default
    // is no: only counts and safe labels go out. A proxy alias and a source
    // alias are safe labels whatever this says.
    struct Options: Equatable {
        var includeNames: Bool = false
    }

    struct BytesOut: Codable, Equatable {
        let up: Int64
        let down: Int64
    }

    struct PeakOut: Codable, Equatable {
        let at: Double
        let bytesPerSecond: Double
        let upPerSecond: Double
        let downPerSecond: Double
    }

    struct SeriesPoint: Codable, Equatable {
        let at: Double
        let seconds: Double
        let up: Int64
        let down: Int64
        let byProxy: [String: BytesOut]
        let bySource: [String: BytesOut]
        let byApp: [String: BytesOut]
    }

    struct WindowOut: Codable, Equatable {
        let granularity: String
        let peak: PeakOut?
        let totalUp: Int64
        let totalDown: Int64
        let latestUpPerSecond: Double
        let latestDownPerSecond: Double
        let series: [SeriesPoint]
    }

    struct OverviewOut: Codable, Equatable {
        let totalConnections: Int
        let totalBytesUp: Int64
        let totalBytesDown: Int64
        let activeFlows: Int
        let idleFlows: Int
        let proxyCount: Int
        let appCount: Int
        let ruleCount: Int
        let alertCount: Int
    }

    struct EntryOut: Codable, Equatable {
        let label: String
        let bytesUp: Int64
        let bytesDown: Int64
        let totalBytes: Int64
        let connections: Int
        let hits: UInt64
        let lastHitAt: Double?
    }

    struct RankingsOut: Codable, Equatable {
        let proxy: [EntryOut]
        let source: [EntryOut]
        let app: [EntryOut]
        let rule: [EntryOut]
    }

    struct AlertOut: Codable, Equatable {
        let kind: String
        let count: Int
    }

    struct Document: Codable, Equatable {
        let format: String
        let version: Int
        let generatedAt: Double
        let anonymized: Bool
        let window: WindowOut
        let overview: OverviewOut
        let rankings: RankingsOut
        let alerts: [AlertOut]
    }

    static let formatName = "proxiroute-statistics"
    static let version = 1

    // The raw names to the safe labels. Built once for the whole document so
    // that the same proxy is "proxy-1" in the ranking and in every point of
    // the series.
    private struct Aliases {
        var proxy: [String: String] = [:]
        var source: [String: String] = [:]
        var app: [String: String] = [:]
        var rule: [String: String] = [:]

        func bytes(_ values: [String: StatisticsTimeline.Bytes], _ table: [String: String]) -> [String: BytesOut] {
            var out: [String: BytesOut] = [:]
            for (key, value) in values {
                guard let safe = table[key] else { continue }
                out[safe] = BytesOut(up: value.up, down: value.down)
            }
            return out
        }
    }

    private static func aliases(digest: StatisticsDigest,
                                window: StatisticsTimeline.Window,
                                options: Options) -> Aliases {
        var out = Aliases()

        var proxyNames = Set(digest.byProxy.map { $0.key })
        var sourceNames = Set(digest.bySource.map { $0.key })
        var appNames = Set(digest.byApp.map { $0.key })
        for point in window.points {
            proxyNames.formUnion(point.byProxy.keys)
            sourceNames.formUnion(point.bySource.keys)
            appNames.formUnion(point.byApp.keys)
        }

        var proxyIndex = 0
        for name in proxyNames.sorted() {
            if name == "Direct" {
                out.proxy[name] = "direct"
            } else {
                proxyIndex += 1
                out.proxy[name] = "proxy-\(proxyIndex)"
            }
        }

        var clientIndex = 0
        var gatewayIndex = 0
        var sourceIndex = 0
        for name in sourceNames.sorted() {
            if name == "machine" {
                out.source[name] = "this-machine"
            } else if name.hasPrefix("gateway:") {
                gatewayIndex += 1
                out.source[name] = "gateway-\(gatewayIndex)"
            } else if name.hasPrefix("client:") {
                clientIndex += 1
                out.source[name] = "client-\(clientIndex)"
            } else {
                sourceIndex += 1
                out.source[name] = "source-\(sourceIndex)"
            }
        }

        var appIndex = 0
        for name in appNames.sorted() {
            if options.includeNames {
                out.app[name] = safeName(name) ?? "unknown"
            } else {
                appIndex += 1
                out.app[name] = "app-\(appIndex)"
            }
        }

        var ruleIndex = 0
        for entry in digest.byRule {
            let safe = options.includeNames ? safeName(entry.label) : nil
            if let safe {
                out.rule[entry.key] = safe
            } else {
                ruleIndex += 1
                out.rule[entry.key] = "rule-\(ruleIndex)"
            }
        }
        return out
    }

    // A name that is let through on purpose: one line, no control character
    // and not longer than a column. Nothing else of the name is changed.
    private static func safeName(_ raw: String) -> String? {
        let cleaned = raw.unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) }
            .map { String($0) }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(64))
    }

    // The safe document. Everything that is written is built here from the
    // counts and the aliases; no raw string of the caller goes into it.
    static func document(digest: StatisticsDigest,
                         window: StatisticsTimeline.Window,
                         generatedAt: TimeInterval,
                         options: Options = Options()) -> Document {
        let table = aliases(digest: digest, window: window, options: options)

        let series = window.points.map { point in
            SeriesPoint(at: point.at,
                        seconds: point.seconds,
                        up: point.up,
                        down: point.down,
                        byProxy: table.bytes(point.byProxy, table.proxy),
                        bySource: table.bytes(point.bySource, table.source),
                        byApp: table.bytes(point.byApp, table.app))
        }
        let peak = window.peak.map { peak in
            PeakOut(at: peak.at, bytesPerSecond: peak.bytesPerSecond,
                    upPerSecond: peak.upPerSecond, downPerSecond: peak.downPerSecond)
        }
        let windowOut = WindowOut(granularity: window.granularity.rawValue,
                                  peak: peak,
                                  totalUp: window.totalUp,
                                  totalDown: window.totalDown,
                                  latestUpPerSecond: window.latestUpPerSecond,
                                  latestDownPerSecond: window.latestDownPerSecond,
                                  series: series)

        func entries(_ list: [StatisticsDigest.Entry], _ table: [String: String]) -> [EntryOut] {
            return list.compactMap { entry in
                guard let label = table[entry.key] else { return nil }
                return EntryOut(label: label,
                                bytesUp: entry.bytesUp,
                                bytesDown: entry.bytesDown,
                                totalBytes: entry.totalBytes,
                                connections: entry.connections,
                                hits: entry.hits,
                                lastHitAt: entry.lastHitAt)
            }
        }

        let rankings = RankingsOut(proxy: entries(digest.byProxy, table.proxy),
                                   source: entries(digest.bySource, table.source),
                                   app: entries(digest.byApp, table.app),
                                   rule: entries(digest.byRule, table.rule))
        let overview = OverviewOut(totalConnections: digest.overview.totalConnections,
                                   totalBytesUp: digest.overview.totalBytesUp,
                                   totalBytesDown: digest.overview.totalBytesDown,
                                   activeFlows: digest.overview.activeFlows,
                                   idleFlows: digest.overview.idleFlows,
                                   proxyCount: digest.overview.proxyCount,
                                   appCount: digest.overview.appCount,
                                   ruleCount: digest.overview.ruleCount,
                                   alertCount: digest.alerts.count)
        let alerts = digest.alerts.map { AlertOut(kind: $0.kind.rawValue, count: $0.count) }
        return Document(format: formatName,
                        version: version,
                        generatedAt: generatedAt,
                        anonymized: !options.includeNames,
                        window: windowOut,
                        overview: overview,
                        rankings: rankings,
                        alerts: alerts)
    }

    static func jsonData(_ document: Document) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }

    // One field of a CSV row. A field that holds a comma, a quote or a line
    // break is put in quotes and its quotes are doubled.
    private static func csvField(_ value: String) -> String {
        let needsQuotes = value.contains(",") || value.contains("\"")
            || value.contains("\n") || value.contains("\r")
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // The CSV form. The columns are the same for every row:
    //
    //   section,label,bytes_up,bytes_down,total_bytes,connections,hits,value
    //
    // overview rows hold the totals and the counts, proxy/source/app/rule
    // rows hold the ranking, alert rows hold the kind and the count, and
    // series rows hold the buckets of the window.
    static func csv(_ document: Document) -> String {
        var rows: [[String]] = []
        rows.append(["section", "label", "bytes_up", "bytes_down", "total_bytes",
                     "connections", "hits", "value"])

        let overview = document.overview
        rows.append(["overview", "total",
                     "\(overview.totalBytesUp)", "\(overview.totalBytesDown)",
                     "\(overview.totalBytesUp + overview.totalBytesDown)",
                     "\(overview.totalConnections)", "0", ""])
        rows.append(["overview", "active_flows", "", "", "", "", "", "\(overview.activeFlows)"])
        rows.append(["overview", "idle_flows", "", "", "", "", "", "\(overview.idleFlows)"])
        rows.append(["overview", "proxies", "", "", "", "", "", "\(overview.proxyCount)"])
        rows.append(["overview", "applications", "", "", "", "", "", "\(overview.appCount)"])
        rows.append(["overview", "rules", "", "", "", "", "", "\(overview.ruleCount)"])
        rows.append(["window", "granularity", "", "", "", "", "", document.window.granularity])

        func rankingRows(_ section: String, _ entries: [EntryOut]) {
            for entry in entries {
                rows.append([section, entry.label,
                             "\(entry.bytesUp)", "\(entry.bytesDown)",
                             "\(entry.totalBytes)", "\(entry.connections)",
                             "\(entry.hits)", ""])
            }
        }
        rankingRows("proxy", document.rankings.proxy)
        rankingRows("source", document.rankings.source)
        rankingRows("app", document.rankings.app)
        rankingRows("rule", document.rankings.rule)

        for alert in document.alerts {
            rows.append(["alert", alert.kind, "", "", "", "", "", "\(alert.count)"])
        }
        for point in document.window.series {
            rows.append(["series", String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), point.at),
                         "\(point.up)", "\(point.down)", "\(point.up + point.down)", "", "", ""])
        }
        let lines = rows.map { row in row.map { csvField($0) }.joined(separator: ",") }
        return lines.joined(separator: "\n") + "\n"
    }

    static func data(digest: StatisticsDigest,
                     window: StatisticsTimeline.Window,
                     format: Format,
                     generatedAt: TimeInterval,
                     options: Options = Options()) throws -> Data {
        let doc = document(digest: digest, window: window,
                           generatedAt: generatedAt, options: options)
        switch format {
        case .json:
            return try jsonData(doc)
        case .csv:
            return Data(csv(doc).utf8)
        }
    }

    // Writes the export with one atomic write. The parent folder has to
    // exist: the save panel and the caller choose a place that does.
    static func write(digest: StatisticsDigest,
                      window: StatisticsTimeline.Window,
                      format: Format,
                      generatedAt: TimeInterval,
                      options: Options = Options(),
                      to url: URL) throws {
        let payload = try data(digest: digest, window: window, format: format,
                               generatedAt: generatedAt, options: options)
        try payload.write(to: url, options: .atomic)
    }
}
