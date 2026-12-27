import Foundation
import Darwin

// The user-space side of the IPv6 web forwarder.
//
// The packet filter of macOS rewrites the destination of an IPv6 packet for
// a wildcard redirect without fixing the checksum of the transport, so the
// kernel drops the packet before it reaches the gateway. The helper catches
// the packet from the interface before the filter, gives the gateway a copy
// with the destination of this machine, the port of the gateway and a
// correct checksum, and lets the rules of the filter make the state that
// translates the answer back. The client is given a static neighbor entry
// for the address it sends from, because the answers of this machine leave
// through the neighbor cache of the interface, and the client of the network
// does not answer the solicitation for the temporary address of its own.
final class GatewayIPv6UserForwarder {

    // The address of the tunnel interface. It is only the interface by which
    // the corrected copy goes back into the kernel; the address is private
    // and is not a gateway of any client.
    static let utunAddress = "fd00:7072:6f78::1/64"

    private let interface: String
    private let redirectAddress: [UInt8]
    private let redirectPort: UInt16
    private let subnet: IPv6WebPacketRewriter.IPv6CIDR?
    private let allowedSources: [IPv6WebPacketRewriter.IPv6CIDR]
    private let deniedSources: [IPv6WebPacketRewriter.IPv6CIDR]
    private let ownAddresses: [[UInt8]]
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
    private var lastFailure = ""

    init?(interface: String,
          redirectAddressV6: String,
          redirectPort: Int,
          subnetV6: String,
          accessPolicy: GatewayAccessControl?,
          ownAddresses: [String],
          log: @escaping (String) -> Void) {
        guard !interface.isEmpty,
              redirectPort > 0, redirectPort < 65536,
              let address = IPv6WebPacketRewriter.ipv6Bytes(redirectAddressV6),
              let subnet = IPv6WebPacketRewriter.IPv6CIDR(subnetV6) else { return nil }
        self.interface = interface
        self.redirectAddress = address
        self.redirectPort = UInt16(redirectPort)
        self.subnet = subnet
        let sources = IPv6WebPacketRewriter.policySourcesV6(subnetV6: subnetV6, policy: accessPolicy)
        self.allowedSources = sources.allowed
        self.deniedSources = sources.denied
        var own: [[UInt8]] = [address]
        for text in ownAddresses {
            guard let bytes = IPv6WebPacketRewriter.ipv6Bytes(text), !own.contains(bytes) else { continue }
            own.append(bytes)
        }
        self.ownAddresses = own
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
            return "The IPv6 user-space forwarder could not make a tunnel: \(String(cString: strerror(errno)))"
        }
        let nameText = String(cString: name)
        guard let configured = ToolRunner.run("/sbin/ifconfig",
                                              [nameText, "inet6", GatewayIPv6UserForwarder.utunAddress, "up"]),
              configured.succeeded else {
            close(utun)
            return "The tunnel of the IPv6 user-space forwarder could not be configured."
        }
        let prefix = subnet?.prefixBytes ?? []
        let prefixToPass = prefix.isEmpty ? [UInt8(0)] : prefix
        var readLength: UInt32 = 0
        let bpf = interface.withCString { interfacePointer in
            prefixToPass.withUnsafeBufferPointer { prefixPointer in
                proxiroute_bpf_open(interfacePointer, prefixPointer.baseAddress,
                                    Int32(prefix.count), &readLength)
            }
        }
        guard bpf >= 0, readLength > 0 else {
            let reason = String(cString: strerror(errno))
            close(utun)
            return "The packet capture of the IPv6 user-space forwarder on \(interface) could not be opened: \(reason)"
        }
        stateLock.lock()
        utunFD = utun
        bpfFD = bpf
        bpfReadLength = readLength
        stateLock.unlock()
        let worker = Thread { [weak self] in self?.run() }
        worker.start()
        thread = worker
        logHandler("The IPv6 user-space forwarder is listening to \(interface) on \(nameText).")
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
        logHandler("The IPv6 user-space forwarder was stopped.")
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
                    logHandler("The IPv6 user-space forwarder could not read \(interface): \(String(cString: strerror(errno)))")
                }
                return
            }
        }
    }

    private func process(frame: [UInt8]) {
        guard let packet = IPv6WebPacketRewriter.ethernetIPv6Packet(from: frame),
              let addresses = IPv6WebPacketRewriter.addresses(of: packet) else { return }
        guard IPv6WebPacketRewriter.sourceIsAllowed(addresses.sourceBytes,
                                                    allowed: allowedSources,
                                                    denied: deniedSources) else { return }
        if let mac = IPv6WebPacketRewriter.ethernetSourceMAC(from: frame) {
            rememberNeighbor(address: addresses.source, mac: mac)
        }
        guard IPv6WebPacketRewriter.destinationNeedsUserForwarder(addresses.destinationBytes,
                                                                  subnet: subnet,
                                                                  ownAddresses: ownAddresses) else { return }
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
            let failure = "The IPv6 user-space forwarder could not put a packet of \(addresses.source) into this machine: \(String(cString: strerror(errno)))"
            if failure != lastFailure {
                lastFailure = failure
                logHandler(failure)
            }
            return
        }
        if injectedSources.insert(addresses.source).inserted {
            let destination = IPv6WebPacketRewriter.ipv6Text(redirectAddress) ?? "this machine"
            logHandler("The IPv6 user-space forwarder carries the web traffic of \(addresses.source) to \(destination):\(redirectPort).")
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
