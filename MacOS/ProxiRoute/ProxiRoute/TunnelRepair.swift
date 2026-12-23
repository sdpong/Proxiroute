import Foundation
@preconcurrency import NetworkExtension

// What the app and the command line do when the tunnel does not start (issue #282): ask macOS why, and
// remove ProxiRoute's saved network configurations so the next attempt starts from a fresh one. A saved
// configuration can go bad, for example when it was first written while the extension was still waiting
// for approval, and macOS then stops the tunnel again at once, with no message of its own.
nonisolated enum TunnelRepair {
    static func describe(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.localizedDescription) (\(e.domain) \(e.code))"
    }

    // the reason macOS recorded for the last time this tunnel stopped
    static func lastDisconnectReason(_ session: NETunnelProviderSession, completion: @escaping (String) -> Void) {
        let answer = Answer(completion)
        session.fetchLastDisconnectError { error in
            answer.say(error.map(describe) ?? "no error was reported")
        }
    }

    // The completion of a call of the app, carried to the thread of the
    // system that answers.
    //
    // The callbacks of NetworkExtension come on threads of their own. The
    // completion always ran on that thread (the callers hop to the main queue
    // themselves), and the box is the promise to the compiler that moving the
    // closure there is what was done before.
    private final class Answer: @unchecked Sendable {
        private let body: (String) -> Void
        init(_ body: @escaping (String) -> Void) { self.body = body }
        func say(_ text: String) { body(text) }
    }

    // The question of the caller, carried to the queue of the removal.
    private final class Gate: @unchecked Sendable {
        private let ask: (() -> Void) -> Bool
        init(_ ask: @escaping (() -> Void) -> Bool) { self.ask = ask }
        func mayRemove(_ removal: @escaping () -> Void) -> Bool { ask(removal) }
    }

    // What the removals have said so far.
    //
    // The state lived in local variables of the function and was changed
    // from closures running on different threads; it lives in one object
    // with one lock now, and the closures share that object.
    private final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var removed: [String] = []
        private var problems: [String] = []
        private var stoppedByTheAnswer = false

        func note(_ text: String, problem: Bool) {
            lock.lock()
            if problem { problems.append(text) } else { removed.append(text) }
            lock.unlock()
        }

        func stop() {
            lock.lock(); stoppedByTheAnswer = true; lock.unlock()
        }

        var wasStopped: Bool {
            lock.lock(); defer { lock.unlock() }
            return stoppedByTheAnswer
        }

        var summary: (removed: [String], problems: [String]) {
            lock.lock(); defer { lock.unlock() }
            return (removed, problems)
        }
    }

    // The removals of the saved transparent proxy configurations, one after
    // the other.
    //
    // It is a class of its own so that the closures of the system carry one
    // Sendable thing - this object - and not the list of the managers, the
    // gate of the caller and the bookkeeping. The order of the removals and
    // the place where each one runs are the same as before: on the main
    // queue, inside the gate of the caller.
    private final class Removal: @unchecked Sendable {
        private let ours: [NETransparentProxyManager]
        private let gate: Gate
        private let progress: Progress

        init(ours: [NETransparentProxyManager], gate: Gate, progress: Progress) {
            self.ours = ours
            self.gate = gate
            self.progress = progress
        }

        func removeTheNextOne(_ index: Int, _ done: @escaping @Sendable () -> Void) {
            guard index < ours.count else { return done() }
            DispatchQueue.main.async {
                let manager = self.ours[index]
                let itWasRemoved = self.gate.mayRemove {
                    manager.removeFromPreferences { error in
                        if let error = error {
                            self.progress.note("could not remove the network configuration: \(describe(error))", problem: true)
                        } else {
                            self.progress.note("network configuration", problem: false)
                        }
                        self.removeTheNextOne(index + 1, done)
                    }
                }
                if !itWasRemoved {
                    self.progress.stop()
                    done()
                }
            }
        }
    }

    // removes the transparent proxy configuration and the DNS proxy entry. only entries of this
    // app are ever touched: the configurations of other apps carry other provider bundle ids.
    //
    // The configurations of ProxiRoute itself are all removed, also the ones an older build
    // wrote: they carry the code signature hash of the extension binary of that day, and when
    // that binary is gone macOS refuses to start them ("the VPN app used by this configuration
    // is not installed"). This is the repair path, it only runs when the tunnel has already
    // failed, so a configuration that cannot start is worth throwing away.
    // the completion gets one line that says what was removed.
    //
    // The removals are done one after the other, and each removal is done
    // inside `runIfItMayRemove`: the caller asks a question that changes with
    // time - whether a start was asked for or a tunnel came up since the
    // repair was asked for - and the question and the removal are done under
    // one lock, so that a start that is asked for in between waits for the
    // removal. The question is asked on the main queue, where the notices of
    // the tunnel come, and without waiting for the main queue from a thread
    // that the main queue may be waiting for. When the answer is no, nothing
    // more is taken out, and the summary says that.
    static func removeSavedConfigurations(extensionIdentifier: String,
                                          runIfItMayRemove: @escaping (() -> Void) -> Bool = { $0(); return true },
                                          completion: @escaping (String) -> Void) {
        let progress = Progress()
        let gate = Gate(runIfItMayRemove)
        let answer = Answer(completion)

        NETransparentProxyManager.loadAllFromPreferences { managers, loadError in
            if let loadError = loadError { progress.note("could not read the network configuration: \(describe(loadError))", problem: true) }
            let ours = (managers ?? []).filter {
                let proto = $0.protocolConfiguration as? NETunnelProviderProtocol
                // the provider id of this build, or a configuration this app wrote
                // earlier (the extension id changed once, and the old configuration
                // is still ours and still broken)
                if proto?.providerBundleIdentifier == extensionIdentifier { return true }
                return NetworkConfigOwner.isOurs($0)
            }
            // The removal is done on the main queue, inside the gate of the
            // caller. The answer of the system comes back on a thread of its
            // own, and the next removal waits for it.
            let removal = Removal(ours: ours, gate: gate, progress: progress)
            let group = DispatchGroup()
            group.enter()
            removal.removeTheNextOne(0) { group.leave() }
            group.enter()
            let dns = NEDNSProxyManager.shared()
            dns.loadFromPreferences { dnsLoadError in
                guard dnsLoadError == nil, dns.providerProtocol?.providerBundleIdentifier == extensionIdentifier else { return group.leave() }
                DispatchQueue.main.async {
                    let itWasRemoved = gate.mayRemove {
                        dns.removeFromPreferences { error in
                            if let error = error { progress.note("could not remove the DNS proxy entry: \(describe(error))", problem: true) }
                            else { progress.note(L10n.t("DNS proxy entry"), problem: false) }
                            group.leave()
                        }
                    }
                    if !itWasRemoved {
                        progress.stop()
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) {
                let (removed, problems) = progress.summary
                var text = removed.isEmpty ? L10n.t("Nothing to remove") : L10n.f("Removed the saved %@", removed.joined(separator: " and "))
                if progress.wasStopped {
                    text = L10n.t("Nothing more was removed: a tunnel came up since the repair was asked for")
                }
                if !problems.isEmpty { text += L10n.f(". Problems: %@", problems.joined(separator: "; ")) }
                answer.say(text)
            }
        }
    }
}
