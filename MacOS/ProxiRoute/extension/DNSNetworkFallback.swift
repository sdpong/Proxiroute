import Foundation

// The answer of the machine itself, for the time when the road of the other
// side of the world is dark.
//
// The provider is asked a question by a program of the machine, and it is the
// provider that answers. When the road to the other side of the world is
// dark there is no answer to give, and the program is left without a name.
//
// The fallback of the provider is the answer of the machine itself: the
// question goes out in plain text to a resolver that the policy names, and
// the answer comes back to the program. It is the fallback of the extension
// itself: the app is not asked, and the extension does not wait for the app
// to ask.
//
// It is off by default, and it stays off until the user turns it on. A name
// that leaves the machine in plain text is the one thing this way out exists
// to prevent, and only the user may decide that it is worth it.
enum DNSNetworkFallback {

    // A resolver the answer of the machine may come from.
    struct Target: Equatable {
        let host: String
        let port: UInt16
    }

    // The resolvers the policy names, in the order it names them.
    //
    // A resolver without a port is asked on port 53. One that is not a host
    // is left out, and so is one that would be this program itself: while the
    // entry of the dns proxy is on, the provider is the resolver of the
    // machine, and a question that goes to it comes back to this program and
    // is asked again.
    static func targets(resolvers: [String]) -> [Target] {
        var out: [Target] = []
        for text in resolvers {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            var host = trimmed
            var port: UInt16 = 53
            if let colon = trimmed.lastIndex(of: ":"), trimmed.filter({ $0 == ":" }).count == 1 {
                let tail = trimmed[trimmed.index(after: colon)...]
                // a port that is not a port makes the whole entry a mistake:
                // it is left out, and not taken for a host with a colon in it
                guard let parsed = UInt16(tail), parsed > 0 else { continue }
                host = String(trimmed[trimmed.startIndex..<colon])
                port = parsed
            }
            host = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty else { continue }
            // a host that is not a host at all: it would not be asked, and the
            // question would be lost
            guard host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == ":" || $0 == "_" }) else { continue }
            guard !isThisProgramItself(host: host, port: port) else { continue }
            out.append(Target(host: host, port: port))
        }
        return out
    }

    // The address that is this program itself.
    //
    // The provider is the resolver of the machine while the entry is on, and
    // a question that goes to it is a question that comes back here.
    //
    // Every way of saying the loopback is here, and not only 127.0.0.1: the
    // machine has more than one way of writing it, and a question that goes
    // out to any of them comes straight back.
    static func isThisProgramItself(host: String, port: UInt16) -> Bool {
        guard port == 53 else { return false }
        let name = host.lowercased()
        if name == "localhost" || name == "localhost.localdomain" { return true }
        if name == "::1" || name == "0:0:0:0:0:0:0:1" || name == "[::1]" { return true }
        // the whole of 127.0.0.0/8 is the loopback of the machine
        if name.hasPrefix("127.") {
            let parts = name.split(separator: ".")
            if parts.count == 4, parts.dropFirst().allSatisfy({ UInt8($0) != nil }) { return true }
        }
        return false
    }

    // The number the question of the resolver of the machine goes out with.
    //
    // It is not the number the program asked with: the question that goes out
    // is a question of this program's own, and the answer of the resolver has
    // to carry this number, so that it can be told apart from the answer of
    // somebody else that arrives at the same time.
    static func newID(clientID: UInt16) -> UInt16 {
        let candidate = clientID &+ 0x4000
        if candidate != clientID { return candidate }
        return clientID &+ 1
    }

    // The answer of the resolver of the machine, with the number of the
    // question of the program back on it.
    //
    // Three things have to be said of the message that came back, and all of
    // them have to be said of it:
    //
    //   - it carries the number of the question that went out, or it is the
    //     answer of another question and is thrown away;
    //   - it says that it is a response, or it is a question and not an
    //     answer;
    //   - it carries the same question that went out, or it is the answer of
    //     another name that happens to carry the same number.
    //
    // The number and the bit of the response are not enough: a resolver that
    // answers the wrong name with the right number is a resolver that is not
    // answering this question.
    static func accepts(answer: Data, ourID: UInt16, clientID: UInt16, question: Data) -> Data? {
        guard let id = DNSParser.id(of: answer), id == ourID else { return nil }
        guard DNSParser.isAResponse(answer) else { return nil }
        guard sameQuestion(answer, question: question) else { return nil }
        return DNSParser.setID(answer, to: clientID)
    }

    // Whether the question that came back in the answer is the question that
    // went out.
    //
    // The header is not compared: the flags of an answer are not the flags of
    // a question, and the number of the answer is the number of this
    // program's own question. The question itself is compared, name and type.
    static func sameQuestion(_ answer: Data, question: Data) -> Bool {
        guard let asked = DNSParser.query(from: answer) else { return false }
        let a = [UInt8](asked)
        let q = [UInt8](question)
        guard a.count > 12, q.count >= a.count else { return false }
        return Array(a[12...]) == Array(q[12..<a.count])
    }

    // What the answer of the machine was asked under.
    //
    // An answer that was given while the user had asked for it is not given
    // after the user has taken it back: the mark of the policy is on the
    // answer, and the answer is only used when the mark is the same one.
    static func fingerprint(askTheNetwork: Bool, resolvers: [String]) -> String {
        return (askTheNetwork ? "on" : "off") + "|" + resolvers.joined(separator: ",")
    }

    // One answer, and only one.
    //
    // The answer of a resolver can come at any moment: the timeout ends the
    // wait, and the answer may still arrive after it. The waiting is done
    // once and only once, and the late answer is thrown away.
    final class OneShot {
        private let lock = NSLock()
        private var taken = false

        // Whether this one is the one that is used. True exactly once.
        func take() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if taken { return false }
            taken = true
            return true
        }

        // Whether it has been taken already.
        var isTaken: Bool {
            lock.lock()
            defer { lock.unlock() }
            return taken
        }
    }

    // What is remembered about the road of the other side of the world.
    //
    // A road that did not answer a moment ago is dark a moment later as well,
    // and the question does not have to wait for it to be found dark again:
    // the answer of the machine comes first, and the road is only asked when
    // the machine does not answer either.
    final class Memory {
        private let lock = NSLock()
        private var lastFailure: TimeInterval?
        private let seconds: TimeInterval

        init(rememberSeconds: TimeInterval = 10) {
            self.seconds = rememberSeconds
        }

        // The road did not answer.
        func noteFailure(now: TimeInterval = Date().timeIntervalSince1970) {
            lock.lock(); lastFailure = now; lock.unlock()
        }

        // The road answered: it is not dark.
        func noteSuccess() {
            lock.lock(); lastFailure = nil; lock.unlock()
        }

        // Whether the road is believed to be dark right now.
        func isDark(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard let last = lastFailure else { return false }
            return now - last <= seconds
        }
    }

    // The answers of the machine itself, for a short while.
    //
    // They are not kept in the cache of the provider: that one is the cache of
    // the roads of the other side of the world, and an answer that came from
    // this machine does not belong in it. It is kept here instead, with the
    // mark of the policy on it, and it is only given out while the mark is the
    // same one: the user who turns the fallback off does not get the answers
    // of the machine back.
    final class Cache {
        static let shared = Cache()

        // How long an answer of the machine is kept.
        static let ttl: TimeInterval = 30
        // How many are kept at the same time.
        static let limit = 64

        private struct Entry {
            let answer: Data
            let fingerprint: String
            let expires: TimeInterval
        }

        private let lock = NSLock()
        private var entries: [String: Entry] = [:]

        func remember(_ answer: Data, for key: String, fingerprint: String,
                      now: TimeInterval = Date().timeIntervalSince1970) {
            lock.lock()
            defer { lock.unlock() }
            if entries.count >= Cache.limit,
               let oldest = entries.min(by: { $0.value.expires < $1.value.expires })?.key {
                entries.removeValue(forKey: oldest)
            }
            entries[key] = Entry(answer: answer, fingerprint: fingerprint, expires: now + Cache.ttl)
        }

        // The answer of the machine, if it was given under the same policy.
        func answer(for key: String, fingerprint: String,
                    now: TimeInterval = Date().timeIntervalSince1970) -> Data? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = entries[key] else { return nil }
            guard entry.expires > now else {
                entries.removeValue(forKey: key)
                return nil
            }
            guard entry.fingerprint == fingerprint else { return nil }
            return entry.answer
        }

        // Everything is forgotten: the policy changed, or the machine woke up.
        func clear() {
            lock.lock()
            entries.removeAll()
            lock.unlock()
        }
    }
}
