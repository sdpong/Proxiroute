import Foundation

// The SOCKS5 servers the DNS proxy may use to reach a resolver that is
// somewhere else.
//
// The transparent proxy provider is the one that knows the proxies: it is
// given them when the tunnel starts. A DNS proxy provider cannot be sent a
// message, so the list is written into the shared container and read back
// from there - the same way the DNS policy travels.
//
// Only the servers that can carry udp are in the list. An http proxy has no
// way to carry a datagram, so it is of no use for a query that goes out as
// one.
final class DNSRelayStore {
    static let shared = DNSRelayStore()

    private let lock = NSLock()
    private var cached: [Socks5RelayEndpoint] = []
    private var lastRead: TimeInterval = 0

    // the list is read at most this often, so a burst of dns queries does not
    // turn into a burst of file reads
    private static let refreshInterval: TimeInterval = 2

    private init() {}

    // The servers that are known right now.
    var endpoints: [Socks5RelayEndpoint] {
        refreshIfStale()
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    // Writes the list where the dns proxy provider can find it.
    func publish(_ endpoints: [Socks5RelayEndpoint]) {
        lock.lock()
        cached = endpoints
        lastRead = ProcessInfo.processInfo.systemUptime
        lock.unlock()

        guard let url = DNSRelayStore.sharedURL,
              let data = try? JSONSerialization.data(withJSONObject: DNSRelayStore.wire(endpoints)) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // Forgets the list. It is called when the tunnel stops, so that a stale
    // address is not used the next time the tunnel comes up.
    func clear() {
        lock.lock()
        cached = []
        lastRead = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        try? FileManager.default.removeItem(at: DNSRelayStore.sharedURL ?? URL(fileURLWithPath: "/dev/null"))
    }

    private func refreshIfStale() {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let age = now - lastRead
        lock.unlock()
        guard age > DNSRelayStore.refreshInterval else { return }
        lock.lock()
        lastRead = now
        lock.unlock()
        guard let loaded = DNSRelayStore.readShared() else { return }
        lock.lock()
        cached = loaded
        lock.unlock()
    }

    // The wire form: the plain numbers a json file can hold.
    static func wire(_ endpoints: [Socks5RelayEndpoint]) -> [[String: Any]] {
        return endpoints.map { endpoint in
            [
                "host": endpoint.host,
                "port": Int(endpoint.port),
                "username": endpoint.username,
                "password": endpoint.password
            ]
        }
    }

    static var sharedURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.com.sdpong.ProxiRoute")?
            .appendingPathComponent("dns_relay.json")
    }

    static func readShared() -> [Socks5RelayEndpoint]? {
        guard let url = sharedURL,
              let data = try? Data(contentsOf: url),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var out: [Socks5RelayEndpoint] = []
        for item in list {
            guard let host = item["host"] as? String, !host.isEmpty,
                  let port = item["port"] as? Int, port > 0, port <= 65535 else { continue }
            out.append(Socks5RelayEndpoint(
                host: host,
                port: UInt16(port),
                username: item["username"] as? String ?? "",
                password: item["password"] as? String ?? ""
            ))
        }
        return out
    }
}
