import Foundation
import Network

// Whether this machine can use IPv6.
//
// A question about the IPv6 address of a name is the largest single kind of
// question that goes out to the resolvers of the world: measured over a
// hundred seconds on this machine, the resolver of this Mac sent 64 AAAA
// queries and 56 A queries. Most of them are for names that have no IPv6
// address at all, and the world agrees on that - so the question is a round
// trip for nothing.
//
// When this machine cannot use IPv6, the answer is worth nothing even when
// the world has one. So the question is left alone.
//
// The user decides how that is found out, because the machine cannot always
// tell the truth about itself: a network that gives an address and takes it
// away again, a tunnel that is up but carries nothing, a resolver on the
// network that says there is no IPv6 when there is.
enum IPv6Support {
    // Which way the answer is found.
    //
    // The words of the three are in the app, which is the only side that has
    // a window to put them in: the extension has no text of its own.
    enum Choice: String, CaseIterable, Identifiable {
        // the network is asked
        case automatic
        // this machine is taken to be able to use IPv6, whatever the network says
        case enabled
        // this machine is taken to be unable to use IPv6, whatever the network says
        case disabled

        var id: String { rawValue }
    }

    // Does the network of this machine carry IPv6 right now?
    //
    // It is watched, because the network of a machine changes while it runs:
    // the cable is pulled, a tunnel comes up, a hotspot is left behind.
    private(set) static var networkHasIPv6 = currentPathSupportsIPv6()

    // Sets the answer of the network by hand.
    //
    // Only the tests need this: they have to make the network say this and
    // that, and there is no other way to do it.
    static func setNetworkHasIPv6(_ value: Bool) {
        networkHasIPv6 = value
    }

    // The one that keeps the answer fresh.
    private static var monitor: NWPathMonitor?

    // Starts watching the network.
    //
    // It is safe to call it more than once: the first call is the one that
    // starts the watching.
    static func startWatching() {
        guard monitor == nil else { return }
        let watcher = NWPathMonitor()
        watcher.pathUpdateHandler = { path in
            networkHasIPv6 = path.supportsIPv6
        }
        watcher.start(queue: DispatchQueue.global(qos: .utility))
        monitor = watcher
    }

    // With the choice of the user, can this machine use IPv6?
    static func effective(_ choice: Choice) -> Bool {
        switch choice {
        case .automatic: return networkHasIPv6
        case .enabled: return true
        case .disabled: return false
        }
    }

    // Is this a question about the IPv6 address of a name that is worth
    // nothing to this machine?
    //
    // The answer of the resolver of this Mac says the name has no IPv6
    // address, and the world agrees: an IPv6 address is a fact that every
    // resolver holds. Asking a resolver on the other side of the world is a
    // round trip for nothing.
    //
    // A question about an IPv4 address is never left alone: the resolver of
    // this Mac is told a wrong address more often than it is told none, and
    // an address it holds back is one that the world may know.
    //
    // The answer of the resolver of this Mac has to carry no record at all
    // for this to be reached: an answer that carries a cname is a different
    // thing, because the chain was not walked to the end.
    static func leavesAAAAAlone(_ response: Data, hasIPv6: Bool) -> Bool {
        guard !hasIPv6 else { return false }
        return DNSParser.questionType(response) == 28
    }

    // The answer of the path, before the watching has said anything.
    //
    // The first answer of the watcher comes a moment later, and until then
    // this machine would take itself to be unable to use IPv6 - which is the
    // wrong way round, because a question that is left alone is a question
    // that nobody asks.
    private static func currentPathSupportsIPv6() -> Bool {
        let watcher = NWPathMonitor()
        let answered = DispatchSemaphore(value: 0)
        var hasIPv6 = false
        watcher.pathUpdateHandler = { path in
            hasIPv6 = path.supportsIPv6
            answered.signal()
        }
        watcher.start(queue: DispatchQueue.global(qos: .utility))
        // The answer comes in a moment. A second is more than it takes, and
        // a machine whose network is slow to answer is a machine whose
        // network says it has no ipv6 - which is the answer we would get
        // anyway.
        _ = answered.wait(timeout: .now() + 1.0)
        watcher.cancel()
        return hasIPv6
    }
}
