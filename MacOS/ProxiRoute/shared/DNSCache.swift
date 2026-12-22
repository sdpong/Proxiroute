import Foundation

// The answers of the names, kept for a while.
//
// A name that was answered a moment ago is very likely to have the same
// answer now. Asking again costs a tls handshake and a round trip, and when
// the road to the resolvers is closed - the machine is behind a firewall, the
// link is down, the resolvers of the policy are not reachable - the question
// is not answered at all until the time of the answer is up.
//
// The cache is the answer to that: a name that is in it is answered at once,
// and the question does not leave the machine.
//
// What is kept is the answer itself, and not the name of the resolver that
// gave it: the name of the resolver is a detail of the road, and the road
// changes more often than the answer does.
//
// The time an answer is kept is a compromise. Too short and the cache does
// nothing; too long and a name that changed its address is still answered
// with the old one. A hundred and twenty seconds is the middle of it, and it
// is the time the resolvers of the policy themselves use most of the time.
enum DNSCache {

    // how long an answer is kept
    static let ttl: TimeInterval = 120

    // how long a failure is kept
    //
    // A failure is the answer of a road that was closed, and the road may be
    // open again in a moment. It is kept for a short while only, and it is
    // kept so that a program that asks again does not have to wait for the
    // road to be found closed all over again: a client that retries every
    // two seconds gets its answer at once instead of after five seconds.
    static let failureTTL: TimeInterval = 5

    // how many answers are kept at most
    static let limit = 512

    // One answer and the moment it goes out of date.
    private final class Entry {
        let answer: Data
        let expires: TimeInterval
        init(answer: Data, expires: TimeInterval) {
            self.answer = answer
            self.expires = expires
        }
    }

    // One deadline in the heap below: the moment an entry goes out of date
    // and the key it belongs to.
    private struct Deadline {
        let expires: TimeInterval
        let key: String
    }

    private static let lock = NSLock()
    private static var entries: [String: Entry] = [:]
    // The deadlines of the entries, kept as a min-heap on `expires` so that
    // the oldest answer can be found without walking the whole table.
    //
    // An entry that is replaced or removed leaves its old record behind; a
    // record is skipped when it reaches the top if it does not match the entry
    // that is in the table now, and the heap is rebuilt from the table when it
    // has grown past twice the table plus a little.
    private static var deadlines: [Deadline] = []
    private static var hits = 0
    private static var misses = 0

    private static func pushDeadline(_ record: Deadline) {
        deadlines.append(record)
        var index = deadlines.count - 1
        while index > 0 {
            let parent = (index - 1) / 2
            if deadlines[parent].expires <= deadlines[index].expires { break }
            deadlines.swapAt(parent, index)
            index = parent
        }
    }

    private static func popDeadline() -> Deadline? {
        guard !deadlines.isEmpty else { return nil }
        let first = deadlines[0]
        let last = deadlines.removeLast()
        if !deadlines.isEmpty {
            deadlines[0] = last
            siftDeadlineDown(0)
        }
        return first
    }

    private static func siftDeadlineDown(_ index: Int) {
        var parent = index
        while true {
            let left = parent * 2 + 1
            if left >= deadlines.count { break }
            let right = left + 1
            var smallest = left
            if right < deadlines.count && deadlines[right].expires < deadlines[left].expires {
                smallest = right
            }
            if deadlines[parent].expires <= deadlines[smallest].expires { break }
            deadlines.swapAt(parent, smallest)
            parent = smallest
        }
    }

    private static func rebuildDeadlinesLocked() {
        deadlines.removeAll(keepingCapacity: true)
        for (key, entry) in entries {
            deadlines.append(Deadline(expires: entry.expires, key: key))
        }
        if deadlines.count < 2 { return }
        var index = deadlines.count / 2 - 1
        while index >= 0 {
            siftDeadlineDown(index)
            index -= 1
        }
    }

    private static func dropOldestEntryLocked() {
        while let oldest = popDeadline() {
            if let entry = entries[oldest.key], entry.expires == oldest.expires {
                entries.removeValue(forKey: oldest.key)
                return
            }
        }
    }

    private static func compactDeadlinesIfNeededLocked() {
        if deadlines.count > entries.count * 2 + 32 {
            rebuildDeadlinesLocked()
        }
    }

    // The key of a question: the name and the kind of record that is asked
    // for. The kind is part of the key, because the address of a name and the
    // mail server of the same name are two different answers.
    static func key(for query: Data) -> String? {
        guard let name = DNSParser.questionName(query) else { return nil }
        let type = DNSParser.questionType(query) ?? 0
        return "\(name)|\(type)"
    }

    // The answer that is kept for a question, if there is one that is still
    // good.
    static func answer(for key: String,
                       now: TimeInterval = Date().timeIntervalSince1970) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else {
            misses += 1
            return nil
        }
        guard entry.expires > now else {
            entries.removeValue(forKey: key)
            compactDeadlinesIfNeededLocked()
            misses += 1
            return nil
        }
        hits += 1
        return entry.answer
    }

    // An answer is kept for a while.
    //
    // An answer that is a failure is kept for a short while only: it is the
    // answer of a road that was closed, and the road may be open again in a
    // moment.
    //
    // An answer that says "no such name" is not kept at all. It is the truth
    // about the name, but it is a truth that a resolver on the other side of
    // the world may not share, and a name that was asked once and not known
    // is asked again later with a different answer in mind.
    static func remember(_ answer: Data, for key: String,
                          now: TimeInterval = Date().timeIntervalSince1970) {
        // an answer that is a failure is kept, but not for long
        var ttl: TimeInterval?
        if let code = DNSParser.responseCode(answer) {
            if code == 0 {
                ttl = DNSCache.ttl
            } else if code == 2 {
                ttl = DNSCache.failureTTL
            }
        }
        guard let ttl else { return }
        lock.lock()
        defer { lock.unlock() }
        let expires = now + ttl
        if entries.count >= DNSCache.limit {
            dropOldestEntryLocked()
        }
        entries[key] = Entry(answer: answer, expires: expires)
        pushDeadline(Deadline(expires: expires, key: key))
        compactDeadlinesIfNeededLocked()
    }

    // The answer that says the question was not answered is kept for a moment.
    //
    // Both sides of the program make that answer when nobody answered: the
    // extension, and the app of the gateway mode. The extension kept it and
    // the app did not, and the difference was not in the design - it was that
    // one side remembered the answer it had already made and the other one
    // threw it away. A client that asks again a few seconds later paid the
    // full wait of the closed road again, on the app side only.
    //
    // The way it is kept is the way of a failure: for a short while only, and
    // not for ever - the road may be open again in a moment.
    static func rememberFailure(_ failure: Data, for question: Data,
                                now: TimeInterval = Date().timeIntervalSince1970) {
        if let key = key(for: question) {
            remember(failure, for: key, now: now)
        }
    }

    // How many answers were given out of the cache, and how many questions
    // had to go out to the network.
    //
    // The two numbers are said in the log of the provider, so that a person
    // who watches the machine can see how much of the work the cache does.
    static func statistics() -> (hits: Int, misses: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (hits, misses)
    }

    // The answers are forgotten.
    //
    // It is said when the provider stops: an answer that was given a minute
    // ago is not the answer of a network that has just changed.
    static func clear() {
        lock.lock()
        entries.removeAll()
        deadlines.removeAll()
        hits = 0
        misses = 0
        lock.unlock()
    }
}
