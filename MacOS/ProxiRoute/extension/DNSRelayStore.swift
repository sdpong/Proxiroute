import Foundation

// The SOCKS5 servers the DNS proxy may use to reach a resolver that is
// somewhere else.
//
// The transparent proxy provider is the one that knows the proxies: it is
// given them when the tunnel starts. A DNS proxy provider cannot be sent a
// message, so the list is written into the shared container and read back
// from there - the same way the DNS policy travels.
//
// WP01: the list in the shared container no longer holds a password. The
// tunnel provider keeps the passwords in memory and serves the list from a
// loopback broker (shared/DNSRelayBroker.swift); the file only carries the
// ephemeral port and token of that broker, with mode 0600. A legacy file
// that still holds the old wire array is read for compatibility.
//
// Only the servers that can carry udp are in the list. An http proxy has no
// way to carry a datagram, so it is of no use for a query that goes out as
// one.
final class DNSRelayStore {
    static let shared = DNSRelayStore()

    private let lock = NSLock()
    private var cached: [Socks5RelayEndpoint] = []
    private var lastRead: TimeInterval = 0
    private var broker: DNSRelayBrokerServer?
    private var brokerStarted = false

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
    //
    // The password stays in this process: the broker answers on loopback,
    // and the file carries only the broker port and the random token.
    func publish(_ endpoints: [Socks5RelayEndpoint]) {
        lock.lock()
        cached = endpoints
        lastRead = ProcessInfo.processInfo.systemUptime
        if endpoints.isEmpty {
            let server = broker
            broker = nil
            brokerStarted = false
            lock.unlock()
            server?.stop()
            if let url = DNSRelayStore.sharedURL { try? FileManager.default.removeItem(at: url) }
            ProviderDiagnostics.note("DNS relay list: \(endpoints.count) server(s) published", level: .notice)
            return
        }
        guard let url = DNSRelayStore.sharedURL,
              let payload = try? JSONSerialization.data(withJSONObject: DNSRelayStore.wire(endpoints)) else {
            lock.unlock()
            ProviderDiagnostics.note("DNS relay list: \(endpoints.count) server(s) published", level: .notice)
            return
        }
        let server: DNSRelayBrokerServer
        if let existing = broker {
            server = existing
        } else {
            let created = DNSRelayBrokerServer()
            broker = created
            server = created
            brokerStarted = false
        }
        var port: UInt16 = 0
        if !brokerStarted {
            if let descriptor = server.start() {
                brokerStarted = true
                port = descriptor.brokerPort
            }
        } else {
            port = server.port
        }
        if port > 0 {
            server.update(payload: payload)
            let descriptor = DNSRelayBrokerDescriptor(brokerPort: port, token: server.token, count: endpoints.count)
            if let data = try? JSONEncoder().encode(descriptor) {
                try? data.write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
        lock.unlock()
        ProviderDiagnostics.note("DNS relay list: \(endpoints.count) server(s) published", level: .notice)
    }

    // Stops the broker and removes the descriptor when the tunnel stops.
    func withdraw() {
        lock.lock()
        let server = broker
        broker = nil
        brokerStarted = false
        lock.unlock()
        server?.stop()
        if let url = DNSRelayStore.sharedURL { try? FileManager.default.removeItem(at: url) }
        ProviderDiagnostics.note("DNS relay list: withdrawn", level: .info)
    }

    // Takes the list as it comes with the configuration of the dns proxy.
    //
    // The dns proxy is a provider of its own: it is not part of the tunnel
    // and it does not live in the same process as it, not always. The system
    // hands the configuration of the dns proxy to the provider when it
    // starts, and the list of the servers goes with it - so the provider
    // knows the servers even when it shares no process with the tunnel.
    //
    // An empty list is not taken: a list that is empty is a list that cannot
    // answer anything, and the list that is already there is better than
    // none.
    func set(_ wire: [[String: Any]]) {
        let loaded = DNSRelayStore.decode(wire)
        guard !loaded.isEmpty else { return }
        lock.lock()
        cached = loaded
        lastRead = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        ProviderDiagnostics.note("DNS relay list: \(loaded.count) server(s) from the configuration", level: .notice)
    }

    // The list is the list of the proxies of the profile, not a part of the
    // tunnel: the dns proxy provider is a provider of its own that keeps
    // running when the tunnel stops, and it needs the list to ask a resolver
    // that is somewhere else.
    //
    // So the list is not thrown away when the tunnel stops. A name that the
    // resolver of this machine cannot answer is asked again through the
    // proxy, and a list that is empty is a list that cannot answer anything.
    // The list is replaced when the profile is: that happens when the tunnel
    // comes up, and the tunnel comes up with the profile.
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

    // The wire form of the relay list that the broker serves on loopback.
    static func wire(_ endpoints: [Socks5RelayEndpoint]) -> [[String: Any]] {
        return endpoints.map { endpoint in
            [
                "id": endpoint.id,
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
              let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        // Legacy file: the old wire array, read only.
        if let list = json as? [[String: Any]] {
            return DNSRelayStore.decode(list)
        }
        // Broker descriptor: fetch the list from the loopback broker.
        guard let object = json as? [String: Any],
              let descriptorData = try? JSONSerialization.data(withJSONObject: object),
              let descriptor = try? JSONDecoder().decode(DNSRelayBrokerDescriptor.self, from: descriptorData),
              descriptor.isValid,
              let payload = DNSRelayBrokerClient.fetch(descriptor: descriptor),
              let list = try? JSONSerialization.jsonObject(with: payload) as? [[String: Any]] else {
            return nil
        }
        return DNSRelayStore.decode(list)
    }

    // Reads the wire form back into endpoints.
    //
    // A server that cannot be read is left out: the list is a list of the
    // servers that can carry a query, and a server that is not there is not
    // one of them.
    static func decode(_ wire: [[String: Any]]) -> [Socks5RelayEndpoint] {
        var out: [Socks5RelayEndpoint] = []
        for item in wire {
            guard let host = item["host"] as? String, !host.isEmpty,
                  let port = item["port"] as? Int, port > 0, port <= 65535 else { continue }
            out.append(Socks5RelayEndpoint(
                host: host,
                port: UInt16(port),
                username: item["username"] as? String ?? "",
                password: item["password"] as? String ?? "",
                id: item["id"] as? String ?? ""))
        }
        return out
    }
}
