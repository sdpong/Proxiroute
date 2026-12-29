import Foundation

// The helper of the gateway mode.
//
// It is a program of root that does the three things that need root, and
// nothing else:
//
//   - it loads the rules of the packet filter and turns the forwarding of
//     the machine on, and puts both back when the gateway is turned off;
//   - it asks the kernel where a redirected connection was going before it
//     was redirected;
//   - it says whether it is there, so that the app can tell the person in
//     front of the window what is going on.
//
// The rules of the app, the proxies and the carrying of the bytes are not
// here. They are in the app, which runs as the person who is sitting in
// front of the machine: the app is the one that knows the rules, and the
// helper is the one that knows the machine.
//
// The helper is started by the system at boot and stays up. It waits on a
// unix socket and answers one question at a time.

final class GatewayHelper {

    // The socket it waits on.
    private var listener: Int32 = -1

    // Whether the gateway is on right now.
    //
    // The helper keeps this because the app asks it whether the gateway is
    // on, and because the helper has to know what to put back when it is
    // turned off.
    private var gatewayEnabled = false

    // The interface the traffic of the network comes in through.
    private var interface: String?
    // The port the redirected traffic is taken in on.
    private var redirectPort: Int?
    // The address the redirected traffic is taken in on.
    private var redirectAddress: String?
    // WP14: the ipv6 address the traffic of the ipv6 clients is taken in on,
    // when the app waits on one.
    private var redirectAddressV6: String?

    // The lock that guards the state of the gateway.
    //
    // The helper answers one question at a time, but the watchdog of the
    // gateway runs beside it, and the two of them touch the same state.
    private let stateLock = NSLock()

    // The thread of the watchdog.
    private var watchdogThread: Thread?
    // Whether the watchdog is asked to stop.
    private var watchdogStop = false
    // How many times in a row the port had nobody on it.
    private var watchdogMisses = 0

    // The rules of the gateway, as they were when the gateway was turned on.
    //
    // The helper keeps them so that it can put them back on its own: the
    // machine takes its own rules back when the network comes and goes, and
    // the traffic of the clients is not redirected any more until they are
    // put back. The app asks the helper every three seconds, but the app is
    // not always there - and the helper is.
    private var armedRules: GatewayFilter.Rules?

    // What to do with the answer of the filter.
    //
    // The keeper is the part that decides, and it is a value of its own so that
    // it can be tried without a filter and without a root.
    private var rulesKeeper = RulesKeeper()

    // The watch of the rules of the filter.
    //
    // The watch is what says who took the rules of the gateway away: it looks
    // at the filter from time to time, and it writes down what it sees when
    // the rules are not in the filter any more.
    private var pfWatch = PfWatch()

    // The watch of the tool that changes the rules.
    //
    // It is the part that names the one who did it: the tool that watches the
    // system says which programs are run, and the lines about the ones that
    // change the rules of the filter are kept.
    private let pfToolWatch = PfToolWatch()

    // The watch of the files the rules live in.
    //
    // The watch of the system says which programs are run; it does not say
    // which files are written. Six anchor files were taken away on this
    // machine and the only trace of it was the time of the folder they were
    // in, so the files are watched as well.
    private var pfFileWatch = PfFileWatch()

    // The IPv6 Router Advertisement service, when it is sending.
    //
    // It is guarded by stateLock, like the state of the gateway: the
    // service is started when the gateway is turned on and stopped when the
    // gateway is turned off or taken back.
    private var routerAdvertisementService: GatewayRouterAdvertisementService?

    // The user-space IPv6 forwarder, when it is carrying the web traffic of
    // the ipv6 clients with the corrected checksum.
    private var ipv6UserForwarder: GatewayIPv6UserForwarder?

    // The version of the helper, which is in every answer. It is the same
    // number as GatewayProtocol.version: version 2 speaks the access
    // control language of the gateway.
    static let version = "2"

    // MARK: - the life of the helper

    func run() -> Int32 {
        // the socket is made first: a failure here is the one thing that
        // stops the helper from being any use at all
        let fd = listen()
        guard fd >= 0 else {
            let reason = String(cString: strerror(errno))
            FileHandle.standardError.write(Data("The helper could not open its socket: \(reason)\n".utf8))
            return 1
        }

        // the machine may be shut down while the helper is waiting
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        // The app can go away while the helper is writing the answer to it.
        //
        // The other end of the socket is then closed, and the write of the
        // answer goes into a pipe that has no reader any more. The machine
        // answers that with SIGPIPE, and a program that has not said that it
        // does not want that signal dies on the spot.
        //
        // It was measured: every time the app went away, the helper died a
        // moment later with SIGPIPE, and the system put a new one in its
        // place. The new one knows nothing: it thinks the gateway is off, it
        // leaves the rules of the filter where they are, and the traffic of
        // the clients keeps being sent to a port where nobody waits.
        //
        // The helper is a program that runs for days and the app is restarted
        // now and then. The helper must not die when the app does.
        signal(SIGPIPE, SIG_IGN)

        acceptLoop()
        close(listener)
        return 0
    }

    // Makes the socket and waits on it.
    private func listen() -> Int32 {
        // The socket of the machine belongs to the helper of the system.
        //
        // A helper that is run as somebody else may not take it: the app asks
        // its questions there, and a helper of another user that takes it
        // answers with the answers of a program that cannot open /dev/pf -
        // and the app takes that for the truth.
        //
        // It was measured on the nineteenth of November: a helper of a test
        // was run as the user of the console without being told where its
        // socket was, so it took the socket of the machine, and the app was
        // told "Permission denied" for forty seconds.
        //
        // The check is here, before anything is made and before anything is
        // taken away: a helper that is not root must not even be able to
        // remove the socket of the machine.
        let path = GatewayProtocol.socketPathInUse
        guard GatewayProtocol.socketPathIsAllowed(path: path, isRoot: geteuid() == 0) else {
            FileHandle.standardError.write(
                Data((GatewayProtocol.reasonTheSocketIsNotAllowed(path: path) + "\n").utf8))
            errno = EACCES
            return -1
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            Darwin.close(fd)
            return -1
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            // the path is written with the zero that ends it: the kernel
            // reads as many bytes as sun_len says, and without the zero it
            // would read whatever was in the memory after the name
            var bytes = pathBytes
            bytes.append(0)
            raw.copyBytes(from: bytes)
        }
        // The length of the address that is used: the two bytes in front of
        // the name (the length and the family), the name, and the zero that
        // ends it. The kernel reads as many bytes as this says, so a length
        // of the whole struct would have it read the memory after the name
        // as well.
        let headerLength = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)!
        address.sun_len = UInt8(headerLength + pathBytes.count + 1)

        // the socket of a run that was killed is left behind, and the new one
        // cannot take its place. The file is only removed when it is really
        // there.
        //
        // It was measured on the nineteenth of November that a helper that is
        // not root *can* remove the socket of the helper that is: the file is
        // open to everybody, and the folder of /var/run is open to the group
        // of the daemon. So this is not a protection, and taking it for one
        // is how the accident of that day happened. The protection is the
        // check above: a helper that is not root does not get this far.
        if access(path, F_OK) == 0 {
            if unlink(path) != 0 {
                Darwin.close(fd)
                errno = EADDRINUSE
                return -1
            }
        }
        // the errno of the check above is still the one of the check, and it
        // would be told to the person as the reason of a later failure
        errno = 0

        // the length is read before the address is given to the kernel: the
        // address is borrowed while it is in use, and reading a field of it
        // at the same time is a fight over the same memory
        let addressLength = socklen_t(address.sun_len)
        let bound = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(fd, generic, addressLength)
            }
        }
        guard bound == 0 else {
            // the socket of this run is not there, so nothing is left behind
            Darwin.close(fd)
            return -1
        }

        // the socket is for the people of the machine: the helper checks who
        // is on the other end of it anyway, but the folder is not for
        // everybody
        chmod(path, 0o666)

        // The room of the waiting questions is big.
        //
        // It was sixteen, and the helper answered one question at a time: the
        // questions that came after the sixteenth one found the room full and
        // were refused by the system. It was measured on this machine on the
        // thirtieth of November 2026 that nine datagrams were lost at
        // 21:47:50 - the app asked the helper nine questions in sixty six
        // milliseconds, and the questions that were dropped were the lookups
        // of the addresses of the clients.
        //
        // The room is big enough for a burst, and the questions that are in it
        // are answered one after the other, in threads of their own.
        guard Darwin.listen(fd, GatewayHelper.theRoomOfTheWaitingQuestions) == 0 else {
            Darwin.close(fd)
            return -1
        }

        listener = fd
        return fd
    }

    // How many questions are answered at the same time.
    //
    // The helper answered one question at a time, and the app asks it
    // something every second. It was measured on this machine on the
    // thirtieth of November 2026 that nine datagrams were lost at 21:47:50:
    // the app asked the helper nine questions in sixty six milliseconds, the
    // socket of the helper had room for sixteen waiting questions, and the
    // questions were answered one after the other - so the questions that
    // came after the first one found the room full, and the datagrams that
    // were dropped were the lookups of the addresses of the clients.
    //
    // So there are eight workers now, and they answer the questions one after
    // the other.
    //
    // The workers are started once and stay up. They are not started for
    // every question: a worker that is made for every question is a thread
    // that the program makes without a bound.
    //
    // The number of the workers is bounded: the helper of the gateway mode is
    // a program of root that runs for days, and a client that says nothing
    // would hold a worker for ever otherwise. A client that says nothing
    // holds its worker until the deadline of the question, and the deadline is
    // there for the same reason.
    static let questionsAtTheSameTime = 8

    // How many questions may wait for the system at the same time.
    //
    // The room of the socket is the queue of the questions that the system
    // has accepted and the helper has not taken yet. It was sixteen, and a
    // burst of a hundred questions lost forty of them - the ones that found
    // the room full were refused by the system, and the datagrams of the
    // clients behind the gateway were lost with them.
    //
    // The room is the queue of the workers now, and the accept loop puts the
    // connections in it without waiting: a question that does not fit in it is
    // refused with an answer, and the kernel does not have to refuse it.
    static let theRoomOfTheWaitingQuestions: Int32 = 256

    // How long a question may take before the helper stops waiting for it.
    //
    // This is the deadline of the whole of the question: the time it waits in
    // the room, the time the client takes to say it, the time the answer takes
    // to be made and the time it takes to be written.
    //
    // It was not the deadline of the whole of the question before the round
    // 108: the deadline of the socket is the deadline of one read and the
    // deadline of one write, and the question was read in a loop - so a
    // client that said one byte every second kept a question alive for ever.
    //
    // The app gives up after five seconds, and the deadline of the helper is
    // longer than that: the app is the one that goes away first, and the
    // helper only stops waiting for a client that is still there and says
    // nothing.
    //
    // It is not a wait for ever: a client that says nothing holds a thread
    // of the room, and the helper of the gateway mode is a program of root
    // that runs for days.
    static let theDeadlineOfAQuestion: TimeInterval = 10

    // How long a question may wait for a place in the room.
    //
    // The room of the waiting questions is bounded, and a question that finds
    // the room full waits for a place. That wait has a deadline of its own: the
    // app that asked gives up after five seconds
    // (GatewayHelperClient.ask(_:timeout:)), and a question that waited
    // longer than that would be answered to a client that is gone.
    //
    // Two seconds is enough for a burst: a question is answered in
    // milliseconds, and the burst of a hundred questions was answered whole
    // with the eight places of the room.
    //
    // When the deadline is reached the client is told that the helper is
    // busy: an answer is an answer, and not a silence.
    //
    // It was found by the tests of the round 107: the wait for a place was
    // without a deadline, and the rule of the waits of the program says that
    // a wait has to say how long it waits.
    //
    // The same deadline is the wait of a worker for a question: a worker that
    // waits for ever is a worker that can never be told to stop.
    static let theDeadlineOfTheRoom: TimeInterval = 2

    // The room of the questions that are waiting for a worker.
    //
    // The accept loop does not wait for a worker: it puts the connection in
    // this room and goes back to the kernel at once. A loop that waits is a
    // loop that is not accepting, and a kernel that is not accepting refuses
    // the connections that come after it.
    private let theRoomOfTheQuestions = TheRoomOfTheWaitingQuestions(
        limit: Int(GatewayHelper.theRoomOfTheWaitingQuestions))

    // Waits for a question and answers it, for as long as it is up.
    //
    // The workers are started first, and then the loop takes the connections
    // and puts them in the room. The loop never waits for a worker, and it
    // never waits for the room: a question that does not fit in the room is
    // refused with an answer.
    private func acceptLoop() {
        self.startTheWorkers()
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else {
                if errno == EINTR { continue }
                return
            }
            // The socket of the client is told not to raise a signal when it
            // is written to and the other end is gone: the answer then does
            // not arrive anywhere, and the helper stays where it is.
            var noSignal: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                       socklen_t(MemoryLayout<Int32>.size))

            // The question has a deadline: the helper does not wait for a
            // client that says nothing for ever.
            var deadline = SocketTimeout.timeValue(GatewayHelper.theDeadlineOfAQuestion)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &deadline,
                       socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &deadline,
                       socklen_t(MemoryLayout<timeval>.size))

            // The question goes into the room, and the loop goes back to the
            // kernel at once.
            //
            // It was measured on this machine on the first of December 2026
            // that a burst of two hundred questions lost twelve of them, all
            // of them between the eighteenth and the twenty-sixth millisecond
            // of the burst: the accept loop was waiting for a place for the
            // workers, so it was not accepting, and the kernel refused the
            // connections that came while it was waiting.
            let takenAt = Date()
            if !self.theRoomOfTheQuestions.put(client, at: takenAt) {
                // The room is full. The client is told that the helper is
                // busy, and the socket is closed: the helper does not keep a
                // socket of a question it is not going to answer.
                //
                // The answer is written here and not in a worker, because the
                // room is full and no worker is coming for it.
                log("the helper is busy: the room of the waiting questions is full")
                let refusal = GatewayProtocol.Response.failure(message: "The helper is busy: its room of waiting questions is full.")
                send(response: refusal, to: client)
                Darwin.close(client)
                continue
            }
        }
    }

    // Starts the workers that answer the questions.
    //
    // There are eight of them, and they are started once and stay up: a
    // worker that is started for every question is a thread that the program
    // makes without a bound, and the helper of the gateway mode is a program
    // of root that runs for days.
    //
    // The number of the workers is bounded, and the room of the waiting
    // questions is bounded: a burst that does not fit in the room is refused
    // with an answer, and the kernel does not have to refuse it.
    private func startTheWorkers() {
        for _ in 0..<GatewayHelper.questionsAtTheSameTime {
            let worker = Thread { [weak self] in
                guard let self = self else { return }
                self.theWorker()
            }
            worker.stackSize = 512 * 1024
            worker.start()
        }
    }

    // One worker: it takes the questions out of the room and answers them.
    //
    // The wait for a question has a deadline of its own, so a worker that
    // has nothing to do says so and comes round again.
    private func theWorker() {
        while true {
            guard let question = self.theRoomOfTheQuestions.take(
                deadline: GatewayHelper.theDeadlineOfTheRoom) else {
                // The room was closed, or the wait was over with nothing in
                // the room. The worker comes round again.
                continue
            }
            self.answerTheQuestion(client: question.fd, takenAt: question.takenAt)
        }
    }

    // Answers one question and closes the socket of the client.
    //
    // Every question is answered inside a pool of its own.
    //
    // The helper is a program of root that runs for days, and the app asks
    // it something every second. The answer of pfctl and the answer of
    // netstat are read into buffers, and what the system hands over is only
    // given back when a pool is emptied: without a pool of its own, the
    // helper would keep every buffer it ever read for as long as it is up.
    //
    // The moment the question was taken is carried along: the deadline of the
    // question is counted from the moment the connection was taken, and not
    // from the moment the worker got round to it.
    private func answerTheQuestion(client: Int32, takenAt: Date) {
        autoreleasepool {
            handle(client: client, takenAt: takenAt)
        }
        Darwin.close(client)
    }

    // Reads one question and answers it.
    //
    // The question has one deadline, and it is the whole of the question: the
    // time it waits in the room, the time the client takes to say the
    // question, the time the answer takes to be made and the time it takes to
    // be written.
    //
    // It was measured before the round 108 that the deadline of the socket was
    // the deadline of one read and the deadline of one write, and that the
    // question was read in a loop: a client that said one byte every second
    // kept a question alive for ever, and the helper of the gateway mode is a
    // program of root that runs for days.
    private func handle(client: Int32, takenAt: Date) {
        // who is on the other end
        var credentials = xucred()
        var length = socklen_t(MemoryLayout<xucred>.size)
        let named = getsockopt(client, SOL_LOCAL, LOCAL_PEERCRED, &credentials, &length) == 0
        if !named || !GatewaySocket.isAllowed(uid: credentials.cr_uid) {
            // the answer says nothing about what was asked: a person who may
            // not talk to the helper learns nothing from the way it is refused
            let refusal = GatewayProtocol.Response.failure(message: "This program may not talk to the helper.")
            if let data = GatewayProtocol.encode(refusal) {
                _ = data.withUnsafeBytes { raw in
                    // MSG_NOSIGNAL here as well: the program that is refused
                    // may go away at once, and the refusal must not kill the
                    // helper.
                    Darwin.send(client, raw.baseAddress, raw.count, MSG_NOSIGNAL)
                }
            }
            return
        }

        // The question is read with the deadline that is left of the whole of
        // the question. The socket is told how long it may wait, and the
        // socket is told again for every read: the deadline of the socket is
        // the deadline of one read, and the question is read in a loop.
        let deadline = takenAt.addingTimeInterval(GatewayHelper.theDeadlineOfAQuestion)
        guard let line = readLine(from: client, until: deadline) else {
            // The client did not say the question in the time of the
            // question. It is told so: an answer is an answer, and not a
            // silence. The helper does not keep a socket of a question it is
            // not going to answer.
            log("the question was not said in the time of the question: the client is told that it was too late")
            let refusal = GatewayProtocol.Response.failure(message: "The question was not said in time.")
            send(response: refusal, to: client)
            return
        }
        guard let request = GatewayProtocol.decodeRequest(line) else {
            let refusal = GatewayProtocol.Response.failure(message: "That is not a question the helper understands.")
            send(response: refusal, to: client)
            return
        }

        // The deadline of the question is checked again before the question
        // is answered: a question that waited too long in the room, or that
        // was said too late, is not answered with an answer that is about a
        // question that is over.
        if Date() >= deadline {
            log("the question was over before it was answered: the client is told that it was too late")
            let refusal = GatewayProtocol.Response.failure(message: "The question was not said in time.")
            send(response: refusal, to: client)
            return
        }

        let answer = respond(to: request)
        send(response: answer, to: client)
    }

    // Reads one line: everything up to the newline that ends it.
    //
    // The deadline is the deadline of the whole of the question, and it is
    // the same for every read: the socket is told how long is left, and the
    // read that finds nothing left stops the loop.
    private func readLine(from fd: Int32, until deadline: Date) -> Data? {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while out.count < 1 << 20 {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return nil }
            var leftValue = SocketTimeout.timeValue(left)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &leftValue,
                       socklen_t(MemoryLayout<timeval>.size))
            let n = Darwin.recv(fd, &buffer, buffer.count, 0)
            if n > 0 {
                out.append(contentsOf: buffer[0..<n])
                if let index = out.firstIndex(of: 0x0A) {
                    return out.subdata(in: out.startIndex..<index)
                }
                continue
            }
            if n == 0 {
                // the other side went away before the line was finished
                return out.isEmpty ? nil : out
            }
            if errno == EINTR { continue }
            return nil
        }
        return nil
    }

    // Sends one answer.
    private func send(response: GatewayProtocol.Response, to fd: Int32) {
        guard let data = GatewayProtocol.encode(response) else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                // MSG_NOSIGNAL: the app may be gone, and the write of the
                // answer must not take the helper down with it.
                let n = Darwin.send(fd, base.advanced(by: sent), raw.count - sent, MSG_NOSIGNAL)
                if n <= 0 {
                    if errno == EINTR { continue }
                    if errno == EPIPE {
                        // The app went away while the answer was on its way.
                        // It is written down and not swallowed: this is the
                        // moment the helper died, before it was told not to.
                        log("The app is gone: the answer was written to nobody.")
                    }
                    return
                }
                sent += n
            }
        }
    }

    // MARK: - the questions

    // The answer to a question.
    private func respond(to request: GatewayProtocol.Request) -> GatewayProtocol.Response {
        switch request.command {
        case .status:
            return status()
        case .enable:
            return enable(request)
        case .disable:
            return disable()
        case .lookup:
            return lookup(request)
        case .resolvers:
            return resolvers(request)
        case .routerAdvertisement:
            return routerAdvertisement(request)
        }
    }

    // Is the helper there, and what is it doing?
    private func status() -> GatewayProtocol.Response {
        // the state of the gateway is read under the lock, and the questions
        // to the machine are asked without it: they take their time, and the
        // watchdog is waiting for the lock
        stateLock.lock()
        let enabled = gatewayEnabled
        let currentInterface = interface
        let currentPort = redirectPort
        let currentAddress = redirectAddress
        let currentAddressV6 = redirectAddressV6
        let armedPolicy = armedRules?.accessPolicy
        let routerAdvertisementActive = routerAdvertisementService != nil
        stateLock.unlock()

        var answer = GatewayProtocol.Response.success(version: GatewayHelper.version)
        answer.redirectAddressV6 = currentAddressV6
        answer.supportsIPv6 = true
        // WP05: the helper says that it enforces the access policy and which
        // policy its armed rules carry. The app does not take an old helper's
        // silence for a policy that is in force.
        answer.accessControlVersion = GatewayProtocol.accessControlVersion
        answer.supportsAccessControl = true
        answer.accessPolicyFingerprint = GatewayProtocol.accessPolicyFingerprint(armedPolicy)
        answer.supportsRouterAdvertisement = true
        answer.routerAdvertisementActive = routerAdvertisementActive
        answer.supportsWFC = true
        answer.gatewayEnabled = enabled
        answer.filterEnabled = GatewayFilter.filterEnabled()
        answer.forwardingEnabled = GatewayFilter.forwardingEnabled()
        // the rules of the gateway may be gone while the helper still
        // remembers that it put them there: the machine takes its own rules
        // back when the network comes and goes.
        //
        // The question is only asked when the gateway is on: a gateway that is
        // off has no rules to be in place, and the filter is asked nothing.
        if enabled, let address = currentAddress, let port = currentPort {
            let inPlace = GatewayFilter.rulesInPlace(address: address, port: port,
                                                     addressV6: currentAddressV6)
            answer.rulesInPlace = inPlace

            // The watch sees this answer too.
            //
            // The app asks the helper every few seconds, and the app is the
            // one that puts the rules back the fastest: the rules of the
            // gateway can be gone for two seconds and be there again before
            // the helper's own look of every five seconds has even looked. A
            // watch that only looks every five seconds misses that window
            // entirely, and the one that did it is never written down.
            //
            // Every eye that looks at the filter feeds the watch.
            self.noteTheRulesForTheWatch(inPlace: inPlace)
        }
        answer.interface = currentInterface
        answer.redirectPort = currentPort
        answer.redirectAddress = currentAddress
        return answer
    }

    // Turn the gateway on.
    private func enable(_ request: GatewayProtocol.Request) -> GatewayProtocol.Response {
        stateLock.lock()
        defer { stateLock.unlock() }

        // WP05: the policy of the clients is checked before anything of the
        // machine is touched. An invalid policy is refused whole: a policy
        // with a broken address in it would leave the filter with a rule it
        // cannot read, or worse, with no rule at all.
        let accessPolicy = request.accessPolicy
        if let policy = accessPolicy {
            let errors = policy.validationErrors()
            if !errors.isEmpty {
                return GatewayProtocol.Response.failure(
                    message: "The access control policy is not valid: \(errors.joined(separator: "; "))")
            }
        }

        let wfcClient = request.wfcClient?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeWFC: String?
        if let wfcClient, !wfcClient.isEmpty {
            guard GatewayNetwork.isIPv4Address(wfcClient) else {
                var answer = GatewayProtocol.Response.failure(
                    message: "The Wi-Fi Calling client is not an IPv4 address.")
                answer.supportsWFC = true
                return answer
            }
            activeWFC = wfcClient
        } else {
            activeWFC = nil
        }

        guard let interface = request.interface, !interface.isEmpty else {
            return GatewayProtocol.Response.failure(message: "No interface was named for the gateway.")
        }
        guard let port = request.redirectPort, port > 0, port < 65536 else {
            return GatewayProtocol.Response.failure(message: "No port was named for the gateway.")
        }

        // the network of the clients is read from the interface itself, so
        // that the rules always describe the network as it is now
        guard let network = GatewayNetwork.info(interface: interface) else {
            return GatewayProtocol.Response.failure(message: "The interface \(interface) has no address on this network.")
        }

        // The address the traffic is redirected to.
        //
        // The app names it, because the app is the one that listens on it:
        // the answer of the filter has to come from the same place the
        // traffic was sent to, and the app is the one that sends it. The
        // address has to be an address of this machine, or the answer would
        // come from a place that does not exist.
        //
        // The loopback is an address of this machine as well. It is the one
        // that the traffic of the network has to be redirected to: the filter
        // reads the rules again for a packet that it has redirected, and the
        // packet then carries the address of the redirect as its destination.
        // A rule that names that address would let the packet go before it is
        // taken in, and the client would wait for an answer that never comes.
        // The loopback is not an address of this machine on the network, so
        // no rule that keeps the traffic of the machine out of the redirect
        // names it.
        let ownAddresses = GatewayNetwork.addresses()
        let redirectAddress: String
        if let named = request.redirectAddress, !named.isEmpty {
            guard named == GatewayNetwork.loopback || ownAddresses.contains(named) else {
                return GatewayProtocol.Response.failure(
                    message: "The address \(named) is not an address of this machine.")
            }
            redirectAddress = named
        } else {
            redirectAddress = network.address
        }

        // WP14: the ipv6 address the traffic of the ipv6 clients is taken in
        // on. The app names it when it waits on one; without a name the
        // address of the card is used. When nobody waits on it, no ipv6
        // translation rule is written and the rules below drop the ipv6
        // traffic of the clients rather than let it straight out.
        var redirectAddressV6: String? = nil
        if let named = request.redirectAddressV6, !named.isEmpty {
            guard named == "::1" || ownAddresses.contains(named) else {
                return GatewayProtocol.Response.failure(
                    message: "The address \(named) is not an address of this machine.")
            }
            redirectAddressV6 = named
        } else if let named = network.addressV6 {
            redirectAddressV6 = named
        }
        if activeWFC != nil {
            redirectAddressV6 = nil
        } else if let candidate = redirectAddressV6,
                  isListening(address: candidate, port: port) == false {
            log("Nobody is listening on \(candidate):\(port), so the ipv6 traffic of the clients is dropped.")
            redirectAddressV6 = nil
        }

        // Somebody has to be waiting on the port the traffic is redirected
        // to.
        //
        // The rules of the filter point the traffic of the network at this
        // port of this machine, and the app is the one that waits on it. A
        // port that nobody waits on is a network that is broken for every
        // client on it: the traffic of the clients is redirected to a port
        // where it is never taken in.
        //
        // The app starts waiting before it asks for the rules, so this is
        // the normal order of things and the check is about the other order:
        // the app asking for the rules while it is not waiting. The rules
        // are not put in place then, and the gateway is not armed on a port
        // that nobody carries.
        switch isListening(address: redirectAddress, port: port) {
        case .some(true):
            break
        case .some(false):
            return GatewayProtocol.Response.failure(
                message: "Nobody is listening on \(redirectAddress):\(port), so the traffic of the network cannot be redirected there.")
        case .none:
            // The helper cannot tell, and it does not say that nobody is
            // there: the rules are what the person in front of the window
            // asked for.
            break
        }

        // The addresses of the proxies: the traffic to a proxy does not go
        // through a proxy, or the proxy would be talking to itself. Only the
        // addresses that are written down as numbers can be named in a rule:
        // a proxy that is named by a word is not known to the filter.
        //
        // The same proxy may be written down many times in the list of the
        // app, and a rule that names an address twice is a rule that is read
        // twice.
        var seen = Set<String>()
        let proxyAddresses = (request.proxyHosts ?? []).filter { host in
            guard GatewayNetwork.isAddress(host) else { return false }
            return seen.insert(host).inserted
        }

        let rules = GatewayFilter.Rules(interface: interface,
                                         address: redirectAddress,
                                         subnet: network.subnet,
                                         redirectPort: port,
                                         ownAddresses: ownAddresses,
                                         proxyAddresses: proxyAddresses,
                                         addressV6: redirectAddressV6,
                                         subnetV6: network.subnetV6,
                                         wfcClient: activeWFC,
                                         accessPolicy: accessPolicy)
        switch GatewayFilter.enable(rules: rules) {
        case .success(let message):
            gatewayEnabled = true
            self.interface = interface
            redirectPort = port
            self.redirectAddress = redirectAddress
            self.redirectAddressV6 = redirectAddressV6
            // the rules are kept: the machine may take them back, and the
            // helper has to be able to put them there again on its own
            armedRules = rules
            rulesKeeper = RulesKeeper()
            // the watch of the tool that changes the rules starts here: from
            // now on the helper can say who took the rules away
            pfWatch = PfWatch()
            // the watch of the files starts here as well: the rules come from
            // files, and a file can be changed without the filter being told
            pfFileWatch = PfFileWatch()
            // every line that mentions the tool is written down as it is seen,
            // and not only when something goes wrong: the one that changes the
            // rules may do it once and never again
            //
            // a line of somebody else is written down with the programs that
            // had that name at that moment: the watch of the system says the
            // name of the program, and the name of a shell is not the script
            // it is running
            pfToolWatch.sink = { line in
                var entry = "\(GatewayHelper.stamp(Date())) \(PfToolWatch.marked(line))"
                if let name = PfToolWatch.responsibleName(in: line), !PfToolWatch.isOurs(line) {
                    let programs = ProcessWatch.processes(named: name)
                    if !programs.isEmpty {
                        entry += " ;; the programs with that name at that moment: "
                        entry += programs.joined(separator: " | ")
                    }
                }
                PfToolLedger.append([entry])
            }
            pfToolWatch.start()
            // the watchdog starts here: from now on the port is watched, and
            // the gateway is taken back if nobody is waiting on it
            startWatchdogLocked()
            // The IPv6 Router Advertisement service starts only after the
            // gateway carries the IPv6 traffic: a client whose default route
            // is moved to a machine that is not carrying IPv6 would have no
            // IPv6 network at all.
            _ = startRouterAdvertisementLocked(request.routerAdvertisement)
            // The forwarder carries the web traffic of the gateway and the
            // Wi-Fi Calling datagrams of the proxy server mode: the filter
            // does not fix the transport checksum when it changes the
            // destination address of the wildcard redirect, so the corrected
            // copy is put into the kernel here.
            startIPv6UserForwarderLocked()
            var answer = GatewayProtocol.Response.success(message: message, version: GatewayHelper.version)
            answer.gatewayEnabled = true
            answer.interface = interface
            answer.redirectPort = port
            answer.redirectAddress = redirectAddress
            answer.redirectAddressV6 = redirectAddressV6
            answer.supportsIPv6 = true
            answer.accessControlVersion = GatewayProtocol.accessControlVersion
            answer.supportsAccessControl = true
            answer.accessPolicyFingerprint = GatewayProtocol.accessPolicyFingerprint(accessPolicy)
            answer.supportsRouterAdvertisement = true
            answer.routerAdvertisementActive = routerAdvertisementService != nil
            answer.supportsWFC = true
            return answer
        case .failure(let failure):
            // The gateway could not be turned on.
            //
            // The machine is put back the way it was: **the gateway is either
            // wholly on or wholly off**. A half-open gateway is the state the
            // twenty-seventh round measured - the rules of the old address
            // still in the filter, and nothing waiting on that address any
            // more - and it is the worst of the three: the machine looks
            // like a gateway and is not one.
            //
            // And the whole scene is written down: the words of pfctl are
            // not enough to know what happened, and a refusal that nobody can
            // explain is a refusal that comes back.
            let plan = GatewayEnablePlan.decide(GatewayEnablePlan.Facts(
                theRulesWentIn: false,
                theGatewayWasOn: gatewayEnabled,
                theFilterWasTurnedOnHere: failure.putBack.contains(.theFilterOfTheMachine),
                theForwardingWasTurnedOnHere: failure.putBack.contains(.theForwardingOfTheMachine),
                theFileOfTheRules: failure.theFileOfTheRules))

            var putBack: [String] = []
            switch plan {
            case .theGatewayIsOn:
                break
            case .theGatewayIsTakenBack:
                // The gateway was on and could not be put in place again: it
                // is taken back whole, so that the machine does not stay
                // half-open.
                let answer = disableLocked()
                if answer.ok {
                    // the watchdog stops here: there is nothing left to watch
                    stopWatchdogLocked()
                }
                putBack.append(answer.message ?? "the gateway was taken back")
            case .theGatewayStaysOff(let steps):
                // It was off and it stays off: only what this attempt turned
                // on is put back.
                putBack = GatewayFilter.putBack(steps)
            }

            self.logTheSceneOfAFailure(failure, interface: interface,
                                       address: redirectAddress,
                                       subnet: network.subnet,
                                       putBack: putBack)

            var answer = GatewayProtocol.Response.failure(
                message: "The gateway could not be turned on: \(failure.reason)")
            answer.gatewayEnabled = gatewayEnabled
            answer.interface = interface
            answer.redirectPort = port
            answer.redirectAddress = redirectAddress
            answer.redirectAddressV6 = redirectAddressV6
            answer.supportsIPv6 = true
            answer.supportsRouterAdvertisement = true
            answer.routerAdvertisementActive = routerAdvertisementService != nil
            return answer
        }
    }

    // Put the IPv6 Router Advertisement settings in place while the gateway
    // is on, or take the advertisements back when they are off.
    private func routerAdvertisement(_ request: GatewayProtocol.Request) -> GatewayProtocol.Response {
        stateLock.lock()
        defer { stateLock.unlock() }
        let settings = request.routerAdvertisement
        if let settings, settings.enabled, gatewayEnabled {
            if let failure = startRouterAdvertisementLocked(settings) {
                var answer = GatewayProtocol.Response.failure(message: failure)
                answer.supportsRouterAdvertisement = true
                answer.routerAdvertisementActive = false
                answer.gatewayEnabled = gatewayEnabled
                return answer
            }
        } else {
            stopRouterAdvertisementLocked()
        }
        var answer = GatewayProtocol.Response.success(version: GatewayHelper.version)
        answer.supportsRouterAdvertisement = true
        answer.routerAdvertisementActive = routerAdvertisementService != nil
        answer.gatewayEnabled = gatewayEnabled
        if let settings, settings.enabled, !gatewayEnabled {
            answer.message = "The gateway is off; the IPv6 Router Advertisement service is not running."
        }
        return answer
    }

    // Starts the IPv6 Router Advertisement service for the clients named in
    // the settings. The lock is held by the caller. Returns nil on success,
    // or the reason the service could not start.
    //
    // The service never sends to the all-nodes multicast address: every
    // advertisement goes to the link-local address of one named client.
    private func startRouterAdvertisementLocked(_ settings: GatewayProtocol.RouterAdvertisement?) -> String? {
        stopRouterAdvertisementLocked()
        guard let settings, settings.enabled else { return nil }
        guard gatewayEnabled else {
            return "The gateway is off, so no IPv6 Router Advertisement is sent."
        }
        guard let interface, !interface.isEmpty else {
            return "No interface is known for the gateway, so no IPv6 Router Advertisement is sent."
        }
        guard redirectAddressV6 != nil else {
            let reason = "The gateway is not carrying IPv6 traffic, so no IPv6 Router Advertisement is sent."
            log(reason)
            return reason
        }
        guard let linkLocal = GatewayNetwork.linkLocalIPv6(ofInterface: interface) else {
            let reason = "The interface \(interface) has no link-local IPv6 address, so no IPv6 Router Advertisement is sent."
            log(reason)
            return reason
        }
        guard let linkLayer = GatewayNetwork.linkLayerAddress(ofInterface: interface) else {
            let reason = "The interface \(interface) has no link-layer address, so no IPv6 Router Advertisement is sent."
            log(reason)
            return reason
        }
        let clients = IPv6RouterAdvertisement.parseClients(settings.clients.joined(separator: "\n"))
        guard !clients.isEmpty else {
            let reason = "No IPv6 Router Advertisement client was named, so no Router Advertisement is sent."
            log(reason)
            return reason
        }
        guard let service = GatewayRouterAdvertisementService(interface: interface,
                                                             sourceLinkLocal: linkLocal,
                                                             linkLayerAddress: linkLayer,
                                                             clients: clients,
                                                             log: { [weak self] message in self?.log(message) }) else {
            let reason = "The IPv6 Router Advertisement service could not be made for \(interface)."
            log(reason)
            return reason
        }
        if let failure = service.start() {
            log(failure)
            return failure
        }
        routerAdvertisementService = service
        return nil
    }

    // Stops the IPv6 Router Advertisement service and withdraws the default
    // route through this machine from the clients it had reached. The lock
    // is held by the caller.
    private func stopRouterAdvertisementLocked() {
        guard let service = routerAdvertisementService else { return }
        service.stop()
        routerAdvertisementService = nil
    }

    // Starts the user-space IPv6 forwarder for the wildcard redirect rules
    // of the gateway. The lock is held by the caller. A failure is written
    // down and does not keep the gateway off.
    private func startIPv6UserForwarderLocked() {
        stopIPv6UserForwarderLocked()
        guard gatewayEnabled,
              let interface, !interface.isEmpty,
              let port = redirectPort,
              let address = redirectAddress,
              let rules = armedRules else { return }
        guard let forwarder = GatewayIPv6UserForwarder(interface: interface,
                                                       redirectAddressV4: address,
                                                       redirectAddressV6: redirectAddressV6,
                                                       redirectPort: port,
                                                       subnetV4: rules.subnet,
                                                       subnetV6: rules.subnetV6,
                                                       proxyAddresses: rules.proxyAddresses,
                                                       accessPolicy: rules.accessPolicy,
                                                       ownAddresses: rules.ownAddresses,
                                                       log: { [weak self] message in self?.log(message) },
                                                       wfcClient: rules.wfcClient) else {
            log("The user-space web forwarder could not be made for \(interface).")
            return
        }
        if let failure = forwarder.start() {
            log(failure)
            return
        }
        ipv6UserForwarder = forwarder
    }

    // Stops the user-space IPv6 forwarder. The lock is held by the caller.
    private func stopIPv6UserForwarderLocked() {
        guard let forwarder = ipv6UserForwarder else { return }
        forwarder.stop()
        ipv6UserForwarder = nil
    }

    // Writes down everything that is known about a gateway that could not be
    // turned on.
    //
    // The words of pfctl are not enough: the same words come from a machine
    // that says them for different reasons, and the twenty-seventh round
    // could not understand a refusal of pfctl because only the refusal was
    // written down. The next one has to be understandable.
    private func logTheSceneOfAFailure(_ failure: GatewayFilter.Failure,
                                       interface: String,
                                       address: String,
                                       subnet: String,
                                       putBack: [String]) {
        var lines: [String] = []
        lines.append("The gateway could not be turned on: \(failure.reason)")
        lines.append("the interface was \(interface), the address was \(address), the network of the clients was \(subnet)")
        lines.append("the card has now: \(GatewayNetwork.addresses(ofInterface: interface).joined(separator: ", "))")
        lines.append("the ipv6 address of the card is now: \(GatewayNetwork.ipv6Address(ofInterface: interface) ?? "none")")
        lines.append("the filter is on: \(GatewayFilter.filterEnabled()), the forwarding is on: \(GatewayFilter.forwardingEnabled())")
        lines.append(GatewayFilter.rulesFileState())
        if !putBack.isEmpty {
            lines.append("what was put back: \(putBack.joined(separator: ", "))")
        }
        for line in lines {
            log(line)
        }
    }

    // Turn the gateway off.
    private func disable() -> GatewayProtocol.Response {
        stateLock.lock()
        defer { stateLock.unlock() }
        let answer = disableLocked()
        if answer.ok {
            // the watchdog stops here: there is nothing left to watch
            stopWatchdogLocked()
        }
        return answer
    }

    // Turn the gateway off. The lock is held by the caller.
    //
    // The watchdog is not stopped here: when the rules of the filter could
    // not be put back, the gateway is still armed, and something has to keep
    // trying.
    private func disableLocked() -> GatewayProtocol.Response {
        switch GatewayFilter.disable() {
        case .success(let message):
            // The clients are told that this machine is not their IPv6
            // default router any more before the gateway forgets which
            // clients it had reached.
            stopRouterAdvertisementLocked()
            stopIPv6UserForwarderLocked()
            gatewayEnabled = false
            interface = nil
            redirectPort = nil
            redirectAddress = nil
            redirectAddressV6 = nil
            // there are no rules to put back now: the gateway is off
            armedRules = nil
            rulesKeeper = RulesKeeper()
            // and nothing has to be watched any more
            pfWatch = PfWatch()
            pfFileWatch = PfFileWatch()
            pfToolWatch.sink = nil
            pfToolWatch.stop()
            var answer = GatewayProtocol.Response.success(message: message, version: GatewayHelper.version)
            answer.gatewayEnabled = false
            return answer
        case .failure(let failure):
            return GatewayProtocol.Response.failure(message: failure.reason)
        }
    }

    // Where was this connection going before it was redirected?
    private func lookup(_ request: GatewayProtocol.Request) -> GatewayProtocol.Response {
        guard let clientAddress = request.clientAddress,
              let clientPort = request.clientPort,
              let destinationAddress = request.destinationAddress,
              let destinationPort = request.destinationPort else {
            return GatewayProtocol.Response.failure(message: "That question does not say which connection it is about.")
        }

        let isClientV6 = GatewayNetwork.isIPv6Address(clientAddress)
        let isDestinationV6 = GatewayNetwork.isIPv6Address(destinationAddress)
        guard clientPort > 0, clientPort < 65536,
              destinationPort > 0, destinationPort < 65536 else {
            return GatewayProtocol.Response.failure(message: "That question does not say a place this kernel knows.")
        }
        guard isClientV6 == isDestinationV6 else {
            return GatewayProtocol.Response.failure(message: "That question names the two ends in two different families.")
        }

        // the ports go in the way the kernel wants them: the order of the
        // network, the same order the answer comes back in
        //
        // The protocol is said as well, because the kernel keeps the states
        // of tcp and of udp apart. A state of udp is only found when the
        // variant of the protocol is the one the filter gives to its own
        // rules: that was measured on this machine, where a lookup of a
        // datagram finds its state with the variant at one and finds
        // nothing with it at zero.
        let transport = (request.transport ?? "TCP").uppercased()
        let protocolNumber: Int32
        let protocolVariant: Int32
        if transport == "UDP" {
            protocolNumber = IPPROTO_UDP
            protocolVariant = PROXIROUTE_PF_EXTFILTER_APD
        } else {
            protocolNumber = IPPROTO_TCP
            protocolVariant = 0
        }

        var answer = GatewayProtocol.Response.success(version: GatewayHelper.version)
        answer.clientAddress = clientAddress

        if isClientV6 {
            // WP14: the state of an ipv6 connection is looked up with the
            // ipv6 family. The answer is the same place the traffic was
            // going before the filter redirected it.
            guard let clientBytes = GatewayNetwork.ipv6Bytes(clientAddress),
                  let destinationBytes = GatewayNetwork.ipv6Bytes(destinationAddress) else {
                return GatewayProtocol.Response.failure(message: "That question does not say a place this kernel knows.")
            }
            var result = proxiroute_natlook_result_v6()
            let rc = clientBytes.withUnsafeBufferPointer { clientPointer in
                destinationBytes.withUnsafeBufferPointer { destinationPointer in
                    proxiroute_natlook_v6(clientPointer.baseAddress,
                                          UInt16(clientPort).bigEndian,
                                          destinationPointer.baseAddress,
                                          UInt16(destinationPort).bigEndian,
                                          protocolNumber,
                                          protocolVariant,
                                          &result)
                }
            }
            if rc != 0 {
                let reason = String(cString: strerror(errno))
                return GatewayProtocol.Response.failure(message: "The kernel did not say where this connection was going: \(reason)")
            }
            let bytes = withUnsafeBytes(of: &result.address) { Array($0) }
            guard let original = GatewayNetwork.ipv6Text(bytes), result.port != 0 else {
                return GatewayProtocol.Response.failure(message: "The kernel did not say where this connection was going.")
            }
            answer.originalAddress = original
            answer.originalPort = Int(UInt16(bigEndian: result.port))
            return answer
        }

        guard let client = GatewayNetwork.number(clientAddress),
              let destination = GatewayNetwork.number(destinationAddress) else {
            return GatewayProtocol.Response.failure(message: "That question does not say a place this kernel knows.")
        }
        var result = proxiroute_natlook_result()
        let rc = proxiroute_natlook(client,
                                    UInt16(clientPort).bigEndian,
                                    destination,
                                    UInt16(destinationPort).bigEndian,
                                    protocolNumber,
                                    protocolVariant,
                                    &result)
        if rc != 0 {
            // the kernel says why: there is no such state, or there is more
            // than one and it will not choose
            let reason = String(cString: strerror(errno))
            return GatewayProtocol.Response.failure(message: "The kernel did not say where this connection was going: \(reason)")
        }

        guard result.address != 0 || result.port != 0 else {
            return GatewayProtocol.Response.failure(message: "The kernel did not say where this connection was going.")
        }

        answer.originalAddress = GatewayNetwork.text(result.address)
        answer.originalPort = Int(UInt16(bigEndian: result.port))
        return answer
    }

    // The resolvers of the card of the machine.
    //
    // The provider of the dns proxy takes the questions of the machine that
    // go to an ipv4 resolver into the tunnel, and the ones that go to an
    // ipv6 resolver are not taken: they go out in plain text, with the names
    // in them. So the card must not be given the ipv6 resolver while the
    // entry of the dns proxy is on.
    //
    // The app says when the entry is on and when it is off - it is the one
    // that writes the entry - and the helper does the work of the system.
    // The helper remembers what it took away, so that the card of the machine
    // is put back the way it was when the entry goes off.
    private func resolvers(_ request: GatewayProtocol.Request) -> GatewayProtocol.Response {
        // The card is changed under the lock.
        //
        // The questions are answered at the same time now, and two of them
        // that change the card would fight over it: the memory of the card is
        // written down before the card is changed, and the card is changed
        // after that.
        stateLock.lock()
        defer { stateLock.unlock() }
        let mode = request.resolverMode ?? "state"
        let card = DNSResolvers.theCard()
        let memory = DNSResolvers.readMemory()

        var answer = GatewayProtocol.Response.success(version: GatewayHelper.version)
        answer.resolverService = card?.service
        answer.resolvers = card?.servers
        answer.resolversHidden = memory != nil

        switch mode {
        case "entry-on", "entry-off":
            let plan = DNSResolvers.plan(entryIsOn: mode == "entry-on", card: card, memory: memory)
            answer = applyThePlan(plan)
            // The card is read again when it was changed: the answer says
            // what the card is given now, and not what it was given a moment
            // ago.
            if plan != .nothing {
                let cardNow = DNSResolvers.theCard()
                answer.resolverService = cardNow?.service
                answer.resolvers = cardNow?.servers
            }
            answer.resolversHidden = DNSResolvers.readMemory() != nil
        case "state":
            // nothing is to be done: the app only wants to know
            break
        default:
            return GatewayProtocol.Response.failure(message: "The mode \(mode) is not known.")
        }
        return answer
    }

    // Does what the plan of the resolvers says.
    private func applyThePlan(_ plan: DNSResolvers.Plan) -> GatewayProtocol.Response {
        var answer = GatewayProtocol.Response.success(version: GatewayHelper.version)
        switch plan {
        case .nothing:
            answer.message = "The resolvers of the card are the way they should be."
            return answer
        case .hide(let keep, let memory):
            // The memory is written down before the card is changed: a helper
            // that dies between the two would take the resolvers of the
            // machine away and forget what they were.
            guard DNSResolvers.writeMemory(memory) else {
                return GatewayProtocol.Response.failure(message: "The resolvers of the card could not be remembered.")
            }
            guard DNSResolvers.setResolvers(keep, of: memory.service) else {
                DNSResolvers.forgetMemory()
                return GatewayProtocol.Response.failure(message: "The resolvers of the card could not be set.")
            }
            log("the ipv6 resolver of \(memory.service) was taken away: the card is given \(keep.joined(separator: ", "))")
            answer.message = "The ipv6 resolver of the card was taken away."
            return answer
        case .restore(let memory):
            // The card is given the resolvers it had: the ones the network
            // gives it, when it had none of its own.
            let servers = memory.fromDHCP ? [] : memory.original
            guard DNSResolvers.setResolvers(servers, of: memory.service) else {
                return GatewayProtocol.Response.failure(message: "The resolvers of the card could not be put back.")
            }
            DNSResolvers.forgetMemory()
            log("the resolvers of \(memory.service) were put back")
            answer.message = "The resolvers of the card were put back."
            return answer
        case .forget:
            // The card is not the one the helper set any more: there is
            // nothing of the helper in it to put back.
            DNSResolvers.forgetMemory()
            answer.message = "The resolvers of the card are not the ones of the helper."
            return answer
        }
    }

    // MARK: - the watchdog of the gateway

    // The watchdog of the gateway.
    //
    // The rules of the filter point the traffic of the network at a port of
    // this machine, and the app is the one that waits on it. When the app is
    // gone - killed, crashed, or quit by a person who did not know what it
    // was doing - nobody waits on that port any more, and the traffic of the
    // network is sent to a port where nobody takes it in. Every client of the
    // network loses its internet, and the machine that is the gateway of the
    // network loses it with them.
    //
    // The helper is a program of root that comes up with the machine and
    // stays up, so it is the only one that is there when the app is not. It
    // looks at the port from time to time, and when nobody is waiting on it
    // for long enough, it takes the gateway back: the rules of the filter go,
    // the forwarding goes, and the machine is the way it was.
    //
    // The look is not made once. The app may be restarted, and the port is
    // not waited on for the seconds that takes. The gateway is taken back
    // only after a few looks in a row that found nobody.

    // How often the watchdog looks at the port the traffic comes in on.
    static let watchdogInterval: TimeInterval = 5

    // How many times in a row the port may have nobody on it before the
    // gateway is taken back.
    //
    // The app asks the helper every three seconds and puts the rules of the
    // filter back every ten, so a gateway that was taken back is put back by
    // the app as well - as long as the app is there. The number is here so
    // that the app being restarted, which takes a few seconds and during
    // which the port is not waited on for a moment, is not mistaken for the
    // app being gone.
    static let watchdogMissesAllowed = 4

    // How long the watch of the files of the machine is left running when
    // something goes wrong.
    //
    // The watch of the programs is always on: it is cheap and it says which
    // programs are run. The watch of the files is the one that sees a program
    // that writes the rules of the filter itself, and it says everything the
    // machine does with its files - so it is heavy, and it is only left
    // running for a while after something went wrong. A minute is long enough
    // for the one that is wrong to do it again.
    static let burstSeconds = 60

    // Starts the watchdog. The lock is held by the caller.
    private func startWatchdogLocked() {
        // it is already watching
        if watchdogThread != nil { return }
        watchdogStop = false
        watchdogMisses = 0
        let thread = Thread { [weak self] in self?.watchdogLoop() }
        thread.stackSize = 256 * 1024
        watchdogThread = thread
        thread.start()
    }

    // Stops the watchdog. The lock is held by the caller.
    private func stopWatchdogLocked() {
        watchdogStop = true
        watchdogThread = nil
        watchdogMisses = 0
    }

    // The look of the watchdog, over and over.
    private func watchdogLoop() {
        while true {
            // the waiting is in small pieces, so that the watchdog can be
            // stopped without waiting for the whole time
            var waited = 0.0
            while waited < GatewayHelper.watchdogInterval {
                Thread.sleep(forTimeInterval: 0.2)
                waited += 0.2
                stateLock.lock()
                let stop = watchdogStop
                stateLock.unlock()
                if stop { return }
            }
            // The look runs inside a pool of its own.
            //
            // A thread of Foundation has no pool of its own: what the system
            // hands over is given back when a pool is emptied, and a thread
            // without a pool never empties one. The helper is a program of
            // root that runs for days, and every look reads the state of the
            // machine: without a pool it would keep every buffer it read for
            // as long as it runs.
            autoreleasepool {
                checkThePort()
            }
        }
    }

    // One look of the watchdog.
    private func checkThePort() {
        // the address and the port are read before anything is done, because
        // the way back puts them away
        stateLock.lock()
        let armed = gatewayEnabled
        let address = redirectAddress
        let port = redirectPort
        let card = interface ?? ""
        stateLock.unlock()

        // nothing is watched while the gateway is off: there is nothing to
        // take back, and nothing may be touched
        guard armed, let address, let port else { return }

        // Where is the app waiting for the traffic of the network?
        //
        // The card may have been given another address, and the app may have
        // moved to it: the app is still there, and a gateway that is taken
        // back because the app moved would be worse than a gateway whose
        // rules point at an address of the past.
        let cardAddresses = card.isEmpty ? [] : GatewayNetwork.addresses(ofInterface: card)
        let appAddress = whereTheAppIsWaiting(port: port, rulesAddress: address,
                                              cardAddresses: cardAddresses)

        switch appAddress {
        case .some(let where_):
            stateLock.lock()
            watchdogMisses = 0
            stateLock.unlock()
            // The app is there and takes the traffic in, but the rules of the
            // filter may have gone with the network: the machine takes its own
            // rules back when the network comes and goes, and the traffic of
            // the clients then goes straight to the router of the network.
            //
            // The question is asked of the filter itself, and the keeper
            // decides what is done with the answer.
            keepTheRulesInPlace(address: address, port: port, appAddress: where_)
        case .none:
            // The table of the sockets does not show everything. The sure way
            // is a connection to the address the rules point at.
            switch isListening(address: address, port: port) {
            case .some(true):
                stateLock.lock()
                watchdogMisses = 0
                stateLock.unlock()
                keepTheRulesInPlace(address: address, port: port, appAddress: nil)
            case .some(false):
                stateLock.lock()
                watchdogMisses += 1
                let misses = watchdogMisses
                stateLock.unlock()
                if misses >= GatewayHelper.watchdogMissesAllowed {
                    takeTheGatewayBack()
                }
            case .none:
                // The helper cannot tell, and it does not say that nobody is
                // there: a gateway that is taken back because the helper could
                // not look is worse than a gateway that stays.
                break
            }
        }
    }

    // Are the rules of the gateway really in the filter?
    //
    // The helper remembers that it put them there, and the machine may have
    // taken them back: a network that comes and goes makes macOS read its own
    // rules again, and the rules of the gateway go with them. The traffic of
    // the clients is then not redirected any more, and it goes straight to
    // the router of the network - which is the one thing the gateway mode is
    // there to stop.
    //
    // The question is asked of the filter itself, and the keeper decides what
    // is done with the answer. The keeper is the one that is careful: the
    // rules are only put back when they are really gone, and putting them
    // back reads the rules of the filter again - which drops the connections
    // that are open.
    private func keepTheRulesInPlace(address: String, port: Int, appAddress: String?) {
        // What is known now: the rules the gateway was turned on with, the
        // addresses the card has now, the network of the clients now, and the
        // address the app is waiting on.
        let facts = theFacts(rulesAddress: address, appAddress: appAddress)

        // The address the rules should point at: where the app is waiting,
        // when that is an address of the card; otherwise the address they
        // point at now.
        let wanted = facts.appAddress.flatMap { facts.cardAddresses.contains($0) ? $0 : nil } ?? facts.armedAddress

        // The question is asked of the filter, and it is asked again at once
        // when the first answer says that the rules are gone.
        //
        // A filter that is busy says that too, and the rules are only put
        // back when the filter says so twice. The two answers are asked in the
        // same look, so the rules go back in this very look instead of in the
        // next one - the traffic of the clients goes straight to the router
        // of the network while they are not there, and every second of that
        // is a second of a broken network.
        var inPlace = GatewayFilter.rulesInPlace(address: wanted, port: port)
        if !inPlace {
            inPlace = GatewayFilter.rulesInPlace(address: wanted, port: port)
        }

        // The watch sees every answer, and it writes down what it sees when
        // the rules of the gateway are not in the filter any more.
        self.noteTheRulesForTheWatch(inPlace: inPlace)

        stateLock.lock()
        let decision: RulesKeeper.Decision
        if inPlace {
            decision = rulesKeeper.decide(rulesInPlace: true, now: Date())
        } else {
            // the filter said it twice: the keeper is told twice as well, and
            // it decides in this very look
            _ = rulesKeeper.decide(rulesInPlace: false, now: Date())
            decision = rulesKeeper.decide(rulesInPlace: false, now: Date())
        }
        stateLock.unlock()

        guard decision == .putBack else { return }

        stateLock.lock()
        let armed = armedRules
        stateLock.unlock()
        guard let armed else { return }
        let armedV6 = armed.addressV6

        // Which rules are put back.
        //
        // The rules the gateway was turned on with name the address this
        // machine had at that moment. When the card has been given another
        // address, those rules point at a place where nobody waits, and
        // putting them back sends the traffic of the clients nowhere.
        //
        // So the rules that are put back are the ones that are right now:
        // the rules of the gateway, made again for the address the app is
        // waiting on, or - when nobody is waiting on an address of the card -
        // nothing at all.
        let rules: GatewayFilter.Rules
        let what: String
        switch GatewayRulesPlan.decide(facts) {
        case .theArmedRules:
            rules = armed
            what = "the rules the gateway was turned on with"
        case .rulesFor(let newAddress, let subnet):
            let cardV6 = GatewayNetwork.ipv6Address(ofInterface: armed.interface) ?? armedV6
            let subnetV6 = GatewayNetwork.info(interface: armed.interface)?.subnetV6 ?? armed.subnetV6
            rules = GatewayFilter.Rules(interface: armed.interface,
                                        address: newAddress,
                                        subnet: subnet,
                                        redirectPort: armed.redirectPort,
                                        // the addresses of this machine are
                                        // read again: the machine may have
                                        // been given another one
                                        ownAddresses: GatewayNetwork.addresses(),
                                        proxyAddresses: armed.proxyAddresses,
                                        addressV6: armed.wfcClient == nil ? cardV6 : nil,
                                        subnetV6: subnetV6,
                                        // the access policy is kept with the
                                        // rules: the watchdog puts the rules
                                        // back on its own, and a gateway that
                                        // came back without its policy would
                                        // take in the clients it must refuse
                                        wfcClient: armed.wfcClient,
                                        accessPolicy: armed.accessPolicy)
            what = "rules made again for \(newAddress)"
        case .nothing(let reason):
            log("The rules of the gateway were not put back: \(reason).")
            return
        }

        switch GatewayFilter.enable(rules: rules) {
        case .success:
            log("The rules of the gateway were put in place again: \(what).")
            // The helper now remembers the rules that are in place, so that
            // the next look asks the filter about the address they point at.
            stateLock.lock()
            armedRules = rules
            redirectAddress = rules.address
            redirectAddressV6 = rules.addressV6
            stateLock.unlock()
            // The question is asked again at once: a question that still says
            // that the rules are gone after they have just been put there by
            // this very helper is a question that cannot be believed.
            let afterwards = GatewayFilter.rulesInPlace(address: rules.address, port: port,
                                                        addressV6: rules.addressV6)
            stateLock.lock()
            rulesKeeper.noteTheRulesWerePutBack(rulesInPlaceAfterwards: afterwards, now: Date())
            stateLock.unlock()
        case .failure(let failure):
            log("The rules of the gateway could not be put in place again: \(failure.reason)")
        }
    }

    // What is known now about the rules, about the card and about the app.
    private func theFacts(rulesAddress: String, appAddress: String?) -> GatewayRulesPlan.Facts {
        stateLock.lock()
        let armed = armedRules
        let card = interface ?? ""
        stateLock.unlock()

        let cardAddresses = card.isEmpty ? [] : GatewayNetwork.addresses(ofInterface: card)
        let cardSubnet = card.isEmpty ? "" : (GatewayNetwork.info(interface: card)?.subnet ?? "")

        return GatewayRulesPlan.Facts(
            armedAddress: armed?.address ?? rulesAddress,
            armedSubnet: armed?.subnet ?? "",
            cardAddresses: cardAddresses,
            cardSubnet: cardSubnet,
            appAddress: appAddress,
            armedAddressV6: armed?.addressV6,
            cardAddressV6: card.isEmpty ? nil : GatewayNetwork.ipv6Address(ofInterface: card))
    }

    // Where is the app waiting for the traffic of the network?
    //
    // The answer is the address it is waiting on, or nothing when nobody is
    // waiting. The table of the sockets is read first: it is cheap and it has
    // no effect on anybody.
    //
    // The address the rules point at counts as well: the app may still be
    // waiting there while the card has been given another address, and a
    // gateway that is taken back because the app has not moved yet is worse
    // than a gateway whose rules point at an address of the past.
    private func whereTheAppIsWaiting(port: Int, rulesAddress: String,
                                      cardAddresses: [String]) -> String? {
        let waiting = waitingAddresses(on: port)
        if waiting.contains(where: { $0 == rulesAddress || $0 == "*" || $0 == "0.0.0.0" || $0 == "::" }) {
            return rulesAddress
        }
        // The app may have moved to another address of the card: it is still
        // there, and the rules have to follow it.
        if let onCard = waiting.first(where: { cardAddresses.contains($0) }) {
            return onCard
        }
        return nil
    }

    // The watch of the rules of the filter.
    //
    // When the rules of the gateway are not in the filter any more, this
    // writes down everything that can be known about that moment: what the
    // filter says about itself, what is in it now, which anchors are in it,
    // what the files of the rules look like, whether the app itself put the
    // rules of the machine back, and who ran the tool that changes the rules.
    //
    // This is the answer to a question that has been open since the twelfth
    // round: who took the rules of the gateway away. Until now the only
    // thing that was known was that they went away.
    //
    // The files are watched in every look, and not only when the rules are
    // gone: a file of the rules can be changed without the filter being told
    // at all, and that is a change that nobody would ever hear about.
    private func noteTheRulesForTheWatch(inPlace: Bool) {
        let fingerprint = PfFingerprint(text: GatewayFilter.filterInfo())
        let now = Date()

        // the files of the rules are looked at in every look
        let fileChanges = self.noteTheFilesForTheWatch()

        stateLock.lock()
        let incident = pfWatch.note(fingerprint: fingerprint, rulesInPlace: inPlace, now: now)
        stateLock.unlock()

        guard let incident = incident else {
            // the rules are still in place, but a file of the rules may have
            // been changed: that is written down on its own
            if !fileChanges.isEmpty {
                var lines: [String] = []
                lines.append("--- the files of the rules have changed ---")
                lines.append("when: \(GatewayHelper.stamp(now))")
                lines.append(contentsOf: fileChanges)
                PfIncidentLog.append(lines)
                for line in lines {
                    log(line)
                }
            }
            return
        }

        var lines: [String] = []
        lines.append("--- the rules of the gateway are not in the filter any more ---")
        lines.append("when: \(GatewayHelper.stamp(incident.at))")
        if let seenAt = incident.seenAt {
            lines.append("they were in the filter at \(GatewayHelper.stamp(seenAt))")
        }
        lines.append("the filter says: \(incident.fingerprint.summary)")

        // what is in the filter now: that is what says whose rules took the
        // place of ours
        let snapshot = GatewayFilter.rulesSnapshot()
        lines.append("what is in the filter now:")
        if snapshot.isEmpty {
            lines.append("  (nothing could be read)")
        } else {
            for line in snapshot.split(separator: "\n") {
                lines.append("  " + line)
            }
        }

        // which anchors are in the filter: the rules of everybody else are in
        // anchors, and the name of the anchor is the name of the one who put
        // them there
        let anchors = GatewayFilter.anchorsSnapshot()
        lines.append("which anchors are in the filter now:")
        if anchors.isEmpty {
            lines.append("  (none could be read)")
        } else {
            for line in anchors.split(separator: "\n") {
                lines.append("  " + line)
            }
        }

        // the rules of the translation: they are left out of "pfctl -s all"
        let nat = GatewayFilter.natSnapshot()
        lines.append("the rules of the translation now:")
        if nat.isEmpty {
            lines.append("  (none could be read)")
        } else {
            for line in nat.split(separator: "\n") {
                lines.append("  " + line)
            }
        }

        // the rules of the anchor of the gateway: they are not in the rules of
        // the machine any more, and they are the rules that are applied when
        // the machine reads its own rules again
        let anchorRules = GatewayAnchor.rulesSnapshot()
        lines.append("the rules of the anchor of the gateway now:")
        if anchorRules.isEmpty {
            lines.append("  (none could be read)")
        } else {
            for line in anchorRules.split(separator: "\n") {
                lines.append("  " + line)
            }
        }

        // what the files of the rules look like now
        lines.append("the files of the rules:")
        for line in self.fileSnapshotLines() {
            lines.append("  " + line)
        }
        if !fileChanges.isEmpty {
            lines.append("the files of the rules have changed since the last look:")
            for line in fileChanges {
                lines.append("  " + line)
            }
        }

        // whether the app itself did it: the scripts of the app put the rules
        // of the machine back when the helper is installed or taken away
        if let mark = PfTouchMark.read(), PfTouchMark.isNear(mark, to: now) {
            lines.append("the app itself put the rules of the machine back at \(GatewayHelper.stamp(mark.at)): \(mark.reason)")
        }

        // who ran the tool that changes the rules
        //
        // The lines of the helper itself are left out: the helper asks the
        // filter about itself four times every five seconds, and the answer
        // to the question "who did it" cannot be a question of ours.
        //
        // It is the ledger and not the memory that is read here: the ledger
        // has the programs that had that name at that moment - the number of
        // the process, the number of the one that started it, the name of the
        // user, and the whole of the command - and the memory has only the
        // name of the program.
        let ledgerLines = PfToolLedger.recentLinesOfOthers(limit: 10)
        if ledgerLines.isEmpty {
            lines.append("the watch of the system saw no program of anybody else that changed the rules")
        } else {
            lines.append("the watch of the system saw these:")
            for line in ledgerLines {
                lines.append("  " + line)
            }
        }

        PfIncidentLog.append(lines)
        for line in lines {
            log(line)
        }

        // The watch of the files is started for a short while.
        //
        // The watch of the system says which programs are run, and it does not
        // see a program that writes the rules of the filter itself. The watch
        // of the files does see it, and it is heavy - so it is started when
        // something is wrong, and the one that is wrong is caught in the act
        // the second time it does it.
        pfToolWatch.startBurst(seconds: GatewayHelper.burstSeconds)
    }

    // Looks at the files of the rules and says what changed.
    //
    // The answer is the list of the changes, and it is empty when nothing
    // changed.
    private func noteTheFilesForTheWatch() -> [String] {
        let states = PfWatchedFiles.allStates()
        stateLock.lock()
        let changes = pfFileWatch.note(states: states)
        stateLock.unlock()
        return changes
    }

    // What the files of the rules look like now.
    private func fileSnapshotLines() -> [String] {
        stateLock.lock()
        let lines = pfFileWatch.snapshotLines()
        stateLock.unlock()
        return lines
    }

    // The gateway is taken back.
    //
    // The same way is used as when the app asks for it, so that the machine
    // is put back the way it was: the rules of the filter go, the forwarding
    // goes, and the helper forgets that it had them.
    private func takeTheGatewayBack() {        stateLock.lock()
        defer { stateLock.unlock() }
        guard gatewayEnabled else { return }
        // the address and the port are read before the way back puts them
        // away, because they are what the log has to say
        let address = redirectAddress ?? "?"
        let port = redirectPort ?? 0
        let answer = disableLocked()
        if answer.ok {
            // the watchdog stops here: there is nothing left to watch
            stopWatchdogLocked()
            log("The gateway was taken back: nobody was listening on \(address):\(port).")
        } else {
            // the machine could not be put back, so the gateway is still
            // armed, and the watchdog keeps trying
            log("The gateway could not be taken back: \(answer.message ?? "the machine did not say why.")")
        }
    }

    // Is somebody waiting on the port the traffic of the network is
    // redirected to?
    //
    // The question is about the address the rules point at, and not about the
    // loopback: the traffic of the network is redirected to the address of
    // this machine on the network of the clients, and a question about the
    // loopback would be answered "no" while everything is in order.
    //
    // The table of the sockets of the machine is read first: it is cheap and
    // it has no effect on anybody. When it does not show a program that is
    // waiting on that address, the question is asked once more, by making a
    // connection to it. A program that is waiting answers, and a program that
    // is not there refuses.
    //
    // The answer is nil when the helper cannot tell, and the gateway is left
    // alone then.
    private func isListening(address: String, port: Int) -> Bool? {
        // the fast way: the table of the sockets
        let waiting = waitingAddresses(on: port)
        if waiting.contains(where: { $0 == address || $0 == "*" || $0 == "0.0.0.0" || $0 == "::" }) {
            return true
        }
        // the sure way: the connection itself
        return answers(address: address, port: port)
    }

    // The addresses of the machine that are waiting on a port.
    //
    // The table of the sockets is read and nothing is done with it: the
    // helper does not take the port for itself, and it does not connect to
    // it here, because the traffic of the network is sent to that port and a
    // helper that answers on it would be taking the traffic of the clients
    // for itself.
    private func waitingAddresses(on port: Int) -> [String] {
        guard let answer = ToolRunner.run("/usr/sbin/netstat", ["-an", "-p", "tcp"]) else { return [] }
        guard answer.succeeded else { return [] }
        var found: [String] = []
        for line in answer.text.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 4, fields.last == "LISTEN" else { continue }
            let local = fields[3]
            guard let dot = local.lastIndex(of: ".") else { continue }
            guard String(local[local.index(after: dot)...]) == String(port) else { continue }
            found.append(String(local[..<dot]))
        }
        return found
    }

    // Does somebody answer on the address and the port?
    //
    // The connection is made and closed at once: the question is not whether
    // the program on the other end talks, but whether it is there at all.
    //
    // The connection is not waited for with the time of the system, which is
    // a minute and a quarter. The address may be one that is not on this
    // machine any more - the machine was put on another network, and the
    // rules of the gateway still point at the address it had then - and the
    // answer to such an address never comes. The question is asked with a
    // second of its own, and an answer that does not come in a second is the
    // answer "nobody is there".
    private func answers(address: String, port: Int) -> Bool? {
        let isV6 = GatewayNetwork.isIPv6Address(address)
        guard let number = GatewayNetwork.number(address) else {
            guard isV6, let bytes = GatewayNetwork.ipv6Bytes(address) else { return nil }
            return answersV6(bytes: bytes, port: port)
        }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        // the socket does not wait for itself: the answer is looked for with
        // poll(), and the socket is told not to block
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else { return nil }

        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = in_port_t(UInt16(port)).bigEndian
        local.sin_addr = in_addr(s_addr: in_addr_t(number))

        let started = withUnsafePointer(to: &local) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.connect(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if started == 0 { return true }
        // the connection is on its way: it is waited for, but not for ever
        guard errno == EINPROGRESS || errno == EALREADY else { return false }

        var waiting = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&waiting, 1, 1000) > 0 else { return false }
        var failure: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &length) == 0 else { return nil }
        return failure == 0
    }

    // Does somebody answer on an ipv6 address and the port? The same way as
    // above, on a socket of the ipv6 family.
    private func answersV6(bytes: [UInt8], port: Int) -> Bool? {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else { return nil }

        var local = sockaddr_in6()
        local.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        local.sin6_family = sa_family_t(AF_INET6)
        local.sin6_port = in_port_t(UInt16(port)).bigEndian
        withUnsafeMutableBytes(of: &local.sin6_addr) { raw in
            for index in 0..<min(16, bytes.count) { raw[index] = bytes[index] }
        }
        let started = withUnsafePointer(to: &local) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.connect(fd, generic, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        if started == 0 { return true }
        guard errno == EINPROGRESS || errno == EALREADY else { return false }

        var waiting = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&waiting, 1, 1000) > 0 else { return false }
        var failure: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &length) == 0 else { return nil }
        return failure == 0
    }

    // Says something in the log of the machine.
    //
    // The log of the helper is the error output of the daemon, and it is read
    // without the window of the app being open. What is written here is what
    // happened without the app being there to say it.
    //
    // Every line has the time on it. The log used to have no time on it, and
    // a log without a time on it says only that something happened - not when,
    // and not in which order. The question of what happened to the rules of
    // the filter could not be answered with such a log: the rules went away at
    // some point in the afternoon, and nobody could say who took them.
    private func log(_ message: String) {
        FileHandle.standardError.write(Data("ProxiRoute helper: \(GatewayHelper.stamp(Date())) \(message)\n".utf8))
    }

    // The time of a moment, in a form that can be read by a person.
    //
    // The time of the machine is in the local time of the machine, and it is
    // the time that the log of the machine is read against.
    static func stamp(_ date: Date) -> String {
        return GatewayFilter.stamp(date)
    }
}
