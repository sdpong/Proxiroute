import Foundation

// WP04b: the hits of the rules.
//
// What this test pins:
//
//   - the stable id of a rule travels to the extension (`ruleID` of the
//     payload), an old rule without one falls back to "ext:<ruleId>", and the
//     identity of the list of rules does not change with the new field;
//   - the collector counts once for one recorded flow, aggregates by the
//     stable id and the dimensions of the flow, keeps its limit and its
//     dropped count, and is safe from several threads;
//   - the snapshot and the batch round trip through JSON, a `RuleHits` line
//     is parsed back, and a batch over the provider channel is parsed from
//     the raw answer and from the batch message envelope;
//   - the log fallback is throttled by the contract interval and bounded by
//     the contract batch size, and a reset clears the table and starts a new
//     session;
//   - the app store merges the local, gateway and server records, is
//     idempotent when a batch is seen again, never lowers a running count,
//     replaces the records of a source when its session changes, keeps the
//     hits attached to the stable id after a reorder or a delete, and clears
//     them on reset;
//   - the source of the program: the hits are counted after the decision of
//     a TCP and a UDP flow and not in the relay, the hot path of a flow does
//     not write a log or encode JSON, and the hits are not written into a
//     profile or an export.
//
// Compiled as main.swift by run.sh.

setvbuf(stdout, nil, _IONBF, 0)

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

func checkEqual<T: Equatable>(_ name: String, _ got: T?, _ expected: T?) {
    check(name, got == expected)
}

func jsonData(_ text: String) -> Data {
    return Data(text.utf8)
}

func occurrences(of needle: String, in text: String) -> Int {
    var count = 0
    var rest = text
    while let range = rest.range(of: needle) {
        count += 1
        rest = String(rest[range.upperBound...])
    }
    return count
}

// The text of one function of a source file, by its braces.
func functionBody(_ name: String, in text: String) -> String? {
    guard let start = text.range(of: "func \(name)") else { return nil }
    let after = text[start.upperBound...]
    guard let open = after.firstIndex(of: "{") else { return nil }
    var depth = 0
    var inString = false
    var escaped = false
    var index = open
    while index < text.endIndex {
        let ch = text[index]
        if escaped {
            escaped = false
        } else if inString {
            if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
        } else if ch == "\"" {
            inString = true
        } else if ch == "{" {
            depth += 1
        } else if ch == "}" {
            depth -= 1
            if depth == 0 { return String(text[open...index]) }
        }
        index = text.index(after: index)
    }
    return nil
}

// The source files of the app and of the extension, read through the
// environment the runner exports.
func source(_ name: String, in directory: String?) -> String {
    guard let directory = directory else { return "" }
    let path = (directory as NSString).appendingPathComponent(name)
    return (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}

let extensionDir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"]
let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"]
let providerSource = source("AppProxyProvider.swift", in: extensionDir)
let collectorSource = source("RuleHitCollector.swift", in: extensionDir)
let storeSource = source("RuleHitStore.swift", in: appDir)
let ruleManagerSource = source("RuleManager.swift", in: appDir)
let rulesViewSource = source("ProxyRulesView.swift", in: appDir)
let cliSource = source("CLIRunner.swift", in: appDir)
let schemaSource = source("ProfileSchema.swift", in: ProcessInfo.processInfo.environment["PROXIRoute_SHARED"])
check("the sources of the program were read",
      !providerSource.isEmpty && !collectorSource.isEmpty && !storeSource.isEmpty
        && !ruleManagerSource.isEmpty && !rulesViewSource.isEmpty)

// MARK: - the stable id of a rule

func ruleDict(id: String? = nil,
              localId: String? = nil,
              legacyId: String? = nil,
              name: String = "",
              processes: String = "Safari",
              hosts: String = "example.com",
              ports: String = "443",
              proto: String = "TCP",
              action: String = "DIRECT",
              enabled: Bool = true) -> [String: Any] {
    var d: [String: Any] = [
        "name": name,
        "processNames": processes,
        "targetHosts": hosts,
        "targetPorts": ports,
        "protocol": proto,
        "action": action,
        "enabled": enabled
    ]
    if let id = id { d["id"] = id }
    if let localId = localId { d["localId"] = localId }
    if let legacyId = legacyId { d["Id"] = legacyId }
    return d
}

let newIdRule = ruleDict(id: "new-1", localId: "old-1")
checkEqual("the new id wins over the localId", RuleManager.stableRuleID(of: newIdRule), "new-1")
checkEqual("the localId is the stable id of an old rule", RuleManager.stableRuleID(of: ruleDict(localId: "local-1")), "local-1")
checkEqual("the legacy Id is read as well", RuleManager.stableRuleID(of: ruleDict(legacyId: "legacy-1")), "legacy-1")
checkEqual("a rule with no id has an empty stable id", RuleManager.stableRuleID(of: ruleDict()), "")

let payload = RuleManager.rulePayload([newIdRule, ruleDict(localId: "local-2"), ruleDict(), ruleDict(legacyId: "legacy-3")])
checkEqual("the payload carries the id of the new rule", payload[0]["ruleID"] as? String, "new-1")
checkEqual("the payload carries the localId of an old rule", payload[1]["ruleID"] as? String, "local-2")
checkEqual("a rule without an id travels with an empty id", payload[2]["ruleID"] as? String, "")
checkEqual("the payload carries the legacy id", payload[3]["ruleID"] as? String, "legacy-3")
check("the payload keeps the fields the extension reads",
      payload[0]["processNames"] as? String == "Safari"
        && payload[0]["targetHosts"] as? String == "example.com"
        && payload[0]["targetPorts"] as? String == "443"
        && payload[0]["ruleProtocol"] as? String == "TCP"
        && payload[0]["ruleAction"] as? String == "DIRECT"
        && payload[0]["enabled"] as? Bool == true)

// The identity of the list is made of the fields the rules are matched by:
// the new hit key does not change it, or the app and the extension would
// disagree about which list is running.
let payloadWithIdA = RuleManager.rulePayload([ruleDict(id: "a")])
let payloadWithIdB = RuleManager.rulePayload([ruleDict(id: "b")])
check("the identity of the list ignores the hit key",
      RuleListIdentity.identity(of: payloadWithIdA) == RuleListIdentity.identity(of: payloadWithIdB))

// The extension decodes the key of the rule and gives an old rule a fallback
// that cannot collide with a real id.
func extensionRule(_ json: String) -> ProxyRule? {
    return try? JSONDecoder().decode(ProxyRule.self, from: jsonData(json))
}

let extensionJSON = String(data: try! JSONSerialization.data(withJSONObject: payload[0]), encoding: .utf8)!
let decodedWithKey = extensionRule(extensionJSON)
checkEqual("the extension decodes the stable rule id", decodedWithKey?.ruleID, "new-1")
checkEqual("the stable rule id is the key of the hits", decodedWithKey?.stableRuleID, "new-1")

let legacyJSON = #"{"ruleId":7,"processNames":"curl","targetHosts":"","targetPorts":"","ruleProtocol":"BOTH","ruleAction":"DIRECT","enabled":true}"#
let decodedLegacy = extensionRule(legacyJSON)
check("an old rule without the id still decodes", decodedLegacy != nil)
checkEqual("an old rule falls back to its number", decodedLegacy?.stableRuleID, "ext:7")
checkEqual("an old rule has no stable id field", decodedLegacy?.ruleID, nil)
let emptyKeyJSON = #"{"ruleId":8,"ruleID":"","processNames":"curl","targetHosts":"","targetPorts":"","ruleProtocol":"BOTH","ruleAction":"DIRECT"}"#
checkEqual("an empty rule id falls back too", extensionRule(emptyKeyJSON)?.stableRuleID, "ext:8")

// Reordering or replacing the list changes the number of a rule but not its
// stable id.
if var kept = decodedWithKey {
    kept.ruleId = 99
    checkEqual("the stable id survives a new rule number", kept.stableRuleID, "new-1")
}
if var legacy = decodedLegacy {
    legacy.ruleId = 99
    checkEqual("the fallback follows the rule number when there is no id", legacy.stableRuleID, "ext:99")
}

// MARK: - the collector

let collector = RuleHitCollector(sessionID: "sess-1")
check("a hit without a rule id is not counted",
      collector.record(ruleID: "", process: "curl", at: 1) == false && collector.snapshot(now: 2).records.isEmpty)

_ = collector.record(ruleID: "rule-a", ruleIndex: 0, process: "curl", host: "example.com", port: 443, transport: "TCP", at: 100)
_ = collector.record(ruleID: "rule-a", ruleIndex: 0, process: "curl", host: "example.com", port: 443, transport: "TCP", at: 105)
_ = collector.record(ruleID: "rule-a", ruleIndex: 1, process: "Safari", host: "example.com", port: 443, transport: "TCP", at: 110)
_ = collector.record(ruleID: "rule-a", process: "curl", host: "example.com", port: 443, transport: "UDP", at: 111)
_ = collector.record(ruleID: "rule-a", process: "curl", host: "example.com", port: 443, transport: "TCP", source: .gateway, client: "192.168.1.20", at: 112)
let beenHit = collector.record(ruleID: "rule-b", process: "curl", host: "example.com", port: 443, transport: "TCP", at: 113)
check("a hit of a rule is counted", beenHit)

let snapshot = collector.snapshot(now: 200)
checkEqual("the records are one per rule and dimensions", snapshot.records.count, 5)
checkEqual("the snapshot carries the session", snapshot.sessionID, "sess-1")
checkEqual("the snapshot carries the generated time", snapshot.generatedAt, 200)
checkEqual("nothing was dropped", snapshot.droppedRecords, 0)

func record(_ records: [RuleTelemetry.Record], rule: String, process: String?, host: String?, port: Int?,
            transport: String?, source: RuleTelemetry.Source = .local, client: String? = nil) -> RuleTelemetry.Record? {
    return records.first {
        $0.ruleID == rule && $0.process == process && $0.host == host && $0.port == port
            && $0.transport == transport && $0.source == source && $0.client == client
    }
}

let curlTCP = record(snapshot.records, rule: "rule-a", process: "curl", host: "example.com", port: 443,
                     transport: "TCP", source: .local, client: nil)
checkEqual("the same flow of the same rule adds up", curlTCP?.hits, 2)
checkEqual("the first hit is the earliest hit", curlTCP?.firstHitAt, 100)
checkEqual("the last hit is the latest hit", curlTCP?.lastHitAt, 105)
checkEqual("the rule index is kept as a hint", curlTCP?.ruleIndex, 0)
let safariTCP = record(snapshot.records, rule: "rule-a", process: "Safari", host: "example.com", port: 443,
                       transport: "TCP", source: .local, client: nil)
checkEqual("another program is another line", safariTCP?.hits, 1)
checkEqual("another program keeps its own rule index hint", safariTCP?.ruleIndex, 1)
let curlUDP = record(snapshot.records, rule: "rule-a", process: "curl", host: "example.com", port: 443,
                     transport: "UDP", source: .local, client: nil)
checkEqual("another protocol is another line", curlUDP?.hits, 1)
let gatewayHit = record(snapshot.records, rule: "rule-a", process: "curl", host: "example.com", port: 443,
                        transport: "TCP", source: .gateway, client: "192.168.1.20")
checkEqual("another source and client are another line", gatewayHit?.hits, 1)
checkEqual("the source of the gateway hit is kept", gatewayHit?.source, .gateway)
checkEqual("the client of the gateway hit is kept", gatewayHit?.client, "192.168.1.20")
let ruleBHit = record(snapshot.records, rule: "rule-b", process: "curl", host: "example.com", port: 443,
                      transport: "TCP", source: .local, client: nil)
checkEqual("another rule is another line", ruleBHit?.hits, 1)

// The snapshot is the batch the provider channel sends: the same records.
let providerBatch = collector.batch(now: 201)
checkEqual("the provider batch has the same records", providerBatch.records, snapshot.records)
checkEqual("the provider batch has the same dropped count", providerBatch.droppedRecords, 0)
checkEqual("the provider batch has the contract version", providerBatch.version, RuleTelemetry.currentVersion)

// Snapshot and batch round trip through JSON.
let snapshotData = try! JSONEncoder().encode(snapshot)
let snapshotBack = try! JSONDecoder().decode(RuleTelemetry.Snapshot.self, from: snapshotData)
checkEqual("the snapshot round trips through json", snapshotBack, snapshot)
let batchData = try! JSONEncoder().encode(providerBatch)
let batchBack = try! JSONDecoder().decode(RuleTelemetry.Batch.self, from: batchData)
checkEqual("the batch round trips through json", batchBack, providerBatch)
let collectorData = collector.batchData(now: 202)
check("the collector encodes the batch of the provider answer", collectorData != nil)
if let collectorData {
    checkEqual("the encoded answer is the batch", try? JSONDecoder().decode(RuleTelemetry.Batch.self, from: collectorData), collector.batch(now: 202))
    checkEqual("the provider answer is parsed back", RuleHitStore.parseProviderResponse(collectorData), collector.batch(now: 202))
    let envelope: [String: Any] = ["type": RuleTelemetry.Wire.batchMessage,
                                   "batch": try! JSONSerialization.jsonObject(with: collectorData)]
    if let envelopeData = try? JSONSerialization.data(withJSONObject: envelope) {
        checkEqual("the batch message envelope is parsed back",
                   RuleHitStore.parseProviderResponse(envelopeData), collector.batch(now: 202))
    } else {
        check("the batch message envelope was made", false)
    }
}
check("an answer that is not json is refused", RuleHitStore.parseProviderResponse(Data("not json".utf8)) == nil)
check("an empty answer is refused", RuleHitStore.parseProviderResponse(Data()) == nil)

// MARK: - the limit and the dropped records

let limited = RuleHitCollector(sessionID: "sess-limit", maxRecords: 2)
check("the first record fits", limited.record(ruleID: "r1", process: "a", at: 1))
check("the second record fits", limited.record(ruleID: "r2", process: "a", at: 2))
check("a hit of a record that is in the table still counts", limited.record(ruleID: "r1", process: "a", at: 3))
check("a record over the limit is dropped", limited.record(ruleID: "r3", process: "a", at: 4) == false)
check("another record over the limit is dropped", limited.record(ruleID: "r4", process: "a", at: 5) == false)
let limitedSnapshot = limited.snapshot(now: 10)
checkEqual("the snapshot holds no more than the limit", limitedSnapshot.records.count, 2)
checkEqual("the dropped records are counted", limitedSnapshot.droppedRecords, 2)
checkEqual("the hit of a kept record is counted", record(limitedSnapshot.records, rule: "r1", process: "a", host: nil, port: nil, transport: nil)?.hits, 2)
checkEqual("the batch carries the dropped count too", limited.batch(now: 11).droppedRecords, 2)

// MARK: - the log fallback

let logger = RuleHitCollector(sessionID: "sess-log")
check("a collector with no hit writes no line", logger.takeLogLine(now: 100) == nil)
_ = logger.record(ruleID: "rule-log", process: "curl", host: "example.com", port: 443, transport: "TCP", at: 50)
let line1 = logger.takeLogLine(now: 100)
check("a line of hits starts with the contract prefix", line1?.hasPrefix("\(RuleTelemetry.Wire.logLinePrefix) ") == true)
let batch1 = line1.flatMap { RuleHitStore.parseLogLine($0) }
checkEqual("the session of the line is parsed", batch1?.sessionID, "sess-log")
checkEqual("the line carries the hit", batch1?.records.first?.ruleID, "rule-log")
checkEqual("the line carries the running count", batch1?.records.first?.hits, 1)
checkEqual("the line carries the dimensions of the flow", batch1?.records.first?.host, "example.com")
check("a line with nothing changed is not written", logger.takeLogLine(now: 101) == nil)

_ = logger.record(ruleID: "rule-log", process: "curl", host: "example.com", port: 443, transport: "TCP", at: 51)
check("no line is written before the minimum interval", logger.takeLogLine(now: 100.5) == nil)
let line2 = logger.takeLogLine(now: 101)
let batch2 = line2.flatMap { RuleHitStore.parseLogLine($0) }
checkEqual("the second line carries the new count", batch2?.records.first?.hits, 2)
check("a line after a quiet second is not written", logger.takeLogLine(now: 103) == nil)

// A batch holds at most the contract number of records, and the keys that
// did not fit come in the next line.
let many = RuleHitCollector(sessionID: "sess-many")
for i in 0..<(RuleTelemetry.maxRecordsPerBatch + 44) {
    _ = many.record(ruleID: "rule-\(String(format: "%04d", i))", process: "curl", at: 10)
}
let manyLine1 = many.takeLogLine(now: 200)
let manyBatch1 = manyLine1.flatMap { RuleHitStore.parseLogLine($0) }
checkEqual("one line holds at most the contract batch size", manyBatch1?.records.count, RuleTelemetry.maxRecordsPerBatch)
let manyLine2 = many.takeLogLine(now: 201)
let manyBatch2 = manyLine2.flatMap { RuleHitStore.parseLogLine($0) }
checkEqual("the rest comes in the next line", manyBatch2?.records.count, 44)
checkEqual("the first line starts with the first key",
           manyBatch1?.records.first?.ruleID, "rule-0000")
check("no key is lost between the two lines",
      Set((manyBatch1?.records ?? []) + (manyBatch2?.records ?? [])).count == RuleTelemetry.maxRecordsPerBatch + 44)

// A line that is not a line of hits is not a batch.
check("a connection line is not a line of hits", RuleHitStore.parseLogLine("Connection TCP curl -> example.com:443 via Direct") == nil)
check("the prefix alone is not a line of hits", RuleHitStore.parseLogLine("RuleHits") == nil)
check("the prefix has to be a word", RuleHitStore.parseLogLine("RuleHitsX {}") == nil)
check("a broken json is not a line of hits", RuleHitStore.parseLogLine("RuleHits {") == nil)

// The wire names are the ones of the contract.
check("the wire names are the frozen contract",
      RuleTelemetry.Wire.getMessage == "getRuleTelemetry"
        && RuleTelemetry.Wire.resetMessage == "resetRuleTelemetry"
        && RuleTelemetry.Wire.batchMessage == "ruleTelemetryBatch"
        && RuleTelemetry.Wire.logLinePrefix == "RuleHits")

// MARK: - reset

let oldSession = logger.snapshot(now: 1).sessionID
logger.reset()
let afterReset = logger.snapshot(now: 2)
check("reset clears the records", afterReset.records.isEmpty)
checkEqual("reset clears the dropped count", afterReset.droppedRecords, 0)
check("reset clears the batch", logger.batch(now: 3).records.isEmpty)
check("reset starts a new session", afterReset.sessionID != oldSession)
check("reset clears the pending line", logger.takeLogLine(now: 500) == nil)
_ = logger.record(ruleID: "rule-new", process: "curl", at: 60)
checkEqual("a hit after reset starts from one", logger.snapshot(now: 61).records.first?.hits, 1)
check("a hit after reset is reported again", logger.takeLogLine(now: 501) != nil)

// MARK: - the store: several sources, one count per line

func hit(_ rule: String, process: String? = nil, host: String? = nil, port: Int? = nil,
         transport: String? = "TCP", source: RuleTelemetry.Source = .local, client: String? = nil,
         hits: UInt64, first: TimeInterval? = nil, last: TimeInterval? = nil,
         index: Int? = nil) -> RuleTelemetry.Record {
    return RuleTelemetry.Record(ruleID: rule, ruleIndex: index, process: process, host: host,
                                port: port, transport: transport, source: source, client: client,
                                hits: hits, firstHitAt: first, lastHitAt: last)
}

let store = RuleHitStore()
let localBatch = RuleTelemetry.Batch(sessionID: "ext-1", generatedAt: 100, records: [
    hit("r1", process: "curl", host: "a.com", port: 443, hits: 3, first: 10, last: 30, index: 0),
    hit("r1", process: "Safari", host: "b.com", port: 80, hits: 1, first: 20, last: 20, index: 0)
], droppedRecords: 2)
store.merge(localBatch)
let gatewayBatch = RuleTelemetry.Batch(sessionID: "gw-1", generatedAt: 110, records: [
    hit("r1", host: "a.com", port: 443, source: .gateway, client: "192.168.1.20", hits: 5, first: 15, last: 40)
], droppedRecords: 1)
store.merge(gatewayBatch)
let serverSnapshot = RuleTelemetry.Snapshot(sessionID: "srv-1", generatedAt: 120, records: [
    hit("r2", host: "example.com", port: 443, source: .server, client: "10.0.0.5", hits: 7, first: 50, last: 60)
], droppedRecords: 3)
store.merge(serverSnapshot)

let merged = store.summary()
checkEqual("the hits of a rule add up across processes, hosts and sources", merged.rules["r1"]?.hits, 9)
checkEqual("the last hit is the latest across the sources", merged.rules["r1"]?.lastHitAt, 40)
checkEqual("the top app is the process with the most hits", merged.rules["r1"]?.topProcess, "curl")
checkEqual("the top host is the host with the most hits", merged.rules["r1"]?.topHost, "a.com")
checkEqual("the hits of another rule are separate", merged.rules["r2"]?.hits, 7)
checkEqual("the top host of a gateway or server rule is kept", merged.rules["r2"]?.topHost, "example.com")
checkEqual("the top app of a gateway or server rule is empty when it has no process", merged.rules["r2"]?.topProcess, nil)
checkEqual("the dropped counts of the sources add up", merged.droppedRecords, 2 + 1 + 3)

// The same line can come again when the log is read back: the count is not
// added twice.
store.merge(localBatch)
checkEqual("a batch seen again does not add the hits twice", store.summary().rules["r1"]?.hits, 9)

// An older line can come after a newer one: the running count never goes
// down and the latest hit never goes back.
let olderLocal = RuleTelemetry.Batch(sessionID: "ext-1", generatedAt: 90, records: [
    hit("r1", process: "curl", host: "a.com", port: 443, hits: 2, first: 5, last: 25)
], droppedRecords: 0)
store.merge(olderLocal)
let afterOlder = store.summary()
checkEqual("an older count does not lower the running count", afterOlder.rules["r1"]?.hits, 9)
checkEqual("an older hit does not lower the last hit", afterOlder.rules["r1"]?.lastHitAt, 40)
checkEqual("an older dropped count does not lower the dropped count", afterOlder.droppedRecords, 2 + 1 + 3)

// A new session of the extension (a tunnel that came up again, or a reset)
// starts from one: the records of the old session of that source are gone,
// and the records of the gateway and the server are not.
let newLocalSession = RuleTelemetry.Batch(sessionID: "ext-2", generatedAt: 200, records: [
    hit("r2", process: "curl", host: "a.com", port: 443, hits: 1, first: 190, last: 190)
], droppedRecords: 0)
store.merge(newLocalSession)
let afterNewSession = store.summary()
checkEqual("the old local lines are gone with their session", afterNewSession.rules["r1"]?.hits, 5)
checkEqual("the lines of the gateway stay", afterNewSession.rules["r1"]?.topHost, "a.com")
checkEqual("the new local line of another rule is in", afterNewSession.rules["r2"]?.hits, 8)
checkEqual("the dropped count of the old local session is gone", afterNewSession.droppedRecords, 0 + 1 + 3)
store.merge(localBatch)
checkEqual("a line of a retired session is ignored", store.summary().rules["r1"]?.hits, 5)
checkEqual("a retired session does not bring back its dropped count", store.summary().droppedRecords, 0 + 1 + 3)

// A gateway record with the same rule but its own client is a line of its
// own: two clients do not overwrite one another.
let secondClient = RuleTelemetry.Batch(sessionID: "gw-1", generatedAt: 210, records: [
    hit("r1", host: "a.com", port: 443, source: .gateway, client: "192.168.1.21", hits: 4, first: 205, last: 205)
], droppedRecords: 0)
store.merge(secondClient)
checkEqual("two clients of one rule add up", store.summary().rules["r1"]?.hits, 9)

// The store has a limit of its own and counts what it had to drop.
let tinyStore = RuleHitStore(maxRecords: 1)
tinyStore.merge(RuleTelemetry.Batch(sessionID: "t-1", generatedAt: 1, records: [
    hit("a", process: "p", hits: 1),
    hit("b", process: "p", hits: 1)
]))
checkEqual("the store holds no more than its limit", tinyStore.summary().rules.count, 1)
checkEqual("the store counts its dropped record", tinyStore.summary().droppedRecords, 1)

store.reset()
checkEqual("reset clears the window", store.summary(), RuleHitStore.Summary.empty)

// MARK: - the hits follow the stable id across a reorder and a delete

let rulesBefore = [
    ruleDict(id: "r1", name: "First", action: "DIRECT"),
    ruleDict(localId: "r2", name: "Second", action: "BLOCK"),
    ruleDict(localId: "r3", name: "Third", action: "DIRECT")
]
let idsBefore = RuleManager.rulePayload(rulesBefore).compactMap { $0["ruleID"] as? String }
checkEqual("the payload keeps the ids in the order of the list", idsBefore, ["r1", "r2", "r3"])
let reordered = [rulesBefore[2], rulesBefore[0]]
let idsAfter = RuleManager.rulePayload(reordered).compactMap { $0["ruleID"] as? String }
checkEqual("a reorder keeps the id of every rule", idsAfter, ["r3", "r1"])
check("a deleted rule is not mapped to another one", !idsAfter.contains("r2"))
let namedBefore = RuleManager.rulePayload(reordered).compactMap { $0["ruleID"] as? String }
checkEqual("sending the reordered list again keeps the ids", namedBefore, idsAfter)

let idStore = RuleHitStore()
idStore.merge(RuleTelemetry.Batch(sessionID: "ext-id", generatedAt: 1, records: [
    hit("r1", process: "curl", host: "a.com", port: 443, hits: 6, first: 1, last: 1),
    hit("r2", process: "curl", host: "b.com", port: 80, hits: 4, first: 2, last: 2),
    hit("r3", process: "curl", host: "c.com", port: 443, hits: 2, first: 3, last: 3)
]))
let idSummary = idStore.summary()
let visibleIDs = RuleManager.rulePayload(reordered).compactMap { $0["ruleID"] as? String }
checkEqual("the hits of the reordered rules follow their ids",
           visibleIDs.compactMap { idSummary.rules[$0]?.hits }, [2, 6])
check("the hits of a deleted rule are not attributed to a rule that is left",
      idSummary.rules["r2"]?.hits == 4 && visibleIDs.firstIndex(of: "r2") == nil)

// MARK: - the program counts after the decision and never per packet

let recordCalls = occurrences(of: "recordRuleHit(", in: providerSource)
checkEqual("the hit is counted at the two decision points and defined once", recordCalls, 3)
check("the TCP flow counts after the rule decided",
      providerSource.contains("recordRuleHit(matchedRule, process: displayName, host: matchedName ?? logDest,")
        && providerSource.contains("port: Int(portNum), transport: \"TCP\")"))
check("the UDP flow counts after the rule decided",
      providerSource.contains("recordRuleHit(matchedRule, process: displayName, host: nil, port: nil, transport: \"UDP\")"))

if let tcp = functionBody("handleTCPFlow", in: providerSource),
   let udp = functionBody("handleUDPFlow", in: providerSource) {
    checkEqual("one TCP flow is one hit", occurrences(of: "recordRuleHit(", in: tcp), 1)
    checkEqual("one UDP flow is one hit", occurrences(of: "recordRuleHit(", in: udp), 1)
} else {
    check("the two flow handlers were read", false)
}
for name in ["relayData", "relayClientToProxy", "relayProxyToClient", "proxyTCPFlow",
             "proxyUDPFlowViaSOCKS5", "readAndForwardClientUDP", "readAndForwardRelayUDP"] {
    if let body = functionBody(name, in: providerSource) {
        check("\(name) does not count a hit per packet or per datagram",
              occurrences(of: "recordRuleHit(", in: body) == 0
                && occurrences(of: "ruleHits.record", in: body) == 0)
    } else {
        check("\(name) was read", false)
    }
}

if let helper = functionBody("recordRuleHit", in: providerSource) {
    check("the hot path helper only records in memory",
          !helper.contains("ProviderDiagnostics") && !helper.contains("JSONEncoder")
            && !helper.contains("sendLogToApp") && !helper.contains("log(")
            && !helper.contains("appendLog") && !helper.contains("rulesLock")
            && !helper.contains("proxyLock"))
} else {
    check("the hot path helper was read", false)
}
let recordBody = functionBody("record", in: collectorSource) ?? ""
check("the collector does not log or encode in record",
      !recordBody.isEmpty && !recordBody.contains("ProviderDiagnostics")
        && !recordBody.contains("JSONEncoder") && !recordBody.contains("FileManager"))
if let reporter = functionBody("reportRuleHits", in: providerSource) {
    check("the log fallback is written by the report timer only",
          reporter.contains("ruleHits.takeLogLine()")
            && reporter.contains("ProviderDiagnostics.note(line, level: .info)"))
} else {
    check("the report of the hits was read", false)
}
check("the log fallback is called from the report timer",
      occurrences(of: "self.reportRuleHits()", in: providerSource) == 1)
check("the full table is read over the provider channel only on the message",
      occurrences(of: "ruleHits.batchData()", in: providerSource) == 1
        && providerSource.contains("action == RuleTelemetry.Wire.getMessage")
        && providerSource.contains("action == RuleTelemetry.Wire.resetMessage"))
check("the table is cleared on a reset, on clearRules and on stop",
      occurrences(of: "ruleHits.reset()", in: providerSource) >= 3)
check("the collector has no log, no file and no preference",
      !collectorSource.contains("ProviderDiagnostics") && !collectorSource.contains("AppLog")
        && !collectorSource.contains("FileManager") && !collectorSource.contains("UserDefaults")
        && !collectorSource.contains("print("))
check("the collector encodes json after its lock is let go",
      collectorSource.range(of: "JSONEncoder") != nil
        && collectorSource.contains("lock.unlock()"))
check("the hits are not part of the preferences or of an export",
      !storeSource.contains("UserDefaults") && !storeSource.contains("FileManager")
        && !storeSource.contains("AppLog") && !storeSource.contains("ProfileSchema")
        && !schemaSource.contains("RuleTelemetry.Record")
        && !cliSource.contains("RuleHitStore") && !cliSource.contains("ruleHitSummary"))

if let toDict = functionBody("toDict", in: rulesViewSource) {
    check("the store of the rules carries no hits", !toDict.contains("hit") && !toDict.contains("Hit"))
} else {
    check("the stored shape of a rule was read", false)
}
check("the rules window shows the hits by their stable id",
      rulesViewSource.contains("viewModel.ruleHitSummary.rules[rule.hitKey]")
        && rulesViewSource.contains("viewModel.resetRuleHits()")
        && rulesViewSource.contains("var hitKey: String"))
check("the rule editor keeps the stable id of an edited rule",
      rulesViewSource.contains("ruleID: existingRule?.ruleID"))
check("the rule payload sends the stable id",
      ruleManagerSource.contains("\"ruleID\": stableRuleID(of: rule)"))
check("the provider decodes the stable id from the payload",
      providerSource.contains("case ruleID") && providerSource.contains("forKey: .ruleID")
        && providerSource.contains("var stableRuleID: String"))

// MARK: - several threads at once

let concurrent = RuleHitCollector(sessionID: "sess-concurrent")
DispatchQueue.concurrentPerform(iterations: 8) { worker in
    for i in 0..<50 {
        _ = concurrent.record(ruleID: "rule-c", process: "p\(worker)", host: "h\(i % 5)",
                              port: 443, transport: "TCP", at: 1000 + Double(i))
        if i % 10 == 0 {
            _ = concurrent.snapshot(now: 1001)
            _ = concurrent.takeLogLine(now: 1000 + Double(i * 3))
        }
    }
}
let concurrentSnapshot = concurrent.snapshot(now: 5000)
let concurrentTotal = concurrentSnapshot.records.reduce(UInt64(0)) { $0 + $1.hits }
checkEqual("the hits of every thread add up", concurrentTotal, UInt64(8 * 50))
checkEqual("every thread and host is a line of its own", concurrentSnapshot.records.count, 8 * 5)
check("every line of the concurrent write has its count", concurrentSnapshot.records.allSatisfy { $0.hits == 10 })
checkEqual("nothing of the concurrent write was dropped", concurrentSnapshot.droppedRecords, 0)

let concurrentStore = RuleHitStore()
DispatchQueue.concurrentPerform(iterations: 8) { worker in
    let batch = RuleTelemetry.Batch(sessionID: "ext-c", generatedAt: Double(worker), records: [
        hit("rule-c", process: "p\(worker)", host: "h\(worker % 2)", port: 443, hits: UInt64(worker + 1),
            first: Double(worker), last: Double(worker))
    ])
    concurrentStore.merge(batch)
    _ = concurrentStore.summary()
}
checkEqual("the store merges from several threads",
           concurrentStore.summary().rules["rule-c"]?.hits,
           UInt64((0..<8).reduce(0) { $0 + ($1 + 1) }))

// MARK: - the end

if fails == 0 {
    print("wp04b rule hits tests: ALL PASS")
} else {
    print("wp04b rule hits tests: \(fails) FAILED")
    exit(1)
}
