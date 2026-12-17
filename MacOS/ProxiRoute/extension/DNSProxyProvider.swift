import NetworkExtension

// Intercepts system DNS, forwards each query to the real resolver, and records
// the resulting IP -> domain mapping so the transparent proxy can match rules by
// domain. DoH/DoT that an app does itself is not visible here (by design).
//
// The policy decides what happens to a name: which resolver answers it, whether
// the answer may become a proxy destination at all, and whether the proxy server
// is the one that resolves the name.
class DNSProxyProvider: NEDNSProxyProvider {
    // one udp session per (flow, resolver), reused for every query on that flow.
    // the system resolver keeps a handful of long-lived flows, so this replaces a
    // socket per query with a few sockets total
    private final class FlowSessions {
        private var sessions: [String: NWUDPSession] = [:]
        private let lock = NSLock()
        private var closed = false

        func session(for server: NWHostEndpoint, create: () -> NWUDPSession, onNew: (NWUDPSession) -> Void) -> NWUDPSession? {
            let key = "\(server.hostname):\(server.port)"
            lock.lock()
            defer { lock.unlock() }
            if closed { return nil }
            if let existing = sessions[key], existing.state == .ready || existing.state == .preparing || existing.state == .waiting {
                return existing
            }
            sessions[key]?.cancel()
            let fresh = create()
            sessions[key] = fresh
            onNew(fresh)
            return fresh
        }

        func closeAll() {
            lock.lock()
            let all = sessions.values
            sessions.removeAll()
            closed = true
            lock.unlock()
            all.forEach { $0.cancel() }
        }
    }

    // what the provider has done so far. the app reads this back from the log,
    // which is the only channel a build that is not signed by a developer has.
    private final class Counters {
        private let lock = NSLock()
        private var queries = 0
        private var answers = 0
        private var namesSeen = Set<String>()
        private var lastName = ""
        private var lastAddresses = ""

        func countQuery() {
            lock.lock(); queries += 1; lock.unlock()
        }

        func countAnswer(name: String, addresses: [String]) {
            lock.lock()
            answers += 1
            // The name of a question the app asked the proxy about itself is
            // not counted, and it does not become the last name either.
            //
            // The log does not show it: the line of the answer is not written
            // for a name of ours, and the line of the status says the last
            // name that the log knows. A book that says more names than the
            // log shows is a book that counts something that never happened.
            //
            // The answers themselves are still counted: they are answers of
            // the proxy, and the numbers of the answers are the numbers of
            // the traffic of the machine.
            if !OwnQuestions.isOurs(name) {
                namesSeen.insert(name)
                lastName = name
                lastAddresses = addresses.joined(separator: ", ")
            }
            lock.unlock()
        }

        func snapshot() -> (queries: Int, answers: Int, names: Int, lastName: String, lastAddresses: String) {
            lock.lock(); defer { lock.unlock() }
            return (queries, answers, namesSeen.count, lastName, lastAddresses)
        }
    }

    private var flowStates: [ObjectIdentifier: FlowSessions] = [:]
    private let statesLock = NSLock()
    private let counters = Counters()

    // What the provider saw of the queries.
    //
    // The question that matters is whether a query arrived at all. A query
    // that did not arrive is answered by the resolver of the network, and the
    // person sees a name that does not resolve - with nothing in the log.
    //
    // The numbers say where it was lost: a flow that came in and was not
    // opened, a flow that was opened and never carried a query, a flow that
    // was not a datagram flow at all.
    private final class Arrivals {
        private let lock = NSLock()
        private var flows = 0
        private var opened = 0
        private var failed = 0
        private var refused = 0
        private var queries = 0

        func countFlow() { lock.lock(); flows += 1; lock.unlock() }
        func countOpened() { lock.lock(); opened += 1; lock.unlock() }
        func countFailed() { lock.lock(); failed += 1; lock.unlock() }
        func countRefused() { lock.lock(); refused += 1; lock.unlock() }
        func countQuery() { lock.lock(); queries += 1; lock.unlock() }

        // The numbers so far, and the count starts again.
        func take() -> (flows: Int, opened: Int, failed: Int, refused: Int, queries: Int) {
            lock.lock(); defer { lock.unlock() }
            let out = (flows, opened, failed, refused, queries)
            flows = 0; opened = 0; failed = 0; refused = 0; queries = 0
            return out
        }
    }

    private let arrivals = Arrivals()

    // How long the two roads took.
    //
    // The two roads are the resolvers that speak tls and the other side of
    // the world. The numbers are said in the status of the provider, so that
    // a person who watches the machine can see where the time of a question
    // goes: on the twentieth of November 2026 the closed door cost two
    // seconds on the first road and half a second on the second one, and
    // without these numbers that was not visible.
    private final class Roads {
        private let lock = NSLock()
        private var tls: [Double] = []
        private var remote: [Double] = []
        // the questions that did not open a connection at all, because the
        // road was known to be closed
        private var skipped = 0
        // the questions that did ask the road, counted without a limit: the
        // list above keeps only the last two hundred
        private var asked = 0
        // the questions of the other side of the world that were answered
        private var remoteAnswered = 0
        // the questions of the other side of the world that were not
        private var remoteMissed = 0
        // when this book began, so that the share of the time the road was
        // believed closed has something to be a share of
        private let began = Date().timeIntervalSince1970

        func addTLS(_ ms: Double) {
            lock.lock()
            asked += 1
            tls.append(ms)
            if tls.count > 200 { tls.removeFirst() }
            lock.unlock()
        }

        func skipTLS() {
            lock.lock()
            skipped += 1
            lock.unlock()
        }

        func addRemote(_ ms: Double, answered: Bool) {
            lock.lock()
            remote.append(ms)
            if remote.count > 200 { remote.removeFirst() }
            // the questions of the other side of the world that were answered
            // and the ones that were not, counted without a limit
            //
            // The list above keeps only the last two hundred, and the road
            // was never counted with a number of successes and a number of
            // failures: there was no way to tell whether the other side of
            // the world was answering the names or not.
            if answered { remoteAnswered += 1 } else { remoteMissed += 1 }
            lock.unlock()
        }

        func summary() -> String {
            lock.lock()
            defer { lock.unlock() }
            // how long the road was believed closed, and how long the book
            // has been open: the share of the questions that went without
            // asking is the number that says whether asking six resolvers at
            // once is worth its price
            //
            // The memory of the road belongs to the process of the extension
            // and it outlives the provider: the provider is stopped and
            // started again every time the entry of the dns proxy is written,
            // and the seconds that the road was closed are still counted. So
            // the share is taken of the seconds of this provider and it cannot
            // be more than a hundred per cent.
            //
            // It was more than that on the twenty third of November 2026: it
            // said 1814 %, and a share of more than a hundred per cent is a
            // share of nothing.
            let since = Date().timeIntervalSince1970 - began
            let closed = min(DNSOverTLS.roadClosedSeconds(), since)
            let share = since > 0 ? Int(closed * 100 / since) : 0
            return "the resolvers that speak tls: \(asked) question(s) went to the road, "
                + "the wait of the last \(tls.count) of them: " + Roads.middle(tls)
                + ", the other side of the world: " + Roads.describe(remote)
                + ", \(remoteAnswered) of the questions of the other side of the world were answered"
                + ", \(remoteMissed) of them were not"
                + ", \(skipped) question(s) went without asking anybody"
                + ", \(asked + skipped) question(s) came to the road"
                + ", the road was believed closed for \(Int(closed)) of \(Int(since)) seconds (\(share) %)"
        }

        private static func describe(_ values: [Double]) -> String {
            guard !values.isEmpty else { return "no question yet" }
            return "\(values.count) question(s), " + Roads.middle(values)
        }

        private static func middle(_ values: [Double]) -> String {
            guard !values.isEmpty else { return "no question yet" }
            let sorted = values.sorted()
            let middle = sorted[sorted.count / 2]
            let most = sorted.last ?? 0
            return "\(Int(middle)) ms at the middle, \(Int(most)) ms at the most"
        }
    }

    private let roads = Roads()

    override func startProxy(options: [String: Any]?, completionHandler: @escaping (Error?) -> Void) {
        // start with a clean map so old browsing domains don't linger on disk
        DNSMapStore.shared.clear()
        // The level of the log is the one the app chose, and it comes with the
        // configuration of the provider: a message does not arrive at a build
        // that is not signed by a developer, and the level has to work there
        // as well.
        ProviderDiagnostics.takeLevel(from: options)
        ProviderDiagnostics.note("DNS proxy starting", level: .notice)
        // The level of the log is written whatever the level of the log says:
        // a log that cannot say what level it was written at cannot be read.
        ProviderDiagnostics.noteTheLevel()
        // A new generation of the road begins.
        //
        // The connections of the run that is over are thrown away, and the
        // belief that the road is there is forgotten with them: the road of
        // a provider that has just started is not there until it answers.
        //
        // The line says that the generation began, and it is written before
        // any work of this run: the connections that are made after it and
        // the answers that come in after it are of this generation.
        //
        // It is a line of its own, and the lines of the state of the road
        // keep their shape: the app reads them and it reads them for the
        // run that is going on.
        let generation = DNSOverTLS.beginAGeneration()
        ProviderDiagnostics.noteTheState("DNS road: a new generation begins, gen=\(generation), the connections of the old one are thrown away")
        // The network of the machine is watched, so that the state of the old
        // network is thrown away when the network changes.
        //
        // The dns proxy is a provider of its own: it does not live in the
        // tunnel and it does not get the waking of the tunnel. A machine that
        // was asleep has a new network, and the connections of the old one
        // are dead, and the questions that go on them are answered by nothing.
        InterfaceWatcher.shared.start()
        InterfaceWatcher.shared.onChange {
            OldNetwork.forget()
        }
        // where the shared container of the app group is, for this process
        //
        // The extension runs as root and the app does not, so the two of them
        // keep their container in two different homes, and a file one of them
        // writes is not seen by the other. That is why the app asks the dns
        // proxy whether it is answering, instead of reading a file from it.
        if let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.com.sdpong.ProxiRoute") {
            ProviderDiagnostics.note("DNS shared container: \(container.path)", level: .info)
        } else {
            ProviderDiagnostics.note("DNS shared container: none", level: .info)
        }
        // The configuration of the dns proxy is handed to the provider when it
        // starts.
        //
        // The policy and the list of the servers come with it. Before, they
        // came through the shared container of the app group, and a build
        // that is not signed by a developer has no such container: the
        // provider worked with the default policy, which does not resolve
        // names remotely, and every name the resolver of the network did not
        // know stayed unanswered.
        //
        // The configuration is the system's own way of telling a provider how
        // it is to work. It is used here instead of hoping that the provider
        // shares a process with the tunnel.
        if let raw = options?["dnsPolicy"] as? [String: Any] {
            DNSPolicyStore.shared.set(DNSPolicy.fromDictionary(raw))
        }
        if let raw = options?["dnsRelays"] as? [[String: Any]] {
            DNSRelayStore.shared.set(raw)
        }
        // what the policy of this provider really is.
        //
        // The difference between "the resolver of the network does not know
        // this name" and "the name was never asked" is worth a line of its
        // own: it is the difference between a site that is down and a site
        // that the app gave up on.
        ProviderDiagnostics.note(DNSProxyProvider.policySummary(), level: .notice)
        // The state of the road of the resolvers that speak tls is said when
        // it changes.
        //
        // The app is trying the way out of the machine, and it has to let the
        // machine go as soon as the road is there. The app cannot see the road
        // of this process on its own: the two of them are two processes in two
        // different homes, and the only channel between them is the unified
        // log.
        //
        // The road is said when it changes and not every time it is asked: a
        // road that flaps would fill the log with it, and the app follows the
        // log and reads every line of it.
        DNSOverTLS.setRoadStateHook { open in
            ProviderDiagnostics.noteTheState(open ? "DNS road: light" : "DNS road: dark")
        }
        // A connection that is made is written down: the name of it and the
        // generation it belongs to.
        //
        // A connection that is made after the road was thrown away is a
        // connection of the new generation, and that is what the log has to
        // say: it is the only way to tell a connection of this run from a
        // connection of the run that came before it.
        //
        // The line says that the connection was made and not that it is open:
        // the connection is written down before it is asked anything, so the
        // handshake of it has not happened yet. What it says is the moment
        // the connection came into being, and that is what the criteria R3
        // and R4 are about.
        DNSOverTLS.setConnectionHook { id, generation, endpoint in
            ProviderDiagnostics.note("DNS connection: made conn=\(id) gen=\(generation) endpoint=\(endpoint)",
                                     level: .debug)
        }
        // The clock of the roads.
        //
        // It writes down the moment the two roads are dark together, every
        // answer that comes in, and the moment the machine answers the
        // program itself - all of them on one clock, so that the difference
        // between two of them is a thing that can be measured.
        //
        // It is only written when the log is at the debug level: a line for
        // every answer is a lot of lines, and the log of the extension is
        // read by the app and by the person.
        // The run begins here, whatever the level of the log is: the numbers
        // of the clock are the numbers of this run, and a line of a run that
        // is over is not counted in the run that came after it.
        //
        // The number of the run is written down at every level, because the
        // guard that uses it has to work at the level the product runs at: a
        // task of the run that is over must not change the state of the run
        // that is going on.
        DNSRoadClock.shared.beginSession()
        let session = DNSRoadClock.shared.sessionToken()
        DNSProxyProvider.session = session
        if ProviderDiagnostics.theLevel == .debug {
            DNSRoadClock.setWriter { line in
                ProviderDiagnostics.note(line, level: .debug)
            }
            // The state of the two roads is looked at when it changes, and
            // not only when a question comes in: the check of the road goes on
            // in the background, and the state can change between two
            // questions without anybody asking.
            DNSOverTLS.setRoadStateObserver { _, change in
                // The look belongs to the run that made the change: a road
                // that a task of an earlier run finds dark is not the road of
                // the run that came after it, and it must not open a stretch
                // of darkness in it.
                guard change == DNSProxyProvider.session else { return }
                DNSProxyProvider.lookAtTheRoads()
            }
            // Every answer that comes in is written down, and not only the
            // one that wins: a late answer is an answer too, and so is the
            // answer of the check of the road.
            DNSOverTLS.setAnswerObserver { arrival in
                // An answer that comes in after the provider stopped belongs
                // to the run that is over.
                // So does the answer of a question that was asked in that
                // run: the question knows the run it was asked in.  The run
                // is checked again under the lock of the clock, in the same
                // moment as the line is written.
                DNSRoadClock.shared.noteAnswer(road: .tls, verified: arrival.verified,
                                               probe: arrival.probe,
                                               why: arrival.verified ? "" : "id-mismatch",
                                               token: arrival.session)
                // Every answer that was checked against its question says
                // which connection it came on: that is what says whether it
                // came on a connection of the generation that is going on.
                //
                // The line is written for the answers that were checked and
                // for nothing else: an answer that was not checked is not
                // the answer of the question.
                if arrival.verified {
                    ProviderDiagnostics.note("DNS answer: verified over tls gen=\(arrival.generation) conn=\(arrival.connection) probe=\(arrival.probe ? 1 : 0)",
                                             level: .debug)
                }
            }
            DNSProxyProvider.startTheClockOfTheRoads(session: session)
        }
        // the road has not answered yet: it is not known to be there
        ProviderDiagnostics.noteTheState("DNS road: dark")
        writeStatus(running: true)
        completionHandler(nil)
    }

    // The state of the two roads is looked at.
    //
    // The clock of the roads is told what the two roads are believed to be.
    // It is said every time that belief can have changed: when a road is
    // found dark, when a road answers, when the memory of a road is over,
    // and when a question comes in.
    private static func lookAtTheRoads() {
        DNSRoadClock.shared.observe(tlsDark: DNSOverTLS.roadIsClosed(),
                                    remoteDark: DNSProxyProvider.remoteDarkness.isDark(),
                                    token: DNSProxyProvider.session)
    }

    // The run of this provider.
    private static var session: UInt64 = 0

    // The checkpoint of the clock.
    //
    // It is written every ten seconds whatever happens, so that a stretch in
    // which nothing was written down is a stretch in which nothing happened:
    // the numbers of the counters say so.
    private static let clockInterval: TimeInterval = 10
    private static let clockQueue = DispatchQueue(label: "com.sdpong.proxiroute.dns.clock")
    private static var clockTimer: DispatchSourceTimer?

    private static func startTheClockOfTheRoads(session: UInt64) {
        DNSProxyProvider.clockTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DNSProxyProvider.clockQueue)
        timer.schedule(deadline: .now() + DNSProxyProvider.clockInterval,
                       repeating: DNSProxyProvider.clockInterval)
        timer.setEventHandler {
            // The timer of a run that is over is not the timer of the run
            // that came after it: it is refused before it looks at the roads
            // at all.
            // The checkpoint is taken in the same order as the changes of the
            // roads, and the expiry of a belief is applied before it is
            // written: a belief that ended by itself is over at the next
            // checkpoint as well.
            //
            // The timer of a run that is over is refused in the same order:
            // the check and the look are one thing, and the look of a run
            // that is over is not written down.
            DNSRoadClock.shared.serialize {
                guard DNSRoadClock.shared.isCurrent(session) else { return }
                DNSProxyProvider.lookAtTheRoads()
                DNSRoadClock.shared.checkpoint(for: session)
            }
        }
        timer.resume()
        DNSProxyProvider.clockTimer = timer
    }

    // The policy of this provider, in one line, for the log.
    private static func policySummary() -> String {
        return policySummary(of: DNSPolicyStore.shared.policy)
    }

    // The policy of this provider, in one line, for the log.
    private static func policySummary(of policy: DNSPolicy) -> String {
        let resolvers = policy.remoteResolverAddresses.map { $0.host }.joined(separator: ", ")
        let servers = DNSRelayStore.shared.endpoints.map { $0.safeLabel }.joined(separator: ", ")
        let mine = policy.machineResolvers.joined(separator: ", ")
        // The fallback of the provider is said here as well: it is the one
        // setting that lets a name leave this machine in plain text, and a
        // person who reads the log has to be able to see whether it is on.
        return "DNS policy: mode \(policy.mode.rawValue), remote resolvers [\(resolvers)], "
            + "\(policy.excludedDomains.count) excluded name(s), servers [\(servers)], "
            + "the answer of this machine \(policy.askTheNetworkWhenTheRoadIsDark ? "is used" : "is not used")"
            + " with the resolvers [\(mine)]"
    }

    // The policy in force is said when it changes.
    //
    // The policy is read from the shared file every two seconds, and it can
    // change while the provider is running. The line that says what the
    // policy is would say what it was when the provider started, and nothing
    // more: a person who reads the log after a change would not see it.
    //
    // The line is said once for every change, and not for every question:
    // the questions are many and the changes are few.
    private static var saidPolicy: String = ""
    private static let saidPolicyLock = NSLock()

    static func noteThePolicyIfItChanged(_ policy: DNSPolicy) {
        let summary = policySummary(of: policy)
        saidPolicyLock.lock()
        let changed = summary != saidPolicy
        if changed { saidPolicy = summary }
        saidPolicyLock.unlock()
        guard changed else { return }
        ProviderDiagnostics.note("DNS policy in force: \(summary)", level: .notice)
    }

    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        ProviderDiagnostics.note("DNS proxy stopping: \(ProviderDiagnostics.text(for: reason))", level: .notice)
        // The clock of this run stops with it.
        //
        // The answers that come in after this are of the run that is over, and
        // they must not be written into the run that comes next: the window
        // of the next run has to be a window of that run.
        DNSProxyProvider.clockTimer?.cancel()
        DNSProxyProvider.clockTimer = nil
        DNSRoadClock.setWriter(nil)
        DNSOverTLS.setRoadStateObserver(nil)
        DNSOverTLS.setAnswerObserver(nil)
        DNSOverTLS.setConnectionHook(nil)
        // The run is over: a callback of it cannot write into the run that
        // comes after it, and not into the one that comes before the next
        // start either.
        DNSRoadClock.shared.endSession()
        writeStatus(running: false)
        statesLock.lock()
        let all = Array(flowStates.values)
        flowStates.removeAll()
        statesLock.unlock()
        all.forEach { $0.closeAll() }
        DNSMapStore.shared.clear()
        // the answers of the names of the last run are of no use: the network
        // they were asked in may be another one now
        DNSCache.clear()
        completionHandler()
    }

    // the policy reaches this provider through the shared container: a DNS proxy
    // provider has no session that can carry a provider message, so the
    // transparent proxy provider publishes it there and this one reads it back.
    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        // only proxy udp dns, let tcp dns (large responses) pass through untouched
        guard let udp = flow as? NEAppProxyUDPFlow else {
            // A flow that is not a datagram flow is let through, and the
            // resolver of the machine answers it. It is counted, because a
            // count that is not zero means that queries are going past the
            // proxy - and a query that goes past it is answered by the
            // resolver of the network.
            arrivals.countRefused()
            return false
        }
        arrivals.countFlow()

        // The DNS proxy takes every query.
        //
        // What it builds while it does is the ip -> name map, and that map is the
        // only place a host name is known. Without it two things break: a rule
        // that names a host never matches, and the proxy server is given the
        // address instead of the name. An address that only means something on
        // this machine - a local address, or a fake address from a transparent
        // proxy on the network - cannot be used by a server on the other side,
        // so the connection simply fails.
        //
        // The policy says where a query goes, not whether the proxy takes it.
        // Letting the query through used to be the behaviour when no upstream
        // resolver was configured, and it turned every host name rule off
        // without saying anything.

        // the map is what host name rules are matched against, so it has to be
        // filled. the first answers are written to the log, otherwise an empty
        // map looks the same as a provider that never started at all
        DNSProxyProvider.noteAnswers += 1
        if DNSProxyProvider.noteAnswers <= 20 {
            ProviderDiagnostics.note("DNS provider is taking a query", level: .info)
        }
        udp.open(withLocalEndpoint: nil) { [weak self] error in
            guard error == nil, let self = self else {
                // The flow could not be opened. The query is not answered by
                // the proxy then, and the resolver of the machine answers it.
                // It used to happen without a word.
                self?.arrivals.countFailed()
                ProviderDiagnostics.note("DNS: a flow could not be opened: \(error?.localizedDescription ?? "unknown")",
                                         level: .error,
                                         atMostEvery: DNSProxyProvider.sayInterval,
                                         key: "openfailed")
                udp.closeReadWithError(error)
                udp.closeWriteWithError(error)
                return
            }
            self.arrivals.countOpened()
            let state = FlowSessions()
            self.statesLock.lock()
            self.flowStates[ObjectIdentifier(udp)] = state
            self.statesLock.unlock()
            self.readQueries(udp, state)
        }
        return true
    }

    // how many dns answers were written to the log. the counter is per process,
    // the extension is restarted with every tunnel
    private static var noteAnswers = 0

    // the status line is written at most this often, so a busy resolver does not
    // fill the log with it
    private var lastStatusAt: TimeInterval = 0
    private let statusInterval: TimeInterval = 10

    // writes what the provider is doing, so the app can show it
    private func writeStatus(running: Bool, force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        if !force, now - lastStatusAt < statusInterval { return }
        lastStatusAt = now
        let snapshot = counters.snapshot()
        ProviderDiagnostics.noteTheState(DNSStatusWriter.make(running: running,
                                                   road: DNSOverTLS.theRoadIsOpen(),
                                                   queries: snapshot.queries,
                                                   answers: snapshot.answers,
                                                   names: snapshot.names,
                                                   lastName: snapshot.lastName,
                                                   lastAddresses: snapshot.lastAddresses))
        // what the provider saw of the queries.
        //
        // A flow that came in and was not opened, or a flow that was opened
        // and carried no query, is where a query was lost. The numbers are
        // written here, because a query that never arrives leaves no trace at
        // all: the resolver of the machine answers it, and the person sees a
        // name that does not resolve.
        let seen = arrivals.take()
        ProviderDiagnostics.note("DNS arrivals: \(seen.flows) flow(s), \(seen.opened) opened, "
            + "\(seen.failed) failed, \(seen.refused) refused, \(seen.queries) query(s)",
            level: .info)
        // what the cache of the names did.
        //
        // The two numbers are said here so that a person who watches the
        // machine can see how much of the work the cache does, and how many
        // questions had to go out to the network.
        let cache = DNSCache.statistics()
        ProviderDiagnostics.note("DNS cache: \(cache.hits) hit(s), \(cache.misses) miss(es)", level: .info)
        // how long the two roads took
        ProviderDiagnostics.note("DNS roads: \(self.roads.summary())", level: .info)
        // what the three parts of a question over tls cost: the opening of the
        // connection, the waiting for the answer, and the closing of it
        ProviderDiagnostics.note("DNS tls costs: \(DNSCosts.shared.summary())", level: .info)
        // what the places of the openings cost: the wait for a place and the
        // opening of the connection on its own are told apart
        ProviderDiagnostics.note("DNS tls places: \(DNSCosts.shared.placesSummary())", level: .info)
        // how many resolvers the road of the resolvers that speak tls holds.
        //
        // It is the number of connections that a question of the machine opens
        // on it, and it was six until the twenty third of November 2026: the
        // resolvers of the policy were asked from here as well, and three of
        // them cannot be reached from here at all.
        let road = DNSProxyProvider.tlsEndpoints(policy: DNSPolicyStore.shared.policy)
        ProviderDiagnostics.noteTheState("DNS road: \(road.count) resolver(s) that can be reached from here: "
            + road.map { $0.label }.joined(separator: ", "))
        // what the tunnel side costs: the wait for a socket, the round trip,
        // and the time the answer lay there waiting to be seen
        ProviderDiagnostics.note("DNS tunnel costs: \(DNSTunnelCosts.shared.summary())", level: .info)
        // the same numbers, with the questions that were answered apart from
        // the questions that were lost
        ProviderDiagnostics.note("DNS tunnel answers: \(DNSTunnelCosts.shared.answeredSummary())", level: .info)
        // the pairs of a tunnel and a resolver, and what every one of them did
        //
        // The loss of the tunnel was one number for the whole of it, and it
        // did not say whose loss it was. The pair is the thing that answers:
        // a tunnel that answers for one resolver does not answer for another
        // one, and which pairs answer changes with the node behind the
        // tunnel.
        ProviderDiagnostics.note("DNS tunnel pairs: \(DNSTunnelCosts.shared.pairsSummary())", level: .info)
        // what the road over tcp did
        //
        // The road over tcp had no count of its own: there were 1748 questions
        // that went that way in thirteen hours of the machine on the twenty
        // fourth of November 2026, one line about a server that did not answer
        // the request for a tunnel, and not one line that said the road had
        // answered. Nothing could say which of the two roads had answered a
        // name, and nothing could say why the questions that did not answer did
        // not answer.
        //
        // The book says it now: every pair of a server and a resolver is
        // counted on its own with the reasons of the misses, and the names are
        // counted by the road that answered them.
        ProviderDiagnostics.note("DNS road over tcp: \(DNSTCPBook.shared.summary())", level: .info)
        // how long the questions waited before they were really asked
        //
        // The wait is the reason a name does not answer: the provider waits
        // three seconds for a question, and a question that has waited longer
        // than that in a queue is a question whose answer nobody will get.
        // The wait used to be measured from the log of the machine after the
        // fact, which meant the numbers were only there when somebody looked
        // for them - and the machine that needed them most was the one that
        // was busiest.
        ProviderDiagnostics.note("DNS queue of the questions: \(DNSQueueBook.shared.summary())", level: .info)
        // how deep the two queues were, and how long a question waited in them
        //
        // The wait of the book above is the wait of a question that went out;
        // these two are the wait of a question that was still waiting when the
        // thread that does the work took it up - and how many were waiting at
        // the same time.
        ProviderDiagnostics.note("DNS queues: \(DNSQueueGate.provider.summary()); \(DNSQueueGate.tlsRoad.summary()); \(DNSQueueGate.remoteRoad.summary()); \(DNSQueueGate.relay.summary())", level: .info)
    }

    private func finish(_ flow: NEAppProxyUDPFlow, _ state: FlowSessions) {
        statesLock.lock()
        flowStates.removeValue(forKey: ObjectIdentifier(flow))
        statesLock.unlock()
        state.closeAll()
        flow.closeReadWithError(nil)
        flow.closeWriteWithError(nil)
    }

    private func readQueries(_ flow: NEAppProxyUDPFlow, _ state: FlowSessions) {
        flow.readDatagrams { [weak self] datagrams, endpoints, error in
            guard let self = self else { return }

            guard error == nil, let datagrams = datagrams, let endpoints = endpoints, !datagrams.isEmpty else {
                if let error {
                    // The flow was opened and then could not be read. The
                    // query in it is lost, and the resolver of the machine
                    // answers it. It used to happen without a word.
                    self.arrivals.countFailed()
                    ProviderDiagnostics.note("DNS: a flow could not be read: \(error.localizedDescription)",
                                             level: .error,
                                             atMostEvery: DNSProxyProvider.sayInterval,
                                             key: "readfailed")
                }
                self.finish(flow, state)
                return
            }

            for i in 0..<min(datagrams.count, endpoints.count) {
                guard let server = endpoints[i] as? NWHostEndpoint else { continue }
                self.forward(query: datagrams[i], to: server, on: flow, state: state)
            }

            self.readQueries(flow, state)
        }
    }

    // forward one query to its resolver over the flow's shared session
    private func forward(query: Data, to server: NWHostEndpoint, on flow: NEAppProxyUDPFlow, state: FlowSessions) {
        counters.countQuery()
        arrivals.countQuery()

        // the name the query asks for. it decides where the query goes and
        // whether the answer may become a proxy destination
        let name = DNSParser.questionName(query)

        // A name that is not a name is answered here.
        //
        // "https://im.dingtalk.com" is a url that was handed to the resolver
        // by mistake. No resolver answers it: the resolver of this machine
        // waits three seconds and says nothing, and the resolvers on the
        // other side of the world do not know it either - so it would be
        // asked again there, and waited for there too.
        //
        // It is answered here instead, at once, and the program does not
        // wait for a name that does not exist.
        //
        // A reverse lookup is left alone even though it does not look like a
        // name either: the resolver of this machine hands the reverse
        // lookups of this network over with a space in front of the last
        // number of the address, so "1.1.168. 192.in-addr.arpa" is a name
        // with a space in it. It is a question about an address, and the
        // answer it gets depends on where that address is: the reverse of
        // an address of this network is answered by the network itself, and
        // the reverse of an address out there may be answered by a resolver
        // out there. That is decided further down, where the answer of the
        // resolver of this machine is looked at.
        if let name,
           !DNSParser.isAnswerableName(name),
           DNSParser.reverseLookupAddress(name) == nil {
            if let answer = DNSParser.nameError(query) {
                counters.countAnswer(name: name, addresses: [])
                ProviderDiagnostics.note("DNS: \(name) is not a name, it is answered here",
                                         level: .debug,
                                         about: name,
                                         atMostEvery: DNSProxyProvider.sayInterval,
                                         key: "notaname:\(name)")
                flow.writeDatagrams([answer], sentBy: [NWEndpoint](repeating: server, count: 1)) { _ in }
            }
            return
        }

        let policy = DNSPolicyStore.shared.policy
        let excluded: Bool
        var target = server
        if let name {
            switch policy.decision(for: name) {
            case .excluded:
                // an excluded name is answered by the resolver the system handed
                // us, so it never reaches a resolver the user configured
                excluded = true
            case .forward(let resolver):
                excluded = false
                if let resolver, let (host, port) = DNSPolicy.normalizeResolver(resolver) {
                    target = NWHostEndpoint(hostname: host, port: String(port))
                }
            }
        } else {
            excluded = false
        }

        // The way out.
        //
        // In the remote mode the names of this machine must not leave the
        // machine in plain text, so the resolver of the network is not asked at
        // all: the question goes to a resolver that speaks tls, and the answer
        // comes back over the tls.
        //
        // The names that are on the exclusion list, and the names that only
        // mean something on this network, are still answered by the resolver
        // of the system: that is what they are on the list for, and a name
        // that is meant to stay here does not leave here.
        let encrypted = policy.resolvesRemotely && !excluded
            && !(name.map { AppProxyProvider.isLocalOnlyLookup($0) } ?? false)
        if encrypted {
            answerOverTLS(query: query, name: name, to: server, on: flow)
            return
        }

        let session = state.session(for: target, create: { createUDPSession(to: target, from: nil) }, onNew: { fresh in
            // replies are parsed for the ip -> domain map, then handed back to the app
            fresh.setReadHandler({ [weak self] responses, _ in
                guard let responses = responses else { return }
                for response in responses {
                    // What is done with an answer does not depend on where the
                    // answer came from.
                    //
                    // The answer is written back when it is there: the name may
                    // have to go to the other side of the world first.
                    self?.answer(response: response, to: server, excluded: excluded) { out in
                        guard let out else { return }
                        flow.writeDatagrams([out], sentBy: [NWEndpoint](repeating: server, count: 1)) { _ in }
                    }
                }
                self?.writeStatus(running: true)
            }, maxDatagrams: 16)
        })
        session?.writeDatagram(query) { _ in }
    }

    // The answer of a resolver comes in.
    //
    // What is done with it does not depend on where it came from: the address
    // of the name is remembered, and the name is asked again from a resolver
    // that is reached through the proxy when this answer is not good enough.
    //
    // The answer is given back when it is there, and not before: the name may
    // have to go to the other side of the world, and that takes a moment that
    // the program cannot be asked to wait for.
    private func answer(response: Data, to server: NWHostEndpoint,
                        excluded: Bool,
                        completion: @escaping (Data?) -> Void) {
        // A resolver that cannot read the question at all answers "format error".
        //
        // For a reverse lookup that is the same answer as "no such name": the
        // question was about an address, and there is no name for it. A program
        // that reads "format error" may try the question again, and it will not
        // find a name any better - and the resolver of this machine answers
        // that way for every address that is not of this network, which is
        // most of them.
        var reply = response
        if DNSParser.responseCode(response) == 1,
           let asked = DNSParser.questionName(response),
           DNSParser.reverseLookupAddress(asked) != nil,
           let none = DNSParser.nameError(response) {
            reply = none
        }
        if let parsed = DNSParser.parse(response) {
            // an excluded name must not become a proxy destination, so
            // it is not recorded at all
            if !excluded && !DNSPolicyStore.shared.policy.isExcluded(parsed.domain) {
                DNSMapStore.shared.record(domain: parsed.domain, ips: parsed.ips)
                counters.countAnswer(name: parsed.domain, addresses: parsed.ips)
                if DNSProxyProvider.noteAnswers <= 20 {
                    ProviderDiagnostics.note("DNS answer: \(parsed.domain) -> \(parsed.ips.joined(separator: ", "))",
                                             level: .debug,
                                             about: parsed.domain)
                }
            }
        }
        // Whether the name has to be asked again from a resolver that
        // is reached through the proxy.
        //
        // An address that only means something on this machine
        // cannot be the address the proxy connects to: some
        // resolvers answer a name with such an address, and the
        // traffic would never arrive.
        //
        // And a name the resolver of this Mac has nothing to say
        // about may be known by a resolver somewhere else: a
        // resolver inside China answers "no such name" for a name
        // that a resolver outside can see, and the app gives up
        // before it ever opens a connection. The remote mode says
        // that the proxy server is the one that resolves the name.
        //
        // An answer that holds records but no address is not one of
        // them: the resolver answered, the question was about
        // another kind of record, and asking it again somewhere
        // else gives the same kind of answer.
        if AppProxyProvider.needsRemoteAnswer(response: response) {
            // The answer of the resolver of this machine is empty, so the
            // name has to be asked again from a resolver that is reached
            // through the proxy.
            //
            // When it is not asked again, the reason is said out loud.
            // Before, nothing was written: the empty answer of the
            // network was handed to the program that asked, and the
            // browser said that the site does not exist - with no
            // trace anywhere of the fact that the name was never
            // asked a second time. That is the hardest kind of fault
            // to find, so it is written down now.
            let name = DNSParser.questionName(response)
            let reason = DNSPolicyStore.shared.policy.remoteFallbackReason(name: name, excluded: excluded)
            if let reason {
                ProviderDiagnostics.note("DNS: \(name ?? "a name") is not asked again: \(reason)",
                                         level: .warning,
                                         about: name,
                                         atMostEvery: DNSProxyProvider.sayInterval,
                                         key: "skip:\(name ?? "-")")
            } else {
                // The question goes out to the other side of the world
                // and the answer comes back when it is there: the program
                // that asked must not wait for ever, and the thread that
                // asked must not wait at all.
                self.answerRemotely(response: response, excluded: excluded) { answered in
                    if let answered {
                        completion(answered)
                        return
                    }
                    // There was no answer there either. The answer that is in hand
                    // is still the answer of a resolver, and it is written back:
                    // the resolver of the network is not asked for it, because a
                    // name that goes out in plain text is a name the network
                    // knows, and that is the one thing the remote mode is there
                    // to prevent.
                    ProviderDiagnostics.note("DNS: \(name ?? "a name") is answered by the answer that came over tls: there was no answer on the other side of the world",
                                             level: .warning,
                                             about: name,
                                             atMostEvery: DNSProxyProvider.sayInterval,
                                             key: "noanswer:\(name ?? "-")")
                    completion(reply)
                }
                return
            }
        }
        completion(reply)
    }

    // The question goes to a resolver that speaks tls, and the answer comes
    // back over the tls.
    //
    // The resolver of the network is not asked at all: the name of this
    // machine would leave the machine in plain text with it, and the network
    // would know every name that is looked up here.
    //
    // The cache is asked first: a name that was answered a moment ago has
    // very likely the same answer now, and the question does not have to
    // leave the machine at all.
    //
    // The resolvers are then asked at the same time, and the first one that
    // answers is the one that is used. Asked one after the other, a closed
    // road costs the time of all of them before it is certain that nobody
    // answers; asked at the same time, it costs the time of one of them.
    private func answerOverTLS(query: Data, name: String?, to server: NWHostEndpoint,
                                on flow: NEAppProxyUDPFlow) {
        let policy = DNSPolicyStore.shared.policy
        // The policy in force is said when it changes: the policy is read
        // from the shared file every two seconds, and the line that says what
        // the policy is would only say what it was when the provider started.
        DNSProxyProvider.noteThePolicyIfItChanged(policy)
        let endpoints = DNSProxyProvider.tlsEndpoints(policy: policy)
        let key = DNSCache.key(for: query)
        // The order of the ways to answer is a decision of its own, so that it
        // can be proved without compiling the provider.
        //
        // The file of the provider was never in the list of the sources of
        // the logic tests, so every change on this side had to be installed
        // and measured on the machine to be believed (the account of the
        // round 76: "the provider side could only be checked by really
        // compiling it and really measuring a window").
        let cached = key.flatMap { DNSCache.answer(for: $0) }
        let sent = cached.flatMap { answer -> Data? in
            guard let id = DNSParser.id(of: query) else { return nil }
            return DNSParser.setID(answer, to: id)
        }
        // The cache holds a failure when the code of the answer says that the
        // road was closed. A code that cannot be read is not a failure.
        let isFailure = sent.flatMap { DNSParser.responseCode($0) } == 2
        // The two roads are dark, and they have been dark long enough.
        //
        // The belief of a road is much longer than the road is really dark:
        // the road of the resolvers that speak tls is believed to be closed
        // for ten seconds after one failure, and the road of the other side
        // of the world is remembered for ten seconds as well. A road that is
        // only being re-handshaked is therefore believed to be closed, and
        // the answer of the machine leaves the machine in plain text.
        //
        // So the machine is asked only when the roads have been dark without
        // an answer in between for the grace: a road that comes back answers,
        // it is forgotten, and the count starts again.
        let bothRoadsAreDark = DNSOverTLS.roadIsClosed()
            && DNSProxyProvider.remoteDarkness.isDark()
        // The state of the roads is looked at when a question comes in as
        // well: a belief that ended by itself is over at the next question,
        // and the stretch of darkness is over there.
        //
        // The look is in the same order as the changes of the roads: a look
        // that came in between two changes would be a look at a state that
        // nothing was in.
        DNSRoadClock.shared.serialize {
            DNSProxyProvider.lookAtTheRoads()
        }
        let theRoadsHaveBeenDarkLongEnough = DNSProxyProvider.fallbackTiming.mayAskTheMachine()
        let plan = DNSProviderAnswerPlan.firstStep(
            cacheHasAnAnswer: sent != nil && !isFailure,
            cacheHasAFailure: sent != nil && isFailure,
            bothRoadsAreDark: bothRoadsAreDark,
            theUserWantsTheMachine: policy.askTheNetworkWhenTheRoadIsDark,
            theRoadsHaveBeenDarkLongEnough: theRoadsHaveBeenDarkLongEnough)

        switch plan {
        case .answerFromTheCache:
            // The cache first: this is what makes a closed road cheap. The
            // names that are known are answered at once, and only the names
            // that are not known have to wait for the road to open.
            //
            // The cache comes before the answer of the machine itself: a name
            // that was answered a moment ago is answered without going out at
            // all, and nothing leaves the machine because of it.
            guard let out = sent else { return }
            ProviderDiagnostics.note("DNS: \(name ?? "a name") is answered from the cache",
                                     level: .debug,
                                     about: name,
                                     atMostEvery: DNSProxyProvider.sayInterval,
                                     key: "cache:\(name ?? "-")")
            flow.writeDatagrams([out], sentBy: [NWEndpoint](repeating: server, count: 1)) { _ in }
            writeStatus(running: true)
            return
        case .askTheMachineFirst:
            // The answer of the machine itself, when both roads are known to
            // be dark.
            //
            // The road of the resolvers that speak tls was found closed a
            // moment ago, and the road of the other side of the world did not
            // answer then either. The question does not wait for them to be
            // found dark again - the machine answers first, and the roads are
            // only asked when the machine does not answer.
            //
            // It is the fallback of the extension itself: the app is not
            // asked, and the app does not have to be there for it.
            self.answerFromTheMachine(query: query, name: name, to: server, on: flow,
                                      entry: "grace-order") { [weak self] answered in
                guard let self, !answered else { return }
                self.answerOverTheRoads(query: query, name: name, policy: policy,
                                         endpoints: endpoints, key: key, to: server, on: flow,
                                         machineAlreadyTried: true)
            }
            return
        case .answerTheFailureInTheCache:
            // A failure that is in the cache is a failure of a road that was
            // closed a moment ago: it is said as such, not as an answer.
            guard let out = sent else { return }
            ProviderDiagnostics.note("DNS: \(name ?? "a name") is not answered: the road was closed a moment ago",
                                     level: .warning,
                                     about: name,
                                     atMostEvery: DNSProxyProvider.sayInterval,
                                     key: "cachefail:\(name ?? "-")")
            flow.writeDatagrams([out], sentBy: [NWEndpoint](repeating: server, count: 1)) { _ in }
            writeStatus(running: true)
            return
        case .askTheRoads:
            self.answerOverTheRoads(query: query, name: name, policy: policy,
                                     endpoints: endpoints, key: key, to: server, on: flow,
                                     machineAlreadyTried: false)
        }
    }

    // The roads of the other side of the world.
    //
    // The road of the resolvers that speak tls is asked first, and the road
    // that is reached through the proxy is asked when it did not answer.
    // When both of them are dark, and the user has asked for it, the answer
    // of the machine itself is used.
    private func answerOverTheRoads(query: Data, name: String?, policy: DNSPolicy,
                                     endpoints: [DNSOverTLS.Endpoint], key: String?,
                                     to server: NWHostEndpoint, on flow: NEAppProxyUDPFlow,
                                     machineAlreadyTried: Bool) {
        // The run and the generation this question belongs to.
        //
        // They are taken here, before the question is handed to another lane,
        // and they are not taken again: a question of a run that is over is a
        // question of that run, whatever becomes of it later.
        let session = DNSProxyProvider.session
        let generation = DNSOverTLS.currentGeneration()
        guard !endpoints.isEmpty else {
            ProviderDiagnostics.note("DNS: \(name ?? "a name") is not asked: there is no resolver that speaks tls",
                                     level: .warning,
                                     about: name,
                                     atMostEvery: DNSProxyProvider.sayInterval,
                                     key: "notls:\(name ?? "-")")
            if policy.askTheNetworkWhenTheRoadIsDark, !machineAlreadyTried {
                // This entry does not wait for the grace: the window in which
                // the machine is asked here is a window in which the three
                // seconds were not waited for.
                self.answerFromTheMachine(query: query, name: name, to: server, on: flow,
                                          entry: "bypass-no-tls") { [weak self] answered in
                    guard let self, !answered else { return }
                    self.writeFailure(query: query, name: name, to: server, on: flow)
                }
                return
            }
            writeFailure(query: query, name: name, to: server, on: flow)
            return
        }
        // The question goes into the queue of the provider, and the queue is
        // counted: how many questions were in it, and how long this one waited
        // there before a thread took it up.
        //
        // The queue has a width. A question that does not fit in it is not
        // asked at all: the queue is full of questions that are waiting for a
        // thread, and a question that waits there is a question whose answer
        // nobody will get - the provider gives the program the answer of the
        // resolver of the machine after three seconds. So the name goes to the
        // resolver of the machine when the policy allows it, and the log says
        // why the question was not asked.
        guard let dispatchedAt = DNSQueueGate.provider.enter() else {
            ProviderDiagnostics.note("DNS: the queue of the provider is full: \(name ?? "a name") is not asked",
                                     level: .warning,
                                     about: name,
                                     atMostEvery: DNSProxyProvider.sayInterval,
                                     key: "full:\(name ?? "-")")
            if policy.askTheNetworkWhenTheRoadIsDark, !machineAlreadyTried {
                // This entry does not wait for the grace either: the queue of
                // the provider was full, and the machine was asked at once.
                self.answerFromTheMachine(query: query, name: name, to: server, on: flow,
                                          entry: "bypass-queue-full") { [weak self] answered in
                    guard let self, !answered else { return }
                    self.writeFailure(query: query, name: name, to: server, on: flow)
                }
                return
            }
            writeFailure(query: query, name: name, to: server, on: flow)
            return
        }
        // The point where the questions of the road of the resolvers that
        // speak tls are handed out is counted apart.
        //
        // The gate of the provider counts these questions together with the
        // questions of the other side of the world, so its numbers alone do
        // not say how many of them there were or how long they waited for a
        // thread to take them up. This gate says that.
        //
        // It turns nobody away: the width of the provider is the door, and
        // this gate does not open a second one.
        let tlsAt = DNSQueueGate.tlsRoad.enterAndCount()
        DNSProxyProvider.remoteQueue.async { [weak self] in
            DNSQueueGate.tlsRoad.start(at: tlsAt)
            DNSQueueGate.provider.start(at: dispatchedAt)
            defer { DNSQueueGate.tlsRoad.leave() }
            defer { DNSQueueGate.provider.leave() }
            guard let self else { return }
            // The road of the resolvers that speak tls was found closed a
            // moment ago. It is not asked at all.
            //
            // The check that says whether it is still closed goes on in the
            // background, and the question does not wait for it: it goes to
            // the road of the other side of the world at once.
            //
            // Without this, every question of a closed road opened a
            // connection to a resolver that is not there, waited a quarter of
            // a second for it, and threw the connection away again - about
            // three hundred and ninety milliseconds for a connection that
            // could not answer. The road is either open or closed, and the
            // check in the background is the one that finds out which.
            let closed = DNSOverTLS.roadIsClosed()
            let tlsStart = Date()
            let first: (answer: Data, endpoint: DNSOverTLS.Endpoint)?
            if closed {
                first = nil
                self.roads.skipTLS()
            } else {
                // The resolvers are asked at the same time, every one of them
                // on a connection of its own, and the answer that comes first
                // is the answer.
                //
                // They were asked in two steps: the first one alone with a
                // second and a tenth of a second, the rest of them after it
                // with eight tenths of a second. A road that is closed cost
                // both of those waits - two seconds and a tenth of a second -
                // and the extension has no road of its own to fall back on
                // but the one of the other side of the world, which is slower.
                // Every question that found the road closed paid those two
                // seconds before it went to the other side of the world.
                //
                // Asked at the same time, the wait is the wait of one of them,
                // and the wait ends with the last connection and not a moment
                // later.
                first = DNSOverTLS.askFirst(query: query, endpoints: endpoints,
                                            timeout: DNSProxyProvider.tlsWait,
                                            untilAllGiveUp: true,
                                            generation: generation)
                self.roads.addTLS(Date().timeIntervalSince(tlsStart) * 1000)
            }
            guard let first else {
                if closed {
                    // the road was found closed a moment ago and it is still
                    // closed: the question is not asked of anybody else
                    ProviderDiagnostics.note("DNS: the road of the resolvers that speak tls is still closed",
                                             level: .warning,
                                             atMostEvery: DNSProxyProvider.sayInterval,
                                             key: "tlsclosed")
                } else {
                    for endpoint in endpoints {
                        ProviderDiagnostics.note("DNS: the resolver \(endpoint.label) did not answer in time",
                                                 level: .warning,
                                                 atMostEvery: DNSProxyProvider.sayInterval,
                                                 key: "tlsno:\(endpoint.label)")
                    }
                }
                // The road is closed: it is remembered, so that the next
                // question does not wait for it to be found closed again.
                DNSOverTLS.noteRoadClosed(session: session, generation: generation)
                // The moment the roads are found dark is remembered too, and
                // it is not pushed further by the failures that come after
                // it: the fallback waits for it (see DNSFallbackTiming).
                //
                // The moment the clock of the grace starts is written down,
                // and it is written down apart from the moment the two roads
                // are dark together: the grace is counted from the first
                // failure after the last answer, and that failure may be the
                // failure of one road only.
                if DNSProxyProvider.fallbackTiming.noteDark() {
                    DNSRoadClock.shared.noteGraceStarted()
                }
                // The check goes on in the background: the next question must
                // not pay two seconds to find out what this question already
                // found out, and the question that follows finds the answer of
                // the check waiting for it.
                DNSOverTLS.startRoadProbe(query: query, endpoints: endpoints,
                                         session: session, generation: generation)
                // No resolver that speaks tls answered. The other side of the
                // world is asked before the question is given up: that road is
                // encrypted as well, and it is the road that knows the
                // names that a resolver here does not know.
                let remoteStart = Date()
                // The question goes out to the other side of the world, and the
                // answer comes back when it is there: the thread that asked is
                // not held until then.
                self.answerRemotely(query: query, excluded: false) { [weak self] far in
                    guard let self else { return }
                    self.roads.addRemote(Date().timeIntervalSince(remoteStart) * 1000, answered: far != nil)
                    if let far {
                        // The state of the roads is looked at before the
                        // change and after it, in one order: the look before
                        // one change and the look after another one would put
                        // the stretch of darkness at a moment in which nothing
                        // happened.
                        DNSRoadClock.shared.serialize {
                            DNSProxyProvider.lookAtTheRoads()
                            DNSProxyProvider.remoteDarkness.noteSuccess()
                            DNSProxyProvider.lookAtTheRoads()
                        }
                        // A road answered: the roads are not dark any more, and the
                        // moment of the darkness is forgotten.
                        DNSProxyProvider.fallbackTiming.noteLight()
                        if let key { DNSCache.remember(far, for: key) }
                        flow.writeDatagrams([far], sentBy: [NWEndpoint](repeating: server, count: 1)) { _ in }
                        self.writeStatus(running: true)
                        return
                    }
                    DNSRoadClock.shared.serialize {
                        DNSProxyProvider.lookAtTheRoads()
                        DNSProxyProvider.remoteDarkness.noteFailure()
                        DNSProxyProvider.lookAtTheRoads()
                    }
                    // The moment the roads are found dark is remembered, and it is
                    // not pushed further by the failures that come after it.
                    if DNSProxyProvider.fallbackTiming.noteDark() {
                        DNSRoadClock.shared.noteGraceStarted()
                    }
                    // The road of the other side of the world is dark.
                    //
                    // The answer of the machine itself is used when the user has
                    // asked for it: the question goes out in plain text to a
                    // resolver the policy names, and the answer comes back to the
                    // program. It is the fallback of the extension itself, and
                    // the app is not asked for it.
                    //
                    // And it is used only when the roads have been dark without an
                    // answer in between for the grace: a road that is coming back
                    // answers, and the name of the machine must not leave in plain
                    // text while it is on its way back.
                    if policy.askTheNetworkWhenTheRoadIsDark, !machineAlreadyTried,
                       DNSProxyProvider.fallbackTiming.mayAskTheMachine() {
                        self.answerFromTheMachine(query: query, name: name, to: server, on: flow,
                                                  entry: "grace-roads") { [weak self] answered in
                            guard let self, !answered else { return }
                            // Neither road answered, and the machine did not answer
                            // either. The resolver of the network is not asked: the
                            // name would leave the machine in plain text, and that
                            // is the one thing this way out exists to prevent.
                            self.writeFailure(query: query, name: name, to: server, on: flow)
                        }
                        return
                    }
                    // Neither road answered, and the machine did not answer either.
                    // The resolver of the network is not asked: the name would
                    // leave the machine in plain text, and that is the one thing
                    // this way out exists to prevent.
                    self.writeFailure(query: query, name: name, to: server, on: flow)
                }
                return
            }
            // the road answered: it is open
            DNSOverTLS.noteRoadOpen(session: session, generation: generation)
            // A road answered: the moment of the darkness is forgotten.
            DNSProxyProvider.fallbackTiming.noteLight()
            ProviderDiagnostics.note("DNS: \(name ?? "a name") is answered by \(first.endpoint.label) over tls",
                                     level: .debug,
                                     about: name,
                                     atMostEvery: DNSProxyProvider.sayInterval,
                                     key: "tls:\(name ?? "-")")
            // The answer is written back when it is there: the name may have
            // to go to the other side of the world first, and the program
            // cannot be asked to wait for it.
            self.answer(response: first.answer, to: server, excluded: false) { [weak self] out in
                guard let self else { return }
                guard let out else {
                    self.writeFailure(query: query, name: name, to: server, on: flow)
                    return
                }
                // the answer is kept: the next question for the same name is
                // answered at once, and it does not have to leave the machine
                if let key { DNSCache.remember(out, for: key) }
                flow.writeDatagrams([out], sentBy: [NWEndpoint](repeating: server, count: 1)) { _ in }
                self.writeStatus(running: true)
            }
        }
    }

    // The answer that says the name could not be resolved.
    //
    // It is not the answer "no such name": that one says the name does not
    // exist, and this one says that the question was not answered. The
    // program that asked can tell the two apart, and it can try again.
    private func writeFailure(query: Data, name: String?, to server: NWHostEndpoint,
                              on flow: NEAppProxyUDPFlow) {
        guard let failure = DNSParser.serverFailure(query) else { return }
        ProviderDiagnostics.note("DNS: \(name ?? "a name") is not answered: the question was not asked of anyone",
                                 level: .warning,
                                 about: name,
                                 atMostEvery: DNSProxyProvider.sayInterval,
                                 key: "failed:\(name ?? "-")")
        // the failure is kept for a moment: a program that asks again does not
        // have to wait for the road to be found closed all over again
        DNSCache.rememberFailure(failure, for: query)
        flow.writeDatagrams([failure], sentBy: [NWEndpoint](repeating: server, count: 1)) { _ in }
    }

    // The answer of the machine itself, for the time when the road of the
    // other side of the world is dark.
    //
    // The question goes out in plain text to a resolver the policy names, and
    // the answer comes back to the program with the number of its question on
    // it again. The extension does this by itself: the app is not asked, and
    // the app does not have to be there for it.
    //
    // There is no resolver without the policy naming it: the extension does
    // not guess which resolver the machine has, and a list that is empty
    // means that there is no fallback at all.
    //
    // The policy is read again here, right before the question goes out: the
    // user may have turned the fallback off while the question was on its
    // way, and a question that goes out after that is a question nobody asked
    // for.
    //
    // The completion says whether the machine answered. The answer itself is
    // written to the flow here, and the one who waits for the answer is not
    // left waiting on a queue of the network.
    private func answerFromTheMachine(query: Data, name: String?,
                                       to server: NWHostEndpoint,
                                       on flow: NEAppProxyUDPFlow,
                                       entry: String,
                                       completion: @escaping (Bool) -> Void) {
        let policy = DNSPolicyStore.shared.policy
        guard policy.askTheNetworkWhenTheRoadIsDark else {
            completion(false)
            return
        }
        // The machine is asked.
        //
        // The entry says where it was asked from: the two places that wait
        // for the grace, and the two places that do not. It is written down
        // before the question goes out, so that a window in which the machine
        // was asked without the grace is a window that cannot be used to say
        // how long the grace is.
        DNSRoadClock.shared.noteMachineAsked(entry: entry,
                                             qid: DNSParser.id(of: query),
                                             key: DNSRoadClock.key(of: DNSParser.questionName(query)))
        let targets = DNSNetworkFallback.targets(resolvers: policy.machineResolvers)
        guard !targets.isEmpty else {
            completion(false)
            return
        }
        guard let clientID = DNSParser.id(of: query) else {
            completion(false)
            return
        }
        let key = DNSCache.key(for: query)
        let mark = DNSNetworkFallback.fingerprint(askTheNetwork: policy.askTheNetworkWhenTheRoadIsDark,
                                                  resolvers: policy.machineResolvers)
        // An answer of the machine that was given a moment ago is given again
        // at once, and it is not given at all when the policy is not the same
        // one: the answer carries the mark of the policy it was asked under.
        if let key,
           let cached = DNSNetworkFallback.Cache.shared.answer(for: key, fingerprint: mark),
           let out = DNSParser.setID(cached, to: clientID) {
            ProviderDiagnostics.note("DNS: \(name ?? "a name") is answered by the answer of the resolver of this machine",
                                     level: .debug,
                                     about: name,
                                     atMostEvery: DNSProxyProvider.sayInterval,
                                     key: "machinecache:\(name ?? "-")")
            // The answer is written down before it is written, and the result
            // of the write is said out loud with the same number: a write
            // that failed is not an answer of the machine.
            let written = DNSRoadClock.shared.noteMachineSubmitted(
                entry: entry, cached: true, qid: clientID,
                key: DNSRoadClock.key(of: DNSParser.questionName(query)))
            flow.writeDatagrams([out], sentBy: [NWEndpoint](repeating: server, count: 1)) { error in
                DNSRoadClock.shared.noteMachineResult(written, ok: error == nil)
            }
            self.writeStatus(running: true)
            completion(true)
            return
        }
        // The resolvers are asked one after the other, and the first one that
        // answers is the one that is used.
        func ask(_ index: Int) {
            guard index < targets.count else {
                ProviderDiagnostics.note("DNS: \(name ?? "a name") is not answered: the resolver of this machine did not answer either",
                                         level: .warning,
                                         about: name,
                                         atMostEvery: DNSProxyProvider.sayInterval,
                                         key: "machinefail:\(name ?? "-")")
                completion(false)
                return
            }
            let target = targets[index]
            self.askInPlainText(query: query, clientID: clientID, target: target) { answer in
                guard let answer else {
                    ask(index + 1)
                    return
                }
                ProviderDiagnostics.note("DNS: \(name ?? "a name") is answered by the resolver of this machine (\(target.host):\(target.port)), in plain text",
                                         level: .debug,
                                         about: name,
                                         atMostEvery: DNSProxyProvider.sayInterval,
                                         key: "machine:\(name ?? "-")")
                if let key {
                    DNSNetworkFallback.Cache.shared.remember(answer, for: key, fingerprint: mark)
                }
                // The answer is written down before it is written, and the
                // result of the write is said out loud with the same number.
                let written = DNSRoadClock.shared.noteMachineSubmitted(
                    entry: entry, cached: false, qid: clientID,
                    key: DNSRoadClock.key(of: DNSParser.questionName(query)))
                flow.writeDatagrams([answer], sentBy: [NWEndpoint](repeating: server, count: 1)) { error in
                    DNSRoadClock.shared.noteMachineResult(written, ok: error == nil)
                }
                self.writeStatus(running: true)
                completion(true)
            }
        }
        ask(0)
    }

    // One question to one resolver of the machine, in plain text.
    //
    // The question goes out with a number of its own, and the answer that
    // comes back has to carry that number and the same question: the answer
    // of somebody else that arrives at the same time is the answer of
    // another question and is thrown away.
    //
    // The wait is short. The program that asked is waiting, and an answer
    // that comes late is an answer that nobody is there for any more.
    //
    // Nothing waits on the queue of the network here: the question is asked
    // on a queue of its own, and the one who waits is told when the answer
    // comes. An answer that arrives after the wait is over is thrown away,
    // and the one who waits is told exactly once.
    private func askInPlainText(query: Data, clientID: UInt16,
                                 target: DNSNetworkFallback.Target,
                                 completion: @escaping (Data?) -> Void) {
        let ourID = DNSNetworkFallback.newID(clientID: clientID)
        guard let question = DNSParser.setID(query, to: ourID) else {
            completion(nil)
            return
        }
        DNSProxyProvider.machineQueue.async {
            let one = DNSNetworkFallback.OneShot()
            let session = DirectUDPSession(host: target.host, port: target.port,
                                           queue: DNSProxyProvider.machineQueue)
            session.start()
            let finish: (Data?) -> Void = { answer in
                guard one.take() else { return }
                session.cancel()
                completion(answer)
            }
            session.send(question) { error in
                if error != nil { finish(nil) }
            }
            session.receive { data, _ in
                guard let data else {
                    finish(nil)
                    return
                }
                finish(DNSNetworkFallback.accepts(answer: data, ourID: ourID,
                                                  clientID: clientID, question: question))
            }
            DNSProxyProvider.machineQueue.asyncAfter(deadline: .now() + DNSProxyProvider.machineWait) {
                finish(nil)
            }
        }
    }

    // The resolvers that can be asked over tls, and are reachable without a
    // proxy.
    //
    // They are asked before the ones of the policy: the ones of the policy
    // are the ones that are reached through the proxy, and asking one of them
    // from here costs a timeout before it is given up on.
    private static func tlsEndpoints(policy: DNSPolicy) -> [DNSOverTLS.Endpoint] {
        // The resolvers that can be reached from here, and only those.
        //
        // The resolvers of the policy are asked through the proxy, by the
        // relay of the other side of the world. Asked from here as well, every
        // question of the machine opened three more connections that could
        // never answer, and the walk of the path of the network got longer for
        // every one of them: the state that says "the connection is open" is
        // delivered on the same lane, and it waited for the walk to be done.
        var list = DNSOverTLS.direct
        list.append(contentsOf: policy.remoteResolvers)
        return DNSOverTLS.roadFromHere(list)
    }

    // The queue the questions that go to the other side of the world are asked
    // on. It takes many at the same time: one slow answer must not hold up
    // the questions of the other programs.
    private static let remoteQueue = DispatchQueue(label: "com.sdpong.proxiroute.dns.remote",
                                                   qos: .utility,
                                                   attributes: .concurrent)

    // How long the answer of the other side of the world is waited for.
    //
    // It is the budget of the book of the wait of the questions, so that the
    // two are the same number: a question that has waited longer than this is
    // already too late to be of any use, and the extension does not ask it.
    private static let remoteWait: TimeInterval = DNSQueueBook.budget

    // How long a resolver that speaks tls is given to answer.
    //
    // It is asked over a connection of its own, and the handshake of that
    // connection is part of the wait: the resolver of AliDNS answered in about
    // nine milliseconds on the 20th of November 2026, and the whole question
    // came back in less than twenty.
    //
    // All of them are asked at the same time now, every one of them on a
    // connection of its own, and this is the time of all of them together.
    // It was a second and a half for every resolver in turn: with six
    // resolvers a road that is closed cost nine seconds before it was certain
    // that nobody answers.
    private static let tlsWait: TimeInterval = 1.2

    // how often the same thing is said in the log
    private static let sayInterval: TimeInterval = 30

    // What is remembered about the road of the other side of the world.
    //
    // A road that did not answer a moment ago is dark a moment later as well,
    // and the question does not have to wait for it to be found dark again.
    private static let remoteDarkness = DNSNetworkFallback.Memory()

    // When the machine may be answered with the answer of the machine itself.
    //
    // It is the moment of the darkness of the roads and the grace that has to
    // be over before the name of the machine may leave in plain text.
    private static let fallbackTiming = DNSFallbackTiming()

    // How long the answer of the machine itself is waited for.
    //
    // The program that asked is waiting: an answer that comes late is an
    // answer that nobody is there for any more.
    private static let machineWait: TimeInterval = 0.8

    // The queue the questions that go to the resolver of this machine are
    // asked on.
    //
    // It is a queue of its own, and not the one of the other side of the
    // world: a question that goes out in plain text must not wait on the
    // queue of the roads, and the one who waits for its answer must not be
    // on the queue that brings the answer in.
    private static let machineQueue = DispatchQueue(label: "com.sdpong.proxiroute.dns.machine",
                                                    qos: .utility)

    // The queue the ends of the budgets are counted on.
    //
    // A question of the other side of the world is given three seconds, and
    // the end of that time is counted here and not on the queue of the
    // provider: that queue is the one that is full when the budget matters
    // most, and a budget that is counted on a full queue ends when the queue
    // has room again - which is exactly when the budget does not matter any
    // more.
    private static let answerTimer = DispatchQueue(label: "com.sdpong.proxiroute.dns.answer.timer",
                                                    qos: .utility)

    // An answer that is on its way. It is written by the thread that asked,
    // and read by the thread that waits for it.
    private final class AnswerBox {
        private let lock = NSLock()
        private var stored: Data?
        // the road the answer came in on: the udp road or the tcp road
        private var road: DNSRoad?

        func set(_ data: Data?) {
            lock.lock()
            stored = data
            lock.unlock()
        }

        // The road that answered is kept with the answer.
        //
        // The answer of the udp road and the answer of the tcp road are both
        // an answer, and the log has to say which of the two it was: the road
        // over tcp is the road that saves the names that the road over udp
        // says nothing about, and there was no way to see how many of them it
        // saved.
        //
        // The road itself is kept and not its name: the name of the road is
        // said in the log, but the counting of the names is done with the
        // road itself, so that it cannot be counted for the wrong one.
        func setRoad(_ road: DNSRoad) {
            lock.lock()
            self.road = road
            lock.unlock()
        }

        var value: Data? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        // The road the answer came in on.
        var roadLabel: String? {
            lock.lock()
            defer { lock.unlock() }
            return road?.label
        }

        // The road itself, for the counting of the names.
        var roadKind: DNSRoad? {
            lock.lock()
            defer { lock.unlock() }
            return road
        }
    }

    // The answer of a question that is not waited for.
    //
    // The answer and the end of the budget both try to give it back, and only
    // the first one of them gets it: a question that is answered after the
    // budget is over is an answer that nobody is waiting for any more.
    private final class PendingAnswer {
        private let lock = NSLock()
        private var given = false

        // The answer is given back to the one that is waiting for it.
        //
        // false when it was given already: the answer is late, and a late
        // answer is dropped.
        func give(_ answer: Data?) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if given { return false }
            given = true
            return true
        }
    }

    // Asks a name again, this time from a resolver that is reached through the
    // proxy. The answer of that resolver is what the app gets.
    //
    // It is the answer of the proxy's side of the world: the query travels
    // through the proxy, so the network of this machine never sees it, and the
    // resolver that answers is one that knows the name.
    private func answerRemotely(response: Data, excluded: Bool,
                                 completion: @escaping (Data?) -> Void) {
        // the question of the answer is the question to ask again
        guard let query = DNSParser.query(from: response) else { completion(nil); return }
        answerRemotely(query: query, excluded: excluded, completion: completion)
    }

    // The question is asked of a resolver that is reached through the proxy.
    //
    // The question itself is the parameter and not the answer, because the
    // way out that has no answer at all yet has to be able to use it too.
    //
    // The question is not waited for here: the thread that asks it goes on to
    // the next question, and the answer comes back when it is there.
    //
    // That waiting was the disease. Every question held a thread for the whole
    // round trip, and the pool of threads of a machine is not endless: the
    // questions that came after waited in the queue of the provider for
    // seconds, and the provider had given the program the answer of the
    // resolver of the machine long before they went out. Measured on this
    // machine with two hundred names at the same time: the queue held a
    // thousand four hundred and twenty nine questions at the same time, and a
    // question waited thirteen seconds for a thread to take it up.
    //
    // The budget is still the budget: the answer that comes after the three
    // seconds of the provider is an answer that nobody is waiting for any
    // more, and it is dropped.
    private func answerRemotely(query: Data, excluded: Bool,
                                 completion: @escaping (Data?) -> Void) {
        guard !excluded else { completion(nil); return }
        let policy = DNSPolicyStore.shared.policy
        guard policy.resolvesRemotely, let name = DNSParser.questionName(query) else { completion(nil); return }
        // the exclusion list is about names, not about the query that carried
        // them: the name of this answer is the one that decides
        guard !policy.isExcluded(name) else { completion(nil); return }

        // The line is not written every time: the names that no resolver
        // answers are asked again and again, and a line for every attempt
        // fills the log with the same sentence.
        //
        // The kind of the question is written down with it: "asking a name" and
        // "asking a name" are two different questions, and a log that cannot
        // tell them apart cannot say what was saved.
        ProviderDiagnostics.note("DNS remote: asking \(name) [\(DNSParser.questionTypeName(query))] again from a resolver that is reached through the proxy",
                                 level: .debug,
                                 about: name,
                                 atMostEvery: DNSProxyProvider.sayInterval, key: "again:\(name)")
        let box = AnswerBox()
        let pending = PendingAnswer()

        // The moment the question was handed out.
        //
        // The three seconds the provider waits are counted from here, and so
        // is the wait of the question: a question that has waited longer than
        // those three seconds is already too late to be of any use, and the
        // extension does not ask it. See DNSQueueBook.
        //
        // The moment is also the moment the question went into the queue of
        // the provider, so the wait of the question in that queue is counted
        // from the same moment.
        //
        // Two widths are at work here. The queue of the provider has one: a
        // machine that is asked hundreds of names at the same time cannot
        // carry them, and the question that does not fit in is not asked at
        // all. The questions of the other side of the world have a much
        // tighter one, because they are the ones that hold a place in the
        // queue for the whole round trip.
        guard let dispatchedAt = DNSQueueGate.provider.enter() else {
            ProviderDiagnostics.note("DNS remote: the queue of the provider is full: \(name) was not asked",
                                     level: .warning,
                                     about: name,
                                     atMostEvery: DNSProxyProvider.sayInterval, key: "full:\(name)")
            completion(nil)
            return
        }
        guard let remoteAt = DNSQueueGate.remoteRoad.enter() else {
            // The place in the queue of the provider is given back: the
            // question is not going anywhere. It never got a thread, so it
            // was waiting for one until now.
            DNSQueueGate.provider.leave(started: false)
            ProviderDiagnostics.note("DNS remote: too many questions of the other side of the world are on their way: \(name) was not asked",
                                     level: .warning,
                                     about: name,
                                     atMostEvery: DNSProxyProvider.sayInterval, key: "toomany:\(name)")
            completion(nil)
            return
        }

        // The end of the budget.
        //
        // The question is given three seconds, and after that the program is
        // answered without it: a question that is still on its way after that
        // is a question whose answer nobody will get.
        //
        // The end of the budget is counted on a queue of its own, because the
        // queue of the provider is the one that is full when the budget
        // matters most. And it is counted after the widths have been asked:
        // a question that was not asked has no budget to run out of.
        DNSProxyProvider.answerTimer.asyncAfter(deadline: .now() + DNSProxyProvider.remoteWait) {
            guard pending.give(nil) else { return }
            ProviderDiagnostics.note("DNS remote: no answer for \(name) in time",
                                     level: .warning,
                                     about: name,
                                     atMostEvery: DNSProxyProvider.sayInterval, key: "slow:\(name)")
            completion(nil)
        }

        DNSProxyProvider.remoteQueue.async { [weak self] in
            DNSQueueGate.provider.start(at: dispatchedAt)
            DNSQueueGate.remoteRoad.start(at: remoteAt)
            defer { DNSQueueGate.provider.leave() }
            defer { DNSQueueGate.remoteRoad.leave() }
            let answer = RemoteDNS.answer(query: query, name: name, policy: policy,
                                           dispatchedAt: dispatchedAt,
                                           onTheRoad: { road in box.setRoad(road) })
            box.set(answer)
            // The answer is late: the budget is over, nobody is waiting for it
            // any more, and it is dropped.
            guard pending.give(answer) else { return }
            guard let self else { completion(nil); return }
            self.writeStatus(running: true)
            guard let answer else {
                ProviderDiagnostics.note("DNS remote: no answer for \(name)",
                                         level: .warning,
                                         about: name,
                                         atMostEvery: DNSProxyProvider.sayInterval, key: "none:\(name)")
                completion(nil)
                return
            }
            completion(self.theAnswerOfTheOtherSideOfTheWorld(answer, box: box, name: name))
        }
    }

    // The answer of the other side of the world, and what is counted of it.
    //
    // The answer is in hand and it goes back to the program that asked:
    // this is the moment the name is counted for the road that answered
    // it.
    //
    // The extension used to count it as soon as it had an answer in its own
    // box. That answer could come after the three seconds of the provider
    // were over - and then the program had already been given the answer
    // of the resolver of this machine, which is the leak the remote mode
    // is there to prevent, while the book said that the tcp road had
    // saved the name.
    //
    // Measured on the twenty fourth of November 2026, over fifteen minutes
    // of a busy machine: ninety names were counted that the program never
    // received, twenty five of them over tcp. Here the name is counted
    // only when it is really going back.
    //
    // A message that came back is an answer, even when it carries no
    // address.
    //
    // A question about the ipv6 address of a name that has none is
    // answered with "there is none", and a question about a record that
    // is not an address is answered with the records the name has. Both
    // are answers, and both are the answer of the far side of the world.
    //
    // The parser cannot tell them apart from no answer at all: it returns
    // nothing when there is no address in the answer. So the message
    // itself is what says whether the road answered.
    //
    // Before, the answer was thrown away when it carried no address, and
    // the answer of the resolver of this Mac was written back over it -
    // the leak that the remote mode is there to prevent. It happened
    // ninety seven times in thirteen minutes of the machine on the
    // twenty third of November 2026, and every one of them said in the
    // log that the other side of the world had no answer, while it had
    // answered in a hundred and fifty milliseconds.
    //
    // The counting is after this guard, and not one line before it: a
    // message that is not a response at all never goes back to the
    // program, and a name that is counted for it is a name the program
    // never got.
    private func theAnswerOfTheOtherSideOfTheWorld(_ answer: Data?, box: AnswerBox,
                                                   name: String) -> Data? {
        guard let answer else { return nil }
        guard let remote = DNSParser.remoteAnswer(answer) else { return nil }
        // The name of the answer is the name that is in it, and the name that
        // was asked when the answer carries none: the line of the answer has
        // to name something, and a name that is counted is a name that is in
        // the log.
        let domain = remote.name ?? name
        if let real = remote.name {
            // the map of the names is for the answers that carry an address:
            // there is nothing to map when there is no address
            if !remote.addresses.isEmpty {
                DNSMapStore.shared.record(domain: real, ips: remote.addresses)
            }
            counters.countAnswer(name: real, addresses: remote.addresses)
        }
        // The road that answered is said with the answer.
        //
        // Before, the line said that the other side of the world had
        // answered and did not say which of the two roads had done it. The
        // road over tcp is the road that saves the names that the road
        // over udp says nothing about, and there was no way to see how
        // many names it saved.
        let road = box.roadLabel ?? "over an unknown road"
        // The line of the answer is written before the name is counted, so
        // that the log and the book are about the same answers in the same
        // order. What the level of the log does to the line is said below.
        if remote.addresses.isEmpty {
            ProviderDiagnostics.note("DNS answer from the proxy: \(domain) -> no address in it (\(road))",
                                     level: .debug,
                                     about: domain)
        } else {
            ProviderDiagnostics.note("DNS answer from the proxy: \(domain) -> \(remote.addresses.joined(separator: ", ")) (\(road))",
                                     level: .debug,
                                     about: domain)
        }
        // The name is counted here: the answer is going back to the program
        // now, and this is the last moment at which that is true.
        //
        // The counting looks at both names, and the line above looks at the
        // name that is in the answer: the name that was asked is ours
        // whatever the answer says, and the name that is in the answer is
        // ours when the answer is the answer of a question of ours. A name
        // of ours is never counted: the world did not give it back, and a
        // book that counts names that never happened is a book that counts
        // something that never happened.
        //
        // The count does not follow the level of the log. The line above is
        // the transcript of one answer and the count is the tally of all of
        // them: the level says how much of the log is written down, and not
        // what the machine did. A count that stopped with the transcript
        // would say that the program got no names when it got many, and the
        // summary of the road would say the opposite of the truth.
        if let kind = box.roadKind,
           !OwnQuestions.isOurs(answered: domain, asked: name) {
            DNSTCPBook.shared.noteName(overTCP: kind == .tcp)
        }
        return answer
    }
}
