import Foundation

// WP12: the traffic dump as the extension holds it.
//
// The hot path of the relay reads `isCapturing` once and does nothing else
// while it is false: no lock, no allocation. The flag is a plain Bool that is
// written only when a dump starts, stops, is cleared, or reaches its limit.
// When a dump is running, record() passes the flow and the chunk to the
// bounded buffer of the shared core, which applies the filter, the three
// limits and the payload policy.
//
// The messages of the provider channel are answered here as dictionaries:
// startTrafficDump, stopTrafficDump, clearTrafficDump and getTrafficDump.
// getTrafficDump returns metadata only ("meta") or a chunk of the pcap or
// JSONL export as base64 ("pcap" / "jsonl"). A chunk is at most
// TrafficDumpWire.maxChunkBytes raw bytes, so one answer stays well under the
// size the provider channel accepts. The app asks for the next offset until
// done is true.
//
// Nothing here writes a log line: the dump holds traffic metadata and
// possibly payload bytes, and none of it belongs in the log of the machine.
final class TrafficDumpRuntime {
    // Read once on the hot path. No lock and no allocation.
    var isCapturing: Bool = false

    private let lock = NSLock()
    private var buffer: TrafficDumpBuffer?
    // The encoded bytes of the export that is being read in chunks. Encoding
    // the whole capture once and slicing the cached bytes keeps every chunk
    // request from encoding the whole dump again.
    private var exportCache: (format: String, data: Data, ipv6Skipped: Int?)?

    // Starts a new capture, dropping any previous one. Settings with enabled
    // false mean "off": the buffer is released and the flag is cleared. The
    // clamped settings are returned so the app can show what is in force.
    @discardableResult
    func start(_ raw: TrafficDumpSettings) -> TrafficDumpSettings {
        let settings = raw.clamped()
        lock.lock()
        exportCache = nil
        if settings.enabled {
            buffer = TrafficDumpBuffer(settings: settings)
            isCapturing = true
        } else {
            buffer = nil
            isCapturing = false
        }
        lock.unlock()
        return settings
    }

    // Stops capturing and keeps what was captured for the export.
    func stop(now: TimeInterval = Date().timeIntervalSince1970) {
        isCapturing = false
        lock.lock()
        buffer?.stop(now: now)
        exportCache = nil
        lock.unlock()
    }

    // Stops capturing and frees every recorded packet.
    func clear() {
        isCapturing = false
        lock.lock()
        buffer = nil
        exportCache = nil
        lock.unlock()
    }

    func snapshot(now: TimeInterval = Date().timeIntervalSince1970) -> TrafficDumpSnapshot? {
        lock.lock()
        let current = buffer
        lock.unlock()
        guard let result = current?.snapshot(now: now) else { return nil }
        if !result.active { isCapturing = false }
        return result
    }

    // Called only when `isCapturing` is true. When the buffer stops by itself
    // at a limit, the flag is turned off so the hot path goes quiet again.
    func record(_ context: TrafficDumpContext,
                direction: TrafficDumpDirection,
                payload: Data) {
        lock.lock()
        let current = buffer
        lock.unlock()
        guard let current = current else {
            isCapturing = false
            return
        }
        if !current.record(context, direction: direction, payload: payload) {
            isCapturing = false
        }
    }

    // MARK: - provider messages

    func startResponse(_ object: Any?, now: TimeInterval = Date().timeIntervalSince1970) -> [String: Any] {
        guard let object = object, let raw = TrafficDumpWire.decodeSettings(object) else {
            return ["status": "error", "message": "Invalid traffic dump settings"]
        }
        let applied = start(raw)
        var response = TrafficDumpExport.meta(snapshot(now: now))
        response["status"] = "ok"
        response["enabled"] = applied.enabled
        return response
    }

    func stopResponse(now: TimeInterval = Date().timeIntervalSince1970) -> [String: Any] {
        stop(now: now)
        var response = TrafficDumpExport.meta(snapshot(now: now))
        response["status"] = "ok"
        return response
    }

    // The per-connection capture messages of the active connections table.
    // The answer is the same metadata the get message returns, so the app
    // learns the new set of captured flow ids at once. When no dump is
    // running there is no buffer to touch and the answer only says inactive.
    func startFlowsResponse(_ message: [String: Any], now: TimeInterval = Date().timeIntervalSince1970) -> [String: Any] {
        let ids = TrafficDumpWire.decodeFlowIDs(message["flowIds"])
        lock.lock()
        buffer?.capture(flows: ids)
        lock.unlock()
        return flowSelectionResponse(now: now)
    }

    func stopFlowsResponse(_ message: [String: Any], now: TimeInterval = Date().timeIntervalSince1970) -> [String: Any] {
        let ids = TrafficDumpWire.decodeFlowIDs(message["flowIds"])
        lock.lock()
        if let current = buffer {
            current.stopCapturing(flows: ids)
            // The last connection that was being captured stops the dump
            // itself. What was captured stays in the buffer for the export.
            if current.capturedFlows().isEmpty {
                current.stop(now: now)
            }
        }
        lock.unlock()
        return flowSelectionResponse(now: now)
    }

    private func flowSelectionResponse(now: TimeInterval) -> [String: Any] {
        var response = TrafficDumpExport.meta(snapshot(now: now))
        response["status"] = "ok"
        return response
    }

    func clearResponse() -> [String: Any] {
        clear()
        var response = TrafficDumpExport.meta(nil)
        response["status"] = "ok"
        return response
    }

    func getResponse(_ message: [String: Any], now: TimeInterval = Date().timeIntervalSince1970) -> [String: Any] {
        let format = (message["format"] as? String)?.lowercased() ?? TrafficDumpWire.formatPcap
        let current = snapshot(now: now)
        var response = TrafficDumpExport.meta(current)
        response["status"] = "ok"
        response["format"] = format
        if format == TrafficDumpWire.formatMeta { return response }
        guard let snapshot = current else {
            response["offset"] = 0
            response["length"] = 0
            response["totalBytes"] = 0
            response["done"] = true
            response["dataBase64"] = ""
            return response
        }
        let requestedOffset = (message["offset"] as? NSNumber)?.intValue ?? 0
        let requestedLimit = (message["limit"] as? NSNumber)?.intValue ?? TrafficDumpWire.defaultChunkBytes
        // Offset zero starts a new export and asks for a fresh snapshot. The
        // other chunks of the same export read the encoded bytes that were
        // made for the first one.
        lock.lock()
        let cached = requestedOffset > 0 && exportCache?.format == format ? exportCache : nil
        lock.unlock()
        let data: Data
        if let cached {
            data = cached.data
            if let skipped = cached.ipv6Skipped { response["ipv6Skipped"] = skipped }
        } else {
            switch format {
            case TrafficDumpWire.formatPcap:
                let built = TrafficDumpPCAP.encode(snapshot)
                data = built.data
                response["ipv6Skipped"] = built.skippedIPv6
                lock.lock()
                exportCache = (format: format, data: data, ipv6Skipped: built.skippedIPv6)
                lock.unlock()
            case TrafficDumpWire.formatJSONL:
                data = TrafficDumpJSONL.encode(snapshot)
                lock.lock()
                exportCache = (format: format, data: data, ipv6Skipped: nil)
                lock.unlock()
            default:
                return ["status": "error", "message": "Unknown traffic dump format"]
            }
        }
        let offset = min(max(requestedOffset, 0), data.count)
        let limit = min(max(requestedLimit, TrafficDumpWire.minChunkBytes), TrafficDumpWire.maxChunkBytes)
        let piece = TrafficDumpExport.chunk(data, offset: offset, limit: limit)
        response["offset"] = offset
        response["length"] = piece.count
        response["totalBytes"] = data.count
        response["done"] = offset + piece.count >= data.count
        response["dataBase64"] = piece.base64EncodedString()
        return response
    }
}

