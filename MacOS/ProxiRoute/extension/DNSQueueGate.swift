import Foundation

// The queue of questions, and what it did.
//
// The provider hands its questions to a queue and the queue hands them to the
// threads that do the work. Two things about that queue were never measured:
// how many questions were waiting in it at the same time, and how long a
// question waited there before it was really asked.
//
// The wait of a question in a queue is the reason a name answers late: the
// provider gives the program the answer of the resolver of the machine after
// three seconds, and a question that has waited longer than that is work for
// nothing (see DNSQueueBook).
//
// This is the gate of a queue: it counts what is in it and how long the
// questions wait there. The wait is counted from the moment the question was
// handed out to the moment the thread that does the work takes it up - the
// time the question lay in the queue, and nothing else.
final class DNSQueueGate {
    // The gate of the queue of the provider: the questions that go to the
    // other side of the world go through it, and so do the questions of the
    // road of the resolvers that speak tls.
    static let provider = DNSQueueGate(name: "the queue of the provider", width: DNSQueueGate.width)

    // The gate of the questions of the other side of the world.
    //
    // These are the ones that hold a place in the queue of the provider for
    // the whole round trip, and they are the ones that must not be many at the
    // same time: the queue of the provider has a width of its own, and it is
    // wide enough for the questions of the road that answers in a moment.
    // These are not.
    static let remoteRoad = DNSQueueGate(name: "the questions of the other side of the world",
                                          width: DNSQueueGate.remoteWidth)

    // The gate of the questions of the road of the resolvers that speak tls.
    //
    // These are asked at one point of the queue of the provider, and they are
    // the ones that come first: a question that goes to the other side of the
    // world passes this point on its way there. The gate of the provider
    // counts both of them, so the number of this one is the number of the
    // point that was asked first, apart from the questions of the other side
    // of the world.
    //
    // It counts and it does not turn anybody away: it is a gate of a
    // measurement, not a door. The width of the provider is the door, and
    // this gate does not open a second one.
    static let tlsRoad = DNSQueueGate(name: "the questions of the road of the resolvers that speak tls",
                                      width: DNSQueueGate.unlimited)

    // The gate of the queue of the relay: the questions that go out to the
    // servers go through it.
    //
    // A name asks two pairs at a time, so the relay carries twice as many
    // questions as there are names on their way: a width that was the same
    // would refuse the second pair of a name that was already accepted.
    static let relay = DNSQueueGate(name: "the queue of the relay", width: DNSQueueGate.relayWidth)

    // The width of the queue of the provider.
    //
    // The questions of the road of the resolvers that speak tls are asked in a
    // moment - a few dozen milliseconds - and the questions of the other
    // side of the world are counted apart (see the width below). So this
    // width only has to stop a machine that is asked hundreds of names at the
    // same time from taking them all in at once.
    static let width = 256

    // The width of the questions of the other side of the world.
    //
    // Every one of them waits for the road to answer, and the road has three
    // seconds. A machine that is asked two hundred names at the same time has
    // a pool of threads that is not endless, and a question that waits in the
    // queue is a question whose answer nobody will get any more: the provider
    // gives the program the answer of the resolver of the machine after three
    // seconds.
    //
    // So the questions of the other side of the world are counted apart, and
    // only that many go on their way at the same time. The question that does
    // not fit in is not asked at all: the name goes to the resolver of the
    // machine when the policy allows it, and the log says why the question
    // was not asked.
    //
    // Thirty two is the width: more questions of the other side of the world
    // than that at the same time is a machine that is already answering with
    // the answer of its own resolver, and a question that is asked after that
    // is work for nothing.
    static let remoteWidth = 32

    // The width of the queue of the relay: two pairs of every name are asked
    // at the same time.
    static let relayWidth = remoteWidth * 2

    // The width of a queue that has none: every question fits in it.
    static let unlimited = Int.max

    // The name of the queue, as it is said in the log.
    let name: String

    // How many questions may be in the queue at the same time.
    let width: Int

    private let lock = NSLock()
    // how many questions are in the queue right now
    private var waiting = 0
    // how many were in it at the same time, at the most
    private var deepest = 0
    // how many went in
    private var entered = 0
    // how many were refused because the queue was full
    private var refused = 0
    // how many of them are still waiting for a thread to take them up
    private var pending = 0
    // how many were waiting for a thread at the same time, at the most
    //
    // This is the length of the queue itself. The number above is the number
    // of questions the queue holds in all, the ones that are being worked on
    // included, and the two are not the same thing: a question that has been
    // taken up by a thread is not waiting in the queue any more.
    private var deepestPending = 0
    // how long they waited there before they were really asked
    private var waits: [Double] = []
    // how many of the last waits are kept
    private let limit = 200

    init(name: String, width: Int) {
        self.name = name
        self.width = width
    }

    // A question goes in.
    //
    // The moment it goes in is the moment it was handed out, and the wait of
    // the question in the queue is counted from here.
    //
    // nil when the queue is full: the question is not asked at all, and the
    // one that asked has to say so.
    func enter() -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if waiting >= width {
            refused += 1
            return nil
        }
        waiting += 1
        entered += 1
        pending += 1
        if waiting > deepest { deepest = waiting }
        if pending > deepestPending { deepestPending = pending }
        return Date()
    }

    // A question goes in, and nobody is turned away.
    //
    // This is the gate of a measurement: it says how many questions were there
    // and how long they waited, and it does not refuse anybody. The width of
    // such a gate is not read at all.
    func enterAndCount() -> Date {
        lock.lock()
        defer { lock.unlock() }
        waiting += 1
        entered += 1
        pending += 1
        if waiting > deepest { deepest = waiting }
        if pending > deepestPending { deepestPending = pending }
        return Date()
    }

    // The question is really being asked now: the wait in the queue is over.
    //
    // The question is not waiting for a thread any more, so it is not part of
    // the length of the queue from here on.
    func start(at dispatchedAt: Date) {
        lock.lock()
        defer { lock.unlock() }
        let waited = Date().timeIntervalSince(dispatchedAt)
        waits.append(waited)
        if waits.count > limit { waits.removeFirst() }
        if pending > 0 { pending -= 1 }
    }

    // The question is done: the queue is one shorter.
    //
    // A question that never got a thread - one that was refused further down
    // the road - was still waiting for one until now, and it is counted out
    // of the length of the queue here.
    func leave(started: Bool = true) {
        lock.lock()
        defer { lock.unlock() }
        waiting -= 1
        if !started, pending > 0 { pending -= 1 }
    }

    // The book is emptied. The tests need a gate that is empty.
    func reset() {
        lock.lock()
        waiting = 0
        deepest = 0
        entered = 0
        refused = 0
        pending = 0
        deepestPending = 0
        waits.removeAll()
        lock.unlock()
    }

    // What the queue was.
    //
    // The number that matters is the deepest one: that is how many questions
    // were waiting at the same time, and the wait of a question grows with it.
    // The length of the queue itself is a number of its own, and it is said
    // apart: the questions that are being worked on are in the queue of the
    // provider, but they are not waiting in it.
    func summary() -> String {
        lock.lock()
        defer { lock.unlock() }
        var out = "\(entered) question(s) went in"
        if waiting > 0 {
            out += ", \(waiting) of them are still in it"
        }
        out += ", \(deepest) were in it at the same time at the most"
        out += ", \(deepestPending) were waiting for a thread at the same time at the most"
        if refused > 0 {
            out += ", \(refused) were refused because the queue was full"
        }
        if !waits.isEmpty {
            out += ", they waited \(DNSQueuePercent.middle(of: waits)) ms in the middle"
            out += ", \(DNSQueuePercent.atNinety(of: waits)) ms at the 90th"
            out += ", \(DNSQueuePercent.most(of: waits)) ms at the most"
        }
        return out
    }
}

// The percentiles of a list of times, in milliseconds.
//
// The middle is the one in the middle of the list, the ninetieth is the one
// that nine questions out of ten did not wait longer than, and the most is the
// one that waited the longest.
//
// The list is sorted, so the numbers do not depend on the order the questions
// came in.
enum DNSQueuePercent {
    static func middle(of times: [Double]) -> Int {
        return at(0.5, of: times)
    }

    static func atNinety(of times: [Double]) -> Int {
        return at(0.9, of: times)
    }

    static func most(of times: [Double]) -> Int {
        return at(1.0, of: times)
    }

    // The value at that part of the list.
    //
    // The nearest rank is used: the ninetieth of a hundred is the ninetieth
    // of the sorted list, and a list of one is its own ninetieth.
    private static func at(_ part: Double, of times: [Double]) -> Int {
        guard !times.isEmpty else { return 0 }
        let sorted = times.sorted()
        let rank = Int((part * Double(sorted.count)).rounded(.up)) - 1
        let index = min(max(rank, 0), sorted.count - 1)
        let milliseconds = sorted[index] * 1000
        return Int(milliseconds.rounded())
    }
}
