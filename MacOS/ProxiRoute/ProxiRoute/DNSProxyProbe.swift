import Foundation
import Darwin

// Asks whether the dns proxy of this app is really answering the dns of this
// machine.
//
// The system decides when the dns proxy is called. It has been seen that after
// a new version of the extension is put in place, the system keeps the
// configuration and never calls the provider at all: the entry is there, the
// provider is installed, and nobody told it to begin. The queries of the
// machine then go past it, the names of the network are not known, and no
// window says anything about it.
//
// The shared container cannot be used to ask: the extension runs as root and
// keeps its container in the home of root, and the app keeps its own in the
// home of the person. The two are two different places.
//
// So the app asks the proxy itself.
//
// How: it sends something that is not a name. This dns proxy refuses a thing
// that is not a name at once, and the answer it makes carries no record at
// all. The resolver of the machine answers the same question with FORMERR, or
// with "no such name" and the record of the zone that says so. One of those
// two has something in it, and this one has nothing at all. That difference is
// the mark of who answered.
enum DNSProxyProbe {
    // The name that is not a name. A resolver never asks anybody about it.
    //
    // It is a new name every time.
    //
    // The resolver of the machine keeps the answers it has, and a name that is
    // asked again is answered from that memory: the road is not asked at all,
    // and the answer says nothing about the road. The name that was asked
    // before this round was one name for days - "alive?probe.proxiroute" -
    // and there was no way to tell an answer that came now from an answer
    // that was remembered. It is a new name every time now.
    //
    // The "?" is what makes it a thing that is not a name. This dns proxy
    // refuses a thing that is not a name at once, and the answer it makes
    // carries no record at all - that refusal is the mark of the provider of
    // this app.
    static func probeName(now: Date = Date(), serial: Int = nextSerial()) -> String {
        return OwnQuestions.probeName(epoch: Int(now.timeIntervalSince1970), serial: serial)
    }

    // How many steps the wait between two questions of the try has.
    //
    // Fifteen steps of a second: the wait used to be one sleep of fifteen
    // seconds, and the road of the extension was measured to wake up in two
    // and a half seconds. The window was many times longer than the thing it
    // was waiting for.
    static let waitSteps = 15

    // Is the dns proxy answering the dns of this machine?
    //
    // The question is a name that is not a name, and it is a new one every
    // time. The answer that counts is the one that says "no such name" and
    // has nothing in it - that is the refusal this dns proxy makes of a
    // thing that is not a name.
    //
    // It was measured on this machine on the twenty fifth of November 2026
    // that the router of the network does not answer the very same question
    // in the very same way: it answers a name that is not a name with "no
    // such name" and the record of the zone in it, in nine to seventeen
    // milliseconds, and the provider answers it with nothing in it, in no
    // time at all.
    //
    // The two were once thought to be the same because the provider takes
    // every packet that goes to port 53 while it is in use - the ones that
    // were aimed at the router of the network and at the resolvers of the
    // other side of the world as well. A question that was aimed at another
    // address was answered by the provider all the same, and the two answers
    // were one answer.
    //
    // And for a name under .test the router answers clean as well, so the
    // question has to be a thing that is not a name: the "?" is what makes
    // it one.
    static func isAnswering(timeout: TimeInterval = 2,
                             ask: (TimeInterval, String) -> [UInt8]? = { DNSProxyProbe.ask(timeout: $0, name: $1) }) -> Bool {
        guard let answer = ask(timeout, probeName()) else { return false }
        return isOurAnswer(answer)
    }

    // What the probe of the provider found.
    //
    // The three are not the same, and the difference is the whole point of
    // this round.
    //
    // While the entry of the dns proxy is off, the system does not call the
    // provider: the questions of the machine go to the resolver of the
    // network, and the refusal of the provider does not come - not because
    // the provider is gone, but because the provider is not called. So the
    // answer of the probe says something about the provider only while the
    // entry is on, and the silence of the provider while the entry is off is
    // not a silence: it is what the provider does by definition.
    //
    // The three are kept apart so that the silence cannot be counted by
    // accident: the app has to be able to say "the provider was not asked"
    // as a thing of its own.
    enum Finding: Equatable {
        // The provider answered: it is on the road of the machine.
        case theProviderAnswers
        // The provider did not answer, and it was on the road of the machine.
        case theProviderIsSilent
        // The provider was not asked: the entry of the dns proxy is off, and
        // the system does not call the provider then.
        case theProviderWasNotAsked
    }

    // Asks the provider of the dns proxy whether it is answering.
    //
    // The question is asked only while the entry of the dns proxy is on.
    //
    // While the entry is off, the system does not call the provider, and the
    // answer of 127.0.0.1:53 is the answer of the resolver of the network.
    // The question is not asked then: it would be a question about the
    // resolver of the network, and its silence would say nothing about the
    // provider of this app.
    //
    // It was measured on this machine that the system keeps the whole
    // configuration of the dns proxy and stops calling the provider after a
    // new version of the extension is put in place - the twenty fifth of
    // November 2026. That is the fault the question of the provider is
    // there for, and it can only be asked while the entry is on.
    //
    // entryIsOn: is the entry of the dns proxy on? The app knows it and the
    // probe does not: the app is the one that writes the entry.
    //
    // ask: the question itself. It is given by the caller, so that the
    // tests can say what the answer is without a machine.
    static func findOut(entryIsOn: Bool, ask: () -> Bool) -> Finding {
        guard entryIsOn else { return .theProviderWasNotAsked }
        return ask() ? .theProviderAnswers : .theProviderIsSilent
    }

    // The name that is asked about when the app wants to know whether the way
    // out of this machine is open.
    //
    // It is a new name every time.
    //
    // The resolver of the machine keeps the answers it has, and a name that is
    // asked again is answered from that memory: the road is not asked at all,
    // and the answer says nothing about the road. That was seen on this
    // machine on the 22nd of November 2026 - the question about a name that
    // had been asked before did not reach the extension a second time. A name
    // that is new every time goes out every time, and what comes back says
    // something about the road.
    //
    // It lives under the .test domain, which is reserved for this and never
    // resolves (RFC 6761), so that the name cannot be anybody's.
    static func roadName(now: Date = Date(), serial: Int = nextSerial()) -> String {
        return OwnQuestions.roadName(epoch: Int(now.timeIntervalSince1970), serial: serial)
    }

    // The number that makes the name of the road different every time.
    private static let serialLock = NSLock()
    private static var serialCount = 0
    private static func nextSerial() -> Int {
        serialLock.lock()
        defer { serialLock.unlock() }
        serialCount += 1
        return serialCount
    }

    // Is the machine in the dark?
    //
    // The question is asked of the resolver of the machine, which is the dns
    // proxy of this app while the proxy is on. The name is one that is not
    // there, so that the answer says only whether somebody answered at all:
    // "no such name" means the road answered, and the failure means that
    // nobody answered and the machine has no name for anything.
    //
    // The wait is long enough for the whole way out: the road of the resolvers
    // that speak tls is given a second and a tenth, and the road of the other
    // side of the world three seconds. A question that is not answered in
    // that time is dark as well - nobody answered it.
    //
    // It is the verdict of whatCameBackFromTheMachine, and nothing else: the
    // reading of an answer is in one place, so that the app cannot ask the
    // machine one way here and another way there.
    static func isDark(timeout: TimeInterval = 8) -> Bool {
        return whatCameBackFromTheMachine(timeout: timeout).isDark
    }

    // Waits for the dns proxy of this app to be there.
    //
    // The provider starts because the entry of the dns proxy was written, and
    // the system needs a moment to bring it back. The question that is asked
    // is the one that is not a name: this dns proxy refuses a thing that is
    // not a name at once, and the answer it makes carries no record at all -
    // that refusal is the mark of the provider of this app.
    //
    // The wait is given up after a while: a provider that does not come back
    // is a provider that is not there, and the machine is in the dark either
    // way. It was measured to take twenty two seconds on this machine on the
    // twenty second of November 2026, and the wait is given up after thirty.
    static func waitForTheProvider(timeout: TimeInterval = 30,
                                    sleepOneStep: () -> Void = { Thread.sleep(forTimeInterval: 1) },
                                    isAnswering: () -> Bool = { DNSProxyProbe.isAnswering() }) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isAnswering() { return true }
            sleepOneStep()
        }
        return false
    }

    // Is the machine in the dark, and is it only asked after the dns proxy of
    // this app has answered?
    //
    // The entry of the dns proxy is written back before the road is tried, and
    // the system needs a moment to bring the provider back: the write itself
    // took eight and a half seconds on this machine on the 22nd of November
    // 2026. A question that is asked before the provider is back is a question
    // that nobody answers, and the trial would say that the road is closed when
    // it is open. That is what happened on this machine: four tries in a row
    // failed and the machine stayed in the dark, and the entry of the dns proxy
    // was a door that could be shut but not opened.
    //
    // So the proxy is waited for first. The question it refuses itself says
    // that it is there, and only then the road is asked.
    //
    // The wait is given up after a while: a proxy that does not come back is a
    // proxy that is not there, and the machine stays in the dark - which is the
    // same place it was before the try.
    //
    // Asks the machine whether it can get an answer for a name, and says how
    // many dark answers came in a row.
    //
    // The number of dark answers in a row.
    //
    // One dark answer is not enough. The whole program believes that a road
    // that is closed for a moment is not closed - the hold itself waits for a
    // second dark answer before it turns the dns proxy off - and the try was
    // the one place where a single dark answer sent the machine back into the
    // dark for five more minutes.
    //
    // It was measured on this machine on the 23rd of November 2026: the
    // address of the wi-fi takes about three seconds to come (2.65 s, 3.20 s,
    // 2.65 s), and a question that is asked in that time cannot be answered.
    // The try of 10:41:29 asked once, the question was asked at the moment the
    // wi-fi was coming back, and the machine was back in the dark until the
    // next try five minutes later.
    //
    // The questions are far enough apart. The road that is found closed is
    // remembered for a while - ten seconds - and the questions that come in
    // that time are not asked of it at all. A second question that came before
    // the memory is over would be asked against a road that is believed to be
    // closed, and it would say nothing.
    //
    // The try keeps asking until the road answers or the questions are used
    // up. It was measured on this machine on the 23rd of November 2026: the
    // network was ready three seconds after the wi-fi came back - the tcp
    // port of the resolver opened at once and the tls handshake with it took
    // fifteen milliseconds - and the road of the extension was still closed
    // eighty one seconds later. The try of 11:12:51 gave up twenty eight
    // seconds after it began, and the road came back seventeen seconds later
    // than that.
    //
    // The row of the darks is the row at the end. A road that answered ends
    // the row, and the row that was ended by an answer is a row of nothing:
    // the try of five questions that answered at the fourth is a try that
    // worked, and it is not a try that failed because the first three
    // questions were dark.
    //
    // The wait between the questions is not only a wait.
    //
    // The extension writes down the moment its road opens, and the app reads
    // it back from the unified log: the road of the extension is not the road
    // of the app, and the app cannot see it for itself. So the wait looks at
    // the road between its steps, and it does not sit out the rest of the
    // interval when the road is there.
    //
    // The machine is in the dark while the entry of the dns proxy is on and
    // the road is not there, and the whole point of the try is to end that
    // window as soon as it can be ended. The wait used to be one sleep of
    // fifteen seconds, and the road of the extension was measured to wake up
    // in two and a half seconds on the twenty third of November 2026: the
    // window was many times longer than the thing it was waiting for.
    //
    // The road that is asked about is the one that opened after the last
    // question: a road that opened before it does not make the next question
    // any more likely to be answered, and the try would ask the machine over
    // and over without waiting for anything.
    //
    // roadOpenedAt: when the road of the extension opened the last time, or
    // nil when it has not opened at all.
    //
    // sleepOneStep: one step of the wait. It is given to the tests, so that
    // they do not have to wait fifteen seconds for a thing they are not
    // measuring.
    static func countTheDarks(times: Int = DNSFallbackBook.Book.trialQuestions,
                              timeout: TimeInterval = 30,
                              sleepOneStep: () -> Void = { Thread.sleep(forTimeInterval: 1) },
                              isAnswering: () -> Bool = { DNSProxyProbe.isAnswering() },
                              ask: () -> [UInt8]? = { DNSProxyProbe.ask(timeout: 8, name: roadName()) },
                              roadOpenedAt: () -> Date? = { nil }) -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isAnswering() { break }
            Thread.sleep(forTimeInterval: 1)
        }
        // The number of dark answers in a row. A road that answers ends the
        // row, and the row is the answer of the road.
        var darks = 0
        for index in 0..<times {
            let askedAt = Date()
            if !answerIsDark(ask()) {
                darks = 0
                break
            }
            darks += 1
            if index < times - 1 {
                // The wait is in steps of a second, and the road of the
                // extension is looked at between the steps.
                var left = DNSProxyProbe.waitSteps
                while left > 0 {
                    if theWaitIsCutShort(roadOpenedAt: roadOpenedAt(), lastAskedAt: askedAt) { break }
                    sleepOneStep()
                    left -= 1
                }
            }
        }
        return darks
    }

    // Whether the wait of the try is cut short.
    //
    // The road that is asked about is the one that opened after the last
    // question: a road that opened before it does not make the next question
    // any more likely to be answered, and the try would ask the machine over
    // and over without waiting for anything.
    static func theWaitIsCutShort(roadOpenedAt: Date?, lastAskedAt: Date) -> Bool {
        guard let roadOpenedAt else { return false }
        return roadOpenedAt > lastAskedAt
    }

    // The reading of an answer.
    //
    // Nothing at all is dark: nobody answered. The failure is dark: the
    // question was asked and nobody answered it. Everything else is light:
    // somebody answered, and what it said does not matter - a name that is not
    // there is an answer, and the machine is not in the dark because of it.
    static func answerIsDark(_ answer: [UInt8]?) -> Bool {
        guard let answer else { return true }
        guard answer.count >= 4 else { return true }
        return Int(answer[3] & 0x0F) == 2
    }

    // What came back, and whether the machine is in the dark.
    //
    // The dark has two causes, and they were one thing until this round: the
    // machine is in the dark when nothing came back at all, and it is in the
    // dark when somebody answered and said that it has no answer of its own.
    // The second one was measured on this machine on the twenty eighth of
    // November 2026: the provider of this app answers a name it cannot
    // resolve with the failure (the code is 2), and it says why - "the
    // question was not asked of anyone", or "the road was closed a moment
    // ago" (its own failure cache, which lives five seconds).
    //
    // The four are told apart here:
    //
    //   - nothingCameBack: no answer came back at all. That is a socket that
    //     could not be made, or a question that could not be sent, or a
    //     question that was not answered in time. It does not say that
    //     anybody is there and it does not say that nobody is.
    //   - tooShortToTell: something came back and there is no code in it.
    //     An answer that cannot be read is not an answer.
    //   - somebodySaidItHasNoAnswer: an answer came back and the code in it
    //     says the server failed. Somebody answered, and what it said is that
    //     it has no answer for this name.
    //   - somebodyAnswered: an answer came back and it is not a failure. A
    //     name that is not there is an answer, and the machine is not in the
    //     dark because of it.
    //
    // The verdict of the dark does not change: the first three are dark and
    // the last one is light, which is exactly what answerIsDark says. The
    // books need nothing more than that. What changes is that the app can
    // now say which of them it was, instead of saying "nobody answered" for
    // all of them.
    //
    // The name of a case says what the bytes say and nothing more. The
    // failure does not say that the provider of this app is the one that
    // answered: the question goes to the resolver of the machine, and while
    // the entry of the dns proxy is on that resolver is the provider - but
    // the bytes of the answer do not carry that, and the app does not claim
    // it.
    enum WhatCameBack: Equatable {
        // Nothing came back at all.
        case nothingCameBack
        // Something came back, and there is no code in it.
        case tooShortToTell
        // Somebody answered, and what it said is that it has no answer for
        // this name.
        case somebodySaidItHasNoAnswer
        // Somebody answered, and it was not a failure.
        case somebodyAnswered

        // Is the machine in the dark?
        //
        // The verdict of the old reading, unchanged: a failure is dark and a
        // silence is dark, and everything else is light.
        var isDark: Bool {
            switch self {
            case .nothingCameBack, .tooShortToTell, .somebodySaidItHasNoAnswer: return true
            case .somebodyAnswered: return false
            }
        }

        // The words of it, for the log.
        //
        // The three dark ones are told apart, because they are three
        // different things and only one of them says that somebody answered.
        var theWords: String {
            switch self {
            case .nothingCameBack: return "nothing came back at all"
            case .tooShortToTell: return "what came back was too short to tell"
            case .somebodySaidItHasNoAnswer: return "somebody answered and said that it has no answer"
            case .somebodyAnswered: return "somebody answered"
            }
        }
    }

    // The reading of an answer, with the reason in it.
    //
    // The same verdict as answerIsDark, and the reason besides it.
    static func whatCameBack(_ answer: [UInt8]?) -> WhatCameBack {
        guard let answer else { return .nothingCameBack }
        guard answer.count >= 4 else { return .tooShortToTell }
        if Int(answer[3] & 0x0F) == 2 { return .somebodySaidItHasNoAnswer }
        return .somebodyAnswered
    }

    // The reading of an answer, with the reason in it, asked of the machine.
    //
    // The question is the one of the machine: a name under .test that is new
    // every time. The answer says whether somebody answered, and the reason
    // says whether that somebody said that it has no answer, or whether
    // nothing came back at all.
    static func whatCameBackFromTheMachine(timeout: TimeInterval = 8,
                                           name: String = roadName()) -> WhatCameBack {
        return whatCameBack(ask(timeout: timeout, name: name))
    }

    // Is this answer the one of this dns proxy?
    //
    // It refused a thing that is not a name, and it made the refusal itself:
    // the code says the name does not exist, and there is not one record in
    // the answer, none in the authority part, and nothing else.
    //
    // The resolver of the machine answers the same question with FORMERR, or
    // with "no such name" and the record of the zone that says so. One of
    // those two has something in it, and this one has nothing at all.
    static func isOurAnswer(_ answer: [UInt8]) -> Bool {
        guard answer.count >= 12 else { return false }
        guard answer[2] & 0x80 != 0 else { return false }   // QR: this is an answer
        guard Int(answer[3] & 0x0F) == 3 else { return false } // the name does not exist
        // no record in the answer, none in the authority part, nothing else
        for byte in answer[6..<12] where byte != 0 { return false }
        return true
    }

    // Sends the question to the resolver of this machine and waits for the
    // answer.
    static func ask(timeout: TimeInterval, name: String = probeName()) -> [UInt8]? {
        let query = makeQuery(name: name)
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(53).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }

        var waiting = SocketTimeout.timeValue(timeout)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &waiting, socklen_t(MemoryLayout<timeval>.size))

        let sent = query.withUnsafeBytes { send(fd, $0.baseAddress, query.count, 0) }
        guard sent == query.count else { return nil }

        var buffer = [UInt8](repeating: 0, count: 1024)
        let got = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, 1024, 0) }
        guard got >= 4 else { return nil }
        return Array(buffer[0..<got])
    }

    // The question, in the bytes of a dns message.
    private static func makeQuery(name: String) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes += [0x12, 0x34]                          // the id
        bytes += [0x01, 0x00]                          // a standard question, and it wants the answer
        bytes += [0x00, 0x01]                          // one question
        bytes += [0x00, 0x00, 0x00, 0x00, 0x00, 0x00]  // no answer, no authority, nothing else
        for label in name.split(separator: ".") {
            bytes.append(UInt8(label.utf8.count))
            bytes += Array(label.utf8)
        }
        bytes.append(0)                               // the end of the name
        bytes += [0x00, 0x01]                          // an address
        bytes += [0x00, 0x01]                          // of the internet
        return bytes
    }
}
