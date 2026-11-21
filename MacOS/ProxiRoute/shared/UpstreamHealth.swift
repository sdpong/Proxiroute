import Foundation

// The health of the servers of the policy.
//
// A server that is not there is asked again with every question, and every
// one of those questions costs a connection that is refused and a line in the
// log.
//
// The extension keeps this memory for the servers it asks: the ones whose
// relay could be opened, and the ones that are left alone until a certain
// moment. The app of the gateway mode had no memory of that kind - it
// remembered only the server that gave a relay the last time, and asked it
// first - so the dead servers were asked again with every question.
//
// The memory is here, and the same on both sides: a server that is not there
// is left alone for a while, and the wait grows with every failure.
//
// The first wait is short, and it grows with every failure. A server that is
// not there yet is the normal case right after the tunnel comes up: the proxy
// server of the profile is often still starting. With one flat wait of thirty
// seconds, that single failure would cost every name of the machine half a
// minute of resolution.
final class UpstreamHealth {

    // One memory for the whole program.
    //
    // The app and the extension are two processes, and each has one of these.
    // They do not share it, and they cannot: the state of one is not the
    // state of the other. What they share is the way it is kept.
    static let shared = UpstreamHealth()

    // The waits, in order: the first one is short, and it grows.
    static let waits: [TimeInterval] = [3, 10, 30]

    private let lock = NSLock()
    // the servers that are left alone, and until when
    private var pausedUntil: [String: TimeInterval] = [:]
    // how many times in a row a server was not reached
    private var failures: [String: Int] = [:]
    // the servers whose relay could be opened
    private var reachable: Set<String> = []

    // The name of a server: the host and the port.
    //
    // Two servers with the same host and the same port are one server.
    static func name(of host: String, port: Int) -> String {
        return "\(host):\(port)"
    }

    // Is this server left alone for a moment?
    func isPaused(_ name: String,
                  now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let until = pausedUntil[name] else { return false }
        return until > now
    }

    // The server is not there: it is left alone for a while.
    //
    // A server that is already left alone is not left alone for longer: the
    // round that failed to reach it asks about it again and again, and every
    // one of those asks would push the moment back.
    func noteGone(_ name: String,
                  now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        defer { lock.unlock() }
        if let until = pausedUntil[name], until > now { return }
        let count = (failures[name] ?? 0) + 1
        failures[name] = count
        let waits = UpstreamHealth.waits
        let index = min(max(count - 1, 0), waits.count - 1)
        pausedUntil[name] = now + waits[index]
    }

    // The server gave a relay: it is there, and the next failure is a new one.
    func noteReached(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        pausedUntil[name] = nil
        failures[name] = nil
        reachable.insert(name)
    }

    // The server is there, but it did not give a relay.
    //
    // It is not left alone: it is there, it simply does not do this, and it
    // may be asked again at once.
    func noteThereButNoRelay(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        pausedUntil[name] = nil
        failures[name] = nil
    }

    // The servers that are asked now, in the order they are asked in.
    //
    // The servers whose relay could be opened come first, and the ones that
    // were never reached come last: a server that is not there costs a
    // timeout every time it is asked.
    //
    // The servers that are left alone are not among them. But when every
    // server of the list is left alone, they are all asked again: a question
    // that is not asked of anybody is a question that is not answered, and
    // the wait of the servers is at most a few seconds.
    func asked(_ names: [String],
               now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [String] {
        lock.lock()
        let reachable = self.reachable
        lock.unlock()
        let ordered = names.enumerated().sorted { lhs, rhs in
            let left = reachable.contains(lhs.element) ? 0 : 1
            let right = reachable.contains(rhs.element) ? 0 : 1
            if left != right { return left < right }
            return lhs.offset < rhs.offset
        }.map { $0.element }
        let free = ordered.filter { !isPaused($0, now: now) }
        return free.isEmpty ? ordered : free
    }

    // Forgets everything.
    //
    // It is called when the tunnel stops: a server that was not there a
    // minute ago may be there now, and the memory of it is old.
    func reset() {
        lock.lock()
        defer { lock.unlock() }
        pausedUntil.removeAll()
        failures.removeAll()
        reachable.removeAll()
    }
}
