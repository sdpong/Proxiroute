import Foundation
import Darwin

// The helper side of the IPv6 Router Advertisement service.
//
// The helper is the program of root, and the raw ICMPv6 socket and the
// neighbour tables are what need root. This file turns the clients of the
// settings into link-local addresses (through the neighbour tables of the
// system, with the EUI-64 address of the MAC as the fallback), builds the
// Router Advertisement with IPv6RouterAdvertisement and sends it over the
// raw socket to one client at a time.

// Who is on the link, as the tables of the neighbour discovery of the
// system say it.
enum GatewayNeighborTable {

    struct Snapshot: Equatable {
        // IPv4 address -> MAC address, from the ARP table of the interface.
        var ipv4ToMAC: [String: String] = [:]
        // MAC address -> IPv6 link-local address, from the NDP table of the
        // interface (and from the EUI-64 fallback when it is not there).
        var macToLinkLocal: [String: String] = [:]
    }

    struct LinkLocalNeighbor: Equatable {
        let linkLocal: String
        let mac: String
    }

    // The IPv4 -> MAC lines of "arp -an", for one interface.
    //
    // A line looks like:
    //   ? (192.168.50.10) at e:79:d:2a:49:e6 on en0 ifscope [ethernet]
    // An incomplete entry has "(incomplete)" where the MAC address is and
    // is left out.
    static func parseARP(_ text: String, interface: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 6,
                  fields[2] == "at",
                  fields[4] == "on",
                  fields[5] == interface,
                  fields[1].hasPrefix("("),
                  fields[1].hasSuffix(")") else { continue }
            let address = String(fields[1].dropFirst().dropLast())
            guard let ipv4 = IPv6RouterAdvertisement.normalizeIPv4(address),
                  let mac = IPv6RouterAdvertisement.normalizeMAC(fields[3]) else { continue }
            out[ipv4] = mac
        }
        return out
    }

    // The IPv6 link-local -> MAC lines of "ndp -an", for one interface.
    //
    // A line looks like:
    //   fe80::c79:dff:fe2a:49e6%en0  e:79:d:2a:49:e6  en0 23h27m12s S
    // The global addresses of the table are not link-local and are left out.
    static func parseNDP(_ text: String, interface: String) -> [LinkLocalNeighbor] {
        var out: [LinkLocalNeighbor] = []
        var seen = Set<String>()
        for line in text.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 3, fields[0] != "Neighbor" else { continue }
            let first = fields[0]
            let host: String
            let scope: String?
            if let percent = first.firstIndex(of: "%") {
                host = String(first[..<percent])
                scope = String(first[first.index(after: percent)...])
            } else {
                host = first
                scope = nil
            }
            if let scope, scope != interface { continue }
            if scope == nil, fields[2] != interface { continue }
            guard let bytes = IPv6RouterAdvertisement.linkLocalBytes(host),
                  let linkLocal = IPv6RouterAdvertisement.ipv6Text(bytes),
                  let mac = IPv6RouterAdvertisement.normalizeMAC(fields[1]),
                  seen.insert(linkLocal).inserted else { continue }
            out.append(LinkLocalNeighbor(linkLocal: linkLocal, mac: mac))
        }
        return out
    }

    // The neighbour tables of the interface right now.
    static func snapshot(interface: String) -> Snapshot {
        var snapshot = Snapshot()
        if let answer = ToolRunner.run("/usr/sbin/arp", ["-an"]), answer.succeeded {
            snapshot.ipv4ToMAC = parseARP(answer.text, interface: interface)
        }
        if let answer = ToolRunner.run("/usr/sbin/ndp", ["-an"]), answer.succeeded {
            for neighbor in parseNDP(answer.text, interface: interface) {
                snapshot.macToLinkLocal[neighbor.mac] = neighbor.linkLocal
            }
        }
        return snapshot
    }

    // The link-local address of a MAC address in the form of EUI-64: the
    // universal/local bit is flipped and ff:fe is put in the middle. Android
    // and most clients use this form for the link-local address of their
    // interface, and it is the fallback when the NDP table has not learned
    // the client yet.
    static func eui64LinkLocal(mac: String) -> String? {
        guard let bytes = IPv6RouterAdvertisement.macBytes(mac) else { return nil }
        let linkLocal: [UInt8] = [
            0xfe, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            bytes[0] ^ 0x02, bytes[1], bytes[2], 0xff, 0xfe,
            bytes[3], bytes[4], bytes[5]
        ]
        return IPv6RouterAdvertisement.ipv6Text(linkLocal)
    }

    static func linkLocalAddress(forMAC mac: String, in snapshot: Snapshot) -> String? {
        if let known = snapshot.macToLinkLocal[mac] { return known }
        return eui64LinkLocal(mac: mac)
    }

    // The link-local destination of each client, in the order of the list
    // and without duplicates. A client that cannot be resolved yet (an IPv4
    // address that the ARP table does not know) is left out and is tried
    // again on the next look at the neighbour tables.
    static func resolve(_ clients: [IPv6RouterAdvertisement.Client],
                        snapshot: Snapshot) -> [String] {
        var out: [String] = []
        for client in clients {
            let address: String?
            switch client {
            case .mac(let mac):
                address = linkLocalAddress(forMAC: mac, in: snapshot)
            case .ipv4(let ip):
                if let mac = snapshot.ipv4ToMAC[ip] {
                    address = linkLocalAddress(forMAC: mac, in: snapshot)
                } else {
                    address = nil
                }
            case .linkLocal(let value):
                address = value
            }
            if let address, !out.contains(address) { out.append(address) }
        }
        return out
    }
}

// The service that sends the Router Advertisements to the clients while the
// gateway is on.
//
// One socket of the raw ICMPv6 protocol is bound to the link-local address
// of the interface of the gateway, and every packet goes to the link-local
// address of one client. A thread of its own sends a Router Advertisement
// every few seconds. When the service is stopped it sends a goodbye
// advertisement with a router lifetime of zero to every client it had
// reached, so that the clients drop the default route through this machine
// at once instead of waiting for the lifetime to run out.
final class GatewayRouterAdvertisementService {

    // How long the neighbour tables are trusted before they are read again.
    static let snapshotAge: TimeInterval = 15

    private let interface: String
    private let interfaceIndex: UInt32
    private let sourceLinkLocal: String
    private let sourceBytes: [UInt8]
    private let linkLayerAddress: [UInt8]
    private let clients: [IPv6RouterAdvertisement.Client]
    private let lifetime: UInt16
    private let interval: TimeInterval
    private let logHandler: (String) -> Void

    // The lock guards the socket and the last destinations, and the flag
    // that stops the thread. The thread of the service never takes the lock
    // of GatewayHelper.
    private let sendLock = NSLock()
    private var stopped = false
    private var socketFD: Int32 = -1
    private var destinations: [String] = []

    // Only the thread of the service (and start(), before the thread is
    // started) touches these.
    private var lastSnapshot = GatewayNeighborTable.Snapshot()
    private var lastSnapshotAt = Date.distantPast
    private var loggedDestinations: [String] = []
    private var lastFailure = ""

    init?(interface: String,
          sourceLinkLocal: String,
          linkLayerAddress: [UInt8],
          clients: [IPv6RouterAdvertisement.Client],
          lifetime: UInt16 = IPv6RouterAdvertisement.defaultRouterLifetime,
          interval: TimeInterval = IPv6RouterAdvertisement.defaultInterval,
          log: @escaping (String) -> Void) {
        guard !interface.isEmpty,
              if_nametoindex(interface) > 0,
              let bytes = IPv6RouterAdvertisement.linkLocalBytes(sourceLinkLocal),
              linkLayerAddress.count == 6,
              !clients.isEmpty else { return nil }
        self.interface = interface
        self.interfaceIndex = if_nametoindex(interface)
        self.sourceLinkLocal = IPv6RouterAdvertisement.ipv6Text(bytes) ?? sourceLinkLocal
        self.sourceBytes = bytes
        self.linkLayerAddress = linkLayerAddress
        self.clients = clients
        self.lifetime = lifetime
        self.interval = interval
        self.logHandler = log
    }

    // Opens the socket and starts the thread. Returns nil on success, or
    // the reason the service could not start.
    func start() -> String? {
        let fd = socket(AF_INET6, SOCK_RAW, IPPROTO_ICMPV6)
        guard fd >= 0 else {
            return "The IPv6 Router Advertisement socket could not be opened: \(String(cString: strerror(errno)))"
        }
        var hops: Int32 = 255
        if setsockopt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, &hops, socklen_t(MemoryLayout<Int32>.size)) != 0 {
            let reason = String(cString: strerror(errno))
            close(fd)
            return "The IPv6 Router Advertisement socket could not set the hop limit to 255: \(reason)"
        }
        var local = sockaddr_in6()
        local.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        local.sin6_family = sa_family_t(AF_INET6)
        local.sin6_addr = GatewayRouterAdvertisementService.address(bytes: sourceBytes)
        local.sin6_scope_id = interfaceIndex
        let bound = withUnsafePointer(to: &local) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(fd, generic, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        if bound != 0 {
            let reason = String(cString: strerror(errno))
            close(fd)
            return "The IPv6 Router Advertisement socket could not be bound to \(sourceLinkLocal): \(reason)"
        }
        sendLock.lock()
        socketFD = fd
        sendLock.unlock()
        // The first advertisement goes out before the call returns, so that
        // a client that is already on the link learns the default route at
        // once and not after the first wait of the thread.
        refreshNeighbors()
        sendCycle(lifetime: lifetime)
        let thread = Thread { [weak self] in self?.run() }
        thread.start()
        return nil
    }

    // Stops the thread, sends the goodbye advertisement and closes the
    // socket. It may be called more than once.
    func stop() {
        sendLock.lock()
        if stopped {
            sendLock.unlock()
            return
        }
        stopped = true
        let fd = socketFD
        let targets = destinations
        socketFD = -1
        if fd >= 0 {
            for address in targets {
                guard let bytes = IPv6RouterAdvertisement.linkLocalBytes(address),
                      let packet = IPv6RouterAdvertisement.message(source: sourceBytes,
                                                                  destination: bytes,
                                                                  linkLayerAddress: linkLayerAddress,
                                                                  routerLifetime: 0) else { continue }
                // Two copies: a goodbye may be lost on the wireless link, and
                // the client would then keep the default route until the
                // lifetime of the last advertisement runs out.
                for _ in 0..<2 {
                    _ = send(packet, to: address, fd: fd)
                    usleep(50_000)
                }
            }
        }
        sendLock.unlock()
        if fd >= 0 { close(fd) }
        if !targets.isEmpty {
            logHandler("The IPv6 Router Advertisement was withdrawn from \(targets.joined(separator: ", ")).")
        }
    }

    // The thread of the service: one advertisement every interval, with
    // short steps of waiting so that stop() takes effect quickly.
    private func run() {
        var next = Date().addingTimeInterval(interval)
        while !isStopped() {
            let now = Date()
            if now >= next {
                sendCycle(lifetime: lifetime)
                next = Date().addingTimeInterval(interval)
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    private func isStopped() -> Bool {
        sendLock.lock()
        defer { sendLock.unlock() }
        return stopped
    }

    private func refreshNeighbors() {
        lastSnapshot = GatewayNeighborTable.snapshot(interface: interface)
        lastSnapshotAt = Date()
    }

    // Builds and sends one Router Advertisement to every resolved client.
    private func sendCycle(lifetime: UInt16) {
        if Date().timeIntervalSince(lastSnapshotAt) >= GatewayRouterAdvertisementService.snapshotAge {
            refreshNeighbors()
        }
        let resolved = GatewayNeighborTable.resolve(clients, snapshot: lastSnapshot)
        var failure = ""
        sendLock.lock()
        if stopped || socketFD < 0 {
            sendLock.unlock()
            return
        }
        destinations = resolved
        let fd = socketFD
        for address in resolved {
            guard let bytes = IPv6RouterAdvertisement.linkLocalBytes(address),
                  let packet = IPv6RouterAdvertisement.message(source: sourceBytes,
                                                              destination: bytes,
                                                              linkLayerAddress: linkLayerAddress,
                                                              routerLifetime: lifetime) else { continue }
            let sent = send(packet, to: address, fd: fd)
            if sent != packet.count {
                failure = "The IPv6 Router Advertisement to \(address) could not be sent: \(String(cString: strerror(errno)))"
            }
        }
        sendLock.unlock()

        if !failure.isEmpty {
            if failure != lastFailure {
                lastFailure = failure
                logHandler(failure)
            }
        } else if resolved.isEmpty {
            if loggedDestinations != ["(none)"] {
                loggedDestinations = ["(none)"]
                logHandler("No IPv6 Router Advertisement client of \(interface) could be resolved yet; the service will try again.")
            }
        } else if resolved != loggedDestinations {
            loggedDestinations = resolved
            lastFailure = ""
            logHandler("The IPv6 Router Advertisement is sent to \(resolved.joined(separator: ", ")) (router lifetime \(lifetime)s).")
        }
    }

    // Sends one packet to one link-local address on the interface of the
    // service. The caller holds sendLock.
    private func send(_ packet: [UInt8], to address: String, fd: Int32) -> Int {
        guard let bytes = IPv6RouterAdvertisement.linkLocalBytes(address) else { return -1 }
        var remote = sockaddr_in6()
        remote.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        remote.sin6_family = sa_family_t(AF_INET6)
        remote.sin6_addr = GatewayRouterAdvertisementService.address(bytes: bytes)
        remote.sin6_scope_id = interfaceIndex
        return packet.withUnsafeBytes { raw -> Int in
            withUnsafePointer(to: &remote) { pointer -> Int in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    sendto(fd, raw.baseAddress, raw.count, 0, generic, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }
    }

    private static func address(bytes: [UInt8]) -> in6_addr {
        var storage = in6_addr()
        withUnsafeMutableBytes(of: &storage) { raw in
            for index in 0..<min(16, bytes.count) { raw[index] = bytes[index] }
        }
        return storage
    }
}
