import Foundation

// WP00 frozen contract: rule hit telemetry.
//
// A hit record is counted once per flow, after the rule engine has decided
// which rule (if any) matched. It is never counted per packet. Records are
// aggregated and batched; the stable key is the rule id from
// ProfileSchema.Rule.id, which has to travel with the rule payload to the
// extension (the old UInt32 ruleId is only an index and is not stable).
//
// The provider message channel is refused on ad-hoc signed builds, so the
// same record shape is also written as a log line with `Wire.logLinePrefix`.
// Field names and wire names are frozen for later work packages.
enum RuleTelemetry {
    static let currentVersion = 1
    static let maxRecordsPerSnapshot = 5000
    static let maxRecordsPerBatch = 256
    static let minimumReportInterval: TimeInterval = 1.0

    enum Wire {
        static let getMessage = "getRuleTelemetry"
        static let resetMessage = "resetRuleTelemetry"
        static let batchMessage = "ruleTelemetryBatch"
        // The line is `RuleHits <json>`; the json is a RuleTelemetry.Batch.
        static let logLinePrefix = "RuleHits"
    }

    // Where the flow came from. Raw values are part of the stored snapshot.
    enum Source: String, Codable, CaseIterable {
        case local
        case gateway
        case server
    }

    struct Record: Codable, Equatable, Hashable {
        // The stable rule id from ProfileSchema.Rule.id. An empty id is not valid.
        var ruleID: String
        // The position of the rule in the live list, a hint for display only.
        var ruleIndex: Int?
        // Bundle id or process name for local traffic; nil for gateway/server.
        var process: String?
        // Matched host name or destination address.
        var host: String?
        var port: Int?
        // "TCP" or "UDP".
        var transport: String?
        var source: Source
        // Client address for gateway/server flows; nil for local flows.
        var client: String?
        var hits: UInt64
        // Unix epoch seconds.
        var firstHitAt: TimeInterval?
        var lastHitAt: TimeInterval?

        enum CodingKeys: String, CodingKey {
            case ruleID, ruleIndex, process, host, port, transport, source, client
            case hits, firstHitAt, lastHitAt
        }

        init(ruleID: String,
             ruleIndex: Int? = nil,
             process: String? = nil,
             host: String? = nil,
             port: Int? = nil,
             transport: String? = nil,
             source: Source = .local,
             client: String? = nil,
             hits: UInt64 = 1,
             firstHitAt: TimeInterval? = nil,
             lastHitAt: TimeInterval? = nil) {
            self.ruleID = ruleID
            self.ruleIndex = ruleIndex
            self.process = process
            self.host = host
            self.port = port
            self.transport = transport
            self.source = source
            self.client = client
            self.hits = hits
            self.firstHitAt = firstHitAt
            self.lastHitAt = lastHitAt
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ruleID = try c.decode(String.self, forKey: .ruleID)
            ruleIndex = try c.decodeIfPresent(Int.self, forKey: .ruleIndex)
            process = try c.decodeIfPresent(String.self, forKey: .process)
            host = try c.decodeIfPresent(String.self, forKey: .host)
            port = try c.decodeIfPresent(Int.self, forKey: .port)
            transport = try c.decodeIfPresent(String.self, forKey: .transport)
            let rawSource = try c.decodeIfPresent(String.self, forKey: .source) ?? Source.local.rawValue
            source = Source(rawValue: rawSource) ?? .local
            client = try c.decodeIfPresent(String.self, forKey: .client)
            hits = try c.decodeIfPresent(UInt64.self, forKey: .hits) ?? 1
            firstHitAt = try c.decodeIfPresent(TimeInterval.self, forKey: .firstHitAt)
            lastHitAt = try c.decodeIfPresent(TimeInterval.self, forKey: .lastHitAt)
        }
    }

    // One answer to getMessage, and one batch on the log line.
    struct Batch: Codable, Equatable {
        var version: Int
        var sessionID: String
        var generatedAt: TimeInterval
        var records: [Record]
        var droppedRecords: Int

        enum CodingKeys: String, CodingKey {
            case version, sessionID, generatedAt, records, droppedRecords
        }

        init(version: Int = RuleTelemetry.currentVersion,
             sessionID: String,
             generatedAt: TimeInterval,
             records: [Record],
             droppedRecords: Int = 0) {
            self.version = version
            self.sessionID = sessionID
            self.generatedAt = generatedAt
            self.records = records
            self.droppedRecords = droppedRecords
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decodeIfPresent(Int.self, forKey: .version) ?? RuleTelemetry.currentVersion
            sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID) ?? ""
            generatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .generatedAt) ?? 0
            records = try c.decodeIfPresent([Record].self, forKey: .records) ?? []
            droppedRecords = try c.decodeIfPresent(Int.self, forKey: .droppedRecords) ?? 0
        }
    }

    // A full snapshot of every rule that has been hit since the last reset.
    struct Snapshot: Codable, Equatable {
        var version: Int
        var sessionID: String
        var generatedAt: TimeInterval
        var records: [Record]
        var droppedRecords: Int

        init(version: Int = RuleTelemetry.currentVersion,
             sessionID: String,
             generatedAt: TimeInterval,
             records: [Record],
             droppedRecords: Int = 0) {
            self.version = version
            self.sessionID = sessionID
            self.generatedAt = generatedAt
            self.records = records
            self.droppedRecords = droppedRecords
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decodeIfPresent(Int.self, forKey: .version) ?? RuleTelemetry.currentVersion
            sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID) ?? ""
            generatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .generatedAt) ?? 0
            records = try c.decodeIfPresent([Record].self, forKey: .records) ?? []
            droppedRecords = try c.decodeIfPresent(Int.self, forKey: .droppedRecords) ?? 0
        }
    }
}
