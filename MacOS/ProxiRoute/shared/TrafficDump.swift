import Foundation
import Darwin

// WP12: the traffic dump.
//
// A dump is a bounded, in-memory ring of packet metadata that is written to a
// file only when the person asks for it. It is off by default, it captures no
// payload by default (header only), it never uploads anything, and the hot
// path of the relay checks one boolean before it reaches any of this.
//
// The shapes:
//   - TrafficDumpSettings: what is captured and the three limits;
//   - TrafficDumpFilter: process, host, port, transport, source and rule id;
//   - TrafficDumpBuffer: the bounded buffer, guarded by a lock;
//   - TrafficDumpPCAP: classic pcap (little endian, linktype 101, raw IPv4);
//   - TrafficDumpJSONL: metadata only, one JSON object per line;
//   - TrafficDumpExport: chunking, metadata dictionary, atomic 0600 write.
//
// This file uses Foundation and Darwin only and has no top-level symbols, so
// the app, the extension and every logic test can compile it together.

// MARK: - small shared shapes

enum TrafficDumpTransport: String, Codable, Equatable {
    case tcp = "TCP"
    case udp = "UDP"
}

enum TrafficDumpDirection: String, Codable, Equatable {
    case outbound = "outbound"
    case inbound = "inbound"
}

enum TrafficDumpStopReason: String, Codable, Equatable {
    case maxBytes = "maxBytes"
    case maxPackets = "maxPackets"
    case maxDuration = "maxDuration"
    case stopped = "stopped"
}

// The names on the provider channel. The app and the extension both read
// these, so the two cannot drift apart.
enum TrafficDumpWire {
    static let startMessage = "startTrafficDump"
    static let stopMessage = "stopTrafficDump"
    static let getMessage = "getTrafficDump"
    static let clearMessage = "clearTrafficDump"
    // Per-connection capture inside a running dump: the app sends the live
    // flow ids of the row the person chose. The global filter stays in force
    // for everything else.
    static let startFlowMessage = "startTrafficDumpFlow"
    static let stopFlowMessage = "stopTrafficDumpFlow"

    // The flow ids of a start/stop flow message. A malformed list is empty,
    // which changes nothing and never stops the dump.
    static func decodeFlowIDs(_ value: Any?) -> [UInt64] {
        guard let array = value as? [Any] else { return [] }
        return array.compactMap { ($0 as? NSNumber)?.uint64Value }
    }

    static let formatMeta = "meta"
    static let formatPcap = "pcap"
    static let formatJSONL = "jsonl"

    // One answer cannot be fifteen kilobytes: the provider channel refuses a
    // message of that size. The export is cut into chunks of raw bytes, each
    // answered as base64 on its own. 8192 raw bytes are 10924 base64 bytes,
    // and the rest of the answer is a few hundred bytes.
    static let minChunkBytes = 512
    static let defaultChunkBytes = 4096
    static let maxChunkBytes = 8192

    // The settings travel as a JSON object under "settings".
    static func decodeSettings(_ object: Any) -> TrafficDumpSettings? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(TrafficDumpSettings.self, from: data)
    }

    static func encodeSettings(_ settings: TrafficDumpSettings) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(settings),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }
}

// MARK: - the flow that reaches the buffer

// One chunk of bytes of one flow, as the relay knows it. The destination is
// always the remote side of the flow; the direction says which way the bytes
// were going. The pcap writer swaps the two ends for an inbound record.
struct TrafficDumpContext: Equatable {
    var process: String?
    var bundleId: String?
    var sourceHost: String?
    var sourceIP: String?
    var sourcePort: UInt16
    var destinationHost: String?
    var destinationIP: String?
    var destinationPort: UInt16
    var transport: TrafficDumpTransport
    var ruleID: String?
    // The live flow id of the extension, when the relay knows it. It lets a
    // row of the active connections be captured or stopped on its own.
    var flowID: UInt64?

    init(process: String? = nil,
         bundleId: String? = nil,
         sourceHost: String? = nil,
         sourceIP: String? = nil,
         sourcePort: UInt16 = 0,
         destinationHost: String? = nil,
         destinationIP: String? = nil,
         destinationPort: UInt16 = 0,
         transport: TrafficDumpTransport = .tcp,
         ruleID: String? = nil,
         flowID: UInt64? = nil) {
        self.process = process
        self.bundleId = bundleId
        self.sourceHost = sourceHost
        self.sourceIP = sourceIP
        self.sourcePort = sourcePort
        self.destinationHost = destinationHost
        self.destinationIP = destinationIP
        self.destinationPort = destinationPort
        self.transport = transport
        self.ruleID = ruleID
        self.flowID = flowID
    }
}

// MARK: - the filter

// Missing, empty or "*" means no restriction. The process list follows the
// rule matcher of the extension (ProgramPattern: prefix or glob, comma or
// semicolon separated); the host list follows the host filter of a rule
// (semicolon separated globs, addresses with wildcard octets, CIDR blocks and
// IPv6 prefixes); the port list takes single ports and "low-high" ranges.
struct TrafficDumpFilter: Codable, Equatable {
    var process: String?
    var host: String?
    var port: String?
    var transport: String?
    var source: String?
    var ruleID: String?

    init(process: String? = nil,
         host: String? = nil,
         port: String? = nil,
         transport: String? = nil,
         source: String? = nil,
         ruleID: String? = nil) {
        self.process = process
        self.host = host
        self.port = port
        self.transport = transport
        self.source = source
        self.ruleID = ruleID
    }

    // Trimmed, an empty text is no restriction, the transport is one of TCP,
    // UDP or BOTH (the last one is written as nil).
    func normalized() -> TrafficDumpFilter {
        func text(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { return nil }
            return trimmed
        }
        var out = self
        out.process = text(process)
        out.host = text(host)
        out.port = text(port)
        out.source = text(source)
        out.ruleID = text(ruleID)
        if let raw = text(transport) {
            let upper = raw.uppercased()
            switch upper {
            case "TCP", "UDP": out.transport = upper
            case "BOTH", "ANY", "*": out.transport = nil
            default: out.transport = upper
            }
        } else {
            out.transport = nil
        }
        return out
    }

    func matches(_ context: TrafficDumpContext) -> Bool {
        let filter = normalized()
        if let process = filter.process, !Self.processMatches(process, context: context) { return false }
        if let host = filter.host,
           !Self.valuesMatch(host, separator: ";", candidates: [context.destinationHost, context.destinationIP]) {
            return false
        }
        if let port = filter.port, !Self.portMatches(port, port: context.destinationPort) { return false }
        if let transport = filter.transport {
            switch transport {
            case "TCP": if context.transport != .tcp { return false }
            case "UDP": if context.transport != .udp { return false }
            default: return false
            }
        }
        if let source = filter.source,
           !Self.valuesMatch(source, separator: ",", candidates: [context.sourceHost, context.sourceIP]) {
            return false
        }
        if let ruleID = filter.ruleID {
            let wanted = ruleID.components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !wanted.contains("*") {
                guard let actual = context.ruleID, wanted.contains(actual) else { return false }
            }
        }
        return true
    }

    private static func processMatches(_ list: String, context: TrafficDumpContext) -> Bool {
        var candidates: [String] = []
        if let process = context.process, !process.isEmpty { candidates.append(process) }
        if let bundleId = context.bundleId, !bundleId.isEmpty, bundleId != context.process {
            candidates.append(bundleId)
        }
        guard !candidates.isEmpty else { return false }
        let pieces = list.components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if pieces.contains("*") { return true }
        for pattern in pieces {
            let fullPath = pattern.contains("/") || pattern.contains("\\")
            for candidate in candidates {
                let subject = fullPath ? candidate : (candidate as NSString).lastPathComponent
                if ProgramPattern.matches(pattern: pattern, name: subject) { return true }
            }
        }
        return false
    }

    // A list of host patterns. Each piece is compared with the candidate as an
    // address pattern first (octet wildcards, CIDR, IPv6 prefix or exact
    // address), then as a host name glob, with "*.example.com" covering the
    // apex as well.
    private static func valuesMatch(_ list: String, separator: String, candidates: [String?]) -> Bool {
        let pieces = list.components(separatedBy: separator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if pieces.isEmpty || pieces.contains("*") { return true }
        let present = candidates.compactMap { value -> String? in
            guard let value = value, !value.isEmpty else { return nil }
            return value
        }
        guard !present.isEmpty else { return false }
        for pattern in pieces {
            for candidate in present {
                if addressMatches(pattern, candidate) { return true }
                let lowered = pattern.lowercased()
                let name = candidate.lowercased()
                if ProgramPattern.globMatch(lowered, name) { return true }
                if lowered.hasPrefix("*."), name == String(lowered.dropFirst(2)) { return true }
            }
        }
        return false
    }

    private static func portMatches(_ list: String, port: UInt16) -> Bool {
        let pieces = list.components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if pieces.isEmpty || pieces.contains("*") { return true }
        for piece in pieces {
            if let dash = piece.firstIndex(of: "-") {
                let low = piece[..<dash].trimmingCharacters(in: .whitespaces)
                let high = piece[piece.index(after: dash)...].trimmingCharacters(in: .whitespaces)
                if let lo = UInt16(low), let hi = UInt16(high), lo <= hi, lo...hi ~= port { return true }
            } else if let exact = UInt16(piece), exact == port {
                return true
            }
        }
        return false
    }

    // MARK: addresses

    private static func ipv4Octets(_ text: String) -> [String]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4 else { return nil }
        for part in parts {
            if part == "*" { continue }
            guard let number = UInt8(part) else { return nil }
            if String(number) != part { return nil }
        }
        return parts
    }

    private static func ipv6Bytes(_ text: String) -> [UInt8]? {
        guard text.contains(":") else { return nil }
        var buffer = [UInt8](repeating: 0, count: 16)
        let ok = buffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.inet_pton(AF_INET6, text, base)
        }
        return ok == 1 ? buffer : nil
    }

    private static func ipv4Bytes(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard let number = UInt8(part), String(number) == part else { return nil }
            bytes.append(number)
        }
        return bytes
    }

    private static func addressMatches(_ pattern: String, _ candidate: String) -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        if pattern.contains("/") {
            let halves = pattern.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard halves.count == 2, let prefix = Int(halves[1]), (0...32).contains(prefix),
                  let network = ipv4Bytes(halves[0]), let target = ipv4Bytes(trimmed) else { return false }
            let value = (UInt32(network[0]) << 24) | (UInt32(network[1]) << 16) | (UInt32(network[2]) << 8) | UInt32(network[3])
            let address = (UInt32(target[0]) << 24) | (UInt32(target[1]) << 16) | (UInt32(target[2]) << 8) | UInt32(target[3])
            if prefix == 0 { return true }
            let mask: UInt32 = 0xFFFF_FFFF << UInt32(32 - prefix)
            return (value & mask) == (address & mask)
        }
        if pattern.contains(":") {
            let lowered = pattern.lowercased()
            if lowered.hasSuffix("*") {
                guard let target = ipv6Bytes(trimmed) else { return false }
                var groups = lowered.dropLast().split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                if groups.last == "" { groups.removeLast() }
                for (index, group) in groups.enumerated() {
                    guard index < 8, !group.isEmpty, let value = UInt16(group, radix: 16) else { return false }
                    let targetValue = (UInt16(target[index * 2]) << 8) | UInt16(target[index * 2 + 1])
                    if value != targetValue { return false }
                }
                return true
            }
            guard let left = ipv6Bytes(lowered), let right = ipv6Bytes(trimmed) else { return false }
            return left == right
        }
        guard let patternParts = ipv4Octets(pattern) else { return false }
        guard let candidateParts = ipv4Octets(trimmed) else { return false }
        for index in 0..<4 where patternParts[index] != "*" && patternParts[index] != candidateParts[index] {
            return false
        }
        return true
    }
}

// MARK: - the settings

struct TrafficDumpSettings: Codable, Equatable {
    static let defaultPayloadPrefixBytes = 128
    static let minPayloadPrefixBytes = 16
    static let maxPayloadPrefixBytes = 1024
    static let defaultMaxBytes = 1_048_576
    static let minMaxBytes = 4_096
    static let maxMaxBytes = 4_194_304
    static let defaultMaxPackets = 1_000
    static let minMaxPackets = 1
    static let maxMaxPackets = 20_000
    static let defaultMaxDuration: TimeInterval = 60
    static let minMaxDuration: TimeInterval = 1
    static let maxMaxDuration: TimeInterval = 3_600

    // Off by default, header only by default, hosts redacted by default. The
    // dump never runs unless the person starts it.
    var enabled: Bool = false
    var capturePayload: Bool = false
    var payloadPrefixBytes: Int = TrafficDumpSettings.defaultPayloadPrefixBytes
    var maxBytes: Int = TrafficDumpSettings.defaultMaxBytes
    var maxPackets: Int = TrafficDumpSettings.defaultMaxPackets
    var maxDuration: TimeInterval = TrafficDumpSettings.defaultMaxDuration
    var filter: TrafficDumpFilter = TrafficDumpFilter()
    var redactHosts: Bool = true

    enum CodingKeys: String, CodingKey {
        case enabled, capturePayload, payloadPrefixBytes
        case maxBytes, maxPackets, maxDuration
        case filter, redactHosts
    }

    init(enabled: Bool = false,
         capturePayload: Bool = false,
         payloadPrefixBytes: Int = TrafficDumpSettings.defaultPayloadPrefixBytes,
         maxBytes: Int = TrafficDumpSettings.defaultMaxBytes,
         maxPackets: Int = TrafficDumpSettings.defaultMaxPackets,
         maxDuration: TimeInterval = TrafficDumpSettings.defaultMaxDuration,
         filter: TrafficDumpFilter = TrafficDumpFilter(),
         redactHosts: Bool = true) {
        self.enabled = enabled
        self.capturePayload = capturePayload
        self.payloadPrefixBytes = payloadPrefixBytes
        self.maxBytes = maxBytes
        self.maxPackets = maxPackets
        self.maxDuration = maxDuration
        self.filter = filter
        self.redactHosts = redactHosts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        capturePayload = try c.decodeIfPresent(Bool.self, forKey: .capturePayload) ?? false
        payloadPrefixBytes = try c.decodeIfPresent(Int.self, forKey: .payloadPrefixBytes)
            ?? TrafficDumpSettings.defaultPayloadPrefixBytes
        maxBytes = try c.decodeIfPresent(Int.self, forKey: .maxBytes)
            ?? TrafficDumpSettings.defaultMaxBytes
        maxPackets = try c.decodeIfPresent(Int.self, forKey: .maxPackets)
            ?? TrafficDumpSettings.defaultMaxPackets
        maxDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .maxDuration)
            ?? TrafficDumpSettings.defaultMaxDuration
        filter = try c.decodeIfPresent(TrafficDumpFilter.self, forKey: .filter) ?? TrafficDumpFilter()
        redactHosts = try c.decodeIfPresent(Bool.self, forKey: .redactHosts) ?? true
    }

    // The limits are brought into a range a phone call cannot break: a
    // prefix that fits in a packet, a byte and packet cap that fits in the
    // memory of the extension, and a duration that is a real number of
    // seconds.
    func clamped() -> TrafficDumpSettings {
        var out = self
        out.payloadPrefixBytes = min(max(payloadPrefixBytes, TrafficDumpSettings.minPayloadPrefixBytes),
                                     TrafficDumpSettings.maxPayloadPrefixBytes)
        out.maxBytes = min(max(maxBytes, TrafficDumpSettings.minMaxBytes), TrafficDumpSettings.maxMaxBytes)
        out.maxPackets = min(max(maxPackets, TrafficDumpSettings.minMaxPackets), TrafficDumpSettings.maxMaxPackets)
        if maxDuration.isFinite {
            out.maxDuration = min(max(maxDuration, TrafficDumpSettings.minMaxDuration),
                                  TrafficDumpSettings.maxMaxDuration)
        } else {
            out.maxDuration = TrafficDumpSettings.defaultMaxDuration
        }
        out.filter = filter.normalized()
        return out
    }
}

// MARK: - one recorded packet and one snapshot

struct TrafficDumpPacket: Equatable {
    let seq: UInt64
    let timestamp: TimeInterval
    let process: String?
    let bundleId: String?
    let sourceHost: String?
    let sourceIP: String?
    let sourcePort: UInt16
    let destinationHost: String?
    let destinationIP: String?
    let destinationPort: UInt16
    let transport: TrafficDumpTransport
    let ruleID: String?
    let direction: TrafficDumpDirection
    let bytesOriginal: Int
    let capturedBytes: Int
    // Only when capturePayload is on: at most payloadPrefixBytes of the
    // payload. In header-only mode this is always nil.
    let payloadPrefix: Data?
}

struct TrafficDumpSnapshot: Equatable {
    let settings: TrafficDumpSettings
    let packets: [TrafficDumpPacket]
    let capturedBytes: Int
    let capturedPayloadBytes: Int
    let droppedPackets: Int
    let truncated: Bool
    let stopReason: TrafficDumpStopReason?
    let active: Bool
    let startedAt: TimeInterval
    let endedAt: TimeInterval?
    // The live flow ids the person picked in the active connections table.
    let capturedFlows: [UInt64]
}

// MARK: - the bounded buffer

// Thread safe through one lock. The buffer stops itself when a limit is
// reached: a packet that would cross the byte cap or the packet cap, or one
// that arrives after the duration is over, is counted as dropped and the
// buffer is marked truncated with the reason of the stop. A packet that the
// filter does not want is neither recorded nor counted as dropped.
final class TrafficDumpBuffer {
    private let lock = NSLock()
    private let settings: TrafficDumpSettings
    private var startedAt: TimeInterval
    private var endedAt: TimeInterval?
    private var packets: [TrafficDumpPacket] = []
    private var capturedBytes = 0
    private var capturedPayloadBytes = 0
    private var dropped = 0
    private var truncated = false
    private var stopReason: TrafficDumpStopReason?
    private var active = true
    private var nextSeq: UInt64 = 1
    // Per-connection capture chosen from the active connections table.
    // stoppedFlows wins over capturedFlows and over the global filter; a
    // captured flow is recorded even when the global filter would drop it.
    private var capturedFlowIDs: Set<UInt64> = []
    private var stoppedFlowIDs: Set<UInt64> = []

    init(settings: TrafficDumpSettings, startedAt: TimeInterval = Date().timeIntervalSince1970) {
        self.settings = settings.clamped()
        self.startedAt = startedAt
    }

    // Returns true while the buffer is still capturing. False means the
    // buffer has stopped (by a limit or by hand), and the caller may stop
    // calling until it asks for a new dump.
    @discardableResult
    func record(_ context: TrafficDumpContext,
                direction: TrafficDumpDirection,
                payload: Data,
                now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if now - startedAt >= settings.maxDuration {
            finishLocked(.maxDuration, now: now)
        }
        // A packet the filter does not want is not a dropped packet. An
        // explicit stop on a connection wins over everything; an explicit
        // capture on a connection wins over the global filter.
        if let flowID = context.flowID {
            if stoppedFlowIDs.contains(flowID) { return active }
            if !capturedFlowIDs.contains(flowID), !settings.filter.matches(context) { return active }
        } else if !settings.filter.matches(context) {
            return active
        }
        guard active else {
            dropped += 1
            return false
        }
        let bytes = payload.count
        if packets.count >= settings.maxPackets {
            finishLocked(.maxPackets, now: now)
            dropped += 1
            return false
        }
        if capturedBytes >= settings.maxBytes || capturedBytes + bytes > settings.maxBytes {
            finishLocked(.maxBytes, now: now)
            dropped += 1
            return false
        }
        // Header-only mode never touches the payload: only its length is
        // kept. The prefix is copied only when payload capture was asked for.
        var prefix: Data?
        var captured = 0
        if settings.capturePayload, bytes > 0 {
            let limit = min(settings.payloadPrefixBytes, bytes)
            prefix = Data(payload.prefix(limit))
            captured = limit
        }
        let packet = TrafficDumpPacket(
            seq: nextSeq,
            timestamp: now,
            process: context.process,
            bundleId: context.bundleId,
            sourceHost: context.sourceHost,
            sourceIP: context.sourceIP,
            sourcePort: context.sourcePort,
            destinationHost: context.destinationHost,
            destinationIP: context.destinationIP,
            destinationPort: context.destinationPort,
            transport: context.transport,
            ruleID: context.ruleID,
            direction: direction,
            bytesOriginal: bytes,
            capturedBytes: captured,
            payloadPrefix: prefix
        )
        packets.append(packet)
        nextSeq += 1
        capturedBytes += bytes
        capturedPayloadBytes += captured
        return true
    }

    func stop(now: TimeInterval = Date().timeIntervalSince1970) {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return }
        active = false
        endedAt = now
        if stopReason == nil { stopReason = .stopped }
    }

    // Starts, or resumes, the capture of these connections. A flow that was
    // stopped before is taken out of the stopped set.
    func capture(flows: [UInt64]) {
        lock.lock()
        defer { lock.unlock() }
        for id in flows {
            stoppedFlowIDs.remove(id)
            capturedFlowIDs.insert(id)
        }
    }

    // Stops the capture of these connections. Their packets are not recorded
    // and are not counted as dropped, while the rest of the dump keeps going.
    func stopCapturing(flows: [UInt64]) {
        lock.lock()
        defer { lock.unlock() }
        for id in flows {
            capturedFlowIDs.remove(id)
            stoppedFlowIDs.insert(id)
        }
    }

    func capturedFlows() -> [UInt64] {
        lock.lock()
        defer { lock.unlock() }
        return capturedFlowIDs.sorted()
    }

    // Empties the buffer and starts a new capture with the same settings.
    func reset(now: TimeInterval = Date().timeIntervalSince1970) {
        lock.lock()
        defer { lock.unlock() }
        packets.removeAll()
        capturedBytes = 0
        capturedPayloadBytes = 0
        dropped = 0
        truncated = false
        stopReason = nil
        endedAt = nil
        active = true
        nextSeq = 1
        capturedFlowIDs.removeAll()
        stoppedFlowIDs.removeAll()
        startedAt = now
    }

    func snapshot(now: TimeInterval = Date().timeIntervalSince1970) -> TrafficDumpSnapshot {
        lock.lock()
        defer { lock.unlock() }
        if active, now - startedAt >= settings.maxDuration {
            finishLocked(.maxDuration, now: now)
        }
        return TrafficDumpSnapshot(settings: settings,
                                   packets: packets,
                                   capturedBytes: capturedBytes,
                                   capturedPayloadBytes: capturedPayloadBytes,
                                   droppedPackets: dropped,
                                   truncated: truncated,
                                   stopReason: stopReason,
                                   active: active,
                                   startedAt: startedAt,
                                   endedAt: endedAt,
                                   capturedFlows: capturedFlowIDs.sorted())
    }

    private func finishLocked(_ reason: TrafficDumpStopReason, now: TimeInterval) {
        guard active else { return }
        active = false
        endedAt = now
        stopReason = reason
        if reason != .stopped { truncated = true }
    }
}

// MARK: - classic pcap

// Classic libpcap, little endian, microsecond timestamps, linktype 101
// (LINKTYPE_RAW): every record is a syntactically valid IPv4 packet carrying a
// TCP or UDP header. The source and destination are the real addresses when
// they are IPv4; a host name that has no address is shown as a stable
// documentation address in 192.0.2.0/24 (destination) or 198.51.100.0/24
// (source). The client port of a local flow is not known to the relay, so a
// stable ephemeral port in 49152-65535 is used. Checksums (IPv4, TCP, UDP) are
// computed. Payload bytes are written only when the dump captured a prefix;
// header-only records carry no payload at all. The record's orig_len is the
// original IPv4 length, so a header-only record is marked as a truncated
// capture by Wireshark instead of pretending the payload was empty on the
// wire. IPv6 flows cannot be written as IPv4 and are skipped and counted.
enum TrafficDumpPCAP {
    static let linkTypeRaw: UInt32 = 101
    static let snaplen: UInt32 = 65535
    static let globalHeaderSize = 24
    static let recordHeaderSize = 16

    struct Result: Equatable {
        let data: Data
        let recordCount: Int
        let skippedIPv6: Int
    }

    static func encode(_ snapshot: TrafficDumpSnapshot) -> Result {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(globalHeaderSize + snapshot.packets.count * recordHeaderSize)
        appendLE32(&bytes, 0xA1B2_C3D4)     // magic, written little endian: d4 c3 b2 a1
        appendLE16(&bytes, 2)               // version major
        appendLE16(&bytes, 4)               // version minor
        appendLE32(&bytes, 0)               // thiszone
        appendLE32(&bytes, 0)               // sigfigs
        appendLE32(&bytes, snaplen)
        appendLE32(&bytes, linkTypeRaw)

        var records = 0
        var skippedIPv6 = 0
        // The microseconds of a pcap timestamp are a fraction of a second, not
        // a wait: the number is written down here so no line multiplies a
        // time by a literal next to a cast.
        let microsPerSecond: TimeInterval = 1_000_000
        for packet in snapshot.packets {
            guard let frame = frame(for: packet) else {
                skippedIPv6 += 1
                continue
            }
            let stamp = max(packet.timestamp, 0)
            let seconds = UInt32(min(floor(stamp), Double(UInt32.max)))
            let micros = UInt32(min(max((stamp - floor(stamp)) * microsPerSecond, 0), microsPerSecond - 1))
            let capturedLength = frame.count
            let originalLength = originalLength(for: packet, captured: frame)
            appendLE32(&bytes, seconds)
            appendLE32(&bytes, micros)
            appendLE32(&bytes, UInt32(capturedLength))
            appendLE32(&bytes, UInt32(originalLength))
            bytes.append(contentsOf: frame)
            records += 1
        }
        return Result(data: Data(bytes), recordCount: records, skippedIPv6: skippedIPv6)
    }

    // MARK: the frame

    private static func originalLength(for packet: TrafficDumpPacket, captured frame: [UInt8]) -> Int {
        let headerLength = frame.count - (packet.payloadPrefix?.count ?? 0)
        let remaining = 65535 - headerLength
        let original = headerLength + min(max(packet.bytesOriginal, 0), remaining)
        return max(frame.count, original)
    }

    private static func frame(for packet: TrafficDumpPacket) -> [UInt8]? {
        if isIPv6Literal(packet.destinationIP) || isIPv6Literal(packet.destinationHost)
            || isIPv6Literal(packet.sourceIP) || isIPv6Literal(packet.sourceHost) {
            return nil
        }
        let remote = ipv4Bytes(packet.destinationIP)
            ?? ipv4Bytes(packet.destinationHost)
            ?? placeholderDestination(packet.destinationHost ?? packet.destinationIP ?? "unknown")
        let local = ipv4Bytes(packet.sourceIP)
            ?? ipv4Bytes(packet.sourceHost)
            ?? placeholderSource(packet.process ?? packet.bundleId ?? "local")
        let source = packet.direction == .outbound ? local : remote
        let dest = packet.direction == .outbound ? remote : local

        let flowSeed = "\(packet.process ?? "")|\(packet.bundleId ?? "")|\(packet.destinationHost ?? packet.destinationIP ?? "")|\(packet.destinationPort)"
        let clientPort: UInt16 = packet.sourcePort != 0
            ? packet.sourcePort
            : UInt16(49152 + Int(fnv1a(flowSeed) % 16384))
        let serverPort = packet.destinationPort
        let sourcePort = packet.direction == .outbound ? clientPort : serverPort
        let destinationPort = packet.direction == .outbound ? serverPort : clientPort

        let payload = [UInt8](packet.payloadPrefix ?? Data())
        let transportHeaderLength = packet.transport == .tcp ? 20 : 8
        guard payload.count <= 65535 - 20 - transportHeaderLength else { return nil }
        let protocolNumber: UInt8 = packet.transport == .tcp ? 6 : 17
        let totalLength = 20 + transportHeaderLength + payload.count

        var ip: [UInt8] = [0x45, 0x00]
        appendBE16(&ip, UInt16(totalLength))
        appendBE16(&ip, UInt16(truncatingIfNeeded: packet.seq))
        appendBE16(&ip, 0x4000)             // don't fragment
        ip.append(64)                       // TTL
        ip.append(protocolNumber)
        ip.append(0)
        ip.append(0)                        // checksum, filled below
        ip.append(contentsOf: source)
        ip.append(contentsOf: dest)
        let ipSum = checksum16(ip)
        ip[10] = UInt8(ipSum >> 8)
        ip[11] = UInt8(ipSum & 0xFF)

        var segment: [UInt8] = []
        if packet.transport == .tcp {
            appendBE16(&segment, sourcePort)
            appendBE16(&segment, destinationPort)
            let sequence = UInt32(truncatingIfNeeded: packet.seq &* 1460)
            appendBE32(&segment, sequence)
            appendBE32(&segment, 0)         // acknowledgement
            segment.append(0x50)            // data offset 5 words
            segment.append(0x18)            // PSH + ACK
            appendBE16(&segment, 0xFFFF)    // window
            segment.append(0)
            segment.append(0)               // checksum, filled below
            segment.append(0)
            segment.append(0)               // urgent pointer
            segment.append(contentsOf: payload)
            let sum = transportChecksum(source: source, destination: dest, protocolNumber: 6, segment: segment)
            segment[16] = UInt8(sum >> 8)
            segment[17] = UInt8(sum & 0xFF)
        } else {
            appendBE16(&segment, sourcePort)
            appendBE16(&segment, destinationPort)
            appendBE16(&segment, UInt16(8 + payload.count))
            appendBE16(&segment, 0)         // checksum, filled below
            segment.append(contentsOf: payload)
            var sum = transportChecksum(source: source, destination: dest, protocolNumber: 17, segment: segment)
            if sum == 0 { sum = 0xFFFF }    // zero means "no checksum" for UDP
            segment[6] = UInt8(sum >> 8)
            segment[7] = UInt8(sum & 0xFF)
        }
        return ip + segment
    }

    // MARK: addresses

    private static func ipv4Bytes(_ text: String?) -> [UInt8]? {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        var address = in_addr()
        guard Darwin.inet_pton(AF_INET, raw, &address) == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0.prefix(4)) }
    }

    private static func isIPv6Literal(_ text: String?) -> Bool {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), raw.contains(":") else { return false }
        var buffer = [UInt8](repeating: 0, count: 16)
        let ok = buffer.withUnsafeMutableBytes { rawBuffer -> Int32 in
            guard let base = rawBuffer.baseAddress else { return 0 }
            return Darwin.inet_pton(AF_INET6, raw, base)
        }
        return ok == 1
    }

    private static func fnv1a(_ text: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return hash
    }

    private static func placeholderDestination(_ seed: String) -> [UInt8] {
        return [192, 0, 2, UInt8(fnv1a(seed) % 254 + 1)]
    }

    private static func placeholderSource(_ seed: String) -> [UInt8] {
        return [198, 51, 100, UInt8(fnv1a(seed) % 254 + 1)]
    }

    // MARK: checksums

    private static func checksum16(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var index = 0
        while index < bytes.count {
            let high = UInt32(bytes[index]) << 8
            let low = index + 1 < bytes.count ? UInt32(bytes[index + 1]) : 0
            sum += high | low
            index += 2
        }
        while sum >> 16 != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return ~UInt16(sum & 0xFFFF)
    }

    private static func transportChecksum(source: [UInt8],
                                          destination: [UInt8],
                                          protocolNumber: UInt8,
                                          segment: [UInt8]) -> UInt16 {
        var pseudo: [UInt8] = []
        pseudo.append(contentsOf: source)
        pseudo.append(contentsOf: destination)
        pseudo.append(0)
        pseudo.append(protocolNumber)
        pseudo.append(UInt8(segment.count >> 8))
        pseudo.append(UInt8(segment.count & 0xFF))
        pseudo.append(contentsOf: segment)
        return checksum16(pseudo)
    }

    // MARK: bytes

    private static func appendLE16(_ bytes: inout [UInt8], _ value: UInt16) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8(value >> 8))
    }

    private static func appendLE32(_ bytes: inout [UInt8], _ value: UInt32) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 24) & 0xFF))
    }

    private static func appendBE16(_ bytes: inout [UInt8], _ value: UInt16) {
        bytes.append(UInt8(value >> 8))
        bytes.append(UInt8(value & 0xFF))
    }

    private static func appendBE32(_ bytes: inout [UInt8], _ value: UInt32) {
        bytes.append(UInt8((value >> 24) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8(value & 0xFF))
    }
}

// MARK: - JSONL metadata

// One JSON object per line. The first line is the meta record: it says the
// limits, the counts, and whether the capture was truncated and why. The
// lines after it are the packets. A packet line never carries a payload, not
// even in payload capture mode: only the metadata is exported. When
// redactHosts is on, a host name is replaced by a stable token (host-N) and an
// address by ip-N, so the flows can still be told apart without writing down
// where they went. When it is off the real names and addresses are written.
enum TrafficDumpJSONL {
    static func encode(_ snapshot: TrafficDumpSnapshot) -> Data {
        var lines: [String] = [jsonLine(metaObject(snapshot))]
        var tokens: [String: String] = [:]
        for packet in snapshot.packets {
            lines.append(jsonLine(packetObject(packet, redact: snapshot.settings.redactHosts, tokens: &tokens)))
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private static func metaObject(_ snapshot: TrafficDumpSnapshot) -> [String: Any] {
        return [
            "type": "meta",
            "version": 1,
            "startedAt": snapshot.startedAt,
            "endedAt": snapshot.endedAt ?? NSNull(),
            "capturedPackets": snapshot.packets.count,
            "capturedBytes": snapshot.capturedBytes,
            "capturedPayloadBytes": snapshot.capturedPayloadBytes,
            "droppedPackets": snapshot.droppedPackets,
            "truncated": snapshot.truncated,
            "stopReason": snapshot.stopReason?.rawValue ?? NSNull(),
            "active": snapshot.active,
            "capturePayload": snapshot.settings.capturePayload,
            "payloadPrefixBytes": snapshot.settings.payloadPrefixBytes,
            "redactHosts": snapshot.settings.redactHosts,
            "cap": [
                "maxBytes": snapshot.settings.maxBytes,
                "maxPackets": snapshot.settings.maxPackets,
                "maxDuration": snapshot.settings.maxDuration
            ]
        ]
    }

    private static func packetObject(_ packet: TrafficDumpPacket,
                                     redact: Bool,
                                     tokens: inout [String: String]) -> [String: Any] {
        func host(_ value: String?) -> Any {
            guard redact else { return value ?? NSNull() }
            return token(value, prefix: "host", tokens: &tokens)
        }
        func address(_ value: String?) -> Any {
            guard redact else { return value ?? NSNull() }
            return token(value, prefix: "ip", tokens: &tokens)
        }
        return [
            "type": "packet",
            "seq": Int(packet.seq),
            "timestamp": packet.timestamp,
            "process": packet.process ?? NSNull(),
            "bundleId": packet.bundleId ?? NSNull(),
            "sourceHost": host(packet.sourceHost),
            "sourceIP": address(packet.sourceIP),
            "sourcePort": Int(packet.sourcePort),
            "destinationHost": host(packet.destinationHost),
            "destinationIP": address(packet.destinationIP),
            "destinationPort": Int(packet.destinationPort),
            "transport": packet.transport.rawValue,
            "ruleID": packet.ruleID ?? NSNull(),
            "direction": packet.direction.rawValue,
            "bytesOriginal": packet.bytesOriginal,
            "capturedBytes": packet.capturedBytes,
            "payloadCaptured": packet.payloadPrefix != nil,
            "redacted": redact
        ]
    }

    private static func token(_ value: String?, prefix: String, tokens: inout [String: String]) -> Any {
        guard let value = value, !value.isEmpty else { return NSNull() }
        let key = prefix + ":" + value
        if let existing = tokens[key] { return existing }
        let made = "\(prefix)-\(tokens.count + 1)"
        tokens[key] = made
        return made
    }

    private static func jsonLine(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - export helpers

enum TrafficDumpExport {
    // A dump holds traffic metadata and possibly payload bytes: the file is
    // readable by its owner only.
    static let filePermissions: mode_t = 0o600

    // One chunk of raw export bytes. offset is clamped to the data; a chunk
    // is at most limit bytes and never crosses the end.
    static func chunk(_ data: Data, offset: Int, limit: Int) -> Data {
        let start = min(max(offset, 0), data.count)
        let size = min(max(limit, 1), data.count - start)
        guard size > 0 else { return Data() }
        return data.subdata(in: start..<(start + size))
    }

    // The metadata of a snapshot as a JSON dictionary for the provider answer.
    static func meta(_ snapshot: TrafficDumpSnapshot?) -> [String: Any] {
        guard let snapshot = snapshot else {
            let defaults = TrafficDumpSettings()
            return [
                "active": false,
                "capturedFlows": [NSNumber](),
                "capturePayload": defaults.capturePayload,
                "payloadPrefixBytes": defaults.payloadPrefixBytes,
                "redactHosts": defaults.redactHosts,
                "capturedPackets": 0,
                "capturedBytes": 0,
                "capturedPayloadBytes": 0,
                "droppedPackets": 0,
                "truncated": false,
                "stopReason": NSNull(),
                "startedAt": NSNull(),
                "endedAt": NSNull(),
                "cap": [
                    "maxBytes": defaults.maxBytes,
                    "maxPackets": defaults.maxPackets,
                    "maxDuration": defaults.maxDuration
                ]
            ]
        }
        return [
            "active": snapshot.active,
            "capturedFlows": snapshot.capturedFlows.map { NSNumber(value: $0) },
            "capturePayload": snapshot.settings.capturePayload,
            "payloadPrefixBytes": snapshot.settings.payloadPrefixBytes,
            "redactHosts": snapshot.settings.redactHosts,
            "capturedPackets": snapshot.packets.count,
            "capturedBytes": snapshot.capturedBytes,
            "capturedPayloadBytes": snapshot.capturedPayloadBytes,
            "droppedPackets": snapshot.droppedPackets,
            "truncated": snapshot.truncated,
            "stopReason": snapshot.stopReason?.rawValue ?? NSNull(),
            "startedAt": snapshot.startedAt,
            "endedAt": snapshot.endedAt ?? NSNull(),
            "cap": [
                "maxBytes": snapshot.settings.maxBytes,
                "maxPackets": snapshot.settings.maxPackets,
                "maxDuration": snapshot.settings.maxDuration
            ]
        ]
    }

    // Writes an export chunk by chunk into a temporary file in the same
    // folder. finish() closes it, gives it the owner-only mode and renames it
    // into place, so an existing export is either the old file or the new one
    // and never a half one. cancel() and deinit remove the temporary file and
    // leave the destination as it was.
    final class Writer {
        private let destination: URL
        private let temporary: URL
        private var handle: FileHandle?
        private var closed = false

        init(destination: URL) throws {
            self.destination = destination
            let folder = destination.deletingLastPathComponent()
            self.temporary = folder.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
            guard FileManager.default.createFile(atPath: temporary.path, contents: nil,
                                                 attributes: [.posixPermissions: NSNumber(value: TrafficDumpExport.filePermissions)]) else {
                throw NSError(domain: "TrafficDumpExport", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Could not create the export file"])
            }
            do {
                self.handle = try FileHandle(forWritingTo: temporary)
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                throw error
            }
        }

        func write(_ data: Data) throws {
            guard let handle, !closed else {
                throw NSError(domain: "TrafficDumpExport", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "The export file is closed"])
            }
            try handle.write(contentsOf: data)
        }

        func finish() throws {
            guard let handle, !closed else {
                throw NSError(domain: "TrafficDumpExport", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "The export file is closed"])
            }
            do {
                try handle.synchronize()
                try handle.close()
            } catch {
                self.handle = nil
                self.closed = true
                try? FileManager.default.removeItem(at: temporary)
                throw error
            }
            self.handle = nil
            self.closed = true
            _ = Darwin.chmod(temporary.path, TrafficDumpExport.filePermissions)
            if Darwin.rename(temporary.path, destination.path) != 0 {
                let failure = NSError(domain: "TrafficDumpExport", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: "Could not move the export file into place"])
                try? FileManager.default.removeItem(at: temporary)
                throw failure
            }
            _ = Darwin.chmod(destination.path, TrafficDumpExport.filePermissions)
        }

        func cancel() {
            guard !closed else { return }
            closed = true
            try? handle?.close()
            handle = nil
            try? FileManager.default.removeItem(at: temporary)
        }

        deinit {
            cancel()
        }
    }

    // Writes through a temporary file in the same folder and renames it into
    // place, so an existing export is either the old file or the new one and
    // never a half one. The file is 0600. On any failure the temporary file
    // is removed and the destination is left as it was.
    static func write(_ data: Data, to url: URL) throws {
        let writer = try Writer(destination: url)
        do {
            try writer.write(data)
            try writer.finish()
        } catch {
            writer.cancel()
            throw error
        }
    }
}
