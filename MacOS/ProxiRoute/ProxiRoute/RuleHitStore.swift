import Foundation

// WP04b: the rule hits the window shows.
//
// The extension counts the traffic of this machine. The traffic of the
// gateway and of the proxy server is traffic of the network, and when those
// two are wired in they hand their records to this same store. Every record
// says how many flows of one rule went one way, and the store keeps the
// running count of each line instead of adding two reports of the same line
// together: a `RuleHits` line carries the count of the extension so far, and
// the same line can come again when the unified log is read back.
//
// The store lives in memory only. The hits of a rule are not part of a
// profile, not part of an export and are not written to the preferences.
//
// This file only uses Foundation and is compiled into the tests on its own.
final class RuleHitStore {

    // One line of the table. It is the key of the extension's collector as
    // well: the stable rule id and the dimensions of the flow.
    struct Key: Hashable {
        let ruleID: String
        let process: String?
        let host: String?
        let port: Int?
        let transport: String?
        let source: RuleTelemetry.Source
        let client: String?
    }

    // What the window shows for one rule.
    struct RuleSummary: Equatable {
        let ruleID: String
        let hits: UInt64
        let lastHitAt: TimeInterval?
        let topProcess: String?
        let topHost: String?
    }

    struct Summary: Equatable {
        let rules: [String: RuleSummary]
        let droppedRecords: Int
        static let empty = Summary(rules: [:], droppedRecords: 0)
    }

    private let lock = NSLock()
    private var records: [Key: RuleTelemetry.Record] = [:]
    // The session of each source that is the current one, and the sessions
    // whose lines are of a run that is over. A new run of the extension (a
    // tunnel that came up again, or a reset) starts its count from one; the
    // records of the run before it belong to no rule any more.
    private var sessionBySource: [RuleTelemetry.Source: String] = [:]
    private var retiredSessions: [RuleTelemetry.Source: Set<String>] = [:]
    private var droppedBySource: [RuleTelemetry.Source: Int] = [:]
    private var unattributedDropped = 0
    private var mergeDropped = 0
    private let maxRecords: Int

    init(maxRecords: Int = RuleTelemetry.maxRecordsPerSnapshot) {
        self.maxRecords = max(1, maxRecords)
    }

    // Merges one batch, the shape of a `RuleHits` line and of the answer to
    // `getRuleTelemetry`.
    func merge(_ batch: RuleTelemetry.Batch) {
        merge(sessionID: batch.sessionID, generatedAt: batch.generatedAt,
              records: batch.records, droppedRecords: batch.droppedRecords)
    }

    // The same for a snapshot, when a producer sends the whole table.
    func merge(_ snapshot: RuleTelemetry.Snapshot) {
        merge(sessionID: snapshot.sessionID, generatedAt: snapshot.generatedAt,
              records: snapshot.records, droppedRecords: snapshot.droppedRecords)
    }

    private func merge(sessionID: String, generatedAt: TimeInterval,
                       records incoming: [RuleTelemetry.Record], droppedRecords: Int) {
        let sources = Set(incoming.map { $0.source })
        lock.lock()
        var accepted: Set<RuleTelemetry.Source> = []
        for record in incoming where !record.ruleID.isEmpty {
            let source = record.source
            if retiredSessions[source]?.contains(sessionID) == true { continue }
            accepted.insert(source)
            if let current = sessionBySource[source] {
                if current != sessionID {
                    retiredSessions[source, default: []].insert(current)
                    // The lines of the run before it are gone with it. Only
                    // the lines of this source are dropped: the other sources
                    // have sessions of their own.
                    records = records.filter { $0.key.source != source }
                    sessionBySource[source] = sessionID
                    droppedBySource[source] = 0
                }
            } else {
                sessionBySource[source] = sessionID
            }
            let key = Key(record: record)
            if var existing = records[key] {
                // The count of a line is the running count of its producer.
                // The same batch can come again (the log is read back), and
                // an older one can come after a newer one: the count never
                // goes down and is never added twice.
                existing.hits = max(existing.hits, record.hits)
                existing.firstHitAt = RuleHitStore.earlier(existing.firstHitAt, record.firstHitAt)
                existing.lastHitAt = RuleHitStore.later(existing.lastHitAt, record.lastHitAt)
                existing.ruleIndex = record.ruleIndex ?? existing.ruleIndex
                records[key] = existing
            } else if records.count >= maxRecords {
                mergeDropped += 1
            } else {
                records[key] = record
            }
        }
        // The dropped count of a batch belongs to its producer, so the count
        // of a source is the newest one it said and not the sum of the
        // batches that carried it. A batch of a session that is over is not
        // counted at all.
        if sources.count == 1, let source = sources.first {
            if accepted.contains(source) {
                droppedBySource[source] = max(droppedBySource[source] ?? 0, droppedRecords)
            }
        } else if !accepted.isEmpty {
            unattributedDropped = max(unattributedDropped, droppedRecords)
        }
        lock.unlock()
    }

    // What the window shows, by stable rule id. The hits of the lines of one
    // rule are added together: one rule can be hit by more than one program
    // or on more than one host, and the row of the rule is one row.
    func summary() -> Summary {
        lock.lock()
        let all = Array(records.values)
        let dropped = droppedTotalLocked()
        lock.unlock()

        var byRule: [String: (hits: UInt64, last: TimeInterval?,
                              processes: [String: UInt64], hosts: [String: UInt64])] = [:]
        for record in all {
            var acc = byRule[record.ruleID] ?? (hits: 0, last: nil, processes: [:], hosts: [:])
            acc.hits &+= record.hits
            if let last = record.lastHitAt {
                acc.last = RuleHitStore.later(acc.last, last)
            }
            if let process = record.process, !process.isEmpty {
                acc.processes[process, default: 0] &+= record.hits
            }
            if let host = record.host, !host.isEmpty {
                acc.hosts[host, default: 0] &+= record.hits
            }
            byRule[record.ruleID] = acc
        }
        var rules: [String: RuleSummary] = [:]
        for (ruleID, acc) in byRule {
            rules[ruleID] = RuleSummary(ruleID: ruleID,
                                        hits: acc.hits,
                                        lastHitAt: acc.last,
                                        topProcess: RuleHitStore.top(of: acc.processes),
                                        topHost: RuleHitStore.top(of: acc.hosts))
        }
        return Summary(rules: rules, droppedRecords: dropped)
    }

    // Forgets every hit. The window asks for this, and the extension is asked
    // over the provider channel when that channel answers.
    func reset() {
        lock.lock()
        records.removeAll()
        sessionBySource.removeAll()
        retiredSessions.removeAll()
        droppedBySource.removeAll()
        unattributedDropped = 0
        mergeDropped = 0
        lock.unlock()
    }

    // Reads one line of the unified log:
    //   RuleHits {"version":1,"sessionID":"...","generatedAt":...,"records":[...],"droppedRecords":0}
    static func parseLogLine(_ text: String) -> RuleTelemetry.Batch? {
        let prefix = RuleTelemetry.Wire.logLinePrefix
        guard text.hasPrefix(prefix) else { return nil }
        let rest = text.dropFirst(prefix.count)
        guard let first = rest.first, first == " " || first == "\t" else { return nil }
        let json = String(rest.drop(while: { $0 == " " || $0 == "\t" }))
        guard !json.isEmpty, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(RuleTelemetry.Batch.self, from: data)
    }

    // Reads the answer to `getRuleTelemetry`: a Batch itself, a Snapshot
    // (the same fields), or a message of the wire that carries the batch
    // under `batch`.
    static func parseProviderResponse(_ data: Data) -> RuleTelemetry.Batch? {
        var payload = data
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let wrapped = object["batch"] as? [String: Any],
               let wrappedData = try? JSONSerialization.data(withJSONObject: wrapped) {
                payload = wrappedData
            } else if let wrappedData = object["batch"] as? Data {
                payload = wrappedData
            }
        }
        return try? JSONDecoder().decode(RuleTelemetry.Batch.self, from: payload)
    }

    private func droppedTotalLocked() -> Int {
        var total = unattributedDropped + mergeDropped
        for value in droppedBySource.values { total += value }
        return total
    }

    private static func earlier(_ a: TimeInterval?, _ b: TimeInterval?) -> TimeInterval? {
        switch (a, b) {
        case let (x?, y?): return min(x, y)
        case let (x?, nil): return x
        case let (nil, y?): return y
        default: return nil
        }
    }

    private static func later(_ a: TimeInterval?, _ b: TimeInterval?) -> TimeInterval? {
        switch (a, b) {
        case let (x?, y?): return max(x, y)
        case let (x?, nil): return x
        case let (nil, y?): return y
        default: return nil
        }
    }

    private static func top(of counts: [String: UInt64]) -> String? {
        return counts.sorted { a, b in
            if a.value != b.value { return a.value > b.value }
            return a.key < b.key
        }.first?.key
    }
}

private extension RuleHitStore.Key {
    init(record: RuleTelemetry.Record) {
        self.init(ruleID: record.ruleID,
                  process: record.process,
                  host: record.host,
                  port: record.port,
                  transport: record.transport,
                  source: record.source,
                  client: record.client)
    }
}
