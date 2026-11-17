import Foundation
import Network

// Shared IP -> domain map, filled by the DNS proxy and read by the transparent
// proxy. Both providers are loaded into the same extension process, so a plain
// in-memory map is enough. It used to be mirrored to a json file in the app group
// container, which meant a full serialize and write on every new address, a stat
// on every connection, a re-parse on every change, and a list of the sites that
// were visited sitting on disk.
//
// The file lives in the shared folder because the gateway mode of the app needs
// the same two things: the map itself, and the parser that fills it.
//
// The two providers are not always in the same process.
//
// macOS starts the providers of an extension as it sees fit, and after an
// upgrade the dns proxy and the transparent proxy can end up in two processes.
// The map is then two maps: the dns proxy fills its own, the transparent proxy
// reads an empty one, and a rule that names a host never matches. The traffic
// goes out directly, and a site that is only reachable through a proxy is out
// of reach - without anything in the log that says so.
//
// So the map is mirrored to a file that both processes can read. Where that
// file is depends on who writes it: the extension is a sandboxed program and
// may write in its own container only, and both of its providers share that
// container; the app is not sandboxed and writes where the helper of the
// gateway mode reads. The file holds the names of the sites that were
// visited, and it is removed when the map is cleared.
final class DNSMapStore {
    static let shared = DNSMapStore()

    private struct Entry {
        let name: String
        var seen: TimeInterval   // system uptime when a DNS answer last mentioned it
    }

    private let lock = NSLock()
    private var map: [String: [Entry]] = [:]    // ip -> domains, newest last
    private var order: [String] = []            // ips in insertion order, for eviction
    private let maxEntries = 1024
    private let maxDomainsPerIP = 8             // a cdn address can serve many names

    // The file the map is mirrored to.
    //
    // The path can be given in the environment, so that the tests can use a
    // folder of their own instead of the place the system keeps its files.
    //
    // Where the file is depends on who writes it.
    //
    // The extension is a sandboxed program: it may write in its own
    // container and nowhere else. /var/run is not in there, and a write there
    // is refused with "Operation not permitted" - the file is then never
    // written, and the map of the two providers stays two maps. The container
    // of the extension is the one place both of its providers can reach, for
    // they are the same program with the same home.
    //
    // The app is not sandboxed, and it writes where the helper of the gateway
    // mode reads. The two files are apart on purpose: the map of the app is
    // the map of the app, and the map of the extension is the map of the
    // extension.
    static var mirrorURL: URL? = {
        if let given = ProcessInfo.processInfo.environment["PROXIRoute_DNSMAP_FILE"], !given.isEmpty {
            return URL(fileURLWithPath: given)
        }
        if Bundle.main.bundleIdentifier?.hasSuffix(".extension") == true {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            return base.appendingPathComponent("dnsmap.json")
        }
        return URL(fileURLWithPath: "/var/run/com.sdpong.proxiroute.dnsmap.json")
    }()

    // How often the file is written. The map changes with every name that is
    // looked up, and a write for every one of them would be a write on every
    // answer.
    private static let mirrorInterval: TimeInterval = 1
    // How often the file is read. Every connection asks the map for a name, so
    // the file is read from time to time and not for every connection.
    private static let mirrorReadInterval: TimeInterval = 2

    private let mirrorQueue = DispatchQueue(label: "com.sdpong.proxiroute.dnsmap.mirror")
    private let mirrorLock = NSLock()
    private var mirrorWrittenAt: TimeInterval = 0
    private var mirrorReadAt: TimeInterval = 0

    // A store of its own.
    //
    // The tests need two of them: they stand for the two processes the
    // providers can end up in, and they share the file and nothing else.
    init() {}

    // wipe the map. called on start/stop. it also removes the file older versions
    // wrote, so an upgrade doesn't leave that browsing history behind.
    func clear() {
        lock.lock()
        map.removeAll()
        order.removeAll()
        lock.unlock()
        removeLegacyFile()
        removeMirrorFile()
    }

    // DNS proxy: remember that these IPs resolved for this domain
    func record(domain: String, ips: [String], now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let name = domain.lowercased()
        guard !name.isEmpty, !ips.isEmpty else { return }

        lock.lock()
        for ip in ips.map({ DNSMapStore.canonicalAddress($0) }) {
            if map[ip] == nil {
                map[ip] = []
                order.append(ip)
                if order.count > maxEntries {
                    // drop a batch at once so the O(n) removal isn't paid per insert
                    let overflow = order.count - maxEntries + 64
                    for evicted in order.prefix(overflow) { map[evicted] = nil }
                    order.removeFirst(min(overflow, order.count))
                }
            }
            var domains = map[ip] ?? []
            if let existing = domains.firstIndex(where: { $0.name == name }) {
                // seen again, make it the newest and refresh its age
                domains.remove(at: existing)
            } else if domains.count >= maxDomainsPerIP {
                domains.removeFirst()
            }
            domains.append(Entry(name: name, seen: now))
            map[ip] = domains
        }
        lock.unlock()
        mirror()
    }

    // transparent proxy: domains that resolved to this ip, newest first
    func domains(forIP ip: String) -> [String] {
        readMirrorIfStale()
        lock.lock()
        defer { lock.unlock() }
        guard let domains = map[DNSMapStore.canonicalAddress(ip)] else { return [] }
        return domains.reversed().map { $0.name }
    }

    // The newest name for this address, and how old the answer that mentioned
    // it is.
    //
    // The age is what a caller needs when a name is only good while the answer
    // is fresh. A name that is older than that is still the name of the
    // address as far as the rules are concerned: they match on it whatever its
    // age, and a rule that says "*.binance.com" is about that name.
    func newestDomain(forIP ip: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> (name: String, age: TimeInterval)? {
        readMirrorIfStale()
        lock.lock()
        defer { lock.unlock() }
        guard let newest = map[DNSMapStore.canonicalAddress(ip)]?.last else { return nil }
        return (newest.name, now - newest.seen)
    }

    // the name a proxy should get instead of the ip ("let proxy resolve DNS"). the
    // newest name for this address, only if a DNS answer mentioned it within maxAge
    // seconds (the windows app uses the same 5 minutes), and only if it is a
    // plain host name that is safe to put in a CONNECT line
    func latestDomain(forIP ip: String, maxAge: TimeInterval, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> String? {
        guard let newest = newestDomain(forIP: ip, now: now), newest.age <= maxAge,
              DNSMapStore.isSafeHostname(newest.name) else { return nil }
        return newest.name
    }

    // The same address can be written in more than one way.
    //
    // A DNS answer spells an IPv6 address out in full ("fd00:696e:0:0:0:ffff:0:38")
    // while the flow that goes to it spells it the short way ("fd00:696e::ffff:0:38").
    // They are the same address, but as text they are two different keys, and the
    // map is then never found again: the proxy server is given the address where
    // the name was meant, and a site that only answers to a name cannot be reached.
    static func canonicalAddress(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return trimmed }
        if let six = IPv6Address(trimmed) { return "\(six)" }
        return trimmed
    }

    // names come straight out of DNS packets, so they can hold any byte. only
    // letters, digits, '.', '-' and '_' go to a proxy (a space or CRLF would
    // inject into the http CONNECT request), and an ip literal isn't a name
    static func isSafeHostname(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 253, !name.hasPrefix("."), !name.hasSuffix(".") else { return false }
        for byte in name.utf8 {
            switch byte {
            case 0x30...0x39, 0x61...0x7A, 0x41...0x5A, 0x2E, 0x2D, 0x5F: continue
            default: return false
            }
        }
        if IPv4Address(name) != nil || IPv6Address(name) != nil { return false }
        return true
    }

    private func removeLegacyFile() {
        guard let url = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.com.sdpong.ProxiRoute")?
            .appendingPathComponent("dnsmap.json") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - the file that carries the map between the processes

    // Writes the map to the file.
    //
    // It is written whole, and not as a line per name: the file is read by the
    // other process from time to time, and a file that is read whole is a file
    // that is never half written.
    //
    // The wait is checked before the work is queued, so that a burst of names
    // does not queue a burst of writes.
    private func mirror() {
        let now = ProcessInfo.processInfo.systemUptime
        mirrorLock.lock()
        let due = now - mirrorWrittenAt > DNSMapStore.mirrorInterval
        if due { mirrorWrittenAt = now }
        mirrorLock.unlock()
        guard due else { return }
        mirrorQueue.async { [weak self] in
            self?.writeMirror()
        }
    }

    private func writeMirror() {
        guard let url = DNSMapStore.mirrorURL else { return }

        lock.lock()
        var entries: [String: [[Any]]] = [:]
        for (ip, domains) in map {
            entries[ip] = domains.map { [$0.name, $0.seen] as [Any] }
        }
        lock.unlock()

        let payload: [String: Any] = ["version": 1, "entries": entries]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // Reads the file and merges it into the map.
    //
    // The file holds what the other process saw, and the memory holds what
    // this process saw. Neither is complete, and the merge is the sum of the
    // two. The names that were seen last win: the one in the memory is the
    // one this process saw, and it is the newer of the two.
    private func readMirrorIfStale() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - mirrorReadAt > DNSMapStore.mirrorReadInterval else { return }
        mirrorReadAt = now
        guard let url = DNSMapStore.mirrorURL,
              let data = try? Data(contentsOf: url),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = payload["entries"] as? [String: Any] else { return }

        lock.lock()
        for (ip, value) in entries {
            guard let list = value as? [[Any]] else { continue }
            var domains = map[ip] ?? []
            for item in list {
                guard item.count == 2,
                      let name = item[0] as? String, !name.isEmpty,
                      let seen = item[1] as? Double else { continue }
                // the name is already known and it is newer: nothing to do
                if let existing = domains.first(where: { $0.name == name }), existing.seen >= seen { continue }
                if let existing = domains.firstIndex(where: { $0.name == name }) {
                    domains.remove(at: existing)
                }
                domains.append(Entry(name: name, seen: seen))
            }
            if domains.count > maxDomainsPerIP {
                domains.removeFirst(domains.count - maxDomainsPerIP)
            }
            if !domains.isEmpty {
                if map[ip] == nil {
                    order.append(ip)
                    if order.count > maxEntries {
                        let overflow = order.count - maxEntries + 64
                        for evicted in order.prefix(overflow) { map[evicted] = nil }
                        order.removeFirst(min(overflow, order.count))
                    }
                }
                map[ip] = domains
            }
        }
        lock.unlock()
    }

    // the file is removed when the map is wiped: it holds the names of the
    // sites that were visited, and it is of no use after the tunnel stops
    private func removeMirrorFile() {
        guard let url = DNSMapStore.mirrorURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
