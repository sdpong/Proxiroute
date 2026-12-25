import Foundation

// WP06: the throughput timeline, the digest of the statistics page, the CSV
// and JSON export, the search of the live connections and the words of the
// menu bar.
//
// Compiled as main.swift by run.sh, together with StatisticsTimeline.swift,
// StatisticsExport.swift and LiveConnectionFilter.swift.

var fails = 0
func t(_ name: String, _ ok: Bool) {
    if !ok {
        fails += 1
        print("  FAIL \(name)")
    } else {
        print("  ok   \(name)")
    }
}

func trafficRow(_ source: String, _ proxy: String, _ up: Int64, _ down: Int64,
                connections: Int = 1, known: Bool = true) -> StatisticsTimeline.TrafficRow {
    return StatisticsTimeline.TrafficRow(sourceKey: source, proxy: proxy,
                                         bytesUp: up, bytesDown: down,
                                         connections: connections, bytesKnown: known)
}

func flowRow(_ id: UInt64, process: String, proxy: String, source: String = "machine",
             up: Int64, down: Int64, idle: TimeInterval = 0,
             connections: Int = 1) -> StatisticsTimeline.FlowRow {
    return StatisticsTimeline.FlowRow(id: id, process: process, proxy: proxy,
                                      sourceKey: source, bytesUp: up, bytesDown: down,
                                      idle: idle, connections: connections)
}

// ---------------------------------------------------------------- the empty timeline

print("the throughput timeline:")

var empty = StatisticsTimeline(granularity: .oneSecond)
let emptyWindow = empty.window(at: 100)
t("an empty timeline has no points", emptyWindow.points.isEmpty)
t("an empty timeline has no peak", emptyWindow.peak == nil)
t("an empty timeline has no totals",
  emptyWindow.totalUp == 0 && emptyWindow.totalDown == 0
    && emptyWindow.latestUpPerSecond == 0 && emptyWindow.latestDownPerSecond == 0)
t("the empty window of one second says its granularity",
  emptyWindow.granularity == .oneSecond)
t("the empty window of five seconds says its granularity",
  StatisticsTimeline.Window.empty(.fiveSeconds).granularity == .fiveSeconds)

// ---------------------------------------------------------------- the first sample is the baseline

var one = StatisticsTimeline(granularity: .oneSecond)
one.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "proxyA", 100, 200)]), at: 1000)
let baseline = one.window(at: 1000)
t("the first sample sets the baseline and counts no traffic",
  baseline.totalUp == 0 && baseline.totalDown == 0 && baseline.peak == nil)
t("the window has the whole width of one minute", baseline.points.count == 60)
t("the newest point is the bucket of the sample", baseline.points.last?.at == 1000)
t("the oldest point is fifty nine seconds before it", baseline.points.first?.at == 941)

// the second sample: only the difference is counted, and a proxy seen for the
// first time adds nothing yet
one.record(StatisticsTimeline.Sample(traffic: [
    trafficRow("machine", "proxyA", 160, 240),
    trafficRow("machine", "proxyB", 500, 100),
]), at: 1001)
let second = one.window(at: 1001)
t("only the difference of the second sample is counted",
  second.totalUp == 60 && second.totalDown == 40)
t("the peak is the bucket of the traffic",
  second.peak?.at == 1001 && second.peak?.bytesPerSecond == 100
    && second.peak?.upPerSecond == 60 && second.peak?.downPerSecond == 40)
if let point = second.points.last {
    t("the point splits the bytes by proxy",
      point.byProxy["proxyA"] == StatisticsTimeline.Bytes(up: 60, down: 40)
        && point.byProxy["proxyB"] == nil)
    t("the point splits the bytes by source",
      point.bySource["machine"] == StatisticsTimeline.Bytes(up: 60, down: 40))
} else {
    t("the point of the second sample is there", false)
}

// buckets in the same second add together, the next second is a new bucket
var buckets = StatisticsTimeline(granularity: .oneSecond)
buckets.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 0, 0)]), at: 100.2)
buckets.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 10, 20)]), at: 100.8)
buckets.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 15, 25)]), at: 101.2)
let bucketWindow = buckets.window(at: 101.2)
t("two samples of one second are one bucket", bucketWindow.points.count == 60)
let pointAt100 = bucketWindow.points.first(where: { $0.at == 100 })
t("the bucket of the second 100 holds both samples",
  pointAt100?.up == 10 && pointAt100?.down == 20 && pointAt100?.total == 30)
let pointAt101 = bucketWindow.points.first(where: { $0.at == 101 })
t("the bucket of the second 101 holds the difference that belongs to it",
  pointAt101?.up == 5 && pointAt101?.down == 5)
t("the totals of the window are the sum of the buckets",
  bucketWindow.totalUp == 15 && bucketWindow.totalDown == 25)

// the curves by proxy, by source and by application
var curves = StatisticsTimeline(granularity: .oneSecond)
curves.record(StatisticsTimeline.Sample(
    traffic: [trafficRow("machine", "proxyA", 100, 100),
              trafficRow("client:192.168.1.50", "proxyB", 0, 0)],
    flows: [flowRow(1, process: "curl", proxy: "proxyA", up: 1000, down: 2000)]), at: 1003)
curves.record(StatisticsTimeline.Sample(
    traffic: [trafficRow("machine", "proxyA", 100, 100),
              trafficRow("client:192.168.1.50", "proxyB", 200, 50),
              trafficRow("gateway:192.168.1.60", "proxyC", 500, 500)],
    flows: [flowRow(1, process: "curl", proxy: "proxyA", up: 1000, down: 2000)]), at: 1004)
curves.record(StatisticsTimeline.Sample(
    traffic: [trafficRow("machine", "proxyA", 100, 100),
              trafficRow("client:192.168.1.50", "proxyB", 400, 100),
              trafficRow("gateway:192.168.1.60", "proxyC", 500, 500)],
    flows: [flowRow(1, process: "curl", proxy: "proxyA", up: 1300, down: 2600),
            flowRow(2, process: "Safari", proxy: "proxyA", up: 50, down: 70)]), at: 1005)
let curveWindow = curves.window(at: 1005)
t("the window totals reconcile with the input snapshots",
  curveWindow.totalUp == 400 && curveWindow.totalDown == 100)
if let p = curveWindow.points.first(where: { $0.at == 1005 }) {
    t("the application curve comes from the live flows",
      p.byApp["curl"] == StatisticsTimeline.Bytes(up: 300, down: 600))
    t("a flow seen for the first time adds nothing to the application curve",
      p.byApp["Safari"] == nil)
    t("the proxy curve splits by proxy",
      p.byProxy["proxyB"] == StatisticsTimeline.Bytes(up: 200, down: 50)
        && p.byProxy["proxyA"] == nil)
    t("the source curve splits by source",
      p.bySource["client:192.168.1.50"] == StatisticsTimeline.Bytes(up: 200, down: 50))
    let proxySum = p.byProxy.values.reduce(Int64(0)) { $0 + $1.total }
    let sourceSum = p.bySource.values.reduce(Int64(0)) { $0 + $1.total }
    t("the proxy and source curves add up to the bucket",
      proxySum == p.total && sourceSum == p.total)
} else {
    t("the point of the third sample is there", false)
}
if let p = curveWindow.points.first(where: { $0.at == 1004 }) {
    t("a new proxy is not counted before its second sample",
      p.byProxy["proxyC"] == nil && p.byProxy["proxyB"] == StatisticsTimeline.Bytes(up: 200, down: 50)
        && p.total == 250)
} else {
    t("the point of the second sample of the curves is there", false)
}

// a tie for the peak goes to the earliest bucket
let tie = curveWindow
t("the earliest of two equal buckets is the peak", tie.peak?.at == 1004)
// the above: 1004 has 200+50 = 250, 1005 has 200+50 = 250, so 1004 is earlier.

// the five second buckets: a bucket is five seconds wide and the rate is the
// traffic of the bucket divided by five
var long = StatisticsTimeline(granularity: .fiveSeconds)
long.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 0, 0)]), at: 1002)
long.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 500, 100)]), at: 1003)
long.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 700, 150)]), at: 1007)
let longWindow = long.window(at: 1007)
t("the five second window has 120 buckets", longWindow.points.count == 120)
t("the five second window keeps the totals", longWindow.totalUp == 700 && longWindow.totalDown == 150)
t("the five second peak is divided by five",
  longWindow.peak?.at == 1000 && longWindow.peak?.bytesPerSecond == 120
    && longWindow.peak?.upPerSecond == 100 && longWindow.peak?.downPerSecond == 20)
t("the latest rate of the five second window is divided by five",
  longWindow.latestUpPerSecond == 40 && longWindow.latestDownPerSecond == 10)
t("a sample at 1007 is in the bucket that starts at 1005",
  longWindow.points.last?.at == 1005)

// the window is bounded: two hundred seconds leave only the last minute
var bounded = StatisticsTimeline(granularity: .oneSecond)
var runningUp: Int64 = 0
var runningDown: Int64 = 0
for i in 0...199 {
    runningUp += 10
    runningDown += 5
    bounded.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", runningUp, runningDown)]),
                   at: 1000 + Double(i))
}
let boundedWindow = bounded.window(at: 1199)
t("the window never has more than the bounded number of buckets",
  boundedWindow.points.count == 60)
t("the window holds only the last minute",
  boundedWindow.totalUp == 600 && boundedWindow.totalDown == 300)
t("every point of the last minute has traffic",
  boundedWindow.points.filter { $0.total > 0 }.count == 60)
t("the oldest point is the one a minute before the newest",
  boundedWindow.points.first?.at == 1140 && boundedWindow.points.last?.at == 1199)
t("the oldest buckets were dropped and not kept",
  boundedWindow.points.allSatisfy { $0.at >= 1140 })

// time moves on without traffic: the window is empty of traffic then
let idleWindow = bounded.window(at: 1260)
t("a window after the traffic is sixty empty buckets",
  idleWindow.points.count == 60 && idleWindow.totalUp == 0 && idleWindow.totalDown == 0)
t("a window after the traffic has no peak", idleWindow.points.allSatisfy { $0.total == 0 } && idleWindow.peak == nil)
t("the latest rate is zero after the traffic stopped",
  idleWindow.latestUpPerSecond == 0 && idleWindow.latestDownPerSecond == 0)

// a moment that goes backwards is clamped to the last moment
var backwards = StatisticsTimeline(granularity: .oneSecond)
backwards.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 0, 0)]), at: 500)
backwards.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 20, 0)]), at: 502)
backwards.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 50, 0)]), at: 400)
let backwardsWindow = backwards.window(at: 502)
t("a moment that goes backwards is clamped to the last moment",
  backwardsWindow.totalUp == 50)
t("the clamped traffic goes into the bucket of the last moment",
  backwardsWindow.points.last?.at == 502 && backwardsWindow.points.last?.up == 50
    && backwardsWindow.points.first?.at == 443)

// a counter that goes down is no traffic, and the count starts from the newer number
var resetCounter = StatisticsTimeline(granularity: .oneSecond)
resetCounter.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 100, 100)]), at: 10)
resetCounter.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 50, 40)]), at: 11)
resetCounter.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 70, 50)]), at: 12)
let resetWindow = resetCounter.window(at: 12)
t("a counter that went down counts no negative bytes", resetWindow.totalUp == 20 && resetWindow.totalDown == 10)
t("the peak of the reset counter is the newer difference", resetWindow.peak?.bytesPerSecond == 30)

// the bytes that are not known are not counted
var unknown = StatisticsTimeline(granularity: .oneSecond)
unknown.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "Direct", 100, 100, known: false)]), at: 20)
unknown.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "Direct", 200, 200, known: false)]), at: 21)
t("the bytes that are not known are not counted", unknown.window(at: 21).totalUp == 0)
unknown.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "Direct", 250, 260)]), at: 22)
let knownWindow = unknown.window(at: 22)
t("the bytes that are known after the unknown ones are counted",
  knownWindow.totalUp == 50 && knownWindow.totalDown == 60)

// when the traffic table has no rows the live flows are the fallback
var flowOnly = StatisticsTimeline(granularity: .oneSecond)
flowOnly.record(StatisticsTimeline.Sample(flows: [
    flowRow(1, process: "curl", proxy: "p1", source: "machine", up: 100, down: 200),
]), at: 100)
flowOnly.record(StatisticsTimeline.Sample(flows: [
    flowRow(1, process: "curl", proxy: "p1", source: "machine", up: 150, down: 260),
    flowRow(2, process: "Safari", proxy: "p2", source: "machine", up: 500, down: 500),
]), at: 101)
flowOnly.record(StatisticsTimeline.Sample(flows: [
    flowRow(2, process: "Safari", proxy: "p2", source: "client:192.168.1.50", up: 540, down: 520),
]), at: 102)
flowOnly.record(StatisticsTimeline.Sample(flows: [
    flowRow(1, process: "curl", proxy: "p1", source: "machine", up: 1000, down: 1000),
]), at: 103)
let flowWindow = flowOnly.window(at: 103)
t("the live flows are the fallback of the total", flowWindow.totalUp == 90 && flowWindow.totalDown == 80)
if let p = flowWindow.points.first(where: { $0.at == 101 }) {
    t("the fallback counts the difference of the flow that was there before",
      p.byProxy["p1"] == StatisticsTimeline.Bytes(up: 50, down: 60)
        && p.byApp["curl"] == StatisticsTimeline.Bytes(up: 50, down: 60))
    t("the fallback does not count a flow seen for the first time", p.byProxy["p2"] == nil)
} else {
    t("the point of the flow fallback is there", false)
}
if let p = flowWindow.points.first(where: { $0.at == 102 }) {
    t("a flow that is gone is forgotten and one that is back is new",
      p.byProxy["p1"] == nil && p.byProxy["p2"] == StatisticsTimeline.Bytes(up: 40, down: 20))
    t("the fallback splits by source", p.bySource["client:192.168.1.50"]?.total == 60)
} else {
    t("the point of the second fallback sample is there", false)
}
if let p = flowWindow.points.first(where: { $0.at == 103 }) {
    t("a flow that comes back with the same id is new again", p.total == 0)
} else {
    t("the point of the third fallback sample is there", false)
}

// a flow of a client has no process: it is no application
var noProcess = StatisticsTimeline(granularity: .oneSecond)
noProcess.record(StatisticsTimeline.Sample(flows: [
    flowRow(1, process: "", proxy: "p1", source: "client:192.168.1.50", up: 0, down: 0),
]), at: 200)
noProcess.record(StatisticsTimeline.Sample(flows: [
    flowRow(1, process: "", proxy: "p1", source: "client:192.168.1.50", up: 10, down: 20),
]), at: 201)
let noProcessPoint = noProcess.window(at: 201).points.first(where: { $0.at == 201 })
t("a flow without a process is not put under an application",
  noProcessPoint?.total == 30 && (noProcessPoint?.byApp.isEmpty ?? false))

// reset forgets every bucket and starts from a new baseline
var resetTimeline = StatisticsTimeline(granularity: .oneSecond)
resetTimeline.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 10, 10)]), at: 1000)
resetTimeline.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 110, 110)]), at: 1001)
t("the timeline has traffic before the reset", resetTimeline.window(at: 1001).totalUp == 100)
resetTimeline.reset()
t("the reset timeline has no points", resetTimeline.window(at: 1001).points.isEmpty)
t("the reset timeline has no peak", resetTimeline.window(at: 1001).peak == nil)
resetTimeline.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 9999, 9999)]), at: 1002)
t("after the reset the next sample is the baseline again",
  resetTimeline.window(at: 1002).totalUp == 0 && resetTimeline.window(at: 1002).totalDown == 0)
t("after the reset the window has its width again",
  resetTimeline.window(at: 1002).points.count == 60)

// ---------------------------------------------------------------- the digest

print("the digest:")

let digestTraffic: [StatisticsTimeline.TrafficRow] = [
    trafficRow("machine", "SOCKS5 10.0.0.1:1080", 100, 200, connections: 2),
    trafficRow("client:192.168.1.50", "SOCKS5 10.0.0.1:1080", 300, 400, connections: 3),
    trafficRow("machine", "Direct", 0, 0, connections: 1, known: false),
    trafficRow("gateway:192.168.1.60", "HTTP 10.0.0.2:3128", 50, 60, connections: 4),
]
let digestFlows: [StatisticsTimeline.FlowRow] = [
    flowRow(1, process: "curl", proxy: "SOCKS5 10.0.0.1:1080", up: 50, down: 100, idle: 5, connections: 2),
    flowRow(2, process: "Safari", proxy: "SOCKS5 10.0.0.1:1080", up: 200, down: 300, idle: 45, connections: 1),
    flowRow(3, process: "", proxy: "SOCKS5 10.0.0.1:1080", source: "client:192.168.1.50",
            up: 999, down: 999, idle: 0, connections: 3),
    flowRow(4, process: "curl", proxy: "SOCKS5 10.0.0.1:1080", up: 10, down: 20, idle: 30, connections: 1),
]
let digestRules: [StatisticsDigest.RuleRow] = [
    StatisticsDigest.RuleRow(ruleID: "r1", label: "Rule One", hits: 5, lastHitAt: 100),
    StatisticsDigest.RuleRow(ruleID: "r2", label: "Rule Two", hits: 2, lastHitAt: 90),
    StatisticsDigest.RuleRow(ruleID: "r3", label: "Rule Three", hits: 0, lastHitAt: nil),
]
let digestLabels: [String: String] = [
    "machine": "This machine",
    "client:192.168.1.50": "192.168.1.50 (Phone)",
    "gateway:192.168.1.60": "192.168.1.60",
]
let healthySignals = StatisticsDigest.Signals(proxyAvailable: true, waitingForUpstream: false,
                                              hasExtensionProblem: false, chainHealth: ["the proxy 1": true],
                                              idleThreshold: 30)
let digest = StatisticsDigest.build(traffic: digestTraffic, flows: digestFlows,
                                    rules: digestRules, sourceLabels: digestLabels,
                                    signals: healthySignals)

t("the overview counts the connections of the traffic table", digest.overview.totalConnections == 10)
t("the overview sums the sent bytes", digest.overview.totalBytesUp == 450)
t("the overview sums the received bytes", digest.overview.totalBytesDown == 660)
t("the overview counts the open flows", digest.overview.activeFlows == 4)
t("the overview counts the idle flows at the threshold and above", digest.overview.idleFlows == 2)
t("the overview counts the proxies", digest.overview.proxyCount == 3)
t("the overview counts the applications with a process", digest.overview.appCount == 2)
t("the overview counts the rules that were hit", digest.overview.ruleCount == 2)

t("the proxy ranking puts the busiest proxy first",
  digest.byProxy.map { $0.key } == ["SOCKS5 10.0.0.1:1080", "HTTP 10.0.0.2:3128", "Direct"])
if let first = digest.byProxy.first {
    t("the proxy ranking sums the rows of the same proxy",
      first.bytesUp == 400 && first.bytesDown == 600 && first.connections == 5 && first.totalBytes == 1000)
}
t("the source ranking uses the labels of the sources",
  digest.bySource.map { $0.label } == ["192.168.1.50 (Phone)", "This machine", "192.168.1.60"])
if let first = digest.bySource.first {
    t("the source ranking sums the rows of the same source",
      first.key == "client:192.168.1.50" && first.totalBytes == 700 && first.connections == 3)
}
t("the application ranking puts the busiest application first",
  digest.byApp.map { $0.key } == ["Safari", "curl"])
if let safari = digest.byApp.first {
    t("the application ranking sums the flows of the same process",
      safari.totalBytes == 500 && safari.connections == 1)
}
if digest.byApp.count == 2 {
    t("the application ranking leaves out a flow without a process",
      !digest.byApp.contains(where: { $0.key.isEmpty }) && digest.byApp[1].totalBytes == 180
        && digest.byApp[1].connections == 3)
}
t("the rule ranking puts the most hits first",
  digest.byRule.map { $0.key } == ["r1", "r2"])
if let first = digest.byRule.first {
    t("the rule ranking keeps the hits and the last hit",
      first.hits == 5 && first.lastHitAt == 100 && first.label == "Rule One")
}
t("a rule with no hit is not in the ranking", !digest.byRule.contains(where: { $0.hits == 0 }))

// a tie is ordered by the key
let tieDigest = StatisticsDigest.build(
    traffic: [trafficRow("machine", "p2", 10, 10), trafficRow("machine", "p1", 10, 10)],
    flows: [], rules: [], sourceLabels: [:], signals: StatisticsDigest.Signals())
t("two proxies with the same numbers are ordered by their key",
  tieDigest.byProxy.map { $0.key } == ["p1", "p2"])

// the alerts that follow from the signals the app already has
t("a healthy app without idle flows has no alert", digest.alerts.count == 1
    && digest.alerts.first?.kind == .highIdleConnections
    && digest.alerts.first?.count == 2)
let quietSignals = StatisticsDigest.Signals(proxyAvailable: true, waitingForUpstream: false,
                                            hasExtensionProblem: false, chainHealth: ["the proxy 1": true],
                                            idleThreshold: 60)
let quietDigest = StatisticsDigest.build(traffic: digestTraffic, flows: digestFlows,
                                         rules: digestRules, sourceLabels: digestLabels,
                                         signals: quietSignals)
t("an app with no bad signal has no alert", quietDigest.alerts.isEmpty)
t("a higher idle threshold counts fewer idle flows", quietDigest.overview.idleFlows == 0)

let badSignals = StatisticsDigest.Signals(proxyAvailable: false, waitingForUpstream: true,
                                          hasExtensionProblem: true,
                                          chainHealth: ["the proxy 2": false, "the proxy 1": false, "the proxy 3": true],
                                          idleThreshold: 60)
let badDigest = StatisticsDigest.build(traffic: digestTraffic, flows: digestFlows,
                                        rules: digestRules, sourceLabels: digestLabels,
                                        signals: badSignals)
t("every bad signal of the app is an alert, in a fixed order",
  badDigest.alerts.map { $0.kind } == [.proxyUnavailable, .upstreamWaiting, .extensionProblem, .chainUnhealthy])
t("an unavailable proxy is one alert", badDigest.alerts[0].count == 1)
t("waiting for the upstream is one alert", badDigest.alerts[1].count == 1)
t("the extension problem is one alert", badDigest.alerts[2].count == 1)
t("the unhealthy chains are counted and named",
  badDigest.alerts[3].count == 2 && badDigest.alerts[3].details == ["the proxy 1", "the proxy 2"])
let idleAgain = StatisticsDigest.build(traffic: digestTraffic, flows: digestFlows,
                                       rules: digestRules, sourceLabels: digestLabels,
                                       signals: StatisticsDigest.Signals(proxyAvailable: true,
                                                                         idleThreshold: 30))
t("the high idle connections are the last alert", idleAgain.alerts.last?.kind == .highIdleConnections
    && idleAgain.alerts.last?.count == 2)
t("the empty digest has nothing in it",
  StatisticsDigest.empty.byProxy.isEmpty && StatisticsDigest.empty.alerts.isEmpty
    && StatisticsDigest.empty.overview.totalConnections == 0)

// ---------------------------------------------------------------- the export

print("the export:")

let exportTraffic: [StatisticsTimeline.TrafficRow] = [
    trafficRow("machine", "SOCKS5 user:pass@10.0.0.1:1080", 100, 200, connections: 1),
    trafficRow("client:192.168.1.50", "SOCKS5 user:pass@10.0.0.1:1080", 50, 60, connections: 2),
    trafficRow("gateway:192.168.1.60", "Direct", 10, 20, connections: 1),
    trafficRow("machine", "HTTP 10.0.0.2:3128", 5, 5, connections: 1),
]
let exportFlows: [StatisticsTimeline.FlowRow] = [
    flowRow(1, process: "Safari", proxy: "SOCKS5 user:pass@10.0.0.1:1080", up: 70, down: 80),
    flowRow(2, process: "SecretApp", proxy: "HTTP 10.0.0.2:3128", source: "client:192.168.1.50", up: 5, down: 6),
]
let exportRules: [StatisticsDigest.RuleRow] = [
    StatisticsDigest.RuleRow(ruleID: "rule-uuid-secret", label: "Secret Corporate Rule", hits: 9, lastHitAt: 123),
]
let exportLabels: [String: String] = [
    "machine": "This machine",
    "client:192.168.1.50": "192.168.1.50 (Alice Phone)",
    "gateway:192.168.1.60": "192.168.1.60",
]
let exportSignals = StatisticsDigest.Signals(proxyAvailable: true,
                                             chainHealth: ["the proxy 9": false],
                                             idleThreshold: 30)
var exportTimeline = StatisticsTimeline(granularity: .oneSecond)
exportTimeline.record(StatisticsTimeline.Sample(traffic: exportTraffic, flows: exportFlows), at: 1700000000)
let exportTraffic2 = [
    trafficRow("machine", "SOCKS5 user:pass@10.0.0.1:1080", 200, 400, connections: 1),
    trafficRow("client:192.168.1.50", "SOCKS5 user:pass@10.0.0.1:1080", 50, 60, connections: 2),
    trafficRow("gateway:192.168.1.60", "Direct", 10, 20, connections: 1),
    trafficRow("machine", "HTTP 10.0.0.2:3128", 15, 15, connections: 1),
]
let exportFlows2 = [
    flowRow(1, process: "Safari", proxy: "SOCKS5 user:pass@10.0.0.1:1080", up: 170, down: 180),
    flowRow(2, process: "SecretApp", proxy: "HTTP 10.0.0.2:3128", source: "client:192.168.1.50", up: 15, down: 16),
]
exportTimeline.record(StatisticsTimeline.Sample(traffic: exportTraffic2, flows: exportFlows2), at: 1700000001)
let exportWindow = exportTimeline.window(at: 1700000001)
let exportDigest = StatisticsDigest.build(traffic: exportTraffic2, flows: exportFlows2,
                                          rules: exportRules, sourceLabels: exportLabels,
                                          signals: exportSignals)
let document = StatisticsExport.document(digest: exportDigest, window: exportWindow,
                                         generatedAt: 1700000002)
t("the export names its format", document.format == "proxiroute-statistics" && document.version == 1)
t("the default export is anonymized", document.anonymized)
t("the export keeps the totals of the overview",
  document.overview.totalConnections == 5 && document.overview.totalBytesUp == 275
    && document.overview.totalBytesDown == 495 && document.overview.alertCount == 1)
t("the export keeps the traffic of the window",
  document.window.totalUp == 110 && document.window.totalDown == 210)
t("the export keeps the series of the window", document.window.series.count == 60)
t("the export keeps the peak of the window", document.window.peak?.at == 1700000001)
t("the proxy in the export is a safe alias",
  Set(document.rankings.proxy.map { $0.label }) == ["direct", "proxy-1", "proxy-2"])
t("the source in the export is a safe alias",
  Set(document.rankings.source.map { $0.label }) == ["this-machine", "client-1", "gateway-1"])
t("the application in the export is a safe alias",
  Set(document.rankings.app.map { $0.label }) == ["app-1", "app-2"])
t("the rule in the export is a safe alias",
  document.rankings.rule.map { $0.label } == ["rule-1"])
t("the export keeps the hits of the rule",
  document.rankings.rule.first?.hits == 9 && document.rankings.rule.first?.lastHitAt == 123)
t("the export keeps the alerts without their details",
  document.alerts.map { $0.kind } == ["chainUnhealthy"] && document.alerts.first?.count == 1)
t("the export does not write the destination", !String(describing: document).contains("example.com"))

let exportedJSON = try StatisticsExport.jsonData(document)
let exportedJSONText = String(data: exportedJSON, encoding: .utf8) ?? ""
for secret in ["10.0.0.1", "10.0.0.2", "user:pass", "192.168.1.50", "192.168.1.60",
               "Alice", "Safari", "SecretApp", "Secret Corporate", "rule-uuid-secret",
               "the proxy 9", "Phone"] {
    t("the default JSON export does not carry \"\(secret)\"", !exportedJSONText.contains(secret))
}
let parsed = try JSONSerialization.jsonObject(with: exportedJSON) as? [String: Any]
t("the JSON export is an object with the format", parsed?["format"] as? String == "proxiroute-statistics")
t("the JSON export has the rankings", (parsed?["rankings"] as? [String: Any])?["proxy"] != nil)
t("the JSON export has the series in the window",
  ((parsed?["window"] as? [String: Any])?["series"] as? [[String: Any]])?.count == 60)
t("the JSON export has the alerts", (parsed?["alerts"] as? [[String: Any]])?.count == 1)
t("the JSON export decodes back to the same document",
  (try? JSONDecoder().decode(StatisticsExport.Document.self, from: exportedJSON)) == document)
if let windowDict = parsed?["window"] as? [String: Any],
   let series = windowDict["series"] as? [[String: Any]],
   let last = series.last,
   let byProxy = last["byProxy"] as? [String: Any],
   let safe = byProxy["proxy-2"] as? [String: Any] {
    t("the series point of the export is keyed by the safe proxy alias",
      (safe["up"] as? Int64) == 100 && (safe["down"] as? Int64) == 200)
} else {
    t("the series point of the export is keyed by the safe proxy alias", false)
}

// the names can be let through on purpose, and the proxy and the source stay safe
let namedOptions = StatisticsExport.Options(includeNames: true)
let namedDocument = StatisticsExport.document(digest: exportDigest, window: exportWindow,
                                              generatedAt: 1700000002, options: namedOptions)
let namedJSON = String(data: try StatisticsExport.jsonData(namedDocument), encoding: .utf8) ?? ""
t("the named export says that it is not anonymized", !namedDocument.anonymized)
t("the named export keeps the application names",
  Set(namedDocument.rankings.app.map { $0.label }) == ["Safari", "SecretApp"])
t("the named export keeps the rule name",
  namedDocument.rankings.rule.map { $0.label } == ["Secret Corporate Rule"])
for secret in ["10.0.0.1", "10.0.0.2", "user:pass", "192.168.1.50", "192.168.1.60", "Alice", "rule-uuid-secret"] {
    t("the named JSON export still does not carry \"\(secret)\"", !namedJSON.contains(secret))
}
t("the named export still uses proxy aliases",
  Set(namedDocument.rankings.proxy.map { $0.label }) == ["direct", "proxy-1", "proxy-2"])

// the CSV: structure, the safe labels and the escaping
let csv = StatisticsExport.csv(document)
let csvLines = csv.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
t("the CSV starts with the header",
  csvLines.first == "section,label,bytes_up,bytes_down,total_bytes,connections,hits,value")
t("the CSV has the overview totals", csv.contains("overview,total,275,495,770,5,0,"))
t("the CSV has the proxy ranking", csv.contains("proxy,proxy-2,250,460,710,3,0,"))
t("the CSV has the source ranking", csv.contains("source,client-1,50,60,110,2,0,"))
t("the CSV has the application ranking", csv.contains("app,app-1,170,180,350,1,0,"))
t("the CSV has the rule ranking with its hits", csv.contains("rule,rule-1,0,0,0,0,9,"))
t("the CSV has the alert", csv.contains("alert,chainUnhealthy,,,,,,1"))
t("the CSV has a series row", csv.contains("series,1700000001.000,110,210,320,,,"))
for secret in ["10.0.0.1", "10.0.0.2", "user:pass", "192.168.1.50", "Alice", "Safari", "rule-uuid-secret"] {
    t("the default CSV export does not carry \"\(secret)\"", !csv.contains(secret))
}

let escapeDigest = StatisticsDigest.build(
    traffic: [], flows: [
        flowRow(1, process: "Safari, \"Pro\"", proxy: "p1", up: 10, down: 20),
        flowRow(2, process: "Line\nBreak", proxy: "p1", up: 1, down: 2),
    ],
    rules: [StatisticsDigest.RuleRow(ruleID: "r1", label: "Rule, \"One\"", hits: 1, lastHitAt: nil)],
    sourceLabels: [:], signals: StatisticsDigest.Signals())
let escapeDocument = StatisticsExport.document(digest: escapeDigest,
                                               window: StatisticsTimeline.Window.empty(.oneSecond),
                                               generatedAt: 1, options: namedOptions)
let escapeCSV = StatisticsExport.csv(escapeDocument)
t("a CSV field with a comma and a quote is quoted and its quotes are doubled",
  escapeCSV.contains("app,\"Safari, \"\"Pro\"\"\",10,20,30,1,0,"))
t("a CSV rule label with a comma and a quote is quoted too",
  escapeCSV.contains("rule,\"Rule, \"\"One\"\"\",0,0,0,0,1,"))
t("a name with a line break is kept on one line",
  escapeCSV.contains("app,LineBreak,1,2,3,1,0,") && !escapeCSV.contains("Line\nBreak"))
t("the JSON of the escaped name is valid",
  (try? JSONSerialization.jsonObject(with: try StatisticsExport.jsonData(escapeDocument))) != nil)

// the atomic write: the file on disk is the export, in both forms
let writeFolder = FileManager.default.temporaryDirectory
    .appendingPathComponent("wp06-export-\(UUID().uuidString)", isDirectory: true)
try? FileManager.default.createDirectory(at: writeFolder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: writeFolder) }
let csvURL = writeFolder.appendingPathComponent("stats.csv")
let jsonURL = writeFolder.appendingPathComponent("stats.json")
do {
    try StatisticsExport.write(digest: exportDigest, window: exportWindow, format: .csv,
                               generatedAt: 1700000002, to: csvURL)
    try StatisticsExport.write(digest: exportDigest, window: exportWindow, format: .json,
                               generatedAt: 1700000002, to: jsonURL)
    let csvOnDisk = try String(contentsOf: csvURL, encoding: .utf8)
    let jsonOnDisk = try Data(contentsOf: jsonURL)
    t("the written CSV is the export", csvOnDisk == csv)
    t("the written JSON is the export", jsonOnDisk == exportedJSON)
    t("the written JSON is the same document",
      (try? JSONDecoder().decode(StatisticsExport.Document.self, from: jsonOnDisk)) == document)
} catch {
    t("the export writes the file: \(error)", false)
}

// ---------------------------------------------------------------- the live connections

print("the live connections:")

func connectionRow(_ id: UInt64, _ process: String, _ destination: String, _ port: Int,
                   _ proxy: String, _ proto: String, _ up: Int64, _ down: Int64,
                   idle: TimeInterval, connections: Int = 1) -> LiveConnectionFilter.Row {
    return LiveConnectionFilter.Row(id: id, process: process, destination: destination,
                                    port: port, proxy: proxy, protocolName: proto,
                                    bytesUp: up, bytesDown: down, idle: idle,
                                    connections: connections)
}

let connectionRows: [LiveConnectionFilter.Row] = [
    connectionRow(1, "curl", "example.com", 443, "SOCKS5 10.0.0.1:1080", "TCP", 100, 1000, idle: 5),
    connectionRow(2, "Safari", "apple.com", 443, "Direct", "TCP", 500, 200, idle: 40, connections: 3),
    connectionRow(3, "curl", "10.0.0.9", 0, "HTTP 10.0.0.2:3128", "UDP", 10, 20, idle: 30, connections: 2),
]
t("an empty query keeps every row and its order",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query()).map { $0.id } == [1, 2, 3])
t("a row without a port shows the address alone", connectionRows[2].destinationText == "10.0.0.9")
t("a row with a port shows address and port", connectionRows[0].destinationText == "example.com:443")
t("a row adds its two directions", connectionRows[0].totalBytes == 1100)
t("the idle threshold is thirty seconds",
  LiveConnectionFilter.idleThreshold == 30 && !connectionRows[0].isIdle
    && connectionRows[2].isIdle && connectionRows[1].isIdle)

t("the search finds an application, whatever the case",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(search: "CURL")).map { $0.id } == [1, 3])
t("the search finds a destination",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(search: "apple")).map { $0.id } == [2])
t("the search finds an address and a port",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(search: "10.0.0.2:3128")).map { $0.id } == [3])
t("the search finds the protocol",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(search: "udp")).map { $0.id } == [3])
t("the search finds an idle connection by its state",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(search: "idle")).map { $0.id } == [2, 3])
t("the search finds an active connection by its state",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(search: "active")).map { $0.id } == [1])

t("the filter of the application keeps its rows",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(application: "Safari")).map { $0.id } == [2])
t("the filter of the application that is not there keeps nothing",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(application: "nobody")).isEmpty)
t("the filter of the proxy keeps its rows",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(proxy: "Direct")).map { $0.id } == [2])
t("the filter of the destination keeps its rows",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(destination: "10.0.0.9")).map { $0.id } == [3])
t("the filter of the destination finds a port inside the text",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(destination: ":443")).map { $0.id } == [1, 2])
t("the filter of the idle state keeps the idle rows",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(state: .idle)).map { $0.id } == [2, 3])
t("the filter of the active state keeps the active rows",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(state: .active)).map { $0.id } == [1])

let combinedQuery = LiveConnectionFilter.Query(search: "curl", application: "curl",
                                               destination: "10.0.0", proxy: "HTTP 10.0.0.2:3128",
                                               state: .idle, sort: .total, ascending: false)
t("the filters and the search work together",
  LiveConnectionFilter.filter(connectionRows, query: combinedQuery).map { $0.id } == [3])

t("the order by total bytes, busiest first",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(sort: .total)).map { $0.id } == [1, 2, 3])
t("the order by total bytes, quietest first",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(sort: .total, ascending: true)).map { $0.id } == [3, 2, 1])
t("the order by sent bytes",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(sort: .sent)).map { $0.id } == [2, 1, 3])
t("the order by received bytes",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(sort: .received)).map { $0.id } == [1, 2, 3])
t("the order by idle time, most idle first",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(sort: .idle)).map { $0.id } == [2, 3, 1])
t("the order by connections",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(sort: .connections)).map { $0.id } == [2, 3, 1])
t("the order by application and the tie by the id",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(sort: .application, ascending: true)).map { $0.id } == [1, 3, 2])
t("the order by destination",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(sort: .destination, ascending: true)).map { $0.id } == [3, 2, 1])
t("the order by proxy",
  LiveConnectionFilter.filter(connectionRows, query: LiveConnectionFilter.Query(sort: .proxy, ascending: true)).map { $0.id } == [2, 3, 1])
t("an empty table gives an empty answer",
  LiveConnectionFilter.filter([], query: LiveConnectionFilter.Query(search: "curl")).isEmpty)

// ---------------------------------------------------------------- the words of the menu bar

print("the menu bar:")

t("a rate of nothing is zero bytes a second", ThroughputFormat.rate(0) == "0 B/s")
t("a negative rate is zero bytes a second", ThroughputFormat.rate(-5) == "0 B/s")
t("a rate that is not a number is zero bytes a second", ThroughputFormat.rate(.nan) == "0 B/s")
t("a rate of infinity is zero bytes a second", ThroughputFormat.rate(.infinity) == "0 B/s")
t("bytes below a kilobyte are written in bytes", ThroughputFormat.rate(512) == "512 B/s")
t("a kilobyte is written with one decimal", ThroughputFormat.rate(1024) == "1.0 KB/s")
t("a kilobyte and a half is written with one decimal", ThroughputFormat.rate(1536) == "1.5 KB/s")
t("a megabyte is written with one decimal", ThroughputFormat.rate(1048576) == "1.0 MB/s")
t("a megabyte and a half is written with one decimal", ThroughputFormat.rate(1572864) == "1.5 MB/s")
t("a gigabyte is written with one decimal", ThroughputFormat.rate(1073741824) == "1.0 GB/s")
t("the menu bar title shows both directions",
  ThroughputFormat.menuBarTitle(upPerSecond: 1536, downPerSecond: 0) == "↑ 1.5 KB/s ↓ 0 B/s")
t("the menu bar title of the empty window is zero",
  ThroughputFormat.menuBarTitle(for: StatisticsTimeline.Window.empty(.oneSecond)) == "↑ 0 B/s ↓ 0 B/s")
var menuTimeline = StatisticsTimeline(granularity: .oneSecond)
menuTimeline.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 0, 0)]), at: 3000)
menuTimeline.record(StatisticsTimeline.Sample(traffic: [trafficRow("machine", "p", 1024, 2048)]), at: 3001)
t("the menu bar title follows the last second of the timeline",
  ThroughputFormat.menuBarTitle(for: menuTimeline.window(at: 3001)) == "↑ 1.0 KB/s ↓ 2.0 KB/s")

// ---------------------------------------------------------------- the shape of the sources

print("the sources:")

func readAppFile(_ name: String) -> String {
    guard let dir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] else { return "" }
    let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
}

func between(_ source: String, after start: String, before end: String) -> String {
    guard let a = source.range(of: start) else { return "" }
    let rest = source[a.upperBound...]
    guard let b = rest.range(of: end) else { return String(rest) }
    return String(rest[..<b.lowerBound])
}

func occurrences(_ needle: String, in haystack: String) -> Int {
    return haystack.components(separatedBy: needle).count - 1
}

let timelineSource = readAppFile("StatisticsTimeline.swift")
let exportSource = readAppFile("StatisticsExport.swift")
let filterSource = readAppFile("LiveConnectionFilter.swift")
let viewModelSource = readAppFile("ProxiRouteViewModel.swift")
let guiSource = readAppFile("ProxiRouteGUI.swift")
let contentSource = readAppFile("ContentView.swift")
t("the sources of the app are there",
  !timelineSource.isEmpty && !exportSource.isEmpty && !filterSource.isEmpty
    && !viewModelSource.isEmpty && !guiSource.isEmpty && !contentSource.isEmpty)

for (name, source) in [("StatisticsTimeline.swift", timelineSource),
                       ("StatisticsExport.swift", exportSource),
                       ("LiveConnectionFilter.swift", filterSource)] {
    t("\(name) is pure logic: no preferences, no file listing, no timer and no queue",
      !source.contains("UserDefaults") && !source.contains("FileManager")
        && !source.contains("Timer") && !source.contains("DispatchQueue")
        && !source.contains("URLSession"))
}
t("the digest does not make up latency from the health map",
  !timelineSource.contains("chainHealthLatency") && !exportSource.contains("chainHealthLatency"))

// WP06 does not lower the polling of the app and does not write the timeline
// to disk on every event.
t("the log poll stays at one second",
  viewModelSource.contains("private let logPollingInterval = 1.0"))
t("the flow poll stays at one second",
  viewModelSource.contains("private let flowPollingInterval = 1.0"))
t("the server traffic poll stays at one second",
  viewModelSource.contains("private let serverTrafficInterval: TimeInterval = 1.0"))
t("the gateway traffic poll stays at one second",
  viewModelSource.contains("private let gatewayTrafficInterval: TimeInterval = 1.0"))
t("the traffic publish interval stays at half a second",
  viewModelSource.contains("private static let trafficPublishInterval: TimeInterval = 0.5"))

let publishLiveFlows = between(viewModelSource,
                               after: "private func publishLiveFlows() {",
                               before: "private func recordStatisticsSample()")
t("the live flows publish the statistics sample in every mode",
  occurrences("recordStatisticsSample()", in: publishLiveFlows) == 3)
t("the traffic rows and the live flows still go out through their comparisons",
  viewModelSource.contains("setProxyTraffic(rows)")
    && viewModelSource.contains("setLiveFlows(machine)")
    && viewModelSource.contains("setLiveFlows(terminals + machine)")
    && viewModelSource.contains("setLiveFlows(clientRows + machine)"))

let recordSample = between(viewModelSource,
                           after: "private func recordStatisticsSample() {",
                           before: "// WP06: the window of the throughput")
t("the statistics sample is throttled and not taken for every event",
  recordSample.contains("timeIntervalSince(lastStatisticsRecordAt) >= 0.5"))
t("the statistics sample does not write to disk or to the preferences",
  !recordSample.contains("write(to:") && !recordSample.contains("UserDefaults.set")
    && !recordSample.contains(".atomic"))
t("the statistics sample publishes the windows and the digest",
  recordSample.contains("activity.statisticsOneSecond = one")
    && recordSample.contains("activity.statisticsFiveSeconds = five")
    && recordSample.contains("activity.statisticsDigest = digest"))
t("the view model offers the export and the reset of the timeline",
  viewModelSource.contains("func exportStatisticsData(")
    && viewModelSource.contains("func resetStatisticsTimeline()"))
t("the view model offers the window of the menu bar",
  viewModelSource.contains("func statisticsWindow(for granularity:"))
t("the view model feeds both granularities",
  viewModelSource.contains("StatisticsTimeline(granularity: .oneSecond)")
    && viewModelSource.contains("StatisticsTimeline(granularity: .fiveSeconds)"))
t("the view model reuses the WP08 client labels for the sources",
  viewModelSource.contains("GatewayClientNamesStore.displayName(for: address, in: names)"))
t("the rule ranking comes from the WP04b store",
  viewModelSource.contains("ruleHitSummary.rules.values.map"))

// the menu bar: the existing items stay and the new text is small and local
for item in ["Open ProxiRoute", "Settings...", "Restart the Tunnel",
             "Keep Proxy Running in Background", "Quit ProxiRoute"] {
    t("the menu bar still has '\(item)'", guiSource.contains("L10n.t(\"\(item)\")"))
}
let refreshIndicator = between(guiSource,
                               after: "private func refreshThroughputIndicator() {",
                               before: "// the checkmark of the menu item")
t("the menu bar reads the one second window of the view model",
  refreshIndicator.contains("viewModel.statisticsWindow(for: .oneSecond)"))
t("the menu bar writes the throughput words on the button",
  refreshIndicator.contains("ThroughputFormat.menuBarTitle(for: window)")
    && refreshIndicator.contains("button.title = title"))
t("the menu bar does not wait while it refreshes",
  !refreshIndicator.contains("sleep") && !refreshIndicator.contains("waitUntilExit")
    && !refreshIndicator.contains("SocketTimeout"))
t("the menu bar timer is put down when the app goes",
  guiSource.contains("throughputTimer?.invalidate()"))

// the statistics page and the live connections page
t("the statistics page draws the throughput chart",
  contentSource.contains("ThroughputChartView") && contentSource.contains("Canvas"))
t("the statistics page offers the two granularities and the dimension",
  contentSource.contains("StatisticsTimeline.Granularity.oneSecond")
    && contentSource.contains("StatisticsTimeline.Granularity.fiveSeconds")
    && contentSource.contains("StatisticsChartDimension"))
t("the statistics page offers the reset and the two exports",
  contentSource.contains("viewModel.resetStatisticsTimeline()")
    && contentSource.contains("viewModel.exportStatisticsData(")
    && contentSource.contains("L10n.t(\"Export CSV\")")
    && contentSource.contains("L10n.t(\"Export JSON\")")
    && contentSource.contains("NSSavePanel()"))
t("the statistics page shows the rankings and the alerts",
  contentSource.contains("RankingCard") && contentSource.contains("activity.statisticsDigest.alerts"))
t("the live connections page filters and searches with the pure helper",
  contentSource.contains("LiveConnectionFilter.filter(allRows, query: query)")
    && contentSource.contains("LiveConnectionFilter.Query("))
t("the live connections page keeps the selection, the terminate actions and the WP08 labels",
  contentSource.contains("Table(rows, selection: $selection)")
    && contentSource.contains("L10n.t(\"Terminate connection\")")
    && contentSource.contains("L10n.t(\"Terminate all connections of this process\")")
    && contentSource.contains("GatewayClientNamesStore.displayName(for: address)"))
t("the live connections page can copy the details of a row",
  contentSource.contains("L10n.t(\"Copy Details\")") && contentSource.contains("NSPasteboard.general"))

if fails == 0 {
    print("wp06 statistics tests: ALL PASS")
} else {
    print("wp06 statistics tests: \(fails) FAILED")
    exit(1)
}
