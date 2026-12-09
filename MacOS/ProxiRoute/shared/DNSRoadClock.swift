import Foundation
#if canImport(Darwin)
import Darwin
#endif

// The clock of the roads.
//
// One clock for everything that is measured about the roads of the dns: the
// moment the two roads are dark together, every answer that comes in, and
// the moment the machine answers the program itself.
//
// Why a clock of its own:
//
//   - the line of the log says when it was written, not when the thing
//     happened: the two are a hair apart, and under load they are a little
//     more than that apart
//   - the log of the system may leave a line out
//   - so the difference between two moments of the same clock is the thing
//     that is measured, and the clock says the difference itself
//
// The clock is the uptime of the machine in microseconds. It is monotonic: it
// does not jump when the clock of the system is set, and every process of the
// machine reads the same one.
//
// Every line carries the number of the line, and the numbers go one after the
// other without a gap. A line that the log left out is a gap in the numbers,
// and a stretch in which nothing was written down is proved to be a stretch
// in which nothing happened by the checkpoints.
//
// Every line carries the session it belongs to as well: the extension is
// started and stopped, and the checkpoints of a window have to come from the
// same run of the extension as the events of the window.
//
// What is written here is never a name and never a byte of a question. The
// log of the extension is read by the app and by the person, and a name in it
// is a name that left the machine.
final class DNSRoadClock {
    // The roads of the dns, and the machine that answers when they are dark.
    enum Road: String {
        // the road of the resolvers that speak tls, from here
        case tls
        // the road of the other side of the world, through the relay
        case remote
        // the resolver of the machine itself, in plain text
        case machine
    }

    // The one clock of the whole thing.
    //
    // The uptime of the machine is read in microseconds: it is monotonic, it
    // is the same in every process of the machine, and it is not the clock of
    // the wall, which can be set while the machine is running.
    //
    // It is read with clock_gettime(CLOCK_UPTIME_RAW), and that is the very
    // clock that the client of the measurement reads with: the two are one
    // clock and not two clocks that look alike.
    //
    // The clock that cannot be read is not a clock of zero: it is no clock,
    // and the lines that are written without a moment say so, so that a
    // window that holds one of them is refused instead of counted.
    static func now() -> UInt64? {
        clockLock.lock()
        let read = clockReading
        clockLock.unlock()
        if let read = read {
            return read()
        }
        var moment = timespec()
        guard clock_gettime(CLOCK_UPTIME_RAW, &moment) == 0 else { return nil }
        return UInt64(moment.tv_sec) * microsecondsInASecond
            + UInt64(moment.tv_nsec) / nanosecondsInAMicrosecond
    }

    // The clock of the machine, and the reading of it for a test that needs
    // a clock of its own.
    //
    // The clock is read by every process of the machine, and a test cannot
    // say what it reads: two runs that begin in the same microsecond have
    // to be told apart, and that cannot be arranged with the clock of the
    // machine.
    private static let clockLock = NSLock()
    private static var clockReading: (() -> UInt64?)?

    static func setClockForTheTest(_ read: (() -> UInt64?)?) {
        clockLock.lock()
        clockReading = read
        clockLock.unlock()
    }

    // The units of the clock are written down here and not made up where
    // they are used: a number that is built out of another one is a number
    // that two places can disagree about.
    private static let microsecondsInASecond: UInt64 = 1_000_000
    private static let nanosecondsInAMicrosecond: UInt64 = 1000

    static let shared = DNSRoadClock()

    // Where the lines go.
    //
    // The extension sets it, and the app does not: the app has roads of its
    // own and its own log. The clock is in the sources of both of them
    // because both of them walk the road that speaks tls, and the answer that
    // comes in has to be seen by the same clock in either of them.
    private static let writerLock = NSLock()
    private static var writer: ((String) -> Void)?

    static func setWriter(_ write: ((String) -> Void)?) {
        writerLock.lock()
        writer = write
        writerLock.unlock()
    }

    private static func write(_ line: String) {
        writerLock.lock()
        let write = writer
        writerLock.unlock()
        write?(line)
    }

    private let lock = NSLock()
    // The session the lines belong to.
    //
    // It is the uptime of the machine when the run began, so that two runs
    // of the provider never have the same one. The provider is started and
    // stopped, and a line of a run that is over must not be counted in the
    // run that came after it.
    //
    // It is a name of its own and not a moment and not a number: it is
    // made of the name of a run that nobody else has, so that two runs of
    // the provider never have the same one, not even in two processes of the
    // machine that began in the same second, and the lines of two runs are
    // never read as the lines of one run.
    private var session: String = ""
    // The token of the run.
    //
    // It is the token that the callbacks of the run carry, and it is a
    // number of its own and not a moment: two runs that begin in the same
    // microsecond have to be told apart, or the work of the run that is over
    // would be taken for the work of the run that came after it.
    private var token: UInt64 = 0
    // The number of the last run of this process.
    private static var runCount: UInt64 = 0
    // The number of the last event.
    private var sequence = 0
    // The number of the last checkpoint.
    private var checkpoints = 0
    // Whether a stretch of darkness is open.
    private var segmentOpen = false
    // Whether the run has seen the roads not both dark.
    //
    // A run that begins with the two roads already dark cannot say when they
    // became dark together: they may have been dark before the run began.
    // The moment of that stretch is written down, and it says that the moment
    // is not known.
    private var seenLight = false
    // The answers that came in since the stretch of darkness opened.
    private var answersInSegment = 0
    private var countTLS = 0
    private var countRemote = 0
    private var countMachine = 0
    private var countMachineOK = 0
    private var countUnverified = 0
    // Whether the clock could be read when the run began.
    //
    // A run that began while the clock was broken cannot be read: the
    // moment the run began is not known, and every line of it says so.
    private var clockAtStart = true
    // The writes of the machine that are waiting for their result, and the
    // session they belong to.
    private var writes: [String: String] = [:]

    // A run of the provider begins.
    //
    // The numbers of the clock start again, and the session of the run is
    // said in every line from now on. The numbers of a run are the numbers
    // of that run: a line of a run that is over is not counted in the run
    // that came after it.
    func beginSession() {
        // The beginning of a run is in the same order as the looks of the
        // state of the roads: a look that comes in between the end of a run
        // and the beginning of the next one belongs to neither of them.
        serialize {
        lock.lock()
        // The token of the run is a number of its own: two runs of the
        // provider have to be told apart even when they begin in the same
        // microsecond.
        DNSRoadClock.runCount += 1
        let run = DNSRoadClock.runCount
        token = run
        // The session of the lines is a name of its own: two runs that
        // begin in the same microsecond have the same moment, and the
        // moment is not what tells the runs apart.
        let moment = DNSRoadClock.now()
        clockAtStart = moment != nil
        session = UUID().uuidString
        sequence = 0
        checkpoints = 0
        countTLS = 0
        countRemote = 0
        countMachine = 0
        countMachineOK = 0
        countUnverified = 0
        writes.removeAll()
        // The stretch of darkness of the run that is over is not the stretch
        // of this one: the roads may be dark already, and the moment they
        // became dark together is not known.
        segmentOpen = false
        seenLight = false
        lock.unlock()
        }
    }

    // The one order in which the state of the roads is looked at.
    //
    // The state of a road is looked at before a change of it and after it,
    // and the two looks have to be one thing. A change that comes in between
    // them would put the look before one change together with the look after
    // another one, and the stretch of darkness would start or end at a moment
    // in which nothing happened.
    //
    // So the look before, the change and the look after are one order, and
    // every road of the dns takes that order.
    private let serialLock = NSLock()

    func serialize(_ body: () -> Void) {
        serialLock.lock()
        body()
        serialLock.unlock()
    }

    // The number of the next line and the moment of it, taken together.
    //
    // It is called under the lock, so that the order of the numbers and the
    // order of the moments are the same order: two events that happen at the
    // same time must not be able to swap their places.
    private func takeNumberAndMoment() -> (Int, UInt64) {
        sequence += 1
        return (sequence, DNSRoadClock.now() ?? 0)
    }

    // A line without a moment is a line that says that the moment could not
    // be read: the reader of the log has to know that the moment is not
    // there, and not that it is the beginning of the machine.
    //
    // A line of a run that began while the clock was broken says that too:
    // the moment the run began is not known, and the run cannot be read even
    // when the clock comes back afterwards.
    private func line(_ kind: String, _ number: Int, _ stamp: UInt64, _ extra: String) -> String {
        "DNS clock: s=\(session) kind=\(kind) seq=\(number) t=\(stamp) "
            + (stamp == 0 ? "clock=failed " : "")
            + (clockAtStart ? "" : "start=failed ")
            + extra
    }

    // The line is written while the lock is held.
    //
    // The order of the numbers of the lines and the order of the lines
    // themselves have to be the same order: two threads that write at the
    // same time must not be able to put their lines in the wrong order.
    private func writeNow(_ text: String) {
        DNSRoadClock.write(text)
    }

    // The state of the two roads was looked at.
    //
    // The observer says what the two roads are believed to be at this moment,
    // and the clock says what that means: the moment the two of them are dark
    // together, and the moment that is over.
    //
    // It is said before a change of the state and after it, so that a belief
    // that ended by itself is seen. The memory of a road is over after ten
    // seconds, and a road that fails again after that opens a new stretch of
    // darkness - even when no question came in between, and even when the
    // next question reads "both are dark" as if nothing had happened.
    func observe(tlsDark: Bool, remoteDark: Bool, token: UInt64? = nil) {
        let both = tlsDark && remoteDark
        lock.lock()
        // The look belongs to a run.  A look of a run that is over is not
        // written down in the run that came after it: a road that was found
        // dark by a task of the old run must not open a stretch of darkness
        // in the new one.
        if let token, token != self.token {
            lock.unlock()
            return
        }
        // There is no run: the lines of a run that is over are not written
        // down, and a look that comes after the run is over is not written
        // down either.
        if session.isEmpty {
            lock.unlock()
            return
        }
        if segmentOpen && !both {
            // the stretch of darkness is over
            segmentOpen = false
            seenLight = true
            let answered = answersInSegment > 0
            let (number, stamp) = takeNumberAndMoment()
            writeNow(line("light", number, stamp,
                          "why=\(answered ? "answered" : "belief-ended")"))
            lock.unlock()
            return
        }
        if !segmentOpen && both {
            segmentOpen = true
            answersInSegment = 0
            let known = seenLight
            seenLight = false
            let (number, stamp) = takeNumberAndMoment()
            writeNow(line("dark", number, stamp,
                          "tls=\(tlsDark ? 1 : 0) remote=\(remoteDark ? 1 : 0)"
                          + " known=\(known ? 1 : 0)"))
            lock.unlock()
            return
        }
        if !both { seenLight = true }
        lock.unlock()
    }

    // An answer came in on one of the roads.
    //
    // verified says whether the answer was checked against the question it
    // answers: the flags of the message, its number and the question that is
    // in it are what say so. A message that cannot be checked is not the
    // answer of the question.
    //
    // A message that could not be checked is written down as well. It is not
    // an answer and it is not the absence of an answer either: the road said
    // something, and a window in which something was said cannot be used to
    // say that the road was quiet.
    func noteAnswer(road: Road, verified: Bool, probe: Bool = false, why: String = "",
                    token: UInt64? = nil) {
        lock.lock()
        // An answer of a run that is over is not written down in the run
        // that is going on: the question it belongs to was asked in the run
        // that is over.
        if let token, token != self.token {
            lock.unlock()
            return
        }
        if verified {
            switch road {
            case .tls: countTLS += 1
            case .remote: countRemote += 1
            case .machine: break
            }
            if segmentOpen { answersInSegment += 1 }
        } else {
            countUnverified += 1
        }
        let (number, stamp) = takeNumberAndMoment()
        let tail = why.isEmpty ? "" : " why=\(why)"
        writeNow(line("answer", number, stamp,
            "road=\(road.rawValue) verified=\(verified ? 1 : 0) probe=\(probe ? 1 : 0)\(tail)"))
        lock.unlock()
    }

    // The clock of the grace started.
    //
    // It is a moment of its own, and it is not the moment the two roads are
    // dark together: the grace is counted from the first failure after the
    // last answer, and that failure may be the failure of one road only. The
    // two are written down apart, because they are two different things.
    func noteGraceStarted() {
        lock.lock()
        let (number, stamp) = takeNumberAndMoment()
        writeNow(line("grace", number, stamp, ""))
        lock.unlock()
    }

    // The machine is asked.
    //
    // The entry says where the machine was asked from: the two places that
    // wait for the grace, and the two places that do not wait for it. A
    // window in which the machine was asked without the grace is a window in
    // which the three seconds were not waited for, and it cannot be used to
    // say how long the three seconds are.
    func noteMachineAsked(entry: String, qid: UInt16?, key: String) {
        lock.lock()
        let (number, stamp) = takeNumberAndMoment()
        writeNow(line("ask-machine", number, stamp,
                      "entry=\(entry) qid=\(DNSRoadClock.hex(qid)) q=\(key)"))
        lock.unlock()
    }

    // The answer of the machine was given to the program.
    //
    // It is written down before the answer is written, and the number that
    // comes back is the number of the line: the result of the write is said
    // out loud with the same number. A write that failed is not an answer of
    // the machine, and it is said so.
    @discardableResult
    func noteMachineSubmitted(entry: String, cached: Bool, qid: UInt16?, key: String) -> String {
        lock.lock()
        countMachine += 1
        let (number, stamp) = takeNumberAndMoment()
        // The token carries the session of the write, so that the result of
        // a write of a run that is over cannot be counted in the run that
        // came after it - even when the numbers of the two runs are the same.
        let token = "\(session)-\(number)"
        writes[token] = session
        writeNow(line("answer-machine", number, stamp,
                      "entry=\(entry) cached=\(cached ? 1 : 0)"
                      + " qid=\(DNSRoadClock.hex(qid)) q=\(key) token=\(token)"))
        lock.unlock()
        return token
    }

    // The result of the write of the answer of the machine.
    func noteMachineResult(_ token: String, ok: Bool) {
        lock.lock()
        // The result of a write of another session is not written down here:
        // the run it belongs to is over, and the run that is going on must
        // not carry its lines.
        guard writes[token] == session else {
            lock.unlock()
            return
        }
        writes.removeValue(forKey: token)
        if ok { countMachineOK += 1 }
        let (number, stamp) = takeNumberAndMoment()
        writeNow(line("answer-machine-result", number, stamp,
                      "token=\(token) ok=\(ok ? 1 : 0)"))
        lock.unlock()
    }

    // The checkpoint: the numbers of the clock at this moment.
    //
    // It is written every few seconds whatever happens, so that a stretch in
    // which nothing was written down is a stretch in which nothing happened:
    // the numbers of the counters say so, and the number of the last event
    // says that no line was left out between the checkpoints.
    //
    // The snapshot is taken under the same lock as the numbers of the events,
    // so it can never hold a count of an event whose number was not given out
    // yet.
    func checkpoint(for token: UInt64? = nil) {
        lock.lock()
        // The checkpoint of a run that is over is not the checkpoint of the
        // run that came after it.
        if let token, token != self.token {
            lock.unlock()
            return
        }
        checkpoints += 1
        let number = checkpoints
        let last = sequence
        let tls = countTLS
        let remote = countRemote
        let machine = countMachine
        let ok = countMachineOK
        let unverified = countUnverified
        let dark = segmentOpen
        let stamp = DNSRoadClock.now() ?? 0
        writeNow("DNS clock: s=\(session) kind=checkpoint c=\(number)"
            + " last=\(last) t=\(stamp) tls=\(tls) remote=\(remote) machine=\(machine)"
            + " ok=\(ok) unverified=\(unverified) dark=\(dark ? 1 : 0)"
            + (stamp == 0 ? " clock=failed" : "")
            + (clockAtStart ? "" : " start=failed"))
        lock.unlock()
    }

    // Whether a message is the answer of a question.
    //
    // The number of the message, the flags of it and the question that is in
    // it are what say so. The same number is not enough: a message with the
    // number of the question and another question in it belongs to another
    // question.
    //
    // A message that cannot be read is not the answer of the question: it is
    // a message that came in, and the window it is in cannot be used.
    static func isTheAnswer(of question: Data, _ message: Data) -> Bool {
        // The number of the message has to be the number of the question.
        guard let asked = DNSParser.id(of: question),
              let given = DNSParser.id(of: message),
              asked == given else { return false }
        // The flags of the message have to say that it is an answer.
        guard DNSParser.isAResponse(message) else { return false }
        // Both of them have to carry one whole question: a message that
        // carries two questions, or a question that was cut in half, cannot
        // be checked against the question that was asked.
        guard let askedQuestion = questionBytes(of: question),
              let givenQuestion = questionBytes(of: message) else { return false }
        guard askedQuestion.count == givenQuestion.count else { return false }
        // The name is compared without the case, the type and the class with
        // it: the name of a dns question does not care about the case, and
        // the type and the class do.
        let askedName = lowercased(Array(askedQuestion[0..<(askedQuestion.count - 4)]))
        let givenName = lowercased(Array(givenQuestion[0..<(givenQuestion.count - 4)]))
        guard askedName == givenName else { return false }
        return Array(askedQuestion[(askedQuestion.count - 4)...])
            == Array(givenQuestion[(givenQuestion.count - 4)...])
    }

    // The question of a message: the name, the type and the class.
    //
    // The message has to carry exactly one question, and the question has to
    // be whole: a name that is cut in half, or a question without its type
    // and its class, is no question that can be checked.
    private static func questionBytes(of message: Data) -> [UInt8]? {
        let b = [UInt8](message)
        guard b.count >= 12 else { return nil }
        guard Int(b[4]) << 8 | Int(b[5]) == 1 else { return nil }
        let start = 12
        var i = start
        while i < b.count {
            let length = Int(b[i])
            if length == 0 { i += 1; break }
            // a name that points at another one is not a name of a question
            // that can be compared here
            if length & 0xC0 != 0 { return nil }
            i += 1 + length
        }
        guard i <= b.count, i + 4 <= b.count else { return nil }
        return Array(b[start..<(i + 4)])
    }

    private static func lowercased(_ bytes: [UInt8]) -> [UInt8] {
        bytes.map { byte in
            (byte >= 65 && byte <= 90) ? byte + 32 : byte
        }
    }

    // The domain of the question of the measurement.
    //
    // It is under .test, which never resolves, and it is the domain of the
    // questions of the measurement alone.
    static let measurementDomain = "a7.proxiroute.test"

    // The key of a question.
    //
    // It is the token of a question of the measurement: thirty two letters of
    // the alphabet of the numbers, in front of the domain of the
    // measurement. The client that asked made the token and knows it, and
    // that is how the moment the machine answered is tied to the answer that
    // client got, and not to the answer of another question that was going
    // on at the same time.
    //
    // The number of the question is too small for that: sixteen bits are not
    // enough to tell two questions apart that are going on at the same time.
    //
    // The name of a real question is never written down and never hashed
    // either: a name that is not a question of the measurement has no key, and
    // the key of a question of the measurement is the token itself and not a
    // hash of it.
    static func key(of name: String?) -> String {
        guard let name, !name.isEmpty else { return "-" }
        let lower = name.lowercased()
        guard lower.hasSuffix(".\(measurementDomain)") else { return "-" }
        let label = String(lower.dropLast(measurementDomain.count + 1))
        guard label.count == 32 else { return "-" }
        for ch in label {
            guard ch.isASCII, ch.isHexDigit, !ch.isUppercase else { return "-" }
        }
        return label
    }

    // The run is over.
    //
    // The lines of the run that is over are not written down any more, and a
    // callback of that run cannot write into the run that comes after it.
    func endSession() {
        // The end of a run is in the same order as the beginning of one.
        serialize {
        lock.lock()
        session = ""
        token = 0
        writes.removeAll()
        lock.unlock()
        }
    }

    // The session of the run that is going on.
    //
    // A callback that was made in an earlier run carries the session of that
    // run, and it must not write into the run that came after it.
    func sessionToken() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        return token
    }

    func isCurrent(_ token: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return self.token == token
    }

    // The number of a question, as it is written down.
    //
    // It is the number of the dns message, and it says nothing about the name
    // of the question. It is what the client that asked can check against
    // the answer it got, so that the moment the machine answered is the
    // moment of that answer and not the moment of another one.
    static func hex(_ id: UInt16?) -> String {
        guard let id else { return "-" }
        return String(format: "%04x", id)
    }
}
