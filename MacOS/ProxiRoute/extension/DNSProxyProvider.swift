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
            namesSeen.insert(name)
            lastName = name
            lastAddresses = addresses.joined(separator: ", ")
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

    override func startProxy(options: [String: Any]?, completionHandler: @escaping (Error?) -> Void) {
        // start with a clean map so old browsing domains don't linger on disk
        DNSMapStore.shared.clear()
        ProviderDiagnostics.note("DNS proxy starting")
        // where the shared container of the app group is, for this process
        //
        // The extension runs as root and the app does not, so the two of them
        // keep their container in two different homes, and a file one of them
        // writes is not seen by the other. That is why the app asks the dns
        // proxy whether it is answering, instead of reading a file from it.
        if let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.com.sdpong.ProxiRoute") {
            ProviderDiagnostics.note("DNS shared container: \(container.path)")
        } else {
            ProviderDiagnostics.note("DNS shared container: none")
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
        ProviderDiagnostics.note(DNSProxyProvider.policySummary())
        writeStatus(running: true)
        completionHandler(nil)
    }

    // The policy of this provider, in one line, for the log.
    private static func policySummary() -> String {
        let policy = DNSPolicyStore.shared.policy
        let resolvers = policy.remoteResolverAddresses.map { $0.host }.joined(separator: ", ")
        let servers = DNSRelayStore.shared.endpoints.map { $0.label }.joined(separator: ", ")
        return "DNS policy: mode \(policy.mode.rawValue), remote resolvers [\(resolvers)], "
            + "\(policy.excludedDomains.count) excluded name(s), servers [\(servers)]"
    }

    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        ProviderDiagnostics.note("DNS proxy stopping: \(ProviderDiagnostics.text(for: reason))")
        writeStatus(running: false)
        statesLock.lock()
        let all = Array(flowStates.values)
        flowStates.removeAll()
        statesLock.unlock()
        all.forEach { $0.closeAll() }
        DNSMapStore.shared.clear()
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
            ProviderDiagnostics.note("DNS provider is taking a query")
        }
        udp.open(withLocalEndpoint: nil) { [weak self] error in
            guard error == nil, let self = self else {
                // The flow could not be opened. The query is not answered by
                // the proxy then, and the resolver of the machine answers it.
                // It used to happen without a word.
                self?.arrivals.countFailed()
                ProviderDiagnostics.note("DNS: a flow could not be opened: \(error?.localizedDescription ?? "unknown")",
                                         error: true,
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
        ProviderDiagnostics.note(DNSStatusWriter.make(running: running,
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
            + "\(seen.failed) failed, \(seen.refused) refused, \(seen.queries) query(s)")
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
                                             error: true,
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

        let session = state.session(for: target, create: { createUDPSession(to: target, from: nil) }, onNew: { fresh in
            // replies are parsed for the ip -> domain map, then handed back to the app
            fresh.setReadHandler({ [weak self] responses, _ in
                guard let responses = responses else { return }
                for response in responses {
                    // A resolver that cannot read the question at all answers
                    // "format error".
                    //
                    // For a reverse lookup that is the same answer as "no such
                    // name": the question was about an address, and there is
                    // no name for it. A program that reads "format error"
                    // may try the question again, and it will not find a name
                    // any better - and the resolver of this machine answers
                    // that way for every address that is not of this network,
                    // which is most of them.
                    var reply = response
                    if DNSParser.responseCode(response) == 1,
                       let asked = DNSParser.questionName(response),
                       DNSParser.reverseLookupAddress(asked) != nil,
                       let none = DNSParser.nameError(response) {
                        reply = none
                    }
                    var needsRemote = false
                    if let parsed = DNSParser.parse(response) {
                        // an excluded name must not become a proxy destination, so
                        // it is not recorded at all
                        if !excluded && !DNSPolicyStore.shared.policy.isExcluded(parsed.domain) {
                            DNSMapStore.shared.record(domain: parsed.domain, ips: parsed.ips)
                            self?.counters.countAnswer(name: parsed.domain, addresses: parsed.ips)
                            if DNSProxyProvider.noteAnswers <= 20 {
                                ProviderDiagnostics.note("DNS answer: \(parsed.domain) -> \(parsed.ips.joined(separator: ", "))")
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
                    needsRemote = AppProxyProvider.needsRemoteAnswer(response: response)
                    if needsRemote {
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
                                                     atMostEvery: DNSProxyProvider.sayInterval,
                                                     key: "skip:\(name ?? "-")")
                        } else {
                            // The question goes out to the other side of the world
                            // and the answer is waited for with a limit: the
                            // program that asked must not wait for ever, and the
                            // answer of this Mac is written when there is none.
                            let answered = self?.answerRemotely(response: response, excluded: excluded)
                            flow.writeDatagrams([answered ?? reply], sentBy: [NWEndpoint](repeating: server, count: 1)) { _ in }
                            continue
                        }
                    }
                    flow.writeDatagrams([reply], sentBy: [NWEndpoint](repeating: server, count: 1)) { _ in }
                }
                self?.writeStatus(running: true)
            }, maxDatagrams: 16)
        })
        session?.writeDatagram(query) { _ in }
    }

    // The queue the questions that go to the other side of the world are asked
    // on. It takes many at the same time: one slow answer must not hold up
    // the questions of the other programs.
    private static let remoteQueue = DispatchQueue(label: "com.sdpong.proxiroute.dns.remote",
                                                   qos: .utility,
                                                   attributes: .concurrent)

    // How long the answer of the other side of the world is waited for.
    private static let remoteWait: TimeInterval = 3
    // how often the same thing is said in the log
    private static let sayInterval: TimeInterval = 30

    // An answer that is on its way. It is written by the thread that asked,
    // and read by the thread that waits for it.
    private final class AnswerBox {
        private let lock = NSLock()
        private var stored: Data?

        func set(_ data: Data?) {
            lock.lock()
            stored = data
            lock.unlock()
        }

        var value: Data? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    // Asks a name again, this time from a resolver that is reached through the
    // proxy. The answer of that resolver is what the app gets.
    //
    // It is the answer of the proxy's side of the world: the query travels
    // through the proxy, so the network of this machine never sees it, and the
    // resolver that answers is one that knows the name.
    private func answerRemotely(response: Data, excluded: Bool) -> Data? {
        guard !excluded else { return nil }
        let policy = DNSPolicyStore.shared.policy
        guard policy.resolvesRemotely, let name = DNSParser.questionName(response) else { return nil }
        // the exclusion list is about names, not about the query that carried
        // them: the name of this answer is the one that decides
        guard !policy.isExcluded(name) else { return nil }
        // the question of the answer is the question to ask again
        guard let query = DNSParser.query(from: response) else { return nil }

        // The line is not written every time: the names that no resolver
        // answers are asked again and again, and a line for every attempt
        // fills the log with the same sentence.
        //
        // The kind of the question is written down with it: "asking a name" and
        // "asking a name" are two different questions, and a log that cannot
        // tell them apart cannot say what was saved.
        ProviderDiagnostics.note("DNS remote: asking \(name) [\(DNSParser.questionTypeName(query))] again from a resolver that is reached through the proxy",
                                 atMostEvery: DNSProxyProvider.sayInterval, key: "again:\(name)")
        let box = AnswerBox()
        let group = DispatchGroup()
        DNSProxyProvider.remoteQueue.async(group: group) { [weak self] in
            box.set(RemoteDNS.answer(query: query, name: name, policy: policy))
            self?.writeStatus(running: true)
        }
        // the answer is waited for with a limit: the program that asked must
        // not wait for ever
        let waited = group.wait(timeout: .now() + DNSProxyProvider.remoteWait)
        guard waited == .success else {
            ProviderDiagnostics.note("DNS remote: no answer for \(name) in time",
                                     atMostEvery: DNSProxyProvider.sayInterval, key: "slow:\(name)")
            return nil
        }
        guard let answer = box.value else {
            ProviderDiagnostics.note("DNS remote: no answer for \(name)",
                                     atMostEvery: DNSProxyProvider.sayInterval, key: "none:\(name)")
            return nil
        }
        // the answer has to be about the name that was asked for
        guard let parsed = DNSParser.parse(answer) else { return nil }
        DNSMapStore.shared.record(domain: parsed.domain, ips: parsed.ips)
        counters.countAnswer(name: parsed.domain, addresses: parsed.ips)
        ProviderDiagnostics.note("DNS answer from the proxy: \(parsed.domain) -> \(parsed.ips.joined(separator: ", "))")
        return answer
    }
}
