import Foundation
import Darwin

// The user-space side of the web forwarder of the gateway.
//
// The packet filter of macOS rewrites the destination address of a web
// packet for a wildcard redirect without fixing the checksum of the
// transport, so the kernel drops the packet before it reaches the gateway.
// A client that got the address of this machine from the DNS of the gateway
// only needs its port changed, and that path works; a client that uses its
// own resolver or a hard-coded address sends to the real destination and
// needs the address changed.
//
// The helper catches the packet from the interface before the filter, gives
// the gateway a copy with the destination of this machine, the port of the
// gateway and a correct checksum, and lets the rules of the filter make the
// state that translates the answer back. Both IPv4 and IPv6 are carried
// here. For IPv6 the client is also given a static neighbor entry for the
// address it sends from, because the answers of this machine leave through
// the neighbor cache of the interface, and the client of the network does
// not answer the solicitation for the temporary address of its own.
final class GatewayIPv6UserForwarder {

    // The address of the tunnel interface. It is only the interface by which
    // the corrected copy goes back into the kernel; the address is private
    // and is not a gateway of any client.
    static let utunAddress = "fd00:7072:6f78::1/64"
    static let utunAddressV4 = "198.18.0.1/30"

    private let interface: String
    private let redirectAddress4: [UInt8]
    private let redirectPort: UInt16
    // The one client whose ePDG datagrams are carried, when the forwarder is
    // the Wi-Fi Calling one. Nil keeps the web traffic of the gateway.
    private let wfcClient4: [UInt8]?
    private let subnet4: IPv4WebPacketRewriter.IPv4CIDR
    private let allowedSources4: [IPv4WebPacketRewriter.IPv4CIDR]
    private let deniedSources4: [IPv4WebPacketRewriter.IPv4CIDR]
    private let ownAddresses4: [[UInt8]]
    private let proxyAddresses4: [[UInt8]]

    private let redirectAddress6: [UInt8]?
    private let subnet6: IPv6WebPacketRewriter.IPv6CIDR?
    private let allowedSources6: [IPv6WebPacketRewriter.IPv6CIDR]
    private let deniedSources6: [IPv6WebPacketRewriter.IPv6CIDR]
    private let ownAddresses6: [[UInt8]]
    private let proxyAddresses6: [[UInt8]]

    private let logHandler: (String) -> Void

    private let stateLock = NSLock()
    private var stopped = false
    private var utunFD: Int32 = -1
    private var bpfFD: Int32 = -1
    private var bpfReadLength: UInt32 = 0
    private var thread: Thread?
    private var addedNeighbors: [String: String] = [:]

    // Only the thread of the forwarder touches these.
    private var failedNeighbors = Set<String>()
    private var injectedSources = Set<String>()
    private var injectedSources4 = Set<String>()
    private var lastFailure = ""

    init?(interface: String,
          redirectAddressV4: String,
          redirectAddressV6: String?,
          redirectPort: Int,
          subnetV4: String,
          subnetV6: String?,
          proxyAddresses: [String],
          accessPolicy: GatewayAccessControl?,
          ownAddresses: [String],
          log: @escaping (String) -> Void,
          wfcClient: String? = nil) {
        guard !interface.isEmpty,
              redirectPort > 0, redirectPort < 65536,
              let address4 = IPv4WebPacketRewriter.ipv4Bytes(redirectAddressV4),
              let subnet4 = IPv4WebPacketRewriter.IPv4CIDR(subnetV4) else { return nil }
        var address6: [UInt8]? = nil
        var subnet6Object: IPv6WebPacketRewriter.IPv6CIDR? = nil
        var subnetText6: String? = nil
        if let text6 = redirectAddressV6 {
            guard let subnetText = subnetV6,
                  let bytes6 = IPv6WebPacketRewriter.ipv6Bytes(text6),
                  let cidr6 = IPv6WebPacketRewriter.IPv6CIDR(subnetText) else { return nil }
            address6 = bytes6
            subnet6Object = cidr6
            subnetText6 = subnetText
        }
        self.interface = interface
        self.redirectAddress4 = address4
        self.redirectPort = UInt16(redirectPort)
        self.subnet4 = subnet4
        self.wfcClient4 = wfcClient.flatMap { IPv4WebPacketRewriter.ipv4Bytes($0) }
        let sources4 = IPv4WebPacketRewriter.policySourcesV4(subnetV4: subnetV4, policy: accessPolicy)
        self.allowedSources4 = sources4.allowed
        self.deniedSources4 = sources4.denied

        if let subnetText = subnetText6 {
            let sources6 = IPv6WebPacketRewriter.policySourcesV6(subnetV6: subnetText, policy: accessPolicy)
            self.allowedSources6 = sources6.allowed
            self.deniedSources6 = sources6.denied
        } else {
            self.allowedSources6 = []
            self.deniedSources6 = []
        }
        self.redirectAddress6 = address6
        self.subnet6 = subnet6Object

        var own4: [[UInt8]] = [address4]
        var own6: [[UInt8]] = []
        if let address6 { own6.append(address6) }
        for text in ownAddresses {
            if let bytes = IPv4WebPacketRewriter.ipv4Bytes(text), !own4.contains(bytes) {
                own4.append(bytes)
            }
            if let bytes = IPv6WebPacketRewriter.ipv6Bytes(text), !own6.contains(bytes) {
                own6.append(bytes)
            }
        }
        self.ownAddresses4 = own4
        self.ownAddresses6 = own6

        var proxies4: [[UInt8]] = []
        var proxies6: [[UInt8]] = []
        for text in proxyAddresses {
            if let bytes = IPv4WebPacketRewriter.ipv4Bytes(text), !proxies4.contains(bytes) {
                proxies4.append(bytes)
            }
            if let bytes = IPv6WebPacketRewriter.ipv6Bytes(text), !proxies6.contains(bytes) {
                proxies6.append(bytes)
            }
        }
        self.proxyAddresses4 = proxies4
        self.proxyAddresses6 = proxies6
        self.logHandler = log
    }

    // Opens the tunnel and the packet capture and starts the thread.
    // Returns nil on success, or the reason it could not start.
    func start() -> String? {
        var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
        let utun = name.withUnsafeMutableBufferPointer { buffer -> Int32 in
            proxiroute_utun_create(buffer.baseAddress, buffer.count)
        }
        guard utun >= 0 else {
            return "The user-space web forwarder could not make a tunnel: \(String(cString: strerror(errno)))"
        }
        let nameText = String(cString: name)
        guard let configured = ToolRunner.run("/sbin/ifconfig",
                                              [nameText, "inet6", GatewayIPv6UserForwarder.utunAddress, "up"]),
              configured.succeeded else {
            close(utun)
            return "The tunnel of the user-space web forwarder could not be configured."
        }
        // The tunnel needs an address of both families: without an IPv4
        // address of its own the kernel drops the IPv4 packets written into
        // it instead of handing them to the local stack. Different versions
        // of ifconfig take the prefix in a different shape, so the shapes
        // are tried in turn.
        let v4Commands: [[String]] = [
            [nameText, "inet", "198.18.0.1", "198.18.0.2", "up"],
            [nameText, "inet", "198.18.0.1", "netmask", "255.255.255.252", "up"],
            [nameText, "inet", GatewayIPv6UserForwarder.utunAddressV4, "up"]
        ]
        var configured4 = false
        var v4Failure = "ifconfig did not run"
        for arguments in v4Commands {
            guard let answer = ToolRunner.run("/sbin/ifconfig", arguments) else {
                v4Failure = "ifconfig could not be started"
                continue
            }
            if answer.succeeded {
                configured4 = true
                break
            }
            v4Failure = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard configured4 else {
            close(utun)
            return "The IPv4 side of the tunnel of the user-space web forwarder could not be configured: \(v4Failure)"
        }
        let prefix4 = subnet4.prefixBytes
        let prefix6 = subnet6?.prefixBytes ?? []
        let prefix4ToPass = prefix4.isEmpty ? [UInt8(0)] : prefix4
        let prefix6ToPass = prefix6.isEmpty ? [UInt8(0)] : prefix6
        var readLength: UInt32 = 0
        let bpf = interface.withCString { interfacePointer in
            prefix4ToPass.withUnsafeBufferPointer { prefix4Pointer in
                prefix6ToPass.withUnsafeBufferPointer { prefix6Pointer in
                    proxiroute_bpf_open(interfacePointer,
                                        prefix4Pointer.baseAddress, Int32(prefix4.count),
                                        prefix6Pointer.baseAddress, Int32(prefix6.count),
                                        &readLength)
                }
            }
        }
        guard bpf >= 0, readLength > 0 else {
            let reason = String(cString: strerror(errno))
            close(utun)
            return "The packet capture of the user-space web forwarder on \(interface) could not be opened: \(reason)"
        }
        stateLock.lock()
        utunFD = utun
        bpfFD = bpf
        bpfReadLength = readLength
        stateLock.unlock()
        let worker = Thread { [weak self] in self?.run() }
        worker.start()
        thread = worker
        logHandler("The user-space web forwarder is listening to \(interface) on \(nameText).")
        return nil
    }

    // Stops the thread, closes the sockets and removes the neighbor entries
    // this forwarder made.
    func stop() {
        stateLock.lock()
        if stopped {
            stateLock.unlock()
            return
        }
        stopped = true
        stateLock.unlock()
        let deadline = Date().addingTimeInterval(1.5)
        while let worker = thread, !worker.isFinished, Date() < deadline {
            usleep(20_000)
        }
        stateLock.lock()
        let ufd = utunFD
        let bfd = bpfFD
        utunFD = -1
        bpfFD = -1
        bpfReadLength = 0
        let neighbors = Array(addedNeighbors.keys)
        addedNeighbors.removeAll()
        stateLock.unlock()
        if bfd >= 0 { close(bfd) }
        if ufd >= 0 { close(ufd) }
        for address in neighbors {
            var deleted = ToolRunner.run("/usr/sbin/ndp", ["-d", address])?.succeeded == true
            if !deleted {
                // The entry can still be in use by a flow that is closing.
                usleep(100_000)
                deleted = ToolRunner.run("/usr/sbin/ndp", ["-d", address])?.succeeded == true
            }
            if !deleted {
                logHandler("The IPv6 neighbor entry of \(address) could not be removed.")
            }
        }
        logHandler("The user-space web forwarder was stopped.")
    }

    deinit {
        stop()
    }

    private func isStopped() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    private func run() {
        var frame = [UInt8](repeating: 0, count: 65536)
        while !isStopped() {
            stateLock.lock()
            let fd = bpfFD
            let readLength = bpfReadLength
            stateLock.unlock()
            guard fd >= 0, readLength > 0 else { return }
            var received: UInt32 = 0
            let result = frame.withUnsafeMutableBufferPointer { buffer -> Int32 in
                proxiroute_bpf_read_packet(fd, readLength, buffer.baseAddress,
                                           UInt32(buffer.count), &received)
            }
            if result > 0 {
                process(frame: Array(frame[0..<Int(received)]))
            } else if result < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                if !isStopped() {
                    logHandler("The user-space web forwarder could not read \(interface): \(String(cString: strerror(errno)))")
                }
                return
            }
        }
    }

    private func process(frame: [UInt8]) {
        guard frame.count >= 14 else { return }
        if frame[12] == 0x08, frame[13] == 0x00 {
            processIPv4(frame: frame)
        } else if frame[12] == 0x86, frame[13] == 0xdd {
            processIPv6(frame: frame)
        }
    }

    private func processIPv4(frame: [UInt8]) {
        guard let packet = IPv4WebPacketRewriter.ethernetIPv4Packet(from: frame),
              let addresses = IPv4WebPacketRewriter.addresses(of: packet) else { return }
        if let client = wfcClient4 {
            // The Wi-Fi Calling forwarder only takes the datagrams of the
            // one client that the rules name.
            guard addresses.sourceBytes == client else { return }
        } else {
            guard IPv4WebPacketRewriter.sourceIsAllowed(addresses.sourceBytes,
                                                        allowed: allowedSources4,
                                                        denied: deniedSources4) else { return }
        }
        guard IPv4WebPacketRewriter.destinationNeedsUserForwarder(addresses.destinationBytes,
                                                                  subnet: subnet4,
                                                                  ownAddresses: ownAddresses4,
                                                                  proxyAddresses: proxyAddresses4) else { return }
        let isWifiCalling = wfcClient4 != nil
        guard let info = IPv4WebPacketRewriter.packetInfo(of: packet),
              isWifiCalling
                ? IPv4WebPacketRewriter.isWifiCallingDestination(protocolNumber: info.protocolNumber,
                                                                 destinationPort: info.destinationPort)
                : IPv4WebPacketRewriter.isWebDestination(protocolNumber: info.protocolNumber,
                                                         destinationPort: info.destinationPort) else { return }
        guard let rewritten = IPv4WebPacketRewriter.rewriteForRedirect(packet: packet,
                                                                       redirectAddress: redirectAddress4,
                                                                       redirectPort: redirectPort,
                                                                       wifiCalling: isWifiCalling) else { return }
        stateLock.lock()
        let fd = utunFD
        stateLock.unlock()
        guard fd >= 0 else { return }
        let result = rewritten.withUnsafeBufferPointer { buffer -> Int32 in
            proxiroute_utun_write_family(fd, Int32(AF_INET), buffer.baseAddress, buffer.count)
        }
        if result != 0 {
            let failure = "The user-space web forwarder could not put a packet of \(addresses.source) into this machine: \(String(cString: strerror(errno)))"
            if failure != lastFailure {
                lastFailure = failure
                logHandler(failure)
            }
            return
        }
        if injectedSources4.insert(addresses.source).inserted {
            let destination = IPv4WebPacketRewriter.ipv4Text(redirectAddress4) ?? "this machine"
            if isWifiCalling {
                logHandler("The user-space forwarder carries the Wi-Fi Calling datagrams of \(addresses.source) to \(destination):\(redirectPort).")
            } else {
                logHandler("The user-space forwarder carries the IPv4 web traffic of \(addresses.source) to \(destination):\(redirectPort).")
            }
        }
    }

    private func processIPv6(frame: [UInt8]) {
        guard wfcClient4 == nil else { return }
        guard let redirectAddress = redirectAddress6, subnet6 != nil else { return }
        guard let packet = IPv6WebPacketRewriter.ethernetIPv6Packet(from: frame),
              let addresses = IPv6WebPacketRewriter.addresses(of: packet) else { return }
        guard IPv6WebPacketRewriter.sourceIsAllowed(addresses.sourceBytes,
                                                    allowed: allowedSources6,
                                                    denied: deniedSources6) else { return }
        if let mac = IPv6WebPacketRewriter.ethernetSourceMAC(from: frame) {
            rememberNeighbor(address: addresses.source, mac: mac)
        }
        guard IPv6WebPacketRewriter.destinationNeedsUserForwarder(addresses.destinationBytes,
                                                                  subnet: subnet6,
                                                                  ownAddresses: ownAddresses6,
                                                                  proxyAddresses: proxyAddresses6) else { return }
        guard let info = IPv6WebPacketRewriter.packetInfo(of: packet),
              IPv6WebPacketRewriter.isWebDestination(nextHeader: info.nextHeader,
                                                     destinationPort: info.destinationPort) else { return }
        guard let rewritten = IPv6WebPacketRewriter.rewriteForRedirect(packet: packet,
                                                                       redirectAddress: redirectAddress,
                                                                       redirectPort: redirectPort) else { return }
        stateLock.lock()
        let fd = utunFD
        stateLock.unlock()
        guard fd >= 0 else { return }
        let result = rewritten.withUnsafeBufferPointer { buffer -> Int32 in
            proxiroute_utun_write(fd, buffer.baseAddress, buffer.count)
        }
        if result != 0 {
            let failure = "The user-space web forwarder could not put a packet of \(addresses.source) into this machine: \(String(cString: strerror(errno)))"
            if failure != lastFailure {
                lastFailure = failure
                logHandler(failure)
            }
            return
        }
        if injectedSources.insert(addresses.source).inserted {
            let destination = IPv6WebPacketRewriter.ipv6Text(redirectAddress) ?? "this machine"
            logHandler("The user-space forwarder carries the IPv6 web traffic of \(addresses.source) to \(destination):\(redirectPort).")
        }
    }

    // The answer of this machine to the client leaves through the neighbor
    // cache of the interface. The client does not answer the solicitation
    // for its temporary address, so the entry is set from the source address
    // and the link-layer address of the packet the client sent.
    private func rememberNeighbor(address: String, mac: String) {
        stateLock.lock()
        let existing = addedNeighbors[address]
        stateLock.unlock()
        guard existing != mac else { return }
        if failedNeighbors.contains(address) { return }
        let result = ToolRunner.run("/usr/sbin/ndp", ["-s", address, mac])
        if result?.succeeded == true {
            stateLock.lock()
            addedNeighbors[address] = mac
            stateLock.unlock()
            if existing == nil {
                logHandler("The IPv6 neighbor entry of \(address) was set for the user-space forwarder.")
            }
        } else {
            failedNeighbors.insert(address)
            if existing == nil {
                logHandler("The IPv6 neighbor entry of \(address) could not be set.")
            }
        }
    }
}
