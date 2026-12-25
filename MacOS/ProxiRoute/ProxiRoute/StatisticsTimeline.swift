import Foundation

// WP06: the throughput of the app over a window of time, the digest of the
// statistics page, and the words the menu bar shows.
//
// Everything in this file is pure logic. The snapshots are handed in by the
// caller and the moment of every snapshot is given with it, so the tests can
// move time forward without waiting for it and the window can be checked
// against the numbers that went in.
//
// The bytes of the traffic table are totals since the tunnel came up: the
// throughput of a sample is the difference between this sample and the one
// before it. A counter that goes down (a tunnel that was started again, a
// table that was rebuilt) counts as no traffic and not as a negative one.
// The bytes of the live flows are counted the same way: a flow that is seen
// for the first time has no difference yet, and a flow that is gone is
// forgotten.
struct StatisticsTimeline {

    // How wide a bucket is and how many of them are kept.
    //
    // One second keeps a minute of traffic, five seconds keeps ten minutes.
    // The buckets are bounded, so a window that is open for days holds no
    // more memory than one that is open for a minute.
    enum Granularity: String, CaseIterable, Equatable {
        case oneSecond = "1s"
        case fiveSeconds = "5s"

        var bucketSeconds: TimeInterval {
            switch self {
            case .oneSecond: return 1
            case .fiveSeconds: return 5
            }
        }

        var maxBuckets: Int {
            switch self {
            case .oneSecond: return 60
            case .fiveSeconds: return 120
            }
        }
    }

    // Bytes in the two directions.
    struct Bytes: Equatable {
        var up: Int64
        var down: Int64

        init(up: Int64 = 0, down: Int64 = 0) {
            self.up = up
            self.down = down
        }

        var total: Int64 { up + down }

        mutating func add(_ other: Bytes) {
            up += other.up
            down += other.down
        }
    }

    // One row of the traffic table, as the timeline sees it.
    struct TrafficRow: Equatable {
        let sourceKey: String
        let proxy: String
        let bytesUp: Int64
        let bytesDown: Int64
        let connections: Int
        let bytesKnown: Bool
    }

    // One row of the live connections table, as the timeline sees it.
    //
    // `process` is empty for a flow of a client or of a terminal of the
    // network: those have no program, and the application curve does not
    // count them as one.
    struct FlowRow: Equatable {
        let id: UInt64
        let process: String
        let proxy: String
        let sourceKey: String
        let bytesUp: Int64
        let bytesDown: Int64
        let idle: TimeInterval
        let connections: Int
    }

    // One snapshot of the traffic and of the open flows.
    struct Sample: Equatable {
        var traffic: [TrafficRow] = []
        var flows: [FlowRow] = []
    }

    // One point of a window: one bucket, with its traffic split by proxy, by
    // source and by application.
    struct Point: Equatable {
        let at: TimeInterval
        let seconds: TimeInterval
        let up: Int64
        let down: Int64
        let byProxy: [String: Bytes]
        let bySource: [String: Bytes]
        let byApp: [String: Bytes]

        var total: Int64 { up + down }

        var bytesPerSecond: Double { Double(total) / max(seconds, 0.001) }
    }

    // The busiest bucket of a window.
    struct Peak: Equatable {
        let at: TimeInterval
        let bytesPerSecond: Double
        let upPerSecond: Double
        let downPerSecond: Double
    }

    // One window of buckets, from the oldest kept to the newest.
    struct Window: Equatable {
        let granularity: Granularity
        let points: [Point]
        let peak: Peak?
        let totalUp: Int64
        let totalDown: Int64
        let latestUpPerSecond: Double
        let latestDownPerSecond: Double

        static func empty(_ granularity: Granularity) -> Window {
            return Window(granularity: granularity, points: [], peak: nil,
                          totalUp: 0, totalDown: 0,
                          latestUpPerSecond: 0, latestDownPerSecond: 0)
        }
    }

    private struct Bucket {
        var up: Int64 = 0
        var down: Int64 = 0
        var byProxy: [String: Bytes] = [:]
        var bySource: [String: Bytes] = [:]
        var byApp: [String: Bytes] = [:]
    }

    let granularity: Granularity
    private var buckets: [Int64: Bucket] = [:]
    // The counters of the traffic table at the previous sample, by
    // source and proxy.
    private var lastTraffic: [String: Bytes] = [:]
    // The bytes of every live flow at the previous sample.
    private var lastFlows: [UInt64: Bytes] = [:]
    // The moment of the previous sample. A moment that goes backwards is
    // clamped to it, so a clock that is set back does not write into an old
    // bucket that was already pruned.
    private var lastAt: TimeInterval?

    init(granularity: Granularity) {
        self.granularity = granularity
    }

    // The bucket a moment belongs to.
    private func bucketIndex(for time: TimeInterval) -> Int64 {
        return Int64(floor(time / granularity.bucketSeconds))
    }

    // Records one snapshot at one moment.
    mutating func record(_ sample: Sample, at time: TimeInterval) {
        let moment = max(time, lastAt ?? time)
        lastAt = moment
        let index = bucketIndex(for: moment)
        // A bucket that fell out of the window is dropped before the new
        // one goes in: the table stays at most maxBuckets long.
        let oldest = index - Int64(granularity.maxBuckets) + 1
        buckets = buckets.filter { $0.key >= oldest }

        var delta = Bucket()
        var totalUp: Int64 = 0
        var totalDown: Int64 = 0

        // The traffic table: the difference between this sample and the one
        // before. A row that was not there before has no difference yet.
        var seenTraffic: [String: Bytes] = [:]
        for row in sample.traffic {
            let key = row.sourceKey + "|" + row.proxy
            let current = Bytes(up: row.bytesUp, down: row.bytesDown)
            seenTraffic[key] = current
            guard let before = lastTraffic[key], row.bytesKnown else { continue }
            let du = max(0, current.up - before.up)
            let dd = max(0, current.down - before.down)
            guard du > 0 || dd > 0 else { continue }
            let bytes = Bytes(up: du, down: dd)
            delta.byProxy[row.proxy, default: Bytes()].add(bytes)
            delta.bySource[row.sourceKey, default: Bytes()].add(bytes)
            totalUp += du
            totalDown += dd
        }
        lastTraffic = seenTraffic

        // The live flows: the difference of every flow that was there
        // before. A flow that is seen for the first time has no difference.
        var seenFlows: [UInt64: Bytes] = [:]
        var flowDelta = Bucket()
        var flowUp: Int64 = 0
        var flowDown: Int64 = 0
        for flow in sample.flows {
            let current = Bytes(up: flow.bytesUp, down: flow.bytesDown)
            seenFlows[flow.id] = current
            guard let before = lastFlows[flow.id] else { continue }
            let du = max(0, current.up - before.up)
            let dd = max(0, current.down - before.down)
            guard du > 0 || dd > 0 else { continue }
            let bytes = Bytes(up: du, down: dd)
            flowDelta.byProxy[flow.proxy, default: Bytes()].add(bytes)
            flowDelta.bySource[flow.sourceKey, default: Bytes()].add(bytes)
            if !flow.process.isEmpty {
                flowDelta.byApp[flow.process, default: Bytes()].add(bytes)
            }
            flowUp += du
            flowDown += dd
        }
        lastFlows = seenFlows

        // The application curve always comes from the live flows: the
        // traffic table does not say which program moved the bytes. The
        // total and the proxy and source curves come from the traffic table,
        // and fall back to the live flows when the table has no rows yet.
        delta.byApp = flowDelta.byApp
        if sample.traffic.isEmpty {
            delta.byProxy = flowDelta.byProxy
            delta.bySource = flowDelta.bySource
            totalUp = flowUp
            totalDown = flowDown
        }
        delta.up = totalUp
        delta.down = totalDown

        guard delta.up > 0 || delta.down > 0 else { return }
        var bucket = buckets[index] ?? Bucket()
        bucket.up += delta.up
        bucket.down += delta.down
        for (key, bytes) in delta.byProxy {
            bucket.byProxy[key, default: Bytes()].add(bytes)
        }
        for (key, bytes) in delta.bySource {
            bucket.bySource[key, default: Bytes()].add(bytes)
        }
        for (key, bytes) in delta.byApp {
            bucket.byApp[key, default: Bytes()].add(bytes)
        }
        buckets[index] = bucket
    }

    // Forgets every bucket and every counter. The next sample starts over.
    mutating func reset() {
        buckets.removeAll()
        lastTraffic.removeAll()
        lastFlows.removeAll()
        lastAt = nil
    }

    // The window of the last buckets, ending at `now` (or at the moment of
    // the last sample when no moment is given). The buckets that have no
    // traffic are there as zeroes, so the curve has the width of its window.
    func window(at now: TimeInterval? = nil) -> Window {
        guard let lastAt else { return Window.empty(granularity) }
        let end = max(now ?? lastAt, lastAt)
        let endIndex = bucketIndex(for: end)
        let startIndex = endIndex - Int64(granularity.maxBuckets) + 1
        let seconds = granularity.bucketSeconds

        var points: [Point] = []
        points.reserveCapacity(granularity.maxBuckets)
        var totalUp: Int64 = 0
        var totalDown: Int64 = 0
        var peak: Peak? = nil
        var index = startIndex
        while index <= endIndex {
            let bucket = buckets[index]
            let up = bucket?.up ?? 0
            let down = bucket?.down ?? 0
            let at = Double(index) * seconds
            let point = Point(at: at,
                              seconds: seconds,
                              up: up,
                              down: down,
                              byProxy: bucket?.byProxy ?? [:],
                              bySource: bucket?.bySource ?? [:],
                              byApp: bucket?.byApp ?? [:])
            points.append(point)
            totalUp += up
            totalDown += down
            if up + down > 0 {
                let rate = Double(up + down) / seconds
                // The earliest bucket wins a tie: the loops runs from the
                // oldest to the newest and the strict comparison keeps it.
                if peak == nil || rate > (peak?.bytesPerSecond ?? 0) {
                    peak = Peak(at: at,
                                bytesPerSecond: rate,
                                upPerSecond: Double(up) / seconds,
                                downPerSecond: Double(down) / seconds)
                }
            }
            index += 1
        }
        let latest = points.last
        return Window(granularity: granularity,
                      points: points,
                      peak: peak,
                      totalUp: totalUp,
                      totalDown: totalDown,
                      latestUpPerSecond: Double(latest?.up ?? 0) / seconds,
                      latestDownPerSecond: Double(latest?.down ?? 0) / seconds)
    }
}

// The digest of the statistics page: the totals of the traffic table, the
// ranking by proxy, by application, by source and by rule, and the alerts
// that the app can really see.
//
// No latency is made up here. The extension reports whether a hop of a chain
// answers (the health map) and the app reports whether the proxy is up; a
// number that is not one of those is not an alert.
struct StatisticsDigest: Equatable {

    // One line of a ranking.
    struct Entry: Equatable {
        let key: String
        let label: String
        let bytesUp: Int64
        let bytesDown: Int64
        let connections: Int
        let hits: UInt64
        let lastHitAt: TimeInterval?

        var totalBytes: Int64 { bytesUp + bytesDown }
    }

    // The totals of the traffic table and of the open flows.
    struct Overview: Equatable {
        let totalConnections: Int
        let totalBytesUp: Int64
        let totalBytesDown: Int64
        let activeFlows: Int
        let idleFlows: Int
        let proxyCount: Int
        let appCount: Int
        let ruleCount: Int
    }

    enum AlertKind: String, Equatable, CaseIterable {
        case proxyUnavailable
        case upstreamWaiting
        case extensionProblem
        case chainUnhealthy
        case highIdleConnections
    }

    struct Alert: Equatable {
        let kind: AlertKind
        let count: Int
        // The names of the things the alert is about, when there are any.
        // The key of the health map is the id the extension writes, which is
        // safe to show; it is not a proxy address.
        let details: [String]
    }

    // One rule with its hits, as the store of WP04b has it.
    struct RuleRow: Equatable {
        let ruleID: String
        let label: String
        let hits: UInt64
        let lastHitAt: TimeInterval?
    }

    // The signals the app already has. A signal that is not known is left
    // out: there is no guessing here.
    struct Signals: Equatable {
        var proxyAvailable: Bool = true
        var waitingForUpstream: Bool = false
        var hasExtensionProblem: Bool = false
        var chainHealth: [String: Bool] = [:]
        var idleThreshold: TimeInterval = 30
    }

    let overview: Overview
    let byProxy: [Entry]
    let byApp: [Entry]
    let bySource: [Entry]
    let byRule: [Entry]
    let alerts: [Alert]

    static let empty = StatisticsDigest(
        overview: Overview(totalConnections: 0, totalBytesUp: 0, totalBytesDown: 0,
                           activeFlows: 0, idleFlows: 0, proxyCount: 0, appCount: 0, ruleCount: 0),
        byProxy: [], byApp: [], bySource: [], byRule: [], alerts: [])

    // The busiest thing first: the hits first when there are hits, then the
    // bytes, then the connections, then the key so that the order is the
    // same on every run.
    private static func ordered(_ entries: [Entry]) -> [Entry] {
        return entries.sorted { lhs, rhs in
            if lhs.hits != rhs.hits { return lhs.hits > rhs.hits }
            if lhs.totalBytes != rhs.totalBytes { return lhs.totalBytes > rhs.totalBytes }
            if lhs.connections != rhs.connections { return lhs.connections > rhs.connections }
            return lhs.key < rhs.key
        }
    }

    static func build(traffic: [StatisticsTimeline.TrafficRow],
                      flows: [StatisticsTimeline.FlowRow],
                      rules: [RuleRow],
                      sourceLabels: [String: String],
                      signals: Signals) -> StatisticsDigest {
        var totalConnections = 0
        var totalBytesUp: Int64 = 0
        var totalBytesDown: Int64 = 0
        var proxyAcc: [String: (up: Int64, down: Int64, connections: Int)] = [:]
        var sourceAcc: [String: (up: Int64, down: Int64, connections: Int)] = [:]
        for row in traffic {
            totalConnections += row.connections
            totalBytesUp += row.bytesUp
            totalBytesDown += row.bytesDown
            var proxy = proxyAcc[row.proxy] ?? (0, 0, 0)
            proxy.up += row.bytesUp
            proxy.down += row.bytesDown
            proxy.connections += row.connections
            proxyAcc[row.proxy] = proxy
            var source = sourceAcc[row.sourceKey] ?? (0, 0, 0)
            source.up += row.bytesUp
            source.down += row.bytesDown
            source.connections += row.connections
            sourceAcc[row.sourceKey] = source
        }

        var appAcc: [String: (up: Int64, down: Int64, connections: Int)] = [:]
        var idleFlows = 0
        for flow in flows {
            if flow.idle >= signals.idleThreshold { idleFlows += 1 }
            guard !flow.process.isEmpty else { continue }
            var app = appAcc[flow.process] ?? (0, 0, 0)
            app.up += flow.bytesUp
            app.down += flow.bytesDown
            app.connections += flow.connections
            appAcc[flow.process] = app
        }

        let byProxy = ordered(proxyAcc.map { key, value in
            Entry(key: key, label: key, bytesUp: value.up, bytesDown: value.down,
                  connections: value.connections, hits: 0, lastHitAt: nil)
        })
        let bySource = ordered(sourceAcc.map { key, value in
            Entry(key: key, label: sourceLabels[key] ?? key,
                  bytesUp: value.up, bytesDown: value.down,
                  connections: value.connections, hits: 0, lastHitAt: nil)
        })
        let byApp = ordered(appAcc.map { key, value in
            Entry(key: key, label: key, bytesUp: value.up, bytesDown: value.down,
                  connections: value.connections, hits: 0, lastHitAt: nil)
        })
        let hitRules = rules.filter { $0.hits > 0 }
        let byRule = ordered(hitRules.map { rule in
            Entry(key: rule.ruleID,
                  label: rule.label.isEmpty ? rule.ruleID : rule.label,
                  bytesUp: 0, bytesDown: 0, connections: 0,
                  hits: rule.hits, lastHitAt: rule.lastHitAt)
        })

        var alerts: [Alert] = []
        if !signals.proxyAvailable {
            alerts.append(Alert(kind: .proxyUnavailable, count: 1, details: []))
        }
        if signals.waitingForUpstream {
            alerts.append(Alert(kind: .upstreamWaiting, count: 1, details: []))
        }
        if signals.hasExtensionProblem {
            alerts.append(Alert(kind: .extensionProblem, count: 1, details: []))
        }
        let unhealthy = signals.chainHealth
            .filter { !$0.value }
            .map { $0.key }
            .sorted()
        if !unhealthy.isEmpty {
            alerts.append(Alert(kind: .chainUnhealthy, count: unhealthy.count, details: unhealthy))
        }
        if idleFlows > 0 {
            alerts.append(Alert(kind: .highIdleConnections, count: idleFlows, details: []))
        }

        let overview = Overview(totalConnections: totalConnections,
                                totalBytesUp: totalBytesUp,
                                totalBytesDown: totalBytesDown,
                                activeFlows: flows.count,
                                idleFlows: idleFlows,
                                proxyCount: proxyAcc.count,
                                appCount: appAcc.count,
                                ruleCount: hitRules.count)
        return StatisticsDigest(overview: overview,
                                byProxy: byProxy, byApp: byApp,
                                bySource: bySource, byRule: byRule,
                                alerts: alerts)
    }
}

// The words of the throughput: the rate on the statistics page and the small
// text beside the icon in the menu bar.
//
// The format is written down here and not left to a system formatter: the
// same number has to read the same on every machine, and the test checks the
// words.
enum ThroughputFormat {

    private static let posix = Locale(identifier: "en_US_POSIX")

    static func rate(_ bytesPerSecond: Double) -> String {
        let value = bytesPerSecond.isFinite ? max(0, bytesPerSecond) : 0
        if value < 1023.5 {
            return "\(Int(value.rounded())) B/s"
        }
        if value < 1024 * 1024 {
            return String(format: "%.1f KB/s", locale: posix, value / 1024)
        }
        if value < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB/s", locale: posix, value / (1024 * 1024))
        }
        return String(format: "%.1f GB/s", locale: posix, value / (1024 * 1024 * 1024))
    }

    static func menuBarTitle(upPerSecond: Double, downPerSecond: Double) -> String {
        return "↑ \(rate(upPerSecond)) ↓ \(rate(downPerSecond))"
    }

    static func menuBarTitle(for window: StatisticsTimeline.Window) -> String {
        return menuBarTitle(upPerSecond: window.latestUpPerSecond,
                            downPerSecond: window.latestDownPerSecond)
    }
}
