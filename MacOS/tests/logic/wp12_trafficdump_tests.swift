// WP12: the traffic dump. Compiled as main.swift by run.sh together with the
// shared core (all of shared/*.swift) and extension/TrafficDumpRuntime.swift.
import Foundation
import Darwin

setvbuf(stdout, nil, _IONBF, 0)

var fails = 0
func t(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("  FAIL \(name)")
    }
}

func ctx(process: String? = "curl",
         bundle: String? = "com.example.curl",
         host: String? = "example.com",
         ip: String? = "93.184.216.34",
         port: UInt16 = 443,
         transport: TrafficDumpTransport = .tcp,
         sourceHost: String? = nil,
         sourceIP: String? = nil,
         sourcePort: UInt16 = 0,
         ruleID: String? = "r1",
         flowID: UInt64? = nil) -> TrafficDumpContext {
    return TrafficDumpContext(process: process, bundleId: bundle,
                              sourceHost: sourceHost, sourceIP: sourceIP, sourcePort: sourcePort,
                              destinationHost: host, destinationIP: ip, destinationPort: port,
                              transport: transport, ruleID: ruleID, flowID: flowID)
}

func source(_ path: String) -> String {
    return (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}

func env(_ name: String) -> String {
    return ProcessInfo.processInfo.environment[name] ?? ""
}

func containsSequence(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
    guard !needle.isEmpty, haystack.count >= needle.count else { return false }
    for i in 0...(haystack.count - needle.count) where Array(haystack[i..<(i + needle.count)]) == needle {
        return true
    }
    return false
}

func le16(_ b: [UInt8], _ o: Int) -> UInt16 {
    return UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
}

func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
    return UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
}

func be16(_ b: [UInt8], _ o: Int) -> UInt16 {
    return (UInt16(b[o]) << 8) | UInt16(b[o + 1])
}

// One's complement sum, not inverted: a buffer that includes a correct
// checksum adds up to 0xFFFF.
func sum16(_ bytes: [UInt8]) -> UInt16 {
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
    return UInt16(sum & 0xFFFF)
}

func transportChecksumValid(_ ip: [UInt8], _ segmentLength: Int) -> Bool {
    let from = Array(ip[12..<16])
    let to = Array(ip[16..<20])
    let segment = Array(ip[20..<(20 + segmentLength)])
    let pseudo: [UInt8] = from + to + [0, ip[9], UInt8(segmentLength >> 8), UInt8(segmentLength & 0xFF)]
    return sum16(pseudo + segment) == 0xFFFF
}

func parseJSON(_ line: Substring) -> [String: Any] {
    return (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]) ?? [:]
}

// ---------------------------------------------------------------- the settings

let defaults = TrafficDumpSettings()
t("the dump is off by default", defaults.enabled == false)
t("the default capture is header only", defaults.capturePayload == false)
t("the default prefix is 128 bytes", defaults.payloadPrefixBytes == 128)
t("the default byte cap is 1 MiB", defaults.maxBytes == 1_048_576)
t("the default packet cap is 1000", defaults.maxPackets == 1000)
t("the default duration is 60 s", defaults.maxDuration == 60)
t("the default redacts hosts", defaults.redactHosts == true)
t("the default filter is open", defaults.filter == TrafficDumpFilter())

let partial = try! JSONDecoder().decode(TrafficDumpSettings.self, from: Data("{}".utf8))
t("missing fields decode to the closed defaults", partial == defaults)

let customText = "{\"enabled\":true,\"capturePayload\":true,\"payloadPrefixBytes\":256,\"maxBytes\":2097152,\"maxPackets\":50,\"maxDuration\":30,\"redactHosts\":false,\"filter\":{\"process\":\"curl\",\"host\":\"*.example.com\",\"port\":\"80,443\",\"transport\":\"tcp\"}}"
let custom = try! JSONDecoder().decode(TrafficDumpSettings.self, from: Data(customText.utf8))
t("settings decode from JSON", custom.enabled && custom.capturePayload && custom.payloadPrefixBytes == 256)
t("settings decode the caps", custom.maxBytes == 2_097_152 && custom.maxPackets == 50 && custom.maxDuration == 30)
t("settings decode the redaction switch", custom.redactHosts == false)
t("settings decode the filter", custom.filter.process == "curl" && custom.filter.host == "*.example.com" && custom.filter.port == "80,443")
t("clamping normalises the transport", custom.clamped().filter.transport == "TCP")
let customEncoded = try! JSONEncoder().encode(custom)
let customBack = try! JSONDecoder().decode(TrafficDumpSettings.self, from: customEncoded)
t("settings round trip through JSON", customBack == custom)

let messy = TrafficDumpSettings(enabled: true, capturePayload: true, payloadPrefixBytes: 100_000,
                                maxBytes: -5, maxPackets: 0, maxDuration: .infinity,
                                filter: TrafficDumpFilter(process: "  curl  ", host: "  ", port: " 443 ",
                                                          transport: "both", source: "", ruleID: " r1 "),
                                redactHosts: false)
let clamped = messy.clamped()
t("prefix clamps to the maximum", clamped.payloadPrefixBytes == TrafficDumpSettings.maxPayloadPrefixBytes)
t("byte cap clamps to the minimum", clamped.maxBytes == TrafficDumpSettings.minMaxBytes)
t("packet cap clamps to the minimum", clamped.maxPackets == TrafficDumpSettings.minMaxPackets)
t("infinite duration falls back to the default", clamped.maxDuration == TrafficDumpSettings.defaultMaxDuration)
t("NaN duration falls back to the default", TrafficDumpSettings(maxDuration: .nan).clamped().maxDuration == 60)
t("filter values are trimmed", clamped.filter.process == "curl" && clamped.filter.port == "443" && clamped.filter.ruleID == "r1")
t("empty filter values become nil", clamped.filter.host == nil && clamped.filter.source == nil)
t("BOTH transport becomes unrestricted", clamped.filter.transport == nil)

let huge = TrafficDumpSettings(payloadPrefixBytes: 0, maxBytes: 99_000_000,
                               maxPackets: 9_000_000, maxDuration: 99_999).clamped()
t("prefix clamps to the minimum", huge.payloadPrefixBytes == TrafficDumpSettings.minPayloadPrefixBytes)
t("byte cap clamps to the maximum", huge.maxBytes == TrafficDumpSettings.maxMaxBytes)
t("packet cap clamps to the maximum", huge.maxPackets == TrafficDumpSettings.maxMaxPackets)
t("duration clamps to the maximum", huge.maxDuration == TrafficDumpSettings.maxMaxDuration)

// ---------------------------------------------------------------- the wire

t("start message name", TrafficDumpWire.startMessage == "startTrafficDump")
t("stop message name", TrafficDumpWire.stopMessage == "stopTrafficDump")
t("get message name", TrafficDumpWire.getMessage == "getTrafficDump")
t("clear message name", TrafficDumpWire.clearMessage == "clearTrafficDump")
t("export formats are named", TrafficDumpWire.formatMeta == "meta" && TrafficDumpWire.formatPcap == "pcap" && TrafficDumpWire.formatJSONL == "jsonl")
t("chunk sizes keep an answer small", TrafficDumpWire.minChunkBytes == 512 && TrafficDumpWire.defaultChunkBytes == 4096 && TrafficDumpWire.maxChunkBytes == 8192)
let encodedSettings = TrafficDumpWire.encodeSettings(custom)
t("settings encode to a dictionary", encodedSettings?["enabled"] as? Bool == true && encodedSettings?["payloadPrefixBytes"] as? Int == 256)
let decodedSettings = encodedSettings.flatMap { TrafficDumpWire.decodeSettings($0) }
t("dictionary decodes back to settings", decodedSettings == custom)
t("invalid settings object is refused", TrafficDumpWire.decodeSettings(["enabled": "not a bool"]) == nil)
t("non object settings are refused", TrafficDumpWire.decodeSettings("nope") == nil)

// ---------------------------------------------------------------- the filter

let openFilter = TrafficDumpFilter()
t("empty filter matches TCP", openFilter.matches(ctx()))
t("empty filter matches UDP", openFilter.matches(ctx(transport: .udp)))

let processFilter = TrafficDumpFilter(process: "curl")
t("process filter matches the process name", processFilter.matches(ctx(process: "curl", bundle: "com.example.curl")))
t("process filter matches the bundle id", processFilter.matches(ctx(process: "other", bundle: "curl")))
t("process filter excludes another app", !processFilter.matches(ctx(process: "wget", bundle: "com.example.wget")))

let prefixFilter = TrafficDumpFilter(process: "Tabbit Browser")
t("process pattern is a prefix at a word boundary", prefixFilter.matches(ctx(process: "Tabbit Browser Helper (Renderer)")))
t("process pattern does not match a longer word", !prefixFilter.matches(ctx(process: "Tabbit BrowserX")))

let globFilter = TrafficDumpFilter(process: "com.tab-*,Firefox")
t("process glob matches a bundle id", globFilter.matches(ctx(process: "tab", bundle: "com.tab-browser.Tabbit")))
t("process list matches a later entry", globFilter.matches(ctx(process: "Firefox", bundle: "org.mozilla.firefox")))

let hostFilter = TrafficDumpFilter(host: "*.example.com")
t("host wildcard matches a subdomain", hostFilter.matches(ctx(host: "api.example.com")))
t("host wildcard matches the apex", hostFilter.matches(ctx(host: "example.com")))
t("host wildcard excludes another domain", !hostFilter.matches(ctx(host: "evil.test")))

let octetFilter = TrafficDumpFilter(host: "93.184.*.*")
t("host octet wildcard matches an address", octetFilter.matches(ctx(host: "example.com", ip: "93.184.216.34")))
t("host octet wildcard excludes another address", !octetFilter.matches(ctx(host: "example.com", ip: "93.185.216.34")))

let cidrFilter = TrafficDumpFilter(host: "10.0.0.0/8")
t("CIDR matches an address in the block", cidrFilter.matches(ctx(host: "intranet", ip: "10.4.5.6")))
t("CIDR excludes an address outside the block", !cidrFilter.matches(ctx(host: "intranet", ip: "11.4.5.6")))

let v6Filter = TrafficDumpFilter(host: "2001:db8:*")
t("IPv6 prefix matches an address", v6Filter.matches(ctx(host: "v6", ip: "2001:db8:1::5")))
t("IPv6 prefix excludes another prefix", !v6Filter.matches(ctx(host: "v6", ip: "2001:db9:1::5")))

let portFilter = TrafficDumpFilter(port: "80,443,8000-8100")
t("port list matches a single port", portFilter.matches(ctx(port: 443)))
t("port range matches its low edge", portFilter.matches(ctx(port: 8000)))
t("port range matches its high edge", portFilter.matches(ctx(port: 8100)))
t("port filter excludes another port", !portFilter.matches(ctx(port: 8443)))

let tcpFilter = TrafficDumpFilter(transport: "tcp")
t("transport filter matches TCP", tcpFilter.matches(ctx(transport: .tcp)))
t("transport filter excludes UDP", !tcpFilter.matches(ctx(transport: .udp)))
t("BOTH matches UDP", TrafficDumpFilter(transport: "BOTH").matches(ctx(transport: .udp)))
t("an unknown transport matches nothing", !TrafficDumpFilter(transport: "SCTP").matches(ctx()))

let sourceFilter = TrafficDumpFilter(source: "10.0.0.5,192.168.1.*")
t("source filter matches a source address", sourceFilter.matches(ctx(sourceIP: "192.168.1.9")))
t("source filter excludes another source", !sourceFilter.matches(ctx(sourceIP: "172.16.0.1")))

let ruleFilter = TrafficDumpFilter(ruleID: "r1,r2")
t("rule id filter matches a listed id", ruleFilter.matches(ctx(ruleID: "r2")))
t("rule id filter needs a rule id", !ruleFilter.matches(ctx(ruleID: nil)))
t("rule id filter excludes another id", !ruleFilter.matches(ctx(ruleID: "r9")))

let combined = TrafficDumpFilter(process: "curl", host: "*.example.com", port: "443", transport: "TCP", ruleID: "r1")
t("combined filter matches when all conditions match", combined.matches(ctx()))
t("combined filter fails when one condition fails", !combined.matches(ctx(port: 80)))

// ---------------------------------------------------------------- the buffer, header only

let headerSettings = TrafficDumpSettings(enabled: true, capturePayload: false,
                                         maxBytes: 1_000_000, maxPackets: 100, maxDuration: 60)
let buffer = TrafficDumpBuffer(settings: headerSettings, startedAt: 1000)
let secret = Data("TOP-SECRET-TOKEN-1234567890".utf8)
t("header-only record is accepted", buffer.record(ctx(), direction: .outbound, payload: secret, now: 1001))
let one = buffer.snapshot(now: 1001)
t("header-only snapshot holds one packet", one.packets.count == 1)
t("bytesOriginal keeps the real length", one.packets.first?.bytesOriginal == secret.count)
t("header-only capturedBytes is zero", one.packets.first?.capturedBytes == 0)
t("header-only payloadPrefix is nil", one.packets.first?.payloadPrefix == nil)
t("captured bytes total is the observed payload", one.capturedBytes == secret.count)
t("captured payload total is zero", one.capturedPayloadBytes == 0)
t("the snapshot is active and not truncated", one.active && !one.truncated && one.stopReason == nil)
t("the first sequence number is one", one.packets.first?.seq == 1)
t("the timestamp is the record time", one.packets.first?.timestamp == 1001)
t("the flow metadata is kept", one.packets.first?.process == "curl" && one.packets.first?.bundleId == "com.example.curl"
    && one.packets.first?.destinationHost == "example.com" && one.packets.first?.destinationIP == "93.184.216.34"
    && one.packets.first?.destinationPort == 443 && one.packets.first?.transport == .tcp
    && one.packets.first?.ruleID == "r1" && one.packets.first?.direction == .outbound)

let headerPcap = TrafficDumpPCAP.encode(one)
let headerPcapBytes = [UInt8](headerPcap.data)
t("header-only pcap has one record", headerPcap.recordCount == 1 && headerPcap.skippedIPv6 == 0)
t("header-only pcap does not contain the payload", !containsSequence(headerPcapBytes, [UInt8](secret)))
let headerJSONL = String(decoding: TrafficDumpJSONL.encode(one), as: UTF8.self)
t("jsonl does not contain payload bytes", !headerJSONL.contains("TOP-SECRET-TOKEN"))
t("jsonl has no payload prefix key", !headerJSONL.contains("\"payloadPrefix\":"))

// ---------------------------------------------------------------- payload capture

let captureSettings = TrafficDumpSettings(enabled: true, capturePayload: true, payloadPrefixBytes: 16,
                                          maxBytes: 1_000_000, maxPackets: 100, maxDuration: 60)
let capBuffer = TrafficDumpBuffer(settings: captureSettings, startedAt: 1000)
let longPayload = Data(("HEADER0123456789" + "TAIL-SECRET-PART").utf8)
t("payload capture records the chunk", capBuffer.record(ctx(), direction: .outbound, payload: longPayload, now: 1001))
let capSnap = capBuffer.snapshot(now: 1001)
t("payload prefix is capped at prefixBytes", capSnap.packets.first?.payloadPrefix == Data("HEADER0123456789".utf8))
t("capturedBytes counts the prefix", capSnap.packets.first?.capturedBytes == 16)
t("captured payload total counts prefixes", capSnap.capturedPayloadBytes == 16)
t("bytesOriginal still counts the whole chunk", capSnap.packets.first?.bytesOriginal == longPayload.count)
let capPcap = TrafficDumpPCAP.encode(capSnap)
let capPcapBytes = [UInt8](capPcap.data)
t("pcap carries the captured prefix", containsSequence(capPcapBytes, Array("HEADER0123456789".utf8)))
t("pcap carries no bytes past the prefix", !containsSequence(capPcapBytes, Array("TAIL-SECRET-PART".utf8)))
let capJSONL = String(decoding: TrafficDumpJSONL.encode(capSnap), as: UTF8.self)
t("jsonl never carries payload even when captured", !capJSONL.contains("HEADER0123456789") && !capJSONL.contains("TAIL-SECRET"))
t("jsonl says a payload prefix was captured without the bytes", capJSONL.contains("\"payloadCaptured\":true") && !capJSONL.contains("\"payloadPrefix\":"))
t("short payload is captured whole", capBuffer.record(ctx(), direction: .inbound, payload: Data("abc".utf8), now: 1002)
    && capBuffer.snapshot(now: 1002).packets.last?.payloadPrefix == Data("abc".utf8)
    && capBuffer.snapshot(now: 1002).packets.last?.capturedBytes == 3)
t("empty payload captures no prefix", capBuffer.record(ctx(), direction: .outbound, payload: Data(), now: 1003)
    && capBuffer.snapshot(now: 1003).packets.last?.payloadPrefix == nil
    && capBuffer.snapshot(now: 1003).packets.last?.capturedBytes == 0)

// ---------------------------------------------------------------- filter in the buffer

let filteredBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true, maxPackets: 10, filter: TrafficDumpFilter(process: "curl", port: "443")), startedAt: 1000)
t("filtered buffer accepts a matching flow", filteredBuffer.record(ctx(), direction: .outbound, payload: Data("a".utf8), now: 1001))
t("filtered buffer ignores another flow", filteredBuffer.record(ctx(process: "wget"), direction: .outbound, payload: Data("bb".utf8), now: 1002))
let filteredSnap = filteredBuffer.snapshot(now: 1002)
t("filter excludes the non matching packet", filteredSnap.packets.count == 1)
t("a filtered out packet is not a dropped packet", filteredSnap.droppedPackets == 0)
t("filtered bytes count only what matched", filteredSnap.capturedBytes == 1)

// ---------------------------------------------------------------- the limits

let packetBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true, maxBytes: 1_000_000, maxPackets: 3, maxDuration: 600), startedAt: 1000)
var packetResults: [Bool] = []
for i in 0..<5 {
    packetResults.append(packetBuffer.record(ctx(), direction: .outbound, payload: Data(repeating: UInt8(i), count: 10), now: Double(1001 + i)))
}
let packetSnap = packetBuffer.snapshot(now: 1010)
t("packet cap keeps exactly maxPackets", packetSnap.packets.count == 3)
t("packet cap marks the dump truncated", packetSnap.truncated)
t("packet cap records the reason", packetSnap.stopReason == .maxPackets)
t("packet cap stops the buffer", packetSnap.active == false)
t("record returns false once stopped", packetResults == [true, true, true, false, false])
t("packet cap counts the refused packets as dropped", packetSnap.droppedPackets == 2)
t("a stopped buffer records nothing more", packetBuffer.record(ctx(), direction: .outbound, payload: Data("x".utf8), now: 1020) == false
    && packetBuffer.snapshot(now: 1020).packets.count == 3)
t("a stopped buffer counts later matching packets as dropped", packetBuffer.snapshot(now: 1020).droppedPackets == 3)
let filteredStopBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true, maxPackets: 1, filter: TrafficDumpFilter(process: "curl")), startedAt: 1000)
_ = filteredStopBuffer.record(ctx(), direction: .outbound, payload: Data("aa".utf8), now: 1001)
_ = filteredStopBuffer.record(ctx(), direction: .outbound, payload: Data("bb".utf8), now: 1002)
t("a stopped buffer ignores a non matching packet", !filteredStopBuffer.record(ctx(process: "wget"), direction: .outbound, payload: Data("y".utf8), now: 1003)
    && filteredStopBuffer.snapshot(now: 1003).droppedPackets == 1)

let byteBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true, maxBytes: 4096, maxPackets: 100, maxDuration: 600), startedAt: 1000)
t("byte cap accepts the first chunk", byteBuffer.record(ctx(), direction: .outbound, payload: Data(repeating: 1, count: 2048), now: 1001))
t("byte cap accepts a chunk that fills it exactly", byteBuffer.record(ctx(), direction: .outbound, payload: Data(repeating: 2, count: 2048), now: 1002))
t("byte cap refuses a chunk over the cap", byteBuffer.record(ctx(), direction: .outbound, payload: Data(repeating: 3, count: 1), now: 1003) == false)
let byteSnap = byteBuffer.snapshot(now: 1003)
t("byte cap keeps the packets within the cap", byteSnap.packets.count == 2 && byteSnap.capturedBytes == 4096)
t("byte cap marks the dump truncated", byteSnap.truncated && byteSnap.stopReason == .maxBytes && !byteSnap.active)
t("byte cap counts the refused packet", byteSnap.droppedPackets == 1)

let bigChunkBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true, maxBytes: 4096, maxPackets: 100, maxDuration: 600), startedAt: 1000)
t("a single chunk over the cap is refused", bigChunkBuffer.record(ctx(), direction: .outbound, payload: Data(repeating: 9, count: 5000), now: 1001) == false)
let bigChunkSnap = bigChunkBuffer.snapshot(now: 1001)
t("a refused single chunk leaves no packet", bigChunkSnap.packets.isEmpty && bigChunkSnap.capturedBytes == 0)
t("a refused single chunk is marked truncated and dropped", bigChunkSnap.truncated && bigChunkSnap.stopReason == .maxBytes && bigChunkSnap.droppedPackets == 1)

let durationBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true, maxBytes: 1_000_000, maxPackets: 100, maxDuration: 5), startedAt: 1000)
t("duration accepts a packet before the limit", durationBuffer.record(ctx(), direction: .outbound, payload: Data("a".utf8), now: 1004.9))
t("duration refuses a packet at the limit", durationBuffer.record(ctx(), direction: .outbound, payload: Data("bb".utf8), now: 1005) == false)
let durationSnap = durationBuffer.snapshot(now: 1005)
t("duration stop records the reason and truncation", durationSnap.stopReason == .maxDuration && durationSnap.truncated && !durationSnap.active)
t("duration keeps the earlier packet", durationSnap.packets.count == 1 && durationSnap.capturedBytes == 1)
t("duration counts the refused packet as dropped", durationSnap.droppedPackets == 1)
t("duration endedAt is the stop time", durationSnap.endedAt == 1005)

let quietBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true, maxBytes: 4096, maxPackets: 10, maxDuration: 5), startedAt: 1000)
let quietBefore = quietBuffer.snapshot(now: 1004)
t("snapshot before the duration is still active", quietBefore.active && !quietBefore.truncated)
let quietAfter = quietBuffer.snapshot(now: 1006)
t("snapshot after the duration stops by itself", !quietAfter.active && quietAfter.truncated && quietAfter.stopReason == .maxDuration)
t("an expired buffer counts no dropped packets by itself", quietAfter.droppedPackets == 0)

// ---------------------------------------------------------------- stop and reset

let stopBuffer = TrafficDumpBuffer(settings: headerSettings, startedAt: 1000)
_ = stopBuffer.record(ctx(), direction: .outbound, payload: Data("keep".utf8), now: 1001)
stopBuffer.stop(now: 1002)
let stopSnap = stopBuffer.snapshot(now: 1003)
t("manual stop is not truncation", !stopSnap.active && !stopSnap.truncated && stopSnap.stopReason == .stopped)
t("manual stop keeps the captured packets", stopSnap.packets.count == 1 && stopSnap.endedAt == 1002)
t("manual stop counts nothing dropped", stopSnap.droppedPackets == 0)
stopBuffer.stop(now: 1004)
t("a second stop keeps the first reason and time", stopBuffer.snapshot(now: 1005).stopReason == .stopped && stopBuffer.snapshot(now: 1005).endedAt == 1002)

stopBuffer.reset(now: 2000)
let resetSnap = stopBuffer.snapshot(now: 2001)
t("reset clears the packets and counters", resetSnap.packets.isEmpty && resetSnap.capturedBytes == 0 && resetSnap.capturedPayloadBytes == 0
    && resetSnap.droppedPackets == 0 && !resetSnap.truncated && resetSnap.stopReason == nil)
t("reset starts a new active capture", resetSnap.active && resetSnap.startedAt == 2000 && resetSnap.endedAt == nil)
t("reset lets packets be recorded again", stopBuffer.record(ctx(), direction: .outbound, payload: Data("z".utf8), now: 2002)
    && stopBuffer.snapshot(now: 2002).packets.first?.seq == 1)

// ---------------------------------------------------------------- threads

let threadBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true, maxBytes: 4_000_000, maxPackets: 100_000, maxDuration: 600), startedAt: 1000)
let threadCount = 8
let perThread = 50
DispatchQueue.concurrentPerform(iterations: threadCount) { worker in
    for i in 0..<perThread {
        _ = threadBuffer.record(ctx(process: "p\(worker)"), direction: .outbound,
                                payload: Data(repeating: UInt8(worker), count: 10), now: 1001 + Double(i))
    }
}
let threadSnap = threadBuffer.snapshot(now: 1010)
t("concurrent records all land", threadSnap.packets.count == threadCount * perThread)
t("concurrent bytes add up", threadSnap.capturedBytes == threadCount * perThread * 10)
t("concurrent sequence numbers are unique", Set(threadSnap.packets.map { $0.seq }).count == threadCount * perThread)
t("concurrent sequence numbers run from one to n", threadSnap.packets.map { $0.seq } == (1...UInt64(threadCount * perThread)).map { $0 })

// ---------------------------------------------------------------- the extension runtime

let runtime = TrafficDumpRuntime()
t("the runtime starts off", runtime.isCapturing == false)
let offApplied = runtime.start(TrafficDumpSettings(enabled: false))
t("starting with enabled false stays off", offApplied.enabled == false && runtime.isCapturing == false && runtime.snapshot() == nil)
let onApplied = runtime.start(TrafficDumpSettings(enabled: true, capturePayload: false, maxBytes: 100_000, maxPackets: 2, maxDuration: 600))
t("starting with enabled true captures", onApplied.enabled && runtime.isCapturing)
runtime.record(ctx(), direction: .outbound, payload: Data("aaa".utf8))
runtime.record(ctx(), direction: .inbound, payload: Data("bbb".utf8))
t("the runtime records both directions", runtime.snapshot()?.packets.count == 2)
runtime.record(ctx(), direction: .outbound, payload: Data("ccc".utf8))
t("the runtime turns its flag off at a limit", runtime.isCapturing == false)
let runtimeSnap = runtime.snapshot()
t("the runtime snapshot shows the limit", runtimeSnap?.stopReason == .maxPackets && runtimeSnap?.truncated == true && runtimeSnap?.packets.count == 2)
runtime.stop()
t("runtime stop keeps the capture for export", runtime.snapshot()?.packets.count == 2)

let badStart = runtime.startResponse(["enabled": "nope"])
t("runtime start refuses invalid settings", badStart["status"] as? String == "error")
let freshRuntime = TrafficDumpRuntime()
let startAnswer = freshRuntime.startResponse(TrafficDumpWire.encodeSettings(TrafficDumpSettings(enabled: true, maxPackets: 5)))
t("runtime start answer says ok and active", startAnswer["status"] as? String == "ok" && startAnswer["active"] as? Bool == true
    && (startAnswer["capturedPackets"] as? NSNumber)?.intValue == 0)
freshRuntime.record(ctx(), direction: .outbound, payload: Data("hello".utf8))
freshRuntime.stop()
let metaAnswer = freshRuntime.getResponse(["format": TrafficDumpWire.formatMeta])
t("runtime meta answer has the counts", (metaAnswer["capturedPackets"] as? NSNumber)?.intValue == 1
    && (metaAnswer["capturedBytes"] as? NSNumber)?.intValue == 5 && metaAnswer["active"] as? Bool == false)
t("runtime meta answer has no export data", metaAnswer["dataBase64"] == nil)
let fullPcapAnswer = freshRuntime.getResponse(["format": TrafficDumpWire.formatPcap, "offset": 0, "limit": 8192])
let fullPcapData = Data(base64Encoded: fullPcapAnswer["dataBase64"] as? String ?? "") ?? Data()
t("runtime pcap answer is one chunk of the pcap", fullPcapAnswer["status"] as? String == "ok" && fullPcapAnswer["done"] as? Bool == true
    && fullPcapData.count == (fullPcapAnswer["totalBytes"] as? NSNumber)?.intValue && fullPcapData.count == 24 + 16 + 40)
let chunkRuntime = TrafficDumpRuntime()
_ = chunkRuntime.start(TrafficDumpSettings(enabled: true, capturePayload: true, payloadPrefixBytes: 64,
                                           maxBytes: 1_000_000, maxPackets: 20, maxDuration: 600))
for i in 0..<10 {
    chunkRuntime.record(ctx(port: UInt16(8000 + i)), direction: .outbound, payload: Data(repeating: 0x55, count: 100))
}
chunkRuntime.stop()
let chunkFullAnswer = chunkRuntime.getResponse(["format": TrafficDumpWire.formatPcap, "offset": 0, "limit": 8192])
let chunkFullData = Data(base64Encoded: chunkFullAnswer["dataBase64"] as? String ?? "") ?? Data()
t("runtime chunk test export is bigger than one chunk", chunkFullData.count > TrafficDumpWire.minChunkBytes
    && chunkFullAnswer["done"] as? Bool == true)
let firstChunkAnswer = chunkRuntime.getResponse(["format": TrafficDumpWire.formatPcap, "offset": 0, "limit": 32])
let firstChunkData = Data(base64Encoded: firstChunkAnswer["dataBase64"] as? String ?? "") ?? Data()
t("runtime chunk limit is clamped to the minimum", firstChunkData.count == TrafficDumpWire.minChunkBytes
    && firstChunkAnswer["done"] as? Bool == false)
let secondChunkAnswer = chunkRuntime.getResponse(["format": TrafficDumpWire.formatPcap, "offset": 512, "limit": 999_999])
let secondChunkData = Data(base64Encoded: secondChunkAnswer["dataBase64"] as? String ?? "") ?? Data()
t("runtime second chunk finishes the pcap", secondChunkAnswer["done"] as? Bool == true
    && firstChunkData + secondChunkData == chunkFullData)
t("runtime chunk limit is capped at maxChunkBytes", secondChunkData.count <= TrafficDumpWire.maxChunkBytes)
let pastEndAnswer = chunkRuntime.getResponse(["format": TrafficDumpWire.formatPcap, "offset": 999_999, "limit": 4096])
t("runtime chunk past the end is empty and done", pastEndAnswer["done"] as? Bool == true
    && (pastEndAnswer["length"] as? NSNumber)?.intValue == 0 && pastEndAnswer["dataBase64"] as? String == "")
let jsonlAnswer = freshRuntime.getResponse(["format": TrafficDumpWire.formatJSONL, "offset": 0, "limit": 8192])
let jsonlAnswerText = String(decoding: Data(base64Encoded: jsonlAnswer["dataBase64"] as? String ?? "") ?? Data(), as: UTF8.self)
t("runtime jsonl answer is the jsonl text", jsonlAnswer["done"] as? Bool == true && jsonlAnswerText.contains("\"type\":\"packet\""))
let badFormatAnswer = freshRuntime.getResponse(["format": "xml"])
t("runtime unknown format is refused", badFormatAnswer["status"] as? String == "error")
let clearAnswer = freshRuntime.clearResponse()
t("runtime clear answer frees the capture", clearAnswer["status"] as? String == "ok"
    && (clearAnswer["capturedPackets"] as? NSNumber)?.intValue == 0 && freshRuntime.snapshot() == nil)
let emptyPcap = freshRuntime.getResponse(["format": TrafficDumpWire.formatPcap])
t("runtime export with no dump is empty and done", emptyPcap["done"] as? Bool == true && (emptyPcap["totalBytes"] as? NSNumber)?.intValue == 0)

// ---------------------------------------------------------------- per-connection capture

t("start flow message name", TrafficDumpWire.startFlowMessage == "startTrafficDumpFlow")
t("stop flow message name", TrafficDumpWire.stopFlowMessage == "stopTrafficDumpFlow")
t("flow ids decode from numbers", TrafficDumpWire.decodeFlowIDs([NSNumber(value: 3), NSNumber(value: 9)]) == [3, 9])
t("malformed flow ids decode empty", TrafficDumpWire.decodeFlowIDs("nope").isEmpty && TrafficDumpWire.decodeFlowIDs(nil).isEmpty)
t("a context keeps its flow id", ctx(flowID: 7).flowID == 7 && ctx().flowID == nil)

// The global filter excludes curl, but an explicitly captured flow is
// recorded through it and an explicitly stopped flow is excluded even when
// the filter would match it.
let flowBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true,
                                                                  filter: TrafficDumpFilter(process: "wget")),
                                   startedAt: 1000)
t("a flow excluded by the filter is not recorded",
  flowBuffer.record(ctx(process: "curl", flowID: 7), direction: .outbound, payload: Data("a".utf8), now: 1001)
    && flowBuffer.snapshot(now: 1001).packets.isEmpty)
flowBuffer.capture(flows: [7])
t("an explicitly captured flow is recorded through the filter",
  flowBuffer.record(ctx(process: "curl", flowID: 7), direction: .outbound, payload: Data("b".utf8), now: 1002)
    && flowBuffer.snapshot(now: 1002).packets.count == 1)
t("the snapshot lists the captured flows", flowBuffer.snapshot(now: 1002).capturedFlows == [7])
flowBuffer.stopCapturing(flows: [7])
t("stopping a flow clears it from the captured list", flowBuffer.snapshot(now: 1003).capturedFlows.isEmpty)
t("a stopped flow is not recorded",
  flowBuffer.record(ctx(process: "curl", flowID: 7), direction: .outbound, payload: Data("c".utf8), now: 1003)
    && flowBuffer.snapshot(now: 1003).packets.count == 1)
t("a stopped flow is not counted as dropped", flowBuffer.snapshot(now: 1003).droppedPackets == 0)
t("the global filter keeps recording other flows while a flow is stopped",
  flowBuffer.record(ctx(process: "wget", flowID: 8), direction: .outbound, payload: Data("d".utf8), now: 1004)
    && flowBuffer.snapshot(now: 1004).packets.count == 2)
flowBuffer.capture(flows: [7])
t("capturing a stopped flow again resumes it",
  flowBuffer.record(ctx(process: "curl", flowID: 7), direction: .outbound, payload: Data("e".utf8), now: 1005)
    && flowBuffer.snapshot(now: 1005).packets.count == 3
    && flowBuffer.snapshot(now: 1005).capturedFlows == [7])

let flowRuntime = TrafficDumpRuntime()
_ = flowRuntime.start(TrafficDumpSettings(enabled: true, maxPackets: 10,
                                          filter: TrafficDumpFilter(process: "wget")))
let flowStartAnswer = flowRuntime.startFlowsResponse(["flowIds": [NSNumber(value: 11)]])
t("runtime start flow answer says ok and active",
  flowStartAnswer["status"] as? String == "ok" && flowStartAnswer["active"] as? Bool == true)
t("runtime start flow answer lists the captured flow",
  (flowStartAnswer["capturedFlows"] as? [NSNumber])?.map { $0.uint64Value } == [11])
flowRuntime.record(ctx(process: "curl", flowID: 11), direction: .outbound, payload: Data("xyz".utf8))
t("runtime records an explicitly captured flow despite the filter", flowRuntime.snapshot()?.packets.count == 1)
let flowMeta = flowRuntime.getResponse(["format": TrafficDumpWire.formatMeta])
t("runtime metadata lists the captured flows",
  (flowMeta["capturedFlows"] as? [NSNumber])?.map { $0.uint64Value } == [11])
let flowStopAnswer = flowRuntime.stopFlowsResponse(["flowIds": [NSNumber(value: 11)]])
t("runtime stop flow answer clears the captured flow",
  flowStopAnswer["status"] as? String == "ok"
    && ((flowStopAnswer["capturedFlows"] as? [NSNumber])?.isEmpty ?? false))
flowRuntime.record(ctx(process: "curl", flowID: 11), direction: .outbound, payload: Data("abc".utf8))
t("runtime stops recording a stopped flow", flowRuntime.snapshot()?.packets.count == 1)
let flowBad = flowRuntime.startFlowsResponse(["flowIds": "bad"])
t("malformed flow ids are harmless",
  flowBad["status"] as? String == "ok" && ((flowBad["capturedFlows"] as? [NSNumber])?.isEmpty ?? false))
t("the empty metadata lists no captured flow",
  ((freshRuntime.getResponse(["format": TrafficDumpWire.formatMeta])["capturedFlows"] as? [NSNumber])?.isEmpty ?? false))

let lastRuntime = TrafficDumpRuntime()
_ = lastRuntime.start(TrafficDumpSettings(enabled: true, maxPackets: 10,
                                          filter: TrafficDumpFilter(process: "wget")))
_ = lastRuntime.startFlowsResponse(["flowIds": [NSNumber(value: 21), NSNumber(value: 22)]])
_ = lastRuntime.record(ctx(process: "curl", flowID: 21), direction: .outbound, payload: Data("aa".utf8))
let stopOne = lastRuntime.stopFlowsResponse(["flowIds": [NSNumber(value: 21)]])
t("stopping one of two captured flows keeps the dump running",
  stopOne["active"] as? Bool == true
    && (stopOne["capturedFlows"] as? [NSNumber])?.map { $0.uint64Value } == [22])
let stopLast = lastRuntime.stopFlowsResponse(["flowIds": [NSNumber(value: 22)]])
t("stopping the last captured flow stops the dump",
  stopLast["active"] as? Bool == false
    && ((stopLast["capturedFlows"] as? [NSNumber])?.isEmpty ?? false))
t("the stopped dump keeps its captured data for export",
  lastRuntime.snapshot()?.packets.count == 1 && lastRuntime.snapshot()?.stopReason == .stopped)

// ---------------------------------------------------------------- the pcap bytes

let pcapSettings = TrafficDumpSettings(enabled: true, capturePayload: false,
                                       maxBytes: 1_000_000, maxPackets: 100, maxDuration: 600, redactHosts: false)
let pcapBuffer = TrafficDumpBuffer(settings: pcapSettings, startedAt: 1000)
_ = pcapBuffer.record(ctx(process: "curl", bundle: "com.example.curl", host: "example.com", ip: "93.184.216.34",
                          port: 443, transport: .tcp, ruleID: "r1"),
                      direction: .outbound, payload: Data(repeating: 0x41, count: 1000), now: 1000.25)
_ = pcapBuffer.record(ctx(process: "curl", bundle: "com.example.curl", host: "example.com", ip: "93.184.216.34",
                          port: 443, transport: .tcp, ruleID: "r1"),
                      direction: .inbound, payload: Data(repeating: 0x42, count: 500), now: 1000.75)
_ = pcapBuffer.record(ctx(process: "dns", bundle: "com.example.dns", host: "dns.example", ip: nil,
                          port: 53, transport: .udp, sourceHost: "10.0.0.5", sourceIP: "10.0.0.5", ruleID: nil),
                      direction: .outbound, payload: Data(repeating: 0x43, count: 60), now: 1001.0)
_ = pcapBuffer.record(ctx(process: "v6", bundle: "com.example.v6", host: "v6.example", ip: "2001:db8::1",
                          port: 443, transport: .tcp, ruleID: nil),
                      direction: .outbound, payload: Data(repeating: 0x44, count: 10), now: 1001.5)
let pcapSnap = pcapBuffer.snapshot(now: 1002)
let built = TrafficDumpPCAP.encode(pcapSnap)
let px = [UInt8](built.data)
t("pcap keeps the IPv4 records and skips the IPv6 one", built.recordCount == 3 && built.skippedIPv6 == 1)
t("pcap global header is 24 bytes and records follow", px.count == 24 + 16 + 40 + 16 + 40 + 16 + 28)
t("pcap magic is classic little endian", Array(px[0..<4]) == [0xd4, 0xc3, 0xb2, 0xa1])
t("pcap version is 2.4", le16(px, 4) == 2 && le16(px, 6) == 4)
t("pcap thiszone and sigfigs are zero", le32(px, 8) == 0 && le32(px, 12) == 0)
t("pcap snaplen is 65535", le32(px, 16) == 65_535)
t("pcap linktype is LINKTYPE_RAW 101", le32(px, 20) == 101)

// record 1: outbound TCP, header only, real IPv4 destination
let r1 = 24
t("record 1 timestamp in seconds and microseconds", le32(px, r1) == 1000 && le32(px, r1 + 4) == 250_000)
let incl1 = Int(le32(px, r1 + 8))
let orig1 = Int(le32(px, r1 + 12))
t("record 1 captured length is IPv4 plus TCP", incl1 == 40)
t("record 1 original length keeps the real payload size", orig1 == 40 + 1000)
let f1 = r1 + 16
let ip1 = Array(px[f1..<(f1 + incl1)])
t("record 1 IPv4 version and header length", ip1[0] == 0x45)
t("record 1 IPv4 total length is the header only", Int(be16(ip1, 2)) == 40)
t("record 1 IPv4 protocol is TCP", ip1[9] == 6)
t("record 1 IPv4 header checksum is valid", sum16(Array(ip1[0..<20])) == 0xFFFF)
t("record 1 source is a documentation placeholder", ip1[12] == 198 && ip1[13] == 51 && ip1[14] == 100)
t("record 1 destination is the real IPv4", Array(ip1[16..<20]) == [93, 184, 216, 34])
let clientPort1 = be16(ip1, 20)
t("record 1 TCP source port is a derived ephemeral port", clientPort1 >= 49152)
t("record 1 TCP destination port is the real port", be16(ip1, 22) == 443)
t("record 1 TCP data offset is five words", (ip1[32] >> 4) == 5)
t("record 1 TCP flags have PSH and ACK", ip1[33] == 0x18)
t("record 1 TCP header checksum is valid", transportChecksumValid(ip1, incl1 - 20))

// record 2: inbound TCP of the same flow
let r2 = f1 + incl1
let incl2 = Int(le32(px, r2 + 8))
let orig2 = Int(le32(px, r2 + 12))
t("record 2 timestamp in seconds and microseconds", le32(px, r2) == 1000 && le32(px, r2 + 4) == 750_000)
t("record 2 inbound lengths are headers and the real payload", incl2 == 40 && orig2 == 40 + 500)
let f2 = r2 + 16
let ip2 = Array(px[f2..<(f2 + incl2)])
t("record 2 swaps the addresses", Array(ip2[12..<16]) == [93, 184, 216, 34] && ip2[16] == 198 && ip2[17] == 51 && ip2[18] == 100)
t("record 2 server port becomes the source port", be16(ip2, 20) == 443)
t("record 2 client port becomes the destination port", be16(ip2, 22) == clientPort1)
t("record 2 IPv4 header checksum is valid", sum16(Array(ip2[0..<20])) == 0xFFFF)
t("record 2 TCP header checksum is valid", transportChecksumValid(ip2, incl2 - 20))

// record 3: UDP with a host name only and a real source address
let r3 = f2 + incl2
let incl3 = Int(le32(px, r3 + 8))
let orig3 = Int(le32(px, r3 + 12))
t("record 3 UDP header-only lengths", incl3 == 28 && orig3 == 28 + 60)
let f3 = r3 + 16
let ip3 = Array(px[f3..<(f3 + incl3)])
t("record 3 IPv4 protocol is UDP", ip3[9] == 17)
t("record 3 source address is the real source", Array(ip3[12..<16]) == [10, 0, 0, 5])
t("record 3 destination host maps to a stable placeholder", ip3[16] == 192 && ip3[17] == 0 && ip3[18] == 2 && ip3[19] >= 1)
t("record 3 UDP ports are derived client and real 53", be16(ip3, 20) >= 49152 && be16(ip3, 22) == 53)
t("record 3 UDP length is eight bytes with no payload", be16(ip3, 24) == 8)
t("record 3 IPv4 header checksum is valid", sum16(Array(ip3[0..<20])) == 0xFFFF)
t("record 3 UDP checksum is valid", transportChecksumValid(ip3, incl3 - 20))
t("pcap ends exactly after the third record", f3 + incl3 == px.count)

// the placeholder of the same host is the same on a second packet
let stableBuffer = TrafficDumpBuffer(settings: pcapSettings, startedAt: 1000)
_ = stableBuffer.record(ctx(host: "stable.example", ip: nil, port: 80, transport: .udp), direction: .outbound, payload: Data("a".utf8), now: 1000)
_ = stableBuffer.record(ctx(host: "stable.example", ip: nil, port: 80, transport: .udp), direction: .outbound, payload: Data("b".utf8), now: 1001)
let stableBytes = [UInt8](TrafficDumpPCAP.encode(stableBuffer.snapshot(now: 1001)).data)
let stableFirstIncl = Int(le32(stableBytes, 24 + 8))
let stableSecond = 24 + 16 + stableFirstIncl
let stableSecondIncl = Int(le32(stableBytes, stableSecond + 8))
t("a host name maps to the same placeholder in every record",
    Array(stableBytes[(24 + 16 + 16)..<(24 + 16 + 20)]) == Array(stableBytes[(stableSecond + 16 + 16)..<(stableSecond + 16 + 20)])
    && stableSecondIncl == stableFirstIncl && stableSecond + 16 + stableSecondIncl == stableBytes.count)

// payload capture in pcap: captured prefix only, valid checksums, lengths
let payloadSettings = TrafficDumpSettings(enabled: true, capturePayload: true, payloadPrefixBytes: 16,
                                          maxBytes: 100_000, maxPackets: 10, maxDuration: 600, redactHosts: false)
let payloadBuffer = TrafficDumpBuffer(settings: payloadSettings, startedAt: 1000)
let pcapPayload = Data(("GET /0123456789ABCDEF-TAIL").utf8)
_ = payloadBuffer.record(ctx(host: "example.com", ip: "93.184.216.34", port: 80, transport: .tcp),
                         direction: .outbound, payload: pcapPayload, now: 1002)
_ = payloadBuffer.record(ctx(host: "example.com", ip: "93.184.216.34", port: 53, transport: .udp),
                         direction: .outbound, payload: pcapPayload, now: 1003)
let payloadPcap = [UInt8](TrafficDumpPCAP.encode(payloadBuffer.snapshot(now: 1003)).data)
let payloadIncl1 = Int(le32(payloadPcap, 24 + 8))
let payloadOrig1 = Int(le32(payloadPcap, 24 + 12))
t("payload pcap captured length is headers plus the prefix", payloadIncl1 == 40 + 16)
t("payload pcap original length is the whole chunk", payloadOrig1 == 40 + pcapPayload.count)
let payloadIp1 = Array(payloadPcap[(24 + 16)..<(24 + 16 + payloadIncl1)])
t("payload pcap IPv4 total length matches the captured frame", Int(be16(payloadIp1, 2)) == payloadIncl1)
t("payload pcap TCP checksum covers the prefix", transportChecksumValid(payloadIp1, payloadIncl1 - 20))
t("payload pcap writes only the prefix bytes", Array(payloadIp1[40...]) == Array(pcapPayload.prefix(16))
    && !containsSequence(payloadIp1, Array("TAIL".utf8)))
let payloadSecond = 24 + 16 + payloadIncl1
let payloadIncl2 = Int(le32(payloadPcap, payloadSecond + 8))
let payloadIp2 = Array(payloadPcap[(payloadSecond + 16)..<(payloadSecond + 16 + payloadIncl2)])
t("payload pcap UDP length includes the prefix", payloadIncl2 == 28 + 16 && be16(payloadIp2, 24) == 8 + 16)
t("payload pcap UDP checksum covers the prefix", transportChecksumValid(payloadIp2, payloadIncl2 - 20))
t("payload pcap UDP captured bytes are the prefix", Array(payloadIp2[28...]) == Array(pcapPayload.prefix(16)))

// ---------------------------------------------------------------- the jsonl bytes

let jsonlText = String(decoding: TrafficDumpJSONL.encode(pcapSnap), as: UTF8.self)
t("jsonl ends with a newline", jsonlText.hasSuffix("\n"))
let jsonlLines = jsonlText.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.isEmpty }
t("jsonl has one meta line and one line per packet", jsonlLines.count == 5)
let jsonlMeta = parseJSON(jsonlLines[0])
t("jsonl meta is marked", jsonlMeta["type"] as? String == "meta")
t("jsonl meta has the counts", (jsonlMeta["capturedPackets"] as? Int) == 4 && (jsonlMeta["capturedBytes"] as? Int) == 1570
    && (jsonlMeta["capturedPayloadBytes"] as? Int) == 0 && (jsonlMeta["droppedPackets"] as? Int) == 0)
t("jsonl meta says not truncated", jsonlMeta["truncated"] as? Bool == false && jsonlMeta["active"] as? Bool == true)
t("jsonl meta carries the caps", (jsonlMeta["cap"] as? [String: Any])?["maxBytes"] as? Int == 1_000_000
    && (jsonlMeta["cap"] as? [String: Any])?["maxPackets"] as? Int == 100
    && (jsonlMeta["cap"] as? [String: Any])?["maxDuration"] as? Int == 600)
t("jsonl meta says payload capture and redaction state", jsonlMeta["capturePayload"] as? Bool == false
    && jsonlMeta["redactHosts"] as? Bool == false)
let jp1 = parseJSON(jsonlLines[1])
t("jsonl packet line is marked", jp1["type"] as? String == "packet")
t("jsonl packet has the flow metadata", jp1["process"] as? String == "curl" && jp1["bundleId"] as? String == "com.example.curl"
    && jp1["destinationHost"] as? String == "example.com" && jp1["destinationIP"] as? String == "93.184.216.34"
    && (jp1["destinationPort"] as? Int) == 443 && jp1["transport"] as? String == "TCP"
    && jp1["direction"] as? String == "outbound" && jp1["ruleID"] as? String == "r1")
t("jsonl packet has the lengths and no payload", (jp1["bytesOriginal"] as? Int) == 1000 && (jp1["capturedBytes"] as? Int) == 0
    && jp1["payloadCaptured"] as? Bool == false && jp1["payloadPrefix"] == nil && jp1["payload"] == nil)
t("jsonl packet keeps the sequence and timestamp", (jp1["seq"] as? Int) == 1 && (jp1["timestamp"] as? Double) == 1000.25)
let jp2 = parseJSON(jsonlLines[2])
t("jsonl second packet is the inbound direction", jp2["direction"] as? String == "inbound" && (jp2["bytesOriginal"] as? Int) == 500)
let jp4 = parseJSON(jsonlLines[4])
t("jsonl records the IPv6 flow that pcap skipped", jp4["destinationIP"] as? String == "2001:db8::1" && jp4["process"] as? String == "v6")
t("unredacted jsonl keeps the real host names and addresses", jsonlText.contains("example.com") && jsonlText.contains("93.184.216.34"))

// escaping
let weirdProcess = "quote\" back\\slash\nnewline\ttab"
let weirdHost = "host \"quoted\" \\ test"
let escapeBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true, maxBytes: 100_000, maxPackets: 10, maxDuration: 600, redactHosts: false), startedAt: 1000)
_ = escapeBuffer.record(TrafficDumpContext(process: weirdProcess, bundleId: "com.example.weird",
                                           destinationHost: weirdHost, destinationPort: 443, transport: .tcp),
                        direction: .outbound, payload: Data("x".utf8), now: 1000)
let escapeText = String(decoding: TrafficDumpJSONL.encode(escapeBuffer.snapshot(now: 1000)), as: UTF8.self)
let escapeLines = escapeText.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.isEmpty }
t("jsonl keeps one line per object even with newlines in fields", escapeLines.count == 2)
let escapePacket = parseJSON(escapeLines[1])
t("jsonl escapes quotes, backslashes and control characters", escapePacket["process"] as? String == weirdProcess
    && escapePacket["destinationHost"] as? String == weirdHost)

// redaction
let redactBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true, maxBytes: 100_000, maxPackets: 10, maxDuration: 600, redactHosts: true), startedAt: 1000)
_ = redactBuffer.record(ctx(process: "curl", host: "secret.example.com", ip: "93.184.216.34", port: 443),
                        direction: .outbound, payload: Data("abc".utf8), now: 1001)
_ = redactBuffer.record(ctx(process: "curl", host: "secret.example.com", ip: "93.184.216.34", port: 443),
                        direction: .inbound, payload: Data("de".utf8), now: 1002)
let redactText = String(decoding: TrafficDumpJSONL.encode(redactBuffer.snapshot(now: 1002)), as: UTF8.self)
t("redacted jsonl hides host names and addresses", !redactText.contains("secret.example.com") && !redactText.contains("93.184.216.34"))
let redactLines = redactText.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.isEmpty }
let rp1 = parseJSON(redactLines[1])
let rp2 = parseJSON(redactLines[2])
t("redacted jsonl marks the meta and the packets", (parseJSON(redactLines[0])["redactHosts"] as? Bool) == true && rp1["redacted"] as? Bool == true)
t("redacted jsonl uses a stable host token", (rp1["destinationHost"] as? String)?.hasPrefix("host-") == true
    && rp1["destinationHost"] as? String == rp2["destinationHost"] as? String)
t("redacted jsonl uses an address token", (rp1["destinationIP"] as? String)?.hasPrefix("ip-") == true
    && rp1["destinationIP"] as? String == rp2["destinationIP"] as? String)
t("redacted jsonl keeps the process metadata", rp1["process"] as? String == "curl")

// truncation marker in jsonl
let truncBuffer = TrafficDumpBuffer(settings: TrafficDumpSettings(enabled: true, maxBytes: 100_000, maxPackets: 1, maxDuration: 600, redactHosts: false), startedAt: 1000)
_ = truncBuffer.record(ctx(), direction: .outbound, payload: Data("aa".utf8), now: 1001)
_ = truncBuffer.record(ctx(), direction: .outbound, payload: Data("bb".utf8), now: 1002)
let truncLines = String(decoding: TrafficDumpJSONL.encode(truncBuffer.snapshot(now: 1002)), as: UTF8.self)
    .split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.isEmpty }
let truncMeta = parseJSON(truncLines[0])
t("jsonl meta records truncation, reason and drops", truncMeta["truncated"] as? Bool == true
    && truncMeta["stopReason"] as? String == "maxPackets" && (truncMeta["droppedPackets"] as? Int) == 1
    && (truncMeta["capturedPackets"] as? Int) == 1)

// ---------------------------------------------------------------- the export helpers

let raw = Data((0..<10).map { UInt8($0) })
t("chunk at zero returns the requested prefix", TrafficDumpExport.chunk(raw, offset: 0, limit: 4) == Data([0, 1, 2, 3]))
t("chunk at an offset returns the rest", TrafficDumpExport.chunk(raw, offset: 8, limit: 4) == Data([8, 9]))
t("chunk past the end is empty", TrafficDumpExport.chunk(raw, offset: 20, limit: 4).isEmpty)
t("chunk with a negative offset starts at zero", TrafficDumpExport.chunk(raw, offset: -5, limit: 3) == Data([0, 1, 2]))
t("chunk with a zero limit yields one byte", TrafficDumpExport.chunk(raw, offset: 0, limit: 0) == Data([0]))

let metaOfSnap = TrafficDumpExport.meta(pcapSnap)
t("meta dictionary carries the counts", (metaOfSnap["capturedPackets"] as? Int) == 4 && (metaOfSnap["capturedBytes"] as? Int) == 1570
    && (metaOfSnap["truncated"] as? Bool) == false && metaOfSnap["stopReason"] is NSNull)
let metaNil = TrafficDumpExport.meta(nil)
t("meta dictionary of no dump says off and empty", metaNil["active"] as? Bool == false && (metaNil["capturedPackets"] as? Int) == 0
    && (metaNil["capturedBytes"] as? Int) == 0)

let folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("wp12-dump-\(UUID().uuidString.prefix(8))")
try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
defer { try? FileManager.default.removeItem(at: folder) }
let exportURL = folder.appendingPathComponent("export.pcap")
let firstContent = Data("first-content".utf8)
do {
    try TrafficDumpExport.write(firstContent, to: exportURL)
    t("export write creates the file", (try? Data(contentsOf: exportURL)) == firstContent)
} catch {
    t("export write creates the file", false)
}
var info = stat()
_ = lstat(exportURL.path, &info)
t("export file is readable by its owner only (0600)", (info.st_mode & 0o777) == 0o600)
let secondContent = Data("second-content-longer".utf8)
try! TrafficDumpExport.write(secondContent, to: exportURL)
t("export overwrite replaces the whole file", (try? Data(contentsOf: exportURL)) == secondContent)
let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
t("export leaves no temporary file behind", leftovers == ["export.pcap"])
var threw = false
do {
    try TrafficDumpExport.write(firstContent, to: folder.appendingPathComponent("missing/sub/out.pcap"))
} catch {
    threw = true
}
t("export to a missing folder throws", threw)
t("export to a missing folder leaves nothing behind", !FileManager.default.fileExists(atPath: folder.appendingPathComponent("missing").path))

let streamURL = folder.appendingPathComponent("stream.jsonl")
let streamWriter = try! TrafficDumpExport.Writer(destination: streamURL)
try! streamWriter.write(Data("first-line\n".utf8))
try! streamWriter.write(Data("second-line\n".utf8))
try! streamWriter.finish()
t("the streaming writer joins its chunks into the export",
  (try? Data(contentsOf: streamURL)) == Data("first-line\nsecond-line\n".utf8))
var streamInfo = stat()
_ = lstat(streamURL.path, &streamInfo)
t("the streaming writer keeps the export owner-only (0600)", (streamInfo.st_mode & 0o777) == 0o600)
let streamLeftovers = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
t("the streaming writer leaves no temporary file behind", !streamLeftovers.contains { $0.hasSuffix(".tmp") })
let cancelURL = folder.appendingPathComponent("cancelled.jsonl")
let cancelWriter = try! TrafficDumpExport.Writer(destination: cancelURL)
try! cancelWriter.write(Data("partial".utf8))
cancelWriter.cancel()
t("a cancelled writer leaves no export and no temporary file behind",
  !FileManager.default.fileExists(atPath: cancelURL.path)
  && !((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).contains { $0.hasSuffix(".tmp") })

// ---------------------------------------------------------------- source guards

let sharedSource = source(env("PROXIRoute_SHARED") + "/TrafficDump.swift")
let runtimeSource = source(env("PROXIRoute_EXTENSION") + "/TrafficDumpRuntime.swift")
let providerSource = source(env("PROXIRoute_EXTENSION") + "/AppProxyProvider.swift")
let viewSource = source(env("PROXIRoute_APP") + "/TrafficDumpView.swift")
let viewModelSource = source(env("PROXIRoute_APP") + "/ProxiRouteViewModel.swift")
let optionsSource = source(env("PROXIRoute_APP") + "/OptionsTabView.swift")
let contentSource = source(env("PROXIRoute_APP") + "/ContentView.swift")
let l10nSource = source(env("PROXIRoute_APP") + "/L10n.swift")

t("the dump sources are present", !sharedSource.isEmpty && !runtimeSource.isEmpty && !providerSource.isEmpty
    && !viewSource.isEmpty && !viewModelSource.isEmpty && !optionsSource.isEmpty && !l10nSource.isEmpty)

for (name, text) in [("shared core", sharedSource), ("extension runtime", runtimeSource), ("dump view", viewSource)] {
    t("\(name) has no network sending API", !text.contains("URLSession") && !text.contains("URLRequest")
        && !text.contains("NWConnection") && !text.contains("NWListener") && !text.contains("CFStream"))
    t("\(name) has no upload call", !text.contains("upload(") && !text.contains("uploadTo"))
}
t("the shared core writes no log line", !sharedSource.contains("print(") && !sharedSource.contains("NSLog("))
t("the extension runtime writes no log line", !runtimeSource.contains("print(") && !runtimeSource.contains("NSLog(")
    && !runtimeSource.contains("ProviderDiagnostics.note") && !runtimeSource.contains("diag("))
t("the shared core has no top level function or constant",
    !sharedSource.contains("\nfunc ") && !sharedSource.contains("\nlet ") && !sharedSource.contains("\nvar "))

let capturingChecks = providerSource.components(separatedBy: "trafficDump.isCapturing").count - 1
t("the relay hot paths check the dump flag before recording", capturingChecks >= 5)
if let start = providerSource.range(of: "private func relayClientToProxy"),
   let end = providerSource.range(of: "private func relayProxyToClient", range: start.upperBound..<providerSource.endIndex),
   let check = providerSource.range(of: "trafficDump.isCapturing", range: start.lowerBound..<end.lowerBound),
   let write = providerSource.range(of: "proxyConnection.write(data)", range: start.lowerBound..<end.lowerBound) {
    t("TCP client to proxy checks the flag before writing", check.lowerBound < write.lowerBound)
} else {
    t("TCP client to proxy checks the flag before writing", false)
}
if let start = providerSource.range(of: "private func relayProxyToClient"),
   let end = providerSource.range(of: "private func findMatchingRule", range: start.upperBound..<providerSource.endIndex),
   let check = providerSource.range(of: "trafficDump.isCapturing", range: start.lowerBound..<end.lowerBound),
   let write = providerSource.range(of: "clientFlow.write(data)", range: start.lowerBound..<end.lowerBound) {
    t("proxy to client checks the flag before writing", check.lowerBound < write.lowerBound)
} else {
    t("proxy to client checks the flag before writing", false)
}
t("the hot path check is a single bare boolean read", providerSource.contains("if self?.trafficDump.isCapturing == true")
    && providerSource.contains("if self.trafficDump.isCapturing {"))
t("the UDP outbound loop checks the flag", providerSource.contains("if self.trafficDump.isCapturing {\n                    let dumpContext"))

t("the provider handles the start message", providerSource.contains("TrafficDumpWire.startMessage"))
t("the provider handles the stop message", providerSource.contains("TrafficDumpWire.stopMessage"))
t("the provider handles the get message", providerSource.contains("TrafficDumpWire.getMessage"))
t("the provider handles the clear message", providerSource.contains("TrafficDumpWire.clearMessage"))
t("the provider clears the dump when the tunnel stops", providerSource.contains("trafficDump.clear()"))
if let start = providerSource.range(of: "if action == TrafficDumpWire.startMessage"),
   let end = providerSource.range(of: "switch action {", range: start.upperBound..<providerSource.endIndex) {
    let dumpBlock = String(providerSource[start.lowerBound..<end.lowerBound])
    t("the dump messages write no log line", !dumpBlock.contains("log(") && !dumpBlock.contains("diag(")
        && !dumpBlock.contains("ProviderDiagnostics.note(") && !dumpBlock.contains("print("))
} else {
    t("the dump messages write no log line", false)
}
t("the shared core copies a payload only behind the capture switch", sharedSource.contains("if settings.capturePayload, bytes > 0 {")
    && sharedSource.contains("prefix = Data(payload.prefix(limit))"))
t("the shared core caps the copied prefix", sharedSource.contains("let limit = min(settings.payloadPrefixBytes, bytes)"))

t("the view sends through the view model helper", viewSource.contains("viewModel.sendTrafficDumpMessage"))
t("the view uses the wire message names", viewSource.contains("TrafficDumpWire.startMessage")
    && viewSource.contains("TrafficDumpWire.stopMessage") && viewSource.contains("TrafficDumpWire.clearMessage")
    && viewSource.contains("TrafficDumpWire.getMessage"))
t("the view checks the provider channel", viewSource.contains("private var channelOpen: Bool { viewModel.canTerminateFlows }")
    && viewSource.contains("The provider channel is not available"))
t("the view starts from the closed defaults", viewSource.contains("@State private var settings = TrafficDumpSettings()")
    && !viewSource.contains("enabled: true"))
t("the view streams exports through the shared writer", viewSource.contains("TrafficDumpExport.Writer(destination: url)")
    && viewSource.contains("TrafficDumpExportRun") && !viewSource.contains("var all = accumulated"))
t("the view asks for chunks by offset", viewSource.contains("offset: offset + piece.count") && viewSource.contains("TrafficDumpWire.defaultChunkBytes"))
t("the view model helper guards the provider channel", viewModelSource.contains("func sendTrafficDumpMessage")
    && viewModelSource.contains("guard providerChannelAvailable, let session = tunnelSession"))
t("the options page shows the dump card", optionsSource.contains("TrafficDumpView(viewModel: viewModel)"))
t("the l10n table has the dump texts", l10nSource.contains("\"Traffic Dump\":") && l10nSource.contains("\"Enable traffic dump\":")
    && l10nSource.contains("\"Export PCAP...\":") && l10nSource.contains("\"Export JSONL...\":"))

// Per-connection capture: the messages reach the extension, the dump
// contexts carry the live flow id, and the active connections table offers
// the item under Copy Details with the capturing mark.
t("the provider handles the start flow message", providerSource.contains("TrafficDumpWire.startFlowMessage"))
t("the provider handles the stop flow message", providerSource.contains("TrafficDumpWire.stopFlowMessage"))
t("the TCP context gets the live flow id when the relay starts",
  providerSource.contains("setTrafficDumpFlowID(id, for: proxyConnection)")
    && providerSource.contains("context.flowID = id"))
t("the UDP contexts carry the live flow id",
  providerSource.contains("flowID: self.udpTrafficDumpFlowID(for: client)"))
t("the view model keeps the dump state and captured flows",
  viewModelSource.contains("trafficDumpCapturedFlows") && viewModelSource.contains("trafficDumpActive")
    && viewModelSource.contains("TrafficDumpWire.startFlowMessage")
    && viewModelSource.contains("TrafficDumpWire.stopFlowMessage")
    && viewModelSource.contains("canCaptureTrafficFromConnections"))
t("the view model reads the captured flows from the answer",
  viewModelSource.contains("[\"capturedFlows\"] as? [NSNumber]"))
t("the dump view syncs its settings with the view model", viewSource.contains("viewModel.trafficDumpSettings = newValue"))
t("the connections view marks captured rows",
  contentSource.contains("record.circle.fill") && contentSource.contains("isCapturingFlow(flow)")
    && contentSource.contains("capturedFlowIDs"))
t("the connections menu offers capture or stop below Copy Details",
  contentSource.contains("Button(L10n.t(\"Copy Details\"))")
    && contentSource.contains("Button(L10n.t(\"Capture Traffic\"))")
    && contentSource.contains("Button(L10n.t(\"Stop Capture\"))"))
t("the capture item is shown only for machine flows and when enabled",
  contentSource.contains("if canCapture, let flow = selectedFlow, flow.origin == .machine"))
t("the l10n table has the capture items", l10nSource.contains("\"Capture Traffic\":")
    && l10nSource.contains("\"Stop Capture\":"))
t("the capture item follows the feature switch of the dump card",
  viewModelSource.contains("return canTerminateFlows && trafficDumpSettings.enabled")
    && viewModelSource.contains("guard flow.origin == .machine, trafficDumpSettings.enabled else { return }"))
t("capturing a connection starts a stopped dump when the feature is enabled",
  viewModelSource.contains("TrafficDumpWire.startMessage, \"settings\": encoded")
    && viewModelSource.contains("TrafficDumpWire.startFlowMessage"))
t("the dump card has a feature switch that only enables the feature",
  viewSource.contains("Toggle(L10n.t(\"Enable traffic dump\"), isOn: enabledBinding)")
    && viewSource.contains("Binding(get: { settings.enabled }"))
t("the feature switch never starts the dump by itself and stops a running one",
  viewSource.contains("private var enabledBinding: Binding<Bool>"))
if let start = viewSource.range(of: "private var enabledBinding: Binding<Bool>"),
   let end = viewSource.range(of: "private func optionalFilterBinding", range: start.upperBound..<viewSource.endIndex) {
    let block = String(viewSource[start.lowerBound..<end.lowerBound])
    t("the feature switch does not call startDump", !block.contains("startDump()"))
    t("the feature switch stops a running dump when turned off", block.contains("stopDump()"))
} else {
    t("the feature switch does not call startDump", false)
    t("the feature switch stops a running dump when turned off", false)
}
t("the dump card restores its settings and status when its page opens",
  viewSource.contains("settings = viewModel.trafficDumpSettings")
    && viewSource.contains("capturing = viewModel.trafficDumpActive")
    && viewSource.contains("if channelOpen {\n                refreshStatus()\n            }"))
t("the dump card reports the start and the stop",
  viewSource.contains("Traffic capture started.") && viewSource.contains("Traffic capture stopped."))
t("the dump card reports the stopped capture can still be exported",
  viewSource.contains("Traffic capture stopped. The captured data can be exported below."))
t("the connections page polls the dump status while capturing",
  contentSource.contains("if canCapture { onRefreshCapture() }"))
t("the last stopped flow stops the dump in the extension",
  runtimeSource.contains("if current.capturedFlows().isEmpty {")
    && runtimeSource.contains("current.stop(now: now)"))
t("the app stops an orphaned dump when no live flow is captured",
  viewModelSource.contains("TrafficDumpWire.stopMessage")
    && viewModelSource.contains("self.isTrafficDumpCaptured(live)"))
t("the app prompts to export when a stopped capture has data",
  viewModelSource.contains("presentTrafficDumpExportPrompt")
    && viewModelSource.contains("trafficDumpExportPrompt")
    && viewModelSource.contains("func exportTrafficDump(format:"))
t("a lost connection is reconciled as a stopped capture",
  viewModelSource.contains("func reconcileTrafficDumpCaptures()")
    && viewModelSource.contains("activity.liveFlows = flows\n        reconcileTrafficDumpCaptures()"))
t("the window shows the export prompt and the export notice",
  contentSource.contains(".sheet(item: $viewModel.trafficDumpExportPrompt)")
    && contentSource.contains("TrafficDumpExportPromptView(viewModel: viewModel, prompt: prompt)")
    && contentSource.contains("viewModel.trafficDumpNotice"))
t("the export prompt offers PCAP and JSONL with a way to say later",
  viewSource.contains("struct TrafficDumpExportPromptView")
    && viewSource.contains("exportTrafficDump(format: format, to: url)")
    && viewSource.contains("Button(L10n.t(\"Later\"))"))
t("the l10n table has the export prompt texts",
  l10nSource.contains("\"Captured %@ packet(s), %@ byte(s). Export the capture now?\":")
    && l10nSource.contains("\"Later\":"))

print(fails == 0 ? "wp12 traffic dump tests: ALL PASS" : "wp12 traffic dump tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
