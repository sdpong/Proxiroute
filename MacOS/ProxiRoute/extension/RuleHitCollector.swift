import Foundation

// WP04b: the rule hits the extension counted, in one place.
//
// A hit is counted once for every flow, after the rules have decided what
// happens to it. It is never counted per packet: a flow carries thousands of
// packets and its rule is asked once, when the connection is made.
//
// The key is the stable rule id of the rule (the `ruleID` that travels with
// the rule payload) and the dimensions of the flow that draw one line of the
// table: the program, the host, the port, the protocol, where the flow came
// from and the client of the network. The index of the rule in the list is a
// hint and is not part of the key: the list can be reordered while the same
// rule keeps its id.
//
// This file only uses Foundation: no NetworkExtension, no logging, no file.
// The lock is held for the dictionary and nothing else. A snapshot is copied
// out of the lock before it is built, and the JSON of a batch is made after
// the lock has been let go, so the hot path of a flow never waits for the
// encoding of a line and never writes to a log.
final class RuleHitCollector {

    // One line of the table: the stable rule and the dimensions of the flow.
    struct Key: Hashable {
        let ruleID: String
        let process: String?
        let host: String?
        let port: Int?
        let transport: String?
        let source: RuleTelemetry.Source
        let client: String?
    }

    private struct Entry {
        var ruleIndex: Int?
        var hits: UInt64
        var firstHitAt: TimeInterval
        var lastHitAt: TimeInterval
    }

    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]
    // The keys that changed since the last line of the log. A key stays here
    // until a line carrying it was built, so a key that changed more than
    // once between two lines is written once with its running count.
    private var dirty: Set<Key> = []
    private var droppedRecords = 0
    private var sessionID: String
    private var lastLogAt: TimeInterval?
    private let maxRecords: Int
    private let reportInterval: TimeInterval

    init(sessionID: String = UUID().uuidString,
         maxRecords: Int = RuleTelemetry.maxRecordsPerSnapshot,
         reportInterval: TimeInterval = RuleTelemetry.minimumReportInterval) {
        self.sessionID = sessionID
        self.maxRecords = max(1, maxRecords)
        // The contract says a report is not closer than one second to the
        // one before it. A smaller interval is raised to it, never lowered.
        self.reportInterval = max(RuleTelemetry.minimumReportInterval, reportInterval)
    }

    // Counts one hit of one flow. Returns false when the rule id is empty
    // (the contract says an empty id is not a rule) or when the table is full
    // and the record was dropped.
    @discardableResult
    func record(ruleID: String,
                ruleIndex: Int? = nil,
                process: String? = nil,
                host: String? = nil,
                port: Int? = nil,
                transport: String? = nil,
                source: RuleTelemetry.Source = .local,
                client: String? = nil,
                at: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        guard !ruleID.isEmpty else { return false }
        let key = Key(ruleID: ruleID, process: process, host: host, port: port,
                      transport: transport, source: source, client: client)
        lock.lock()
        if var entry = entries[key] {
            entry.hits &+= 1
            if at < entry.firstHitAt { entry.firstHitAt = at }
            if at > entry.lastHitAt { entry.lastHitAt = at }
            entry.ruleIndex = ruleIndex ?? entry.ruleIndex
            entries[key] = entry
            dirty.insert(key)
            lock.unlock()
            return true
        }
        guard entries.count < maxRecords else {
            droppedRecords += 1
            lock.unlock()
            return false
        }
        entries[key] = Entry(ruleIndex: ruleIndex, hits: 1, firstHitAt: at, lastHitAt: at)
        dirty.insert(key)
        lock.unlock()
        return true
    }

    // The full table of hits since the last reset.
    func snapshot(now: TimeInterval = Date().timeIntervalSince1970) -> RuleTelemetry.Snapshot {
        lock.lock()
        let keys = entries.keys.sorted(by: RuleHitCollector.sortsBefore)
        var records: [RuleTelemetry.Record] = []
        records.reserveCapacity(keys.count)
        for key in keys {
            if let entry = entries[key] {
                records.append(RuleHitCollector.record(for: key, entry: entry))
            }
        }
        let dropped = droppedRecords
        let session = sessionID
        lock.unlock()
        return RuleTelemetry.Snapshot(sessionID: session, generatedAt: now,
                                      records: records, droppedRecords: dropped)
    }

    // The answer to `getRuleTelemetry`: the contract says the answer is one
    // batch, the same shape as a line of the log.
    func batch(now: TimeInterval = Date().timeIntervalSince1970) -> RuleTelemetry.Batch {
        let snapshot = self.snapshot(now: now)
        return RuleTelemetry.Batch(sessionID: snapshot.sessionID,
                                   generatedAt: snapshot.generatedAt,
                                   records: snapshot.records,
                                   droppedRecords: snapshot.droppedRecords)
    }

    func batchData(now: TimeInterval = Date().timeIntervalSince1970) -> Data? {
        return try? JSONEncoder().encode(batch(now: now))
    }

    // One line for the fallback of a build without a provider channel:
    //   RuleHits <json of a RuleTelemetry.Batch>
    //
    // Only the keys that changed since the last line are in it, up to the
    // batch limit of the contract, and the line is not made more often than
    // the minimum report interval. The JSON is made after the lock is let go.
    func takeLogLine(now: TimeInterval = Date().timeIntervalSince1970) -> String? {
        lock.lock()
        guard !dirty.isEmpty else {
            lock.unlock()
            return nil
        }
        if let last = lastLogAt, now - last < reportInterval {
            lock.unlock()
            return nil
        }
        let keys = dirty.sorted(by: RuleHitCollector.sortsBefore)
        let taking = keys.prefix(max(1, RuleTelemetry.maxRecordsPerBatch))
        var records: [RuleTelemetry.Record] = []
        records.reserveCapacity(taking.count)
        var sent: [Key] = []
        sent.reserveCapacity(taking.count)
        for key in taking {
            guard let entry = entries[key] else { continue }
            records.append(RuleHitCollector.record(for: key, entry: entry))
            sent.append(key)
        }
        for key in sent { dirty.remove(key) }
        let dropped = droppedRecords
        let session = sessionID
        if records.isEmpty {
            lock.unlock()
            return nil
        }
        lastLogAt = now
        lock.unlock()
        let batch = RuleTelemetry.Batch(sessionID: session, generatedAt: now,
                                        records: records, droppedRecords: dropped)
        guard let data = try? JSONEncoder().encode(batch),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return "\(RuleTelemetry.Wire.logLinePrefix) \(json)"
    }

    // Forgets every hit. The session gets a new name as well: the app sees
    // that the new line belongs to a new run and drops what it kept of the
    // old one for this source.
    func reset() {
        lock.lock()
        entries.removeAll()
        dirty.removeAll()
        droppedRecords = 0
        lastLogAt = nil
        sessionID = UUID().uuidString
        lock.unlock()
    }

    private static func record(for key: Key, entry: Entry) -> RuleTelemetry.Record {
        return RuleTelemetry.Record(ruleID: key.ruleID,
                                    ruleIndex: entry.ruleIndex,
                                    process: key.process,
                                    host: key.host,
                                    port: key.port,
                                    transport: key.transport,
                                    source: key.source,
                                    client: key.client,
                                    hits: entry.hits,
                                    firstHitAt: entry.firstHitAt,
                                    lastHitAt: entry.lastHitAt)
    }

    // The order of the lines is the same on every run: a test that reads a
    // batch back sees the same order, and the first keys that fit in a batch
    // do not change from run to run.
    private static func sortsBefore(_ a: Key, _ b: Key) -> Bool {
        if a.ruleID != b.ruleID { return a.ruleID < b.ruleID }
        if a.source.rawValue != b.source.rawValue { return a.source.rawValue < b.source.rawValue }
        let ap = a.process ?? ""
        let bp = b.process ?? ""
        if ap != bp { return ap < bp }
        let ah = a.host ?? ""
        let bh = b.host ?? ""
        if ah != bh { return ah < bh }
        let aport = a.port ?? -1
        let bport = b.port ?? -1
        if aport != bport { return aport < bport }
        let atr = a.transport ?? ""
        let btr = b.transport ?? ""
        if atr != btr { return atr < btr }
        return (a.client ?? "") < (b.client ?? "")
    }
}
