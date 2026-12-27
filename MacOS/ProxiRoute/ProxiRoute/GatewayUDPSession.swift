import Foundation
import Darwin

// The flow of the datagrams of one client.
//
// A datagram of the network is one flow of one client: everything a client
// sends from one port is one flow, and the flow is kept until it has been
// quiet for a while.
//
// The flow keeps the way out open and carries the datagrams both ways. The
// way out is either a socket of its own - the traffic goes straight out - or
// the association of a socks5 proxy: one connection that asks for it, and
// one socket that the datagrams go through.
//
// One flow has an association of its own, and not one association for many
// flows: the answer of the proxy comes back to the socket the datagram went
// out of, and a socket that is shared by two flows cannot say which of them
// an answer belongs to. The price is one connection to the proxy for every
// flow of the network, and the flows are given up when they are quiet.
final class GatewayUDPSession {

    // Where the datagrams of the client come from, and the key of the flow.
    // WP14: the address is the storage of either family, so that a flow of an
    // ipv6 client is a flow like any other.
    let clientAddress: sockaddr_storage
    let key: String

    // The answer goes back to the client.
    //
    // It goes out of the socket the datagram came in on, and the filter
    // rewrites its address on the way: the client sees the answer from the
    // place it was asking, and not from this machine.
    //
    // The socket is not kept here: it is asked for when the answer goes out,
    // and the answer goes out only when the start of the gateway that took
    // the datagram in is still the one that runs. A socket that is closed
    // and given to somebody else is not a socket to answer from.
    private let sender: (Data, sockaddr_storage) -> Void

    // The way out of the flow.
    private var upstreamSocket: Int32 = -1
    // the connection that holds the association of the proxy open
    private var controlSocket: Int32 = -1
    // where the datagrams have to go, when they go through a proxy
    private var relayAddress = sockaddr_storage()
    // the headers that say which destination a datagram of the association is
    // for
    //
    // There is one of them for a flow that goes through a proxy to a place.
    // The flow that asks a name has one for every resolver: the question goes
    // to them one after the other, and the answer that comes first is the
    // answer.
    //
    // One at a time, and not all at once: two questions on one socket of a
    // proxy are two questions the proxy does not answer. The extension found
    // this out and wrote it down, and the same thing happens here.
    private var headers: [Data] = []
    // which of the headers is being used now
    private var headerIndex: Int = 0
    // whether the datagrams carry a header
    private var carriesHeader = false
    // Whether the flow is answered by the dns of this app.
    //
    // A question that is asked of several resolvers gets several answers, and
    // the terminal asked one question: the answers that come after the first
    // one are thrown away.
    private var oneAnswerOnly = false
    // whether an answer is still waited for
    private var awaitingAnswer = false
    // When the resolver that is asked now has said nothing.
    //
    // The question goes to the resolvers of the policy, and they are reached
    // through the proxy. When the resolver that is asked now has not answered
    // in time, the next one is asked; when there is no next one, the question
    // goes to the resolver the terminal asked, the way it went before.
    private var channelDeadline: Date?

    // The datagrams that are waiting to go out.
    private var pending: [Data] = []
    private let lock = NSLock()

    // The pipe that says "there is something to do".
    private var wakeRead: Int32 = -1
    private var wakeWrite: Int32 = -1

    // whether the flow is still here
    private var closed = false
    // when the flow was last heard from
    private var lastActivity = Date()

    // When the flow of dns is over.
    //
    // The answer was given to the client, and the flow waits a moment for
    // the question that may come after it. When the moment is over, the
    // flow is over: it keeps a thread, a socket and a connection to the
    // proxy, and the client has what it asked for.
    private var lingerDeadline: Date?

    // Whether this flow is a flow of dns.
    //
    // The answer of a resolver is where the name and the address are said
    // together, and the gateway mode needs it: a rule that names a host has
    // nothing else to match against. The flow knows it once the way out is
    // open, because that is when the place it is going to is known.
    private var isDNS = false

    // The flow of the window this datagram flow belongs to.
    //
    // It is known once the way out is open: the place the datagrams are going
    // to is known then, and so is the decision the rules made about them.
    private var flowID: UInt64?

    // The question of where the datagrams were going and where they go now.
    //
    // It is asked on the thread of the flow, so that the thread that takes
    // the datagrams in is never held up by a handshake that takes a moment.
    //
    // The question that is waiting is given with it: a query for a name says
    // which name it is for, and that is what decides whether the dns of this
    // app answers it.
    let planner: (String, Int, Data?, String?) -> Plan?

    // The greeting of a quic connection is split over several Initial
    // datagrams. The pieces are kept here until the name is whole.
    private var quicStream = QUICInitial.Stream()
    private var quicFed = 0
    private var quicServerName: String?
    private var quicWaitDeadline: Date?
    private var quicSettled = false

    // What is said when the flow is over.
    //
    // The flow takes itself out of the place it is kept: a flow that is
    // quiet for a while is a flow that is over, and a flow that stays in the
    // place it is kept is a flow that is kept for ever. The flow of the
    // window comes with it, so that what it carried goes into the count of
    // its terminal.
    var onEnded: ((String, UInt64?) -> Void)?

    // What the flow does when the way out is open.
    //
    // The flow of the window is known then: the place the datagrams go to
    // is known, and so is the decision the rules made about them. The window
    // needs to know which flow of the window belongs to which flow of
    // datagrams, so that the row of the terminal can be closed.
    var onOpened: ((UInt64?) -> Void)?

    // What the flow does with the datagrams of the client.
    struct Plan {
        // where the datagrams were going before the filter redirected them
        let target: FlowTarget
        // where they go now
        let upstream: RuleUpstream
        // why they do not go where the rule said, when that is so
        let note: String?
        // the flow of the window this datagram flow belongs to. The bytes of
        // the flow are counted under the address of the terminal it came from.
        let flow: UInt64?
        // Whether the query is answered by the dns of this app.
        //
        // A query for a name is, when the policy says the names are resolved
        // from somewhere else: the resolver of the network answers with an
        // answer that was made for someone else, and the traffic of the
        // terminal goes nowhere. The dns of this app asks the resolvers of the
        // policy and gives an answer that the traffic can be routed by.
        let answersWithDNS: Bool
    }

    // The bytes of the flow, as they go by.
    //
    // The window shows what every terminal of the network carried, and this
    // is where the bytes of a datagram flow are counted. The flow of the
    // window comes with the bytes: the datagram flow may not know yet which
    // flow it belongs to when the counter is put in place.
    var counter: ((UInt64?, Int64, Int64) -> Void)?

    // How long a flow may say nothing before it is given up.
    //
    // A flow of udp has no closing: a phone that stops using a socket does
    // not say so, and the only sign that a flow is over is the silence. The
    // time is long enough for a call that has a pause in it, and short
    // enough that the machine is not left with the flows of everybody who
    // ever was on the network.
    static let idleTimeout: TimeInterval = 300

    // How long a flow of dns may say nothing before it is given up.
    //
    // A question for a name is a question and an answer: there is no long
    // talk in it. A terminal that gets no answer asks again, and the
    // question that comes again is a flow of its own. A flow of dns that
    // waits five minutes keeps a thread, a socket and a connection to the
    // proxy alive for a question that was answered long ago.
    static let dnsIdleTimeout: TimeInterval = 15

    // How long a flow of dns stays after the answer was given to the client.
    //
    // The terminal may ask again right away - a name that has no answer
    // comes back in a second, and a phone asks for the name and the address
    // of a place one after the other - and the flow that is still there
    // carries the question on the way it has open already. After that the
    // flow is over: the answer was given, and the memory of it is worth
    // nothing.
    static let dnsLinger: TimeInterval = 2

    // The most flows of the network that are kept at the same time.
    //
    // Every flow has a socket and a connection of its own, and a network with
    // many terminals has many flows. The cap is there so that a machine that
    // is the gateway of a big network does not end up with a flow for every
    // datagram that ever came in.
    static let flowLimit = 512

    // MARK: - the making

    init(clientAddress: sockaddr_storage, sender: @escaping (Data, sockaddr_storage) -> Void,
         planner: @escaping (String, Int, Data?, String?) -> Plan?) {
        self.clientAddress = clientAddress
        self.key = GatewayUDPSession.key(for: clientAddress)
        self.sender = sender
        self.planner = planner
        var fds: [Int32] = [0, 0]
        if pipe(&fds) == 0 {
            // the ends of the pipe do not wait: the thread that takes the
            // datagrams in must not be held up by a full pipe
            var flags = fcntl(fds[0], F_GETFL, 0)
            _ = fcntl(fds[0], F_SETFL, flags | O_NONBLOCK)
            flags = fcntl(fds[1], F_GETFL, 0)
            _ = fcntl(fds[1], F_SETFL, flags | O_NONBLOCK)
            wakeRead = fds[0]
            wakeWrite = fds[1]
        }
    }

    // The key of a flow.
    //
    // The address and the port of the client are what tell one flow from
    // another: a client that sends from one port to many places is one flow,
    // and a client that sends from many ports is many flows.
    //
    // WP14: the ipv6 key keeps the address in brackets, so that the colons
    // of the address and the colon before the port cannot be read as the
    // same key as a v4 address with another port.
    static func key(for address: sockaddr_in) -> String {
        return key(for: GatewayDataPlane.storage(of: address))
    }

    static func key(for address: sockaddr_in6) -> String {
        return key(for: GatewayDataPlane.storage(of: address))
    }

    static func key(for address: sockaddr_storage) -> String {
        let host = GatewayDataPlane.text(of: address)
        let port = GatewayDataPlane.port(of: address)
        if host.contains(":") {
            return "[\(host)]:\(port)"
        }
        return "\(host):\(port)"
    }

    // MARK: - the life of the flow

    // Starts the thread of the flow.
    func start() {
        let thread = Thread { [weak self] in
            // A thread of Foundation has no pool of its own: what the system
            // hands over is given back when a pool is emptied, and a thread
            // without a pool never empties one. The flow has a pool of its
            // own, so what it read while the flow was open is given back
            // when the flow is over.
            autoreleasepool {
                self?.loop()
            }
        }
        thread.stackSize = 512 * 1024
        thread.start()
    }

    // Gives the flow up.
    //
    // The socket of the way out and the connection of the association are
    // closed, and the flow is not heard from any more.
    func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()

        if upstreamSocket >= 0 {
            Darwin.close(upstreamSocket)
            upstreamSocket = -1
        }
        if controlSocket >= 0 {
            Darwin.close(controlSocket)
            controlSocket = -1
        }
        if wakeRead >= 0 {
            Darwin.close(wakeRead)
            wakeRead = -1
        }
        if wakeWrite >= 0 {
            Darwin.close(wakeWrite)
            wakeWrite = -1
        }
    }

    // Whether the flow is over.
    //
    // A flow that is over takes no datagram any more, and the terminal that
    // asks again is given a flow of its own.
    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    // Ends the flow from the outside.
    //
    // The sockets are closed and the thread of the flow sees that they are
    // gone and ends. The flow takes itself out of the place it is kept, and
    // what it carried goes into the count of its terminal.
    //
    // A flow of datagrams is not a connection that can be closed for good:
    // the terminal that asks again gets a flow of its own, because a
    // question of a name is asked over and over.
    func terminate() {
        close()
    }

    // How long the flow has been quiet.
    func idleTime() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return Date().timeIntervalSince(lastActivity)
    }

    // MARK: - the datagrams of the client

    // A datagram of the client comes in.
    //
    // It is put in the line and the flow is woken up: the way out may not be
    // open yet, and the datagram waits for it.
    //
    // The answer is whether the datagram was taken in. A flow that is over
    // takes no datagram any more: the caller asks for a flow of its own, so
    // that the question of the terminal is not lost.
    @discardableResult
    func enqueue(_ payload: Data) -> Bool {
        lock.lock()
        if closed {
            lock.unlock()
            return false
        }
        pending.append(payload)
        lastActivity = Date()
        let write = wakeWrite
        lock.unlock()

        guard write >= 0 else { return false }
        var byte: UInt8 = 1
        withUnsafeBytes(of: &byte) { raw in
            guard let base = raw.baseAddress else { return }
            _ = Darwin.write(write, base, 1)
        }
        return true
    }

    // Whether datagrams are waiting to go out.
    private var hasPendingDatagrams: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !pending.isEmpty
    }

    // Empty the pipe that says that there is something to do. The pipe does
    // not say how much there is: one read empties it, and the next datagram
    // writes again.
    private func drainWake() {
        guard wakeRead >= 0 else { return }
        var scratch = [UInt8](repeating: 0, count: 64)
        _ = Darwin.read(wakeRead, &scratch, scratch.count)
    }

    // How long the flow may say nothing before it is given up.
    //
    // A flow of dns is a question and an answer, and it does not wait five
    // minutes for a question that was answered.
    private var idleLimit: TimeInterval {
        return isDNS ? GatewayUDPSession.dnsIdleTimeout : GatewayUDPSession.idleTimeout
    }

    // MARK: - the thread of the flow

    private func loop() {
        // the way out is opened on the thread of the flow: the handshake of
        // an association of a proxy takes a moment, and the thread that
        // takes the datagrams in must not wait for it
        var opened = false
        var buffer = [UInt8](repeating: 0, count: 65535)

        while !isClosed {
            var fds = [pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0)]
            if upstreamSocket >= 0 {
                fds.append(pollfd(fd: upstreamSocket, events: Int16(POLLIN), revents: 0))
            }
            // The wait of the resolver that is asked now is not a minute long,
            // and the loop must not sit on it for half a second more than it
            // has to: the next resolver is asked when the time of this one is
            // over, and the terminal waits for all of it.
            var timeout: Int32 = 500
            if let deadline = channelDeadline {
                let left = deadline.timeIntervalSinceNow
                if left < Double(timeout) / 1000 {
                    timeout = SocketTimeout.milliseconds(max(left, 0.01))
                }
            }
            if !opened, let deadline = quicWaitDeadline {
                let left = deadline.timeIntervalSinceNow
                if left <= 0 {
                    // A poll of zero would wait for ever: one millisecond is
                    // the shortest wait there is.
                    timeout = 1
                } else if left < Double(timeout) / 1000 {
                    timeout = SocketTimeout.milliseconds(left)
                }
            }
            let ready = poll(&fds, nfds_t(fds.count), timeout)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 {
                // The resolver that was asked has said nothing: the next one
                // is asked, and when there is no next one, the question goes
                // to the resolver of the network.
                if let deadline = channelDeadline, Date() >= deadline {
                    askNextResolver()
                    continue
                }
                if !opened, let deadline = quicWaitDeadline, Date() >= deadline {
                    quicWaitDeadline = nil
                    switch open(force: true) {
                    case .opened:
                        opened = true
                        continue
                    case .waiting:
                        continue
                    case .failed:
                        break
                    }
                    if !opened { break }
                }
                // A flow of dns that has given its answer waits a moment for
                // the question that may come after it, and is over after
                // that. The question that comes in that moment is carried by
                // this flow, on the way it has open already.
                if let linger = lingerDeadline {
                    if Date() >= linger && !hasPendingDatagrams { break }
                    continue
                }
                // a flow of udp is over when it is quiet
                if idleTime() > idleLimit { break }
                continue
            }

            var stop = false
            if fds[0].revents & Int16(POLLIN) != 0 {
                if !opened {
                    switch open(force: false) {
                    case .opened:
                        opened = true
                        continue
                    case .waiting:
                        // The greeting is not whole yet: sleep until the next
                        // datagram comes or the wait is over.
                        drainWake()
                        continue
                    case .failed:
                        stop = true
                    }
                } else {
                    sendPending()
                }
            }
            if stop { break }

            if fds.count > 1, fds[1].revents & Int16(POLLIN) != 0 {
                receive(buffer: &buffer)
            }
        }
        close()
        // the flow takes itself out of the place it is kept
        onEnded?(key, flowID)
    }

    // The way out of the flow.
    //
    // Where the datagrams were going is asked of the kernel, and the rules of
    // the app say where they go now.
    private enum OpenOutcome {
        case opened
        case waiting
        case failed
    }

    private func open(force: Bool) -> OpenOutcome {
        let host = GatewayDataPlane.text(of: clientAddress)
        let port = GatewayDataPlane.port(of: clientAddress)
        // The datagrams that have come in so far: the greeting of quic is
        // read from them, and the first one is the question of the dns.
        lock.lock()
        let queue = pending
        lock.unlock()
        if quicFed < queue.count {
            for index in quicFed..<queue.count {
                switch quicStream.add(datagram: queue[index]) {
                case .name(let name):
                    quicServerName = name
                case .waiting:
                    if quicWaitDeadline == nil {
                        quicWaitDeadline = Date().addingTimeInterval(0.35)
                    }
                case .notQUIC:
                    // Not the beginning of quic: there is no greeting to
                    // wait for.
                    if quicServerName == nil { quicSettled = true }
                }
            }
            quicFed = queue.count
        }
        if quicServerName != nil { quicWaitDeadline = nil }
        if !force, quicServerName == nil, !quicSettled {
            if quicWaitDeadline != nil { return .waiting }
        }
        quicWaitDeadline = nil
        let question = queue.first
        guard let plan = planner(host, port, question, quicServerName) else { return .failed }

        isDNS = GatewayDNS.isDNS(port: plan.target.port)
        flowID = plan.flow
        // the window is told which flow of the window this flow of datagrams
        // is, so that the row of the terminal can be closed from the window
        onOpened?(plan.flow)

        switch plan.upstream {
        case .blocked:
            // a rule blocks the traffic: the datagrams are dropped, and the
            // flow is not opened
            return .failed
        default:
            break
        }

        // A query for a name is answered by the dns of this app.
        //
        // The question goes to the resolvers of the policy over tls: the
        // network of this machine never sees the name, and the answer is one
        // that the traffic of the terminal can be routed by.
        //
        // The rule of the app is not asked about it. A question of a name is
        // not traffic that goes to a place: it is a question that the app
        // answers itself, and the place the question was going to is of no
        // use to it. The resolver of the network is not asked either - the
        // question was rewritten to it before, and the name of every terminal
        // of the network went out in plain text because of it.
        if plan.answersWithDNS {
            GatewayDNSChannel.say("A query of a terminal goes to the dns of this app")
            // the door: the question goes out over tls and the answer comes
            // back as a datagram
            if GatewayDNSBridge.shared.open() {
                let port = GatewayDNSBridge.shared.datagramPort
                if port > 0,
                   let socket = LocalProxySocket.connectUDP(host: GatewayDNSBridge.host, port: port) {
                    upstreamSocket = socket
                    return .opened
                }
            }
            // there is no resolver that speaks tls: the question goes to the
            // resolvers of the policy through a server that can carry it
            if let way = GatewayDNSChannel.open() {
                upstreamSocket = way.association.socket
                controlSocket = way.association.control
                relayAddress = GatewayUDPSession.address(host: way.association.host, port: way.association.port)
                carriesHeader = true
                headers = way.headers
                headerIndex = 0
                oneAnswerOnly = true
                awaitingAnswer = true
                channelDeadline = Date().addingTimeInterval(GatewayDNSChannel.resolverWait)
                return .opened
            }
            // There is no way out that keeps the name, and the question is not
            // asked at all. The resolver of the network is not asked either:
            // a name that goes out in plain text is a name the network knows,
            // and that is the one thing this way out exists to prevent.
            GatewayDNSChannel.sayAlways("The dns of this app has no way out that keeps the name: the question is not asked")
            return .failed
        }

        switch plan.upstream {
        case .blocked:
            return .failed
        case .direct:
            // the traffic goes straight out
            guard let socket = LocalProxySocket.connectUDP(host: plan.target.directHost,
                                                           port: plan.target.port) else {
                return .failed
            }
            upstreamSocket = socket
            return .opened
        case .proxy(let endpoint):
            let name = UpstreamHealth.name(of: endpoint.host, port: endpoint.port)
            let opened = LocalProxyDialer.udpAssociate(endpoint: endpoint)
            guard let association = opened.association else {
                // the reason is said out loud, because the three of them are
                // different things: a server that refuses is not there, a
                // server whose handshake does not go through is there and
                // broken, and a server that gives no relay is there and does
                // not do this
                let failure = opened.failure ?? .notThere
                GatewayDNSChannel.sayAlways("The way out of the gateway is not open: "
                                            + "the proxy \(endpoint.id): \(failure.words)")
                if failure.isTheServerGone {
                    // the server is not there: it is not asked again for a
                    // while, so that it does not cost every datagram
                    UpstreamHealth.shared.noteGone(name)
                }
                return .failed
            }
            UpstreamHealth.shared.noteReached(name)
            upstreamSocket = association.socket
            controlSocket = association.control
            relayAddress = GatewayUDPSession.address(host: association.host, port: association.port)
            headers = [LocalProxyDialer.udpHeader(host: plan.target.proxyHost, port: plan.target.port)]
            carriesHeader = true
            return .opened
        case .chain:
            // a chain cannot carry a datagram, and the engine has already said
            // so: the traffic goes straight out
            guard let socket = LocalProxySocket.connectUDP(host: plan.target.directHost,
                                                           port: plan.target.port) else {
                return .failed
            }
            upstreamSocket = socket
            return .opened
        }
    }

    // The channel gave up.
    //
    // None of the resolvers answered in time. The question is not asked
    // again: the resolver of the network is not asked either, for the same
    // reason it is not asked in the first place - the name of the terminal
    // would go out in plain text, and that is the one thing this way out
    // exists to prevent.
    //
    // The terminal asks again when it gets no answer, and the question is
    // asked over tls then.
    private func giveUpChannel() {
        guard channelDeadline != nil else { return }
        channelDeadline = nil
        oneAnswerOnly = false
        headers = []
        headerIndex = 0
        carriesHeader = false
        GatewayDNSChannel.sayAlways("The dns of this app did not answer in time: the question is not asked in plain text")
        if upstreamSocket >= 0 {
            Darwin.close(upstreamSocket)
            upstreamSocket = -1
        }
        if controlSocket >= 0 {
            Darwin.close(controlSocket)
            controlSocket = -1
        }
    }

    // the last question that went out, so that it can go again
    private var lastQuestion: Data?

    // The datagrams that are waiting go out.
    private func sendPending() {
        // the pipe is emptied first: it says that there is something to do,
        // and not how much of it there is
        drainWake()

        lock.lock()
        let queue = pending
        pending.removeAll()
        lock.unlock()

        for payload in queue {
            sendUpstream(payload)
        }
    }

    // One datagram goes out.
    private func sendUpstream(_ payload: Data) {
        guard upstreamSocket >= 0 else { return }
        counter?(flowID, Int64(payload.count), 0)
        lastQuestion = payload
        // A question is on the way again: the flow of dns is busy, and the
        // answer that is waited for is the answer of this one. The flow is
        // not over until this one is answered.
        lingerDeadline = nil
        if carriesHeader {
            // The datagram goes out with the header of the destination that is
            // being asked now.
            //
            // The flow that asks a name has a header for every resolver of the
            // policy, and it uses one of them at a time: a proxy that gets two
            // questions at once on one socket does not answer either of them.
            let index = min(headerIndex, max(headers.count - 1, 0))
            guard headers.indices.contains(index) else { return }
            var datagram = headers[index]
            datagram.append(payload)
            var to = relayAddress
            let length = socklen_t(to.ss_len)
            datagram.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = withUnsafePointer(to: &to) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        Darwin.sendto(upstreamSocket, base, raw.count, 0, generic, length)
                    }
                }
            }
            // A question of the terminal is asked of the resolvers of the
            // policy, and it is waited for: when the resolver that is asked
            // now says nothing in time, the next one is asked, and when there
            // is no next one, the question goes to the resolver the terminal
            // asked.
            if oneAnswerOnly {
                awaitingAnswer = true
                channelDeadline = Date().addingTimeInterval(GatewayDNSChannel.resolverWait)
            }
        } else {
            payload.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = Darwin.send(upstreamSocket, base, raw.count, 0)
            }
        }
    }

    // The resolver that is asked now has said nothing.
    //
    // The next resolver of the policy is asked, and the question goes out
    // again. When there is no next resolver, the channel gives up: the
    // question goes to the resolver the terminal asked, the way it went
    // before.
    private func askNextResolver() {
        guard channelDeadline != nil else { return }
        guard headerIndex + 1 < headers.count else {
            giveUpChannel()
            return
        }
        headerIndex += 1
        GatewayDNSChannel.say("The dns of this app asks the next resolver", "INFO")
        // the question goes out again, to the resolver that is asked now
        if let question = lastQuestion {
            sendUpstream(question)
        }
    }

    // The answer of the other side comes in.
    private func receive(buffer: inout [UInt8]) {
        var from = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let count = withUnsafeMutablePointer(to: &from) { pointer -> Int in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.recvfrom(upstreamSocket, &buffer, buffer.count, 0, generic, &length)
            }
        }
        guard count > 0 else { return }

        var payload = Data(buffer[0..<count])
        counter?(flowID, 0, Int64(count))
        if carriesHeader {
            guard let bare = LocalProxyDialer.stripUDPHeader(payload) else {
                return
            }
            payload = bare
        }
        // A question that was asked of several resolvers gets several answers,
        // and the terminal asked one question: the answers that come after the
        // first one are thrown away.
        if oneAnswerOnly {
            guard awaitingAnswer else { return }
            awaitingAnswer = false
            // The channel answered: there is nothing to fall back to, and the
            // question is not asked again.
            channelDeadline = nil
        }
        // The answer of a resolver is where the name and the address are said
        // together. The gateway mode remembers it, and the rules that name a
        // host have something to match against afterwards.
        if isDNS {
            GatewayDNS.record(answer: payload)
            // The clients are given the address of this machine, so that the
            // filter of the system only has to change the port of the
            // traffic and not its address. The answer is changed to match:
            // the client is told the address of this machine, and the name
            // it asked for is remembered with the addresses it really stood
            // for.
            if let rewritten = GatewayDNS.rewriteAnswer(payload) {
                payload = rewritten
            }
        }
        sendBack(payload)

        // The question was answered and the answer is with the terminal.
        //
        // The flow of a question is over then: it keeps a thread, a socket
        // and a connection to the proxy, and the terminal has what it asked
        // for. The flow waits a moment for the question that may come after
        // it, and is over after that.
        if isDNS {
            lingerDeadline = Date().addingTimeInterval(GatewayUDPSession.dnsLinger)
        }
    }

    // The answer goes back to the client.
    //
    // It goes out of the socket the datagram came in on, and the filter
    // rewrites its address on the way: the client sees the answer from the
    // place it was asking, and not from this machine.
    private func sendBack(_ payload: Data) {
        lock.lock()
        lastActivity = Date()
        lock.unlock()
        sender(payload, clientAddress)
    }

    // The address of a place, as the sockets say it.
    //
    // The proxy may say the relay by name and not by number, and a name that
    // is not looked up would be the address of nobody. WP14: the relay may
    // be an ipv6 address, and then the address is of the ipv6 family.
    static func address(host: String, port: Int) -> sockaddr_storage {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_flags = AI_NUMERICSERV
        var result: UnsafeMutablePointer<addrinfo>?
        if getaddrinfo(host, String(port), &hints, &result) == 0, let first = result {
            defer { freeaddrinfo(result) }
            var candidate: UnsafeMutablePointer<addrinfo>? = first
            while let entry = candidate {
                if let address = entry.pointee.ai_addr {
                    if address.pointee.sa_family == sa_family_t(AF_INET) {
                        let value = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee
                        return GatewayDataPlane.storage(of: value)
                    }
                    if address.pointee.sa_family == sa_family_t(AF_INET6) {
                        let value = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in6.self).pointee
                        return GatewayDataPlane.storage(of: value)
                    }
                }
                candidate = entry.pointee.ai_next
            }
        }
        var fallback = sockaddr_in()
        fallback.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        fallback.sin_family = sa_family_t(AF_INET)
        fallback.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        return GatewayDataPlane.storage(of: fallback)
    }
}
