import Foundation
import Darwin

// The part of the gateway mode that runs in the app.
//
// The helper of root does the three things that need root. This is the other
// half: the traffic of the network comes in here as connections, and this is
// where the bytes are carried.
//
// One connection goes like this:
//
//   1. the rules of the packet filter have redirected it, so it comes to the
//      port this program listens on;
//   2. the program asks the helper where the connection was going before it
//      was redirected. The client of the network says nothing about it, so
//      the kernel is the only one that knows, and the kernel only lets root
//      read it - which is why the question goes to the helper;
//   3. the rules of the app decide where the connection goes. They are the
//      rules of this machine, with one difference: a rule that names a
//      program is not about the traffic of a client, because a client of the
//      network has no program;
//   4. the program opens the connection to the far side and carries the
//      bytes both ways.
//
// The bytes are carried at the level of the bytes and not of the packets. The
// filter gives the reply of the client the address the client wanted to see,
// so the client never learns that its connection went through this machine.
final class GatewayDataPlane {

    // The port the redirected traffic comes in on.
    //
    // It is a port of the loopback: the filter sends the traffic of the
    // network there, and nothing else has to be able to reach it.
    static let redirectPort = 18081

    // How long a connection may say nothing before it is given up.
    //
    // A connection that is idle for a long time is a connection that is not
    // carrying anything, and a machine that is the gateway of a network may
    // have many of them.
    static let idleTimeout: TimeInterval = 300

    // Why the plane could not start.
    //
    // The reason is a word that can be shown to the person in front of the
    // window, so it is kept as a value and not as a number.
    struct Failure: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    // What the plane does with one connection.
    //
    // It is kept away from the sockets, because this is the part that has to
    // be right: it is the place where the rules of the app are read.
    struct Plan: Equatable {
        // where the connection was going before it was redirected
        let target: FlowTarget
        // where it goes now
        let upstream: RuleUpstream
        // why it does not go where the rule said, when that is so
        let note: String?
    }

    // The decision for one connection.
    //
    // The address is the one the connection was going to, and the names are
    // the ones that address is known by - the gateway mode learned them from
    // the dns of the clients. A rule that names a host is matched against
    // the names as well as against the address, and the proxy server is
    // asked for the name, so that the name is resolved where the proxy
    // server is and not here.
    static func plan(rules: [EngineRule],
                     proxies: [ProxyEndpoint],
                     chains: [String: [String]],
                     options: GatewayRouting.Options = GatewayRouting.Options(),
                     originalAddress: String,
                     originalPort: Int,
                     transport: FlowProtocol = .tcp,
                     names: [String] = []) -> Plan {
        let target = FlowTarget(name: names.first,
                                address: originalAddress,
                                aliases: Array(names.dropFirst()),
                                port: originalPort,
                                transport: transport)
        let decision = GatewayRouting.decide(rules: rules, proxies: proxies, chains: chains,
                                             options: options, target: target)
        return Plan(target: target, upstream: decision.upstream, note: decision.note)
    }

    // What the app knows about the traffic that goes through here.
    //
    // The rules are read by the threads of the connections, and they are
    // written by the window, so they have a lock of their own.
    private let stateLock = NSLock()
    private var rules: [EngineRule] = []
    private var proxies: [ProxyEndpoint] = []
    private var chains: [String: [String]] = [:]
    // the switches above the rules
    private var options = GatewayRouting.Options()

    // MARK: - the traffic of the terminals of the network

    // A connection of a terminal of the network.
    //
    // A terminal on the network has no program behind it, so its address is
    // what can be said about it - the same thing the proxy server says about
    // the clients that come to it.
    struct GatewayFlow {
        let id: UInt64
        // the address of the terminal the traffic came from
        let client: String
        // "TCP" or "UDP"
        let protocolName: String
        let destination: String
        let port: Int
        let proxy: String
        var bytesUp: Int64
        var bytesDown: Int64
        let startedAt: Date
        var lastActivity: Date
    }

    // What makes two flows of terminals the same.
    //
    // A terminal asks a resolver for a name with a new port every time, and
    // every one of those questions is a flow of its own. The flows that go
    // from the same terminal to the same place in the same way are the same
    // thing, and the window shows them as one row.
    struct GatewayFlowKey: Hashable {
        let client: String
        let protocolName: String
        let destination: String
        let port: Int
        let proxy: String

        // The key as one text, for the id of the row.
        var text: String {
            return "\(client)|\(protocolName)|\(destination)|\(port)|\(proxy)"
        }
    }

    // A row of the table of the terminals of the network.
    //
    // The flows that are the same are one row: a phone that asks for a name
    // every few seconds had a line of its own for every one of those
    // questions, and the list was a wall of the same line. The row keeps the
    // flows it stands for, so that the whole row can be closed and not only
    // one of the lines under it.
    struct GatewayFlowRow {
        // the id of the row. It is made of the key of the row and not of the
        // ids of the flows, so that the row keeps its place in the table
        // while the flows under it come and go.
        let id: UInt64
        // the address of the terminal the traffic came from
        let client: String
        // "TCP" or "UDP"
        let protocolName: String
        let destination: String
        let port: Int
        let proxy: String
        var bytesUp: Int64
        var bytesDown: Int64
        // when the oldest flow of the row started
        var startedAt: Date
        // when the newest flow of the row was last heard from
        var lastActivity: Date
        // how many flows the row stands for
        var connections: Int
        // the flows the row stands for
        var members: [UInt64]

        // The id of a row.
        //
        // The same key always gets the same id, and two different keys get
        // two different ids: the row is found again in the table, and the
        // rows do not tread on one another.
        static func id(for key: GatewayFlowKey) -> UInt64 {
            // the hash of fnv-1a: the same text always gives the same
            // number, and the numbers are spread out
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in key.text.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
            // the rows of the terminals get a range of their own, so that a
            // row is never a flow of the window that has the same number
            return hash & 0x3FFF_FFFF_FFFF_FFFF
        }
    }

    // What one proxy carried for one terminal.
    struct GatewayProxyTotal {
        // the address of the terminal the traffic came from
        let client: String
        let proxy: String
        let connections: Int
        let bytesUp: Int64
        let bytesDown: Int64
    }

    // The connections that are open right now, and what they carried.
    //
    // The traffic of the terminals of the network is counted here, and it is
    // shown in the window per source: the terminals are told apart by their
    // address, the same way the clients of the proxy server are told apart.
    private let trafficLock = NSLock()
    private var liveFlows: [UInt64: GatewayFlow] = [:]
    private var proxyTotals: [String: [String: (connections: Int, up: Int64, down: Int64)]] = [:]
    private var flowCounter: UInt64 = 0
    // The socket of every flow that is open, so that a flow can be ended
    // from the window. The traffic of a terminal of the network is carried
    // by this program, so unlike the traffic of the machine it can be ended
    // here.
    private var flowSockets: [UInt64: Int32] = [:]
    // The flow of datagrams that carries a flow of the window.
    //
    // A connection of a terminal is ended by shutting its socket down. A
    // flow of datagrams has no connection: the way it goes out is a socket
    // and a thread, and they are closed when the flow is ended.
    private var flowSessions: [UInt64: GatewayUDPSession] = [:]

    // Ends one flow of a terminal of the network.
    //
    // The socket of the terminal is shut down: the relay sees that the other
    // side is gone and ends the connection. The socket itself is closed by
    // the thread that carries it, so that it is closed once and once only.
    //
    // A flow of datagrams is ended by closing its way out: the thread of
    // the flow sees that the sockets are gone and ends. A terminal that
    // asks again gets a flow of its own - a question of a name is asked
    // over and over, and it is not a connection that can be closed for good.
    func terminate(flow id: UInt64) {
        trafficLock.lock()
        let socket = flowSockets[id]
        let session = flowSessions[id]
        trafficLock.unlock()
        if let session {
            session.terminate()
            return
        }
        guard let socket, socket >= 0 else { return }
        shutdown(socket, SHUT_RDWR)
    }

    // A connection opens a flow, and the flow is closed when it is over.
    private func openFlow(client: String, target: FlowTarget, upstream: RuleUpstream,
                          transport: FlowProtocol = .tcp, label: String? = nil) -> UInt64 {
        let now = Date()
        trafficLock.lock()
        flowCounter += 1
        let id = flowCounter
        let name = label ?? upstream.proxyName
        liveFlows[id] = GatewayFlow(id: id, client: client,
                                    protocolName: transport.rawValue,
                                    destination: target.proxyHost,
                                    port: target.port, proxy: name, bytesUp: 0, bytesDown: 0,
                                    startedAt: now, lastActivity: now)
        proxyTotals[client, default: [:]][name, default: (connections: 0, up: 0, down: 0)].connections += 1
        trafficLock.unlock()
        return id
    }

    // The bytes of a flow that is still open.
    private func countFlowBytes(_ flow: UInt64?, up: Int64 = 0, down: Int64 = 0) {
        guard let flow else { return }
        trafficLock.lock()
        if var entry = liveFlows[flow] {
            entry.bytesUp += up
            entry.bytesDown += down
            entry.lastActivity = Date()
            liveFlows[flow] = entry
        }
        trafficLock.unlock()
    }

    // The flow is over: it leaves the list of the open ones, and what it
    // carried goes into the total of its proxy, under its own terminal.
    private func closeFlow(_ flow: UInt64?) {
        trafficLock.lock()
        defer { trafficLock.unlock() }
        guard let flow else { return }
        flowSockets[flow] = nil
        flowSessions[flow] = nil
        guard let entry = liveFlows.removeValue(forKey: flow) else { return }
        var byProxy = proxyTotals[entry.client] ?? [:]
        var total = byProxy[entry.proxy, default: (connections: 0, up: 0, down: 0)]
        total.up += entry.bytesUp
        total.down += entry.bytesDown
        byProxy[entry.proxy] = total
        proxyTotals[entry.client] = byProxy
    }

    // The rows of the table of the terminals.
    //
    // The flows that are the same are one row. The rows come in the order
    // the flows came in, so that the newest traffic is on top.
    static func rows(of flows: [GatewayFlow]) -> [GatewayFlowRow] {
        var order: [GatewayFlowKey] = []
        var rows: [GatewayFlowKey: GatewayFlowRow] = [:]
        for flow in flows {
            let key = GatewayFlowKey(client: flow.client,
                                     protocolName: flow.protocolName,
                                     destination: flow.destination,
                                     port: flow.port,
                                     proxy: flow.proxy)
            if var row = rows[key] {
                // the row stands for one flow more
                row.bytesUp += flow.bytesUp
                row.bytesDown += flow.bytesDown
                row.connections += 1
                row.members.append(flow.id)
                if flow.startedAt < row.startedAt { row.startedAt = flow.startedAt }
                if flow.lastActivity > row.lastActivity { row.lastActivity = flow.lastActivity }
                rows[key] = row
            } else {
                order.append(key)
                rows[key] = GatewayFlowRow(id: GatewayFlowRow.id(for: key),
                                           client: flow.client,
                                           protocolName: flow.protocolName,
                                           destination: flow.destination,
                                           port: flow.port,
                                           proxy: flow.proxy,
                                           bytesUp: flow.bytesUp,
                                           bytesDown: flow.bytesDown,
                                           startedAt: flow.startedAt,
                                           lastActivity: flow.lastActivity,
                                           connections: 1,
                                           members: [flow.id])
            }
        }
        return order.compactMap { rows[$0] }
    }

    // The rows of the table of the terminals, as they are right now.
    func flowRows() -> [GatewayFlowRow] {
        trafficLock.lock()
        defer { trafficLock.unlock() }
        return GatewayDataPlane.rows(of: liveFlows.values.sorted { $0.id > $1.id })
    }

    // The traffic of the terminals of the network, as the window shows it.
    //
    // Every terminal has a line of its own: the terminals of the network are
    // counted apart from each other and from the traffic of this machine.
    func trafficSnapshot() -> (flows: [GatewayFlow], totals: [GatewayProxyTotal]) {
        trafficLock.lock()
        defer { trafficLock.unlock() }
        let flows = liveFlows.values.sorted { $0.id > $1.id }

        // The flows that are open right now still have to be counted: their
        // bytes have not been added to the total yet, they only go there when
        // they end.
        var totals = proxyTotals
        for flow in liveFlows.values {
            var byProxy = totals[flow.client] ?? [:]
            var total = byProxy[flow.proxy, default: (connections: 0, up: 0, down: 0)]
            total.up += flow.bytesUp
            total.down += flow.bytesDown
            byProxy[flow.proxy] = total
            totals[flow.client] = byProxy
        }

        var rows: [GatewayProxyTotal] = []
        for (client, byProxy) in totals {
            for (proxy, total) in byProxy {
                rows.append(GatewayProxyTotal(client: client, proxy: proxy,
                                              connections: total.connections,
                                              bytesUp: total.up, bytesDown: total.down))
            }
        }
        rows.sort { lhs, rhs in
            if lhs.client != rhs.client { return lhs.client < rhs.client }
            return lhs.proxy < rhs.proxy
        }
        return (flows, rows)
    }

    // The port the datagrams are taken in on.
    //
    // The port may be one the system gave, so it is asked of the socket.
    var datagramPort: Int {
        stateLock.lock()
        let fd = datagramFD
        stateLock.unlock()
        guard fd >= 0 else { return 0 }
        var storage = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &storage) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.getsockname(fd, generic, &length)
            }
        }
        guard ok == 0 else { return 0 }
        return Int(UInt16(bigEndian: storage.sin_port))
    }

    // The socket that waits for the traffic.
    private var listenFD: Int32 = -1
    // The socket that waits for the datagrams.
    private var datagramFD: Int32 = -1
    private var running = false

    // The flows of the datagrams, by the client they come from.
    //
    // A datagram of the network is one flow of one client: everything a
    // client sends from one port is one flow.
    private var udpSessions: [String: GatewayUDPSession] = [:]
    private let udpLock = NSLock()

    // The address the traffic of the network is redirected to.
    //
    // It is the address of this machine on the network of the clients, and
    // the kernel looks a flow up by it: the answer of the filter has to come
    // from the same place the traffic was sent to.
    private var redirectAddress: String = "127.0.0.1"
    // The port the traffic of the network is redirected to.
    private var redirectPort: Int = GatewayDataPlane.redirectPort

    // Every address of this machine.
    //
    // A client of the network may ask this machine for a name, and then the
    // query comes to an address of this machine. The query cannot be
    // answered by this machine - it would come back to where it started -
    // so it goes to a resolver of the system instead.
    private var ownAddresses: Set<String> = ["127.0.0.1"]

    // What the traffic has carried so far.
    private var connectionCount = 0
    private var bytesUp: Int64 = 0
    private var bytesDown: Int64 = 0

    // The lines of the log.
    var logHandler: ((String, String) -> Void)?

    // The question of where a connection was going.
    //
    // The helper answers it, because the kernel only lets root read the
    // states of the filter. A test can put another answerer here, so that the
    // part of the plane that does not need a machine can be checked.
    var lookupHandler: ((String, Int, String, Int, String) -> GatewayProtocol.Response)?

    // MARK: - the rules

    // The rules of the app, as the engine reads them.
    //
    // They are given again every time the gateway is turned on, because the
    // rules of the app may have been changed since the last time.
    func update(rules newRules: [EngineRule],
                proxies newProxies: [ProxyEndpoint],
                chains newChains: [String: [String]],
                options newOptions: GatewayRouting.Options = GatewayRouting.Options()) {
        stateLock.lock()
        rules = newRules
        proxies = newProxies
        chains = newChains
        options = newOptions
        stateLock.unlock()
    }

    // The rules as they are right now.
    private func snapshot() -> ([EngineRule], [ProxyEndpoint], [String: [String]], GatewayRouting.Options) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (rules, proxies, chains, options)
    }

    // MARK: - what the traffic has carried

    // How many connections have been carried, and how much they carried.
    var statistics: (connections: Int, up: Int64, down: Int64) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (connectionCount, bytesUp, bytesDown)
    }

    // MARK: - the life of the plane

    // Starts to listen for the traffic of the network.
    //
    // The port has to be listened on before the rules of the filter are put
    // in place: a client whose connection is redirected to a port that nobody
    // listens on is a client with no internet at all.
    //
    // The address is the address of this machine on the network of the
    // clients, and not the loopback. The filter sends the traffic of the
    // network to that address, and the answer of the filter comes back from
    // it: the answer has to come from the same place the traffic was sent
    // to, or the kernel does not recognise it as the answer of the traffic
    // it redirected, and the client sees the answer of somebody else.
    func start(port: Int = GatewayDataPlane.redirectPort,
               address: String = "127.0.0.1") -> Result<String, Failure> {
        stop()

        let result = LocalProxySocket.listen(address: address,
                                             port: port,
                                             interfaceName: nil)
        guard let fd = result.fd else {
            return .failure(Failure(result.reason ?? "The socket could not be made."))
        }

        // the datagrams come in on a socket of their own: a datagram is not a
        // connection, and a socket of connections cannot take one
        let datagrams = LocalProxySocket.listenUDP(address: address, port: port)
        guard let datagramFD = datagrams.fd else {
            Darwin.close(fd)
            return .failure(Failure(datagrams.reason ?? "The socket for the datagrams could not be made."))
        }

        stateLock.lock()
        listenFD = fd
        self.datagramFD = datagramFD
        redirectAddress = address
        redirectPort = port
        // The addresses of this machine are asked once and then kept: a
        // client that asks this machine for a name has to be told where the
        // query really goes, and the addresses of the machine do not change
        // while the gateway is on.
        ownAddresses = Set(LocalAddresses.all().map { $0.address } + ["127.0.0.1", address])
        running = true
        stateLock.unlock()

        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.stackSize = 512 * 1024
        thread.start()

        let datagramThread = Thread { [weak self] in
            self?.datagramLoop()
        }
        datagramThread.stackSize = 512 * 1024
        datagramThread.start()

        return .success("The gateway is listening on \(address):\(port).")
    }

    // Stops listening. The connections that are open are ended as well.
    func stop() {
        stateLock.lock()
        let wasRunning = running
        running = false
        let fd = listenFD
        let datagrams = datagramFD
        listenFD = -1
        datagramFD = -1
        stateLock.unlock()

        if wasRunning, fd >= 0 {
            // the accept in the thread comes back with an error, and the
            // thread ends
            shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        if wasRunning, datagrams >= 0 {
            shutdown(datagrams, SHUT_RDWR)
            Darwin.close(datagrams)
        }

        // the flows of the datagrams go with the socket they came in on
        udpLock.lock()
        let sessions = udpSessions.values
        udpSessions.removeAll()
        udpLock.unlock()
        for session in sessions {
            session.close()
        }
    }

    private var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    // MARK: - accepting

    private func acceptLoop() {
        while isRunning {
            // A thread of Foundation has no pool of its own: what the system
            // hands over is given back when a pool is emptied, and a thread
            // without a pool never empties one. Every client that comes in
            // starts a thread of its own, and the round runs inside a pool of
            // its own, so what the round made is given back when it is over.
            var keepGoing = true
            autoreleasepool {
                stateLock.lock()
                let fd = listenFD
                stateLock.unlock()
                if fd < 0 { keepGoing = false; return }

                var address = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let client = withUnsafeMutablePointer(to: &address) { pointer -> Int32 in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        Darwin.accept(fd, generic, &length)
                    }
                }
                if client < 0 {
                    if errno == EINTR { return }
                    keepGoing = false
                    return
                }

                let thread = Thread { [weak self] in
                    // The thread of the client has a pool of its own as well:
                    // what it reads while it serves the client is given back
                    // when the client is gone.
                    autoreleasepool {
                        self?.handle(client: client)
                    }
                }
                thread.stackSize = 512 * 1024
                thread.start()
            }
            if !keepGoing { break }
        }
    }

    // MARK: - the datagrams

    // The datagrams of the network come in here.
    //
    // A datagram is not a connection: it has no opening and no closing, and
    // the client says nothing about where it was going. The kernel is the
    // only one that knows, and it is asked once for every flow.
    private func datagramLoop() {
        var buffer = [UInt8](repeating: 0, count: 65535)
        while isRunning {
            // A thread of Foundation has no pool of its own: what the system
            // hands over is given back when a pool is emptied, and a thread
            // without a pool never empties one. The round runs inside a pool
            // of its own, so what the round made is given back when it is
            // over.
            var keepGoing = true
            autoreleasepool {
                stateLock.lock()
                let fd = datagramFD
                stateLock.unlock()
                if fd < 0 { keepGoing = false; return }

                var from = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &from) { pointer -> Int in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        Darwin.recvfrom(fd, &buffer, buffer.count, 0, generic, &length)
                    }
                }
                if count < 0 {
                    if errno == EINTR { return }
                    keepGoing = false
                    return
                }
                if count == 0 { return }

                handle(datagram: Data(buffer[0..<count]), from: from)
            }
            if !keepGoing { break }
        }
    }

    // One datagram of the network.
    private func handle(datagram: Data, from client: sockaddr_in) {
        guard let flow = session(for: client) else { return }
        if flow.enqueue(datagram) { return }
        // The flow was over when the datagram came in: it had given its
        // answer and was closing. The question of the terminal must not be
        // lost, so the flow is taken out of the place it is kept and a new
        // one takes the datagram.
        forget(session: flow)
        guard let fresh = session(for: client) else { return }
        _ = fresh.enqueue(datagram)
    }

    // A flow of datagrams that is over leaves the place it is kept.
    private func forget(session: GatewayUDPSession) {
        udpLock.lock()
        if let held = udpSessions[session.key], held === session {
            udpSessions.removeValue(forKey: session.key)
        }
        udpLock.unlock()
    }

    // The flow of a client.
    //
    // The flow is made when the first datagram of the client comes in, and it
    // is kept until it has been quiet for a while. The flows that are quiet
    // are given up from time to time, and there is a cap on how many there
    // may be.
    private func session(for client: sockaddr_in) -> GatewayUDPSession? {
        let key = GatewayUDPSession.key(for: client)

        udpLock.lock()
        let held = udpSessions[key]
        udpLock.unlock()
        if let held {
            // A flow that is over takes no datagram any more. The terminal
            // that asked again is given a flow of its own.
            if !held.isClosed { return held }
            forget(session: held)
        }

        stateLock.lock()
        let fd = datagramFD
        let address = redirectAddress
        let port = redirectPort
        stateLock.unlock()
        guard fd >= 0 else { return nil }

        let made = GatewayUDPSession(clientAddress: client, listenFD: fd) { [weak self] host, clientPort, question in
            guard let self else { return nil }
            return self.planForDatagram(clientAddress: host, clientPort: clientPort,
                                        redirectAddress: address, redirectPort: port,
                                        question: question)
        }
        // the bytes of the flow go into the count of the terminal it came from
        made.counter = { [weak self] flow, up, down in
            self?.countFlowBytes(flow, up: up, down: down)
        }

        udpLock.lock()
        // two datagrams of the same client may come in at the same moment,
        // and there is one flow for both of them
        if let existing = udpSessions[key] {
            udpLock.unlock()
            if !existing.isClosed {
                made.close()
                return existing
            }
            // the flow that was there is over: the new one takes its place
            forget(session: existing)
        }
        let full = udpSessions.count >= GatewayUDPSession.flowLimit
        udpLock.unlock()

        if full {
            // the machine that is the gateway of a big network has many
            // flows, and the quiet ones are given up to make room
            log("There are already \(GatewayUDPSession.flowLimit) flows of datagrams: the quiet ones are given up",
                level: "WARN")
            giveUpQuietFlows()
        }

        udpLock.lock()
        if let existing = udpSessions[key], !existing.isClosed {
            udpLock.unlock()
            made.close()
            return existing
        }
        udpSessions[key] = made
        udpLock.unlock()

        // The window is told which flow of the window this flow of datagrams
        // carries, so that the row of the terminal can be closed from the
        // window.
        made.onOpened = { [weak self] flow in
            guard let self, let flow else { return }
            self.trafficLock.lock()
            self.flowSessions[flow] = made
            self.trafficLock.unlock()
        }

        // the flow takes itself out of the place it is kept when it is over,
        // and what it carried goes into the count of its terminal
        made.onEnded = { [weak self] ended, flow in
            guard let self else { return }
            self.udpLock.lock()
            self.udpSessions.removeValue(forKey: ended)
            self.udpLock.unlock()
            self.closeFlow(flow)
        }

        made.start()
        return made
    }

    // Where the datagrams of a flow go.
    //
    // The kernel is asked where the datagram was going before the filter
    // redirected it, and the rules of the app say where it goes now.
    private func planForDatagram(clientAddress: String, clientPort: Int,
                                  redirectAddress: String, redirectPort: Int,
                                  question: Data?) -> GatewayUDPSession.Plan? {
        let answer = askWhereItWasGoing(peer: (clientAddress, clientPort),
                                        local: (redirectAddress, redirectPort),
                                        transport: "UDP")
        guard answer.ok,
              let originalAddress = answer.originalAddress,
              let originalPort = answer.originalPort else {
            let reason = answer.message ?? "the kernel did not say where the datagram was going"
            log("The datagrams of \(clientAddress) were dropped: \(reason)", level: "ERROR")
            return nil
        }

        // The query for a name that was meant for this machine goes to a
        // resolver of the system instead. It cannot be answered here: the
        // answer would come back to where the query started, and the client
        // would wait for ever.
        let destination = dnsDestination(for: originalAddress, port: originalPort)

        let (allRules, allProxies, allChains, allOptions) = snapshot()
        let plan = GatewayDataPlane.plan(rules: allRules, proxies: allProxies, chains: allChains,
                                         options: allOptions,
                                         originalAddress: destination, originalPort: originalPort,
                                         transport: .udp)
        if let note = plan.note {
            log(note, level: "WARN")
        }
        // A query for a name is answered by the dns of this app, when the
        // policy says the names are resolved from somewhere else. The window
        // says so, so that a person who wonders why the query of a terminal
        // does not go to the resolver of the network can see where the answer
        // came from.
        let askedName = question.flatMap { DNSParser.questionName($0) }
        let answersWithDNS = GatewayDNS.isDNS(port: originalPort)
            && GatewayDNSChannel.answers(name: askedName)
        log("A query of \(clientAddress) for \(askedName ?? "a name that is not in the question") on port \(originalPort): "
            + (answersWithDNS ? "the dns of this app answers it" : "the question goes to the resolver of the network"),
            level: "INFO")
        // A datagram flow that is blocked opens no flow: the window shows the
        // traffic that is carried, and a blocked flow carries nothing.
        var flow: UInt64? = nil
        if case .blocked = plan.upstream {
            flow = nil
        } else {
            flow = openFlow(client: clientAddress, target: plan.target, upstream: plan.upstream,
                            transport: .udp,
                            label: answersWithDNS ? GatewayDNSChannel.label : nil)
        }
        return GatewayUDPSession.Plan(target: plan.target, upstream: plan.upstream,
                                      note: plan.note, flow: flow,
                                      answersWithDNS: answersWithDNS)
    }

    // Where a query for a name really goes.
    //
    // A client of the network may use this machine as its resolver, and then
    // the query comes to an address of this machine. The answer cannot come
    // from here: it would come back to where the query started, and the
    // client would wait for ever. A resolver of the system is asked instead,
    // and it is the one the machine itself uses.
    private func dnsDestination(for address: String, port: Int) -> String {
        guard GatewayDNS.isDNS(port: port), isOwnAddress(address) else { return address }
        guard let resolver = GatewayDNS.systemResolver() else { return address }
        return resolver
    }

    // Whether the address is one of this machine.
    private func isOwnAddress(_ address: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return ownAddresses.contains(address)
    }

    // The flows that have been quiet for too long are given up.
    //
    // A flow of udp has no closing, so the silence is the only sign that it
    // is over.
    func giveUpQuietFlows() {
        udpLock.lock()
        let quiet = udpSessions.values.filter { $0.idleTime() > GatewayUDPSession.idleTimeout }
        for flow in quiet {
            udpSessions.removeValue(forKey: flow.key)
        }
        udpLock.unlock()
        for flow in quiet {
            flow.close()
        }
    }

    // MARK: - one connection

    private func handle(client fd: Int32) {
        defer { Darwin.close(fd) }

        // A client that goes away while the bytes are being written must not
        // take the app down with a signal.
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        guard let peer = GatewayDataPlane.peer(of: fd) else { return }
        guard let local = GatewayDataPlane.local(of: fd) else { return }

        // Where the connection was going before it was redirected.
        //
        // The question names the two ends of the connection the way the
        // socket sees them: the client on one side, and the port of this
        // program on the other. That is the way the kernel keeps the state of
        // a redirected connection, and it is the way it gives the place back.
        let answer = askWhereItWasGoing(peer: peer, local: local)
        guard answer.ok,
              let originalAddress = answer.originalAddress,
              let originalPort = answer.originalPort else {
            let reason = answer.message ?? "the kernel did not say where the connection was going"
            log("The connection of \(peer.address) was closed: \(reason)", level: "ERROR")
            return
        }

        // Where the traffic was really going.
        //
        // The clients of the network are given the address of this machine,
        // so that the filter of the system only has to change the port of
        // the traffic and not its address. The traffic arrives here without
        // saying where it was going - the name the client asked for became
        // an address of this machine - and the name in the first message of
        // the client says where it was going after all.
        var address = originalAddress
        var port = originalPort
        var names: [String] = []
        var head = Data()

        if isOwnAddress(originalAddress), !GatewayDNS.isDNS(port: originalPort) {
            guard let first = peek(fd: fd), let name = GatewayDataPlane.name(in: first) else {
                log("The connection of \(peer.address) was closed: the name of the place is not in the first message",
                    level: "ERROR")
                return
            }
            head = first
            let real = GatewayDNS.addresses(for: name)
            address = real.first ?? originalAddress
            names = [name]
            // The other names of the same place are there for the rules to
            // match against.
            for other in GatewayDNS.names(for: address) where other != name {
                names.append(other)
            }
        } else if GatewayDNS.isDNS(port: originalPort), isOwnAddress(originalAddress) {
            // A question of a name that came over tcp.
            //
            // The dns of this app answers it: the name goes out inside the
            // encrypted part, and the answer is the one the traffic of the
            // terminal can be routed by.
            if answerQuestionOverTCP(fd: fd, peer: peer.address) { return }
            // The question is not one of ours: it goes the way it went
            // before, to the resolver of the network.
            names = GatewayDNS.names(for: originalAddress)
        } else {
            // The names the address is known by. They were learned from the
            // dns of the clients, and they are what a rule that names a host
            // is matched against.
            names = GatewayDNS.names(for: originalAddress)
        }

        let (allRules, allProxies, allChains, allOptions) = snapshot()
        // A query for a name that was meant for this machine goes to a
        // resolver of the system instead.
        let destination = dnsDestination(for: address, port: port)
        let plan = GatewayDataPlane.plan(rules: allRules, proxies: allProxies, chains: allChains,
                                         options: allOptions,
                                         originalAddress: destination, originalPort: port,
                                         names: names)
        if let note = plan.note {
            // the reason the traffic did not go where the rule said is worth
            // a line in the log: a rule that points at something that is not
            // there is a rule that does not do what it says
            log(note, level: "WARN")
        }

        switch plan.upstream {
        case .blocked:
            log("The connection of \(peer.address) to \(plan.target.text) was blocked by a rule", level: "INFO")
            return
        default:
            break
        }

        guard let upstreamFD = dial(plan.upstream, target: plan.target) else {
            log("The connection of \(peer.address) to \(plan.target.text) could not be made", level: "ERROR")
            return
        }

        // The connection opens a flow: the window shows it, and the terminal
        // it came from is told apart from the other terminals by its address.
        let flow = openFlow(client: peer.address, target: plan.target, upstream: plan.upstream)
        // the socket of the terminal is kept, so that the flow can be ended
        // from the window
        trafficLock.lock()
        flowSockets[flow] = fd
        trafficLock.unlock()

        stateLock.lock()
        connectionCount += 1
        stateLock.unlock()

        log("The connection of \(peer.address) to \(plan.target.text) goes \(description(of: plan.upstream))", level: "INFO")
        relay(client: fd, upstream: upstreamFD, dns: GatewayDNS.isDNS(port: plan.target.port), head: head, flow: flow)
    }

    // A question of a name that came over tcp.
    //
    // The question is asked of the resolvers of the policy over tls, and the
    // answer is given to the terminal: the name goes out inside the
    // encrypted part, and the answer is the one the traffic of the terminal
    // can be routed by.
    //
    // The question is read whole: a question of dns over tcp has its two
    // byte length in front of it, and the name is in the message that
    // follows.
    //
    // The answer is false when the question is not ours to answer: a name on
    // the exclusion list is answered by the resolver of the network, and the
    // policy of the app may say that the app answers no name at all.
    private func answerQuestionOverTCP(fd: Int32, peer: String) -> Bool {
        guard let framed = readDNSMessage(fd) else { return false }
        let question = Data(framed.dropFirst(2))
        let name = DNSParser.questionName(question)
        guard GatewayDNSChannel.answers(name: name) else { return false }
        guard let answer = GatewayDNSBridge.shared.ask(question, name: name) else {
            log("The question of \(peer) for \(name ?? "a name") was not answered: "
                + "the name was not asked in plain text", level: "WARN")
            // The client is told that the question could not be answered.
            //
            // The old answer to that was nothing at all, and a client of dns
            // over tcp that gets nothing waits for its own timeout. The
            // answer that says "the question was not answered" ends the wait
            // at once, and the client can ask again.
            guard let failure = DNSParser.serverFailure(question) else { return true }
            var out = Data()
            out.append(UInt8((failure.count >> 8) & 0xFF))
            out.append(UInt8(failure.count & 0xFF))
            out.append(failure)
            out.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = Darwin.write(fd, base, raw.count)
            }
            return true
        }
        // The answer of a resolver is where the name and the address are said
        // together. The gateway mode remembers it, and the rules that name a
        // host have something to match against afterwards.
        GatewayDNS.record(answer: answer)
        var payload = answer
        // The clients are given the address of this machine, so that the
        // filter of the system only has to change the port of the traffic and
        // not its address. The answer is changed to match.
        if let given = GatewayDNS.addressGivenToClients,
           let rewritten = DNSParser.rewriteAddresses(payload, to: given) {
            payload = rewritten
        }
        // The answer goes back with its two byte length in front: that is
        // what dns over tcp is.
        var out = Data()
        out.append(UInt8((payload.count >> 8) & 0xFF))
        out.append(UInt8(payload.count & 0xFF))
        out.append(payload)
        out.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = Darwin.write(fd, base, raw.count)
        }
        log("The question of \(peer) for \(name ?? "a name") is answered over tls", level: "INFO")
        return true
    }

    // One message of dns over tcp.
    //
    // The two bytes in front say how long the message is. The socket waits a
    // moment and gives up: a client that connects and says nothing is not a
    // client that can be answered.
    private func readDNSMessage(_ fd: Int32) -> Data? {
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        defer {
            // The timeout is cleared on purpose: the answer is being read now,
            // and the connection has to be able to wait as long as it lives.
            tv = timeval(tv_sec: 0, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        }
        var head = [UInt8](repeating: 0, count: 2)
        var got = 0
        while got < 2 {
            let count = Darwin.read(fd, &head[got], 2 - got)
            if count > 0 {
                got += count
                continue
            }
            if count < 0, errno == EINTR { continue }
            return nil
        }
        let length = (Int(head[0]) << 8) | Int(head[1])
        guard length > 0, length <= 65535 else { return nil }
        var message = [UInt8](repeating: 0, count: length)
        got = 0
        while got < length {
            let count = Darwin.read(fd, &message[got], length - got)
            if count > 0 {
                got += count
                continue
            }
            if count < 0, errno == EINTR { continue }
            return nil
        }
        var out = Data(head)
        out.append(contentsOf: message)
        return out
    }

    // The first bytes of a connection.
    //
    // The bytes are read out of the socket and kept, because they are the
    // beginning of the conversation and have to be sent on. The wait is
    // short: a client sends its first message as soon as the connection is
    // there.
    private func peek(fd: Int32, limit: Int = 8192, timeout: TimeInterval = 3) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var out = Data()

        // The socket waits a little and then gives up. The wait is the limit
        // of the whole thing: a client sends its first message as soon as the
        // connection is there, and one that does not is a client that cannot
        // be sent anywhere.
        var tv = SocketTimeout.timeValue(timeout)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        defer {
            // The timeout is cleared on purpose: the client is being read
            // now, and the connection has to be able to wait as long as it lives.
            tv = timeval(tv_sec: 0, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        }

        while out.count < limit {
            let room = min(buffer.count, limit - out.count)
            let count = Darwin.recv(fd, &buffer, room, 0)
            if count > 0 {
                out.append(contentsOf: buffer[0..<count])
                // the name is usually in the first bytes, and there is no
                // need to wait for more when it is already there
                if GatewayDataPlane.name(in: out) != nil { break }
                continue
            }
            if count < 0 && errno == EINTR { continue }
            break
        }
        return out.isEmpty ? nil : out
    }

    // The name of the place the client wants.
    //
    // The handshake of tls says it in the clear, in the extension that is
    // called the server name, and an http request says it in the line of the
    // host. Nothing else says it, and a connection that says nothing cannot
    // be sent anywhere.
    static func name(in first: Data) -> String? {
        if let server = TLSClientHello.serverName(in: first) { return server }
        return httpHost(in: first)
    }

    // The host of an http request.
    //
    // The headers of a request are text, and the body that may follow them
    // is not: a request that carries a key or a picture is not text from the
    // first byte to the last one.
    //
    // A reading that gives up on a byte that is not text throws the whole
    // message away, and with it the name of the place the client wanted to
    // go - and the gateway then closes the connection of a client that did
    // nothing wrong. It was measured on the nineteenth of November: the
    // phone of the network sent a POST of WeChat whose body was not text,
    // and the gateway closed the connection three seconds later with "the
    // name of the place is not in the first message".
    //
    // So the headers are taken and the body is left where it is: the message
    // is cut where the headers end, and what is left is read without giving
    // up on a byte.
    private static func httpHost(in first: Data) -> String? {
        let text = String(decoding: headers(of: first), as: UTF8.self)
        let verbs = ["GET ", "POST ", "HEAD ", "PUT ", "OPTIONS ", "DELETE ", "PATCH "]
        guard verbs.contains(where: { text.hasPrefix($0) }) else { return nil }
        for line in text.split(separator: "\r\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("host:") else { continue }
            var host = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            // the line may carry the port with the name
            if let colon = host.lastIndex(of: ":") { host = String(host[host.startIndex..<colon]) }
            host = host.trimmingCharacters(in: .whitespaces)
            return host.isEmpty ? nil : host.lowercased()
        }
        return nil
    }

    // The headers of a message, without the body that may follow them.
    //
    // The headers end where the empty line is. A message that has not been
    // read whole has no empty line yet, and what there is then is used as it
    // is - the name of the place is looked for in it, and the bytes that
    // were read are the bytes that are sent on.
    private static func headers(of first: Data) -> Data {
        let limited = Data(first.prefix(2048))
        guard let end = limited.range(of: Data([13, 10, 13, 10]))?.lowerBound else { return limited }
        return limited.subdata(in: 0..<end)
    }

    // The question to the helper.
    //
    // It is not private, because a test asks it as well: the question is
    // what the plane asks the kernel, and a question that is wrong is a
    // question that is wrong in one place only.
    func askWhereItWasGoing(peer: (address: String, port: Int),
                             local: (address: String, port: Int),
                             transport: String = "TCP") -> GatewayProtocol.Response {
        if let lookupHandler {
            return lookupHandler(peer.address, peer.port, local.address, local.port, transport)
        }
        return GatewayHelperClient.lookup(clientAddress: peer.address, clientPort: peer.port,
                                          destinationAddress: local.address, destinationPort: local.port,
                                          transport: transport).response
    }

    // The way out.
    private func dial(_ upstream: RuleUpstream, target: FlowTarget) -> Int32? {
        switch upstream {
        case .blocked:
            return nil
        case .direct:
            let result = LocalProxySocket.connect(host: target.directHost, port: target.port, timeout: 15)
            return result.fd
        case .proxy(let endpoint):
            return LocalProxyDialer.connectAndGreet(endpoint: endpoint, target: target)
        case .chain(let hops):
            return dialChain(hops, target: target)
        }
    }

    // A chain is walked through one proxy at a time: every proxy but the last
    // one is asked to reach the next one, and the last one is asked to reach
    // the place the client wanted to go.
    private func dialChain(_ hops: [ProxyEndpoint], target: FlowTarget) -> Int32? {
        return LocalProxyDialer.connectAndGreetChain(hops: hops, target: target)
    }

    // MARK: - the relay

    // The traffic goes both ways until one of the sides stops.
    //
    // The idle time is the limit of the wait: a client that goes away without
    // closing the connection does not stay open for ever.
    private func relay(client fd: Int32, upstream upstreamFD: Int32, dns: Bool = false, head: Data = Data(),
                       flow: UInt64? = nil) {
        defer { Darwin.close(upstreamFD) }
        // The flow is over when the connection is: what it carried goes into
        // the total of its proxy.
        defer { closeFlow(flow) }
        LocalProxySocket.clearTimeout(fd)
        LocalProxySocket.clearTimeout(upstreamFD)

        // The first bytes of the client were read out of the socket before
        // the way out was known. They are the beginning of the conversation
        // and go first.
        if !head.isEmpty {
            var sent = 0
            let raw = [UInt8](head)
            while sent < raw.count {
                let written = raw.withUnsafeBytes { pointer -> Int in
                    guard let base = pointer.baseAddress else { return -1 }
                    return Darwin.send(upstreamFD, base.advanced(by: sent), raw.count - sent, 0)
                }
                if written <= 0 {
                    if errno == EINTR { continue }
                    return
                }
                sent += written
            }
            // the bytes that went up are counted here as well: they were read
            // out of the socket of the terminal before the relay began
            countBytes(up: raw.count, down: 0)
            countFlowBytes(flow, up: Int64(raw.count), down: 0)
        }

        var fds = [
            pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: upstreamFD, events: Int16(POLLIN), revents: 0)
        ]
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)

        // The answer of a resolver, when the flow is a flow of dns.
        //
        // A resolver that is asked over tcp says how long the message is in
        // front of the message, and the message itself follows. The bytes are
        // held until all of a message is there: the addresses in it have to
        // be changed before the client sees them, and a message that is only
        // half here cannot be changed. The name is taken out of the message
        // on the way: it is the only place the name is said.
        var dnsBuffer = Data()

        while isRunning {
            fds[0].revents = 0
            fds[1].revents = 0
            let ready = poll(&fds, 2, SocketTimeout.milliseconds(GatewayDataPlane.idleTimeout))
            if ready <= 0 { break }

            for index in 0..<2 {
                guard fds[index].revents != 0 else { continue }
                let from = index == 0 ? fd : upstreamFD
                let to = index == 0 ? upstreamFD : fd

                let count = Darwin.recv(from, &buffer, buffer.count, 0)
                if count <= 0 {
                    if errno == EINTR { continue }
                    // one of the two sides is done: the other one is told that
                    // there will be no more, and the connection ends
                    Darwin.shutdown(to, SHUT_WR)
                    return
                }

                // The answer of the resolver comes back this way, and it is
                // changed before the client sees it: the client is given the
                // address of this machine, so that the filter of the system
                // only has to change the port of the traffic and not its
                // address.
                if dns, index == 1 {
                    dnsBuffer.append(contentsOf: buffer[0..<count])
                    var out = Data()
                    while let message = GatewayDataPlane.takeDNSMessage(&dnsBuffer) {
                        out.append(message)
                    }
                    if !out.isEmpty {
                        let raw = [UInt8](out)
                        var sent = 0
                        while sent < raw.count {
                            let written = raw.withUnsafeBytes { pointer -> Int in
                                guard let base = pointer.baseAddress else { return -1 }
                                return Darwin.send(to, base.advanced(by: sent), raw.count - sent, 0)
                            }
                            if written <= 0 {
                                if errno == EINTR { continue }
                                return
                            }
                            sent += written
                        }
                    }
                    countBytes(up: 0, down: count)
                    continue
                }

                var sent = 0
                while sent < count {
                    let written = buffer.withUnsafeBytes { raw -> Int in
                        guard let base = raw.baseAddress else { return -1 }
                        return Darwin.send(to, base.advanced(by: sent), count - sent, 0)
                    }
                    if written <= 0 {
                        if errno == EINTR { continue }
                        return
                    }
                    sent += written
                }
                countBytes(up: index == 0 ? count : 0, down: index == 0 ? 0 : count)
                // the bytes of the flow of the terminal, for the window
                countFlowBytes(flow, up: Int64(index == 0 ? count : 0), down: Int64(index == 0 ? 0 : count))
            }
        }
    }

    // One message of a flow of dns over tcp.
    //
    // The message says how long it is in front of it, and it is only taken
    // out of the bytes when all of it has come. The name is remembered with
    // the addresses it really stood for, and the addresses in the message are
    // changed to the address of this machine - the client is told that, and
    // its traffic comes here.
    //
    // It says nothing when the message is not all there yet.
    private static func takeDNSMessage(_ buffer: inout Data) -> Data? {
        guard buffer.count >= 2 else { return nil }
        let start = buffer.startIndex
        let length = Int(buffer[start]) << 8 | Int(buffer[start + 1])
        guard length > 0, buffer.count >= length + 2 else { return nil }
        let message = Data(buffer[(start + 2)..<(start + length + 2)])
        buffer.removeSubrange(start..<(start + length + 2))

        // The name is said here and nowhere else, so it is remembered with
        // the addresses it really stood for.
        GatewayDNS.record(answer: message)

        // The client is given the address of this machine.
        var answer = message
        if let given = GatewayDNS.addressGivenToClients,
           let rewritten = DNSParser.rewriteAddresses(message, to: given) {
            answer = rewritten
        }

        // The message goes back in front of the length that says how long it
        // is: the answer may be shorter than the one that came.
        var framed = Data()
        framed.append(UInt8((answer.count >> 8) & 0xFF))
        framed.append(UInt8(answer.count & 0xFF))
        framed.append(answer)
        return framed
    }

    private func countBytes(up: Int, down: Int) {
        stateLock.lock()
        bytesUp += Int64(up)
        bytesDown += Int64(down)
        stateLock.unlock()
    }

    // MARK: - the ends of a connection

    // The other end of a connection, as the socket sees it.
    static func peer(of fd: Int32) -> (address: String, port: Int)? {
        var storage = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &storage) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.getpeername(fd, generic, &length)
            }
        }
        guard ok == 0 else { return nil }
        return (text(of: storage), Int(UInt16(bigEndian: storage.sin_port)))
    }

    // This end of a connection, as the socket sees it.
    //
    // For a redirected connection this is the address and the port the filter
    // sent the traffic to, and they are the second half of the question of
    // where the connection was going.
    static func local(of fd: Int32) -> (address: String, port: Int)? {
        var storage = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &storage) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.getsockname(fd, generic, &length)
            }
        }
        guard ok == 0 else { return nil }
        return (text(of: storage), Int(UInt16(bigEndian: storage.sin_port)))
    }

    // The text of an address.
    static func text(of address: sockaddr_in) -> String {
        var storage = address.sin_addr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &storage, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return "0.0.0.0"
        }
        return String(cString: buffer)
    }

    // MARK: - the log

    private func log(_ message: String, level: String) {
        logHandler?(message, level)
    }

    // How the way out is told in the log.
    private func description(of upstream: RuleUpstream) -> String {
        switch upstream {
        case .direct:
            return "straight out"
        case .blocked:
            return "nowhere, a rule blocks it"
        case .proxy(let endpoint):
            return "through \(endpoint.label)"
        case .chain(let hops):
            let names = hops.map { $0.label }.joined(separator: " and then ")
            return "through \(names)"
        }
    }
}
