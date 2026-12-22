import Foundation
import NetworkExtension

// Giving the provider of the dns proxy another chance.
//
// The entry of the dns proxy says "on", the system believes it, and the
// questions of the machine go to the provider of this app - and to nobody
// else. When the system does not call the provider, the questions go
// nowhere: the machine has no name for anything, and the entry is the only
// way out of that.
//
// The hold of the provider book is what the app does about it: the entry is
// turned off, the machine asks the resolver of the network again, and the
// names come back in plain text.
//
// But the hold has no way to end. It ends when the provider answers, and the
// provider is only called when the entry is on - and the entry is on only
// when the hold is not there. That circle was measured on this machine on
// the twenty sixth of November 2026: the entry was written on at 02:37:22,
// the system did not call the provider, the hold took the entry off at
// 02:38:24, and from then on the app wrote the entry off every five minutes
// and the provider was never called again. The only way out was the app
// being started again: a new app has an empty book, the entry is written
// on, and the system calls the provider.
//
// So the app gives the provider another chance by itself. The entry is
// written on again, the system is asked whether the provider answers, and
// when it does the hold is let go and the names go to the provider again.
// When it does not, the entry goes off again and the machine asks the
// resolver of the network, and the next chance comes later.
//
// The chance is not free: while the entry is on and the provider is not
// there, the machine has no name at all. That is the price of the provider
// coming back. The wait grows when the provider does not come, so that a
// machine whose provider will never come back does not pay the price every
// five minutes for ever.
//
// And the chance can be refused by the system: the configuration of the
// network extensions is being written by somebody else, or the network of
// the machine is changing, and the entry cannot be read or written right
// now. That is not a failed chance - nothing was tried - and it is said
// out loud, so that the chance comes again at the next look instead of
// being spent on nothing.
//
// And a step of the second or of the third kind has two halves: the entry is
// turned off and then on again, or the entry is taken out of the system and
// written into it again. The system refuses whole writes, and the two halves
// of a step are two whole writes - so the system can refuse one of them and
// take the other one, and the step is then not the step that was written
// down.
//
// That was measured on the twenty sixth of November 2026 on this machine: in
// five chances in a row the system refused the write that turned the entry
// off ("configuration is stale [domain: NEDNSProxyErrorDomain, code: 3]"),
// took the write that turned it on again, and the provider was back two
// seconds later. The old way of telling it said that the step worked - the
// half that was refused was thrown away and only its words were kept - and
// the caller said that the provider was brought back. The answer of a step
// says now that a half of it was refused, and which half it was, so that
// nobody is told that a step brought the provider back when the system
// refused half of it.
enum DNSProviderRevival {

    // What can be done to make the system call the provider.
    //
    // The three of them are tried in this order, and the first one that
    // brings the provider back is the end of it.
    enum Step: Equatable {
        // The entry is written on again.
        //
        // This is the least one: the system is told that the entry is on,
        // and the system starts the provider when the entry is on.
        case writeTheEntryOn

        // The entry is written off and then on again.
        //
        // A system that has already started the provider once does not
        // always start it again when the entry is written on: the
        // configuration it holds is the one it has, and nothing changed in
        // it. The way out of that is a change the system can see: off, and
        // then on.
        case turnItOffAndOn

        // The entry is taken out of the system and written into it again.
        //
        // This is the last one: the configuration of the proxy is taken away
        // by the system and the system forgets it. The app writes it back
        // with the same protocol, and the system has to build the session
        // again.
        case takeItOutAndPutItBack
    }

    // Which half of a step the system refused.
    //
    // The steps of the second and of the third kind have two halves: the
    // entry is turned off and then on again, or the entry is taken out of
    // the system and written into it again. The system refuses whole writes
    // and not half steps - that is what the measurement of the twenty sixth
    // of November 2026 says - and the two halves of a step are two whole
    // writes. So the system can refuse one of them and take the other one,
    // and the half that was refused has to be named: a step that was taken
    // after a refused half is not the step that was written down.
    enum Half: Equatable {
        // the half that turns the entry off, or takes it out of the system
        case theFirstHalf
        // the half that writes the entry on again, or into the system again
        case theSecondHalf

        // What the half is called when it is said out loud.
        var whatItIs: String {
            switch self {
            case .theFirstHalf: return "the first half"
            case .theSecondHalf: return "the second half"
            }
        }

        // The mark that says that this half was refused.
        //
        // The words of the system are free text, and a caller must not guess
        // from them - so the words that are said about a refused half begin
        // with this mark, and the function that reads the mark is the only
        // one that reads it. The words of the system are behind the mark:
        // they are of the system, and they are not to be taken apart.
        var theMark: String {
            "\(whatItIs) of the step was refused: "
        }
    }

    // What the answer of one step was.
    enum Result: Equatable {
        // the provider is answering the machine
        case theProviderIsBack
        // the provider is still not there
        case theProviderIsNotBack
        // the system would not read or write the entry: nothing was tried
        case theSystemRefused
        // the system refused one half of the step and took the other one:
        // the provider is answering, and the step was not the step that was
        // written down
        case theProviderIsBackAfterAHalfWasRefused(Half)
        // the system refused one half of the step and took the other one:
        // the provider is still not there
        case theProviderIsNotBackAfterAHalfWasRefused(Half)

        // Is the provider answering the machine after this step?
        //
        // The refusal of a half of the step and the answer of the provider
        // are two different things. The system can refuse to turn the entry
        // off and take the write that turns it on again, and the provider is
        // then there - that was measured on the twenty sixth of November
        // 2026 on this machine. The app has to let the hold go when the
        // provider is answering, and to say that the step was not the step
        // that was written down.
        var theProviderAnswered: Bool {
            switch self {
            case .theProviderIsBack, .theProviderIsBackAfterAHalfWasRefused: return true
            case .theProviderIsNotBack, .theProviderIsNotBackAfterAHalfWasRefused: return false
            case .theSystemRefused: return false
            }
        }

        // What the answer of the step is, in words.
        //
        // The words are here and not in the caller, because the caller says
        // them out loud and the honest words have to be said by one place: a
        // step that was refused in one of its halves is not the step that
        // was written down, and saying that it brought the provider back
        // without saying that is not true.
        var whatItIs: String {
            switch self {
            case .theProviderIsBack:
                return "brought the provider of the dns proxy back"
            case .theProviderIsNotBack:
                return "did not bring the provider of the dns proxy back"
            case .theSystemRefused:
                return "was refused by the system: the entry was not written"
            case .theProviderIsBackAfterAHalfWasRefused(let half):
                return "brought the provider of the dns proxy back, but the system refused \(half.whatItIs) of the step"
            case .theProviderIsNotBackAfterAHalfWasRefused(let half):
                return "did not bring the provider of the dns proxy back, and the system refused \(half.whatItIs) of the step"
            }
        }
    }

    // All the steps, in the order they are tried.
    static let allSteps: [Step] = [.writeTheEntryOn, .turnItOffAndOn, .takeItOutAndPutItBack]

    // How long the wait between two chances is when the provider comes back
    // the first time.
    //
    // It is the same five minutes as the try of the way out: the machine is
    // without its names for a few seconds at a time, and five minutes is
    // often enough.
    static let firstInterval: TimeInterval = 300

    // How long the wait between two chances is when the provider does not
    // come back.
    //
    // It grows, and it stops at ten minutes: a machine whose provider is not
    // coming back must not be without its names every five minutes for ever.
    static let maximumInterval: TimeInterval = 600

    // How long the provider is given to come back after the entry is written
    // on.
    //
    // The provider answers at once when it is there - it was measured at no
    // time at all on this machine on the twenty fifth of November 2026 - and
    // the system needs a moment to start it. The wait of thirty seconds is
    // the one the watch of the first answer uses, and it is measured.
    static let waitForTheProvider: TimeInterval = 30

    // The wait between the entry going off and the entry going on again, in
    // the step that does both.
    static let waitBetweenTheTwoWrites: TimeInterval = 2

    // What the system said, in its own words and with the numbers that go
    // with them.
    //
    // "permission denied" on its own does not say who refused and why: every
    // refusal of the system of the network extensions says that. The domain
    // and the code say which refusal it was, and the error that is under it
    // says what the system was doing when it refused.
    //
    // It was measured on the twenty sixth of November 2026 on this machine:
    // the system refused the write of the entry of the dns proxy with
    // "permission denied", for four seconds, right after the network of the
    // machine came back.
    static func whatTheSystemSaid(_ error: Error?) -> String {
        guard let error else { return "the system did not say why" }
        let ns = error as NSError
        var text = "\(error.localizedDescription) [domain: \(ns.domain), code: \(ns.code)"
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += ", under: \(underlying.domain) \(underlying.code) \"\(underlying.localizedDescription)\""
        }
        text += "]"
        return text
    }

    // Which step comes next when the steps are tried one after the other.
    //
    // The steps that are given are tried in the order they are given. That is
    // the whole point of the parameter: a chance that names one step has to
    // try that step, and not the first step of the list of all of them.
    //
    // It was not so, and the chance of the app named the step it wanted to
    // try: the app gives one step at a time (the first chance writes the
    // entry on again, the second one turns it off and on, the third one takes
    // it out and puts it back), and the walk of the steps started at the first
    // of the list every time. So the second and the third chance tried
    // nothing at all: the walk found the first step of the list, that step was
    // not the one that was asked for, and the chance said "the provider did
    // not come back" without asking anybody anything. The app said it as a
    // failure of the provider, and it was a failure of the program.
    //
    // A step that was tried is not tried again.
    static func nextStep(after results: [Step: Result],
                          among steps: [Step] = DNSProviderRevival.allSteps) -> Step? {
        for step in steps {
            if results[step] == nil { return step }
        }
        return nil
    }

    // Which step the n-th chance tries.
    //
    // One step per chance: a chance that tries all three of them keeps the
    // machine without its names three times as long. The steps are tried
    // one after the other, and then the first one is tried again.
    static func step(forChance number: Int) -> Step {
        let index = number % allSteps.count
        return allSteps[index]
    }

    // Is it time to give the provider another chance?
    //
    // The first chance is always due: the provider is not there, and the app
    // has just started.
    static func isDue(lastAttempt: Date?, now: Date, interval: TimeInterval) -> Bool {
        guard let lastAttempt else { return true }
        return now.timeIntervalSince(lastAttempt) >= interval
    }

    // How long the wait between two chances is, when the last chance did not
    // bring the provider back.
    //
    // The wait grows with every chance that did not work, and it stops at
    // the maximum: a machine whose provider is not coming back does not pay
    // for it every five minutes for ever.
    static func interval(afterFailures failures: Int, first: TimeInterval = firstInterval,
                         maximum: TimeInterval = maximumInterval) -> TimeInterval {
        guard failures > 0 else { return first }
        let grown = first * pow(2, Double(failures - 1))
        return min(grown, maximum)
    }

    // Gives the provider another chance, and says what happened.
    //
    // The steps that are given are tried one after the other, and the first
    // one that brings the provider back is the end of it. The answer of
    // every step is given back, so that the app can say what it tried and
    // what came of it.
    //
    // When no step brought the provider back, the entry goes off again (the
    // writeOff closure), and the machine asks the resolver of the network.
    //
    // refused: true when the system would not read or write the entry.
    // Nothing was tried then, the entry was not touched, and the chance is
    // not a failed chance - the app gives it again at the next look.
    //
    // The entry is read again before every step.
    //
    // It was not so, and the copy of the entry was read once, at the
    // beginning, and every step used that one copy. The system replaces its
    // configuration when the network of the machine changes, and the copy
    // that was read before that is not the current one any more: a write
    // with it is refused with "configuration is stale [domain:
    // NEDNSProxyErrorDomain, code: 3]".
    //
    // That refusal is not about the machine, and it does not last for ever: it
    // was measured on the twenty sixth of November 2026 that the window of it
    // is about five seconds wide, and that the very same copy is taken again
    // when the system puts its configuration back. Reading the entry again is
    // not immunity - it is the difference between a gap of thirty seconds and
    // a gap of milliseconds. The entry is read again before every step.
    //
    // It was measured on the twenty sixth of November 2026 on this machine:
    // the system said "configuration is stale" twice, both times when the
    // copy that was written was read before the system had replaced its
    // configuration.
    //
    // The door of the step hands back what the system said about the step,
    // and the half of the step it said it about.
    //
    // It used to hand back only the words of the system, and the words of a
    // refused half were joined with the words of the other half into one
    // string. The caller could not tell that a half of the step was
    // refused, and it said that the step brought the provider back.
    //
    // The half now travels with the words, behind a mark that says which
    // half it is, and the answer of the step says that a half of it was
    // refused and which half it was. The door of the step keeps its old
    // shape - the words are still words - because the fakes of the tests
    // write words and nothing else.
    //
    // readTheEntry and doTheStep are the two doors into the system. They are
    // given here so that the walk of the steps can be looked at without a
    // machine: the question "does a chance try the step it names" is the
    // question that was answered wrong for two rounds, and it has to be
    // answerable without one. The door of the read is also the door that
    // says how many times the entry is read, and it hands back the copy
    // that was read; the door of the step is told the copy that is written.
    static func bringItBack(extensionIdentifier: String,
                             buildTheProtocol: @escaping () -> NEDNSProxyProviderProtocol?,
                             steps: [Step] = DNSProviderRevival.allSteps,
                             waitForTheProvider: @escaping () -> Bool,
                             writeOff: (() -> Void)? = nil,
                             readTheEntry: @escaping (@escaping (Error?, NEDNSProxyProviderProtocol?) -> Void) -> Void = { then in
                                 let manager = NEDNSProxyManager.shared()
                                 manager.loadFromPreferences { error in then(error, manager.providerProtocol) }
                             },
                             doTheStep: ((Step, NEDNSProxyProviderProtocol?, @escaping (Bool, String?) -> Void) -> Void)? = nil,
                             done: @escaping ([Step: Result], Bool, String?) -> Void) {
        let manager = NEDNSProxyManager.shared()
        var results: [Step: Result] = [:]
        var refused = false
        // What the system said when it refused, if it refused.
        var theWords: String?

        // The step is done with the copy of the entry that was read just
        // before it: the protocol that is written into the system is the one
        // the system has now, and not the one it had before the network
        // changed. The protocol of the app is the one that is written when
        // the app has one: the policy and the list of the servers of the
        // provider have to be the ones that are current.
        let act: (Step, NEDNSProxyProviderProtocol?, @escaping (Bool, String?) -> Void) -> Void = doTheStep ?? { step, proto, then in
            perform(step: step,
                    manager: manager,
                    protocolToWrite: proto,
                    extensionIdentifier: extensionIdentifier, done: then)
        }

        func tryStep(_ step: Step, and then: @escaping () -> Void) {
            tryStep(step, mayTryAgain: true, and: then)
        }

        // The step is tried, and it is tried again once when the system
        // refuses it.
        //
        // The refusal "configuration is stale" is one write wide: the
        // configuration of the system was replaced between the read and the
        // write, and the write after it - with the copy that is read again -
        // goes through. It was measured on the twenty sixth of November 2026
        // on this machine: of ninety-nine writes of a copy that was five
        // seconds old, one was refused, and the write after it was taken.
        // So the chance does not wait for the next look of the app (up to
        // fifteen seconds) with a step that the system would take the second
        // time.
        func tryStep(_ step: Step, mayTryAgain: Bool, and then: @escaping () -> Void) {
            // The entry is read again before the step is tried. The copy
            // that was read before is thrown away: the system can have
            // replaced its configuration while the chance was waiting, and a
            // write with a copy that is not the current one is refused with
            // "configuration is stale".
            readTheEntry { error, copy in
                guard error == nil else {
                    // The system would not let the entry be read: the
                    // configuration of the network extensions is in the hands
                    // of somebody else right now.
                    let message = whatTheSystemSaid(error)
                    AppLog.write("the entry of the dns proxy could not be read for the chance: \(message)", level: "WARN")
                    refused = true
                    theWords = message
                    then()
                    return
                }
                // When the copy was read. The gap between this moment and the
                // moment the write is taken is how long the copy that is
                // written is in flight, and it is the number that says whether
                // the copy that is written is still the one the system has:
                // the refusal "configuration is stale" is not about the age
                // of the copy - it is about another writer having changed
                // the configuration in between.
                let readAt = Date()
                // The protocol that is written into the system is the one the
                // app has now, or the one that was just read: the copy that
                // was read before the network changed is not the current one
                // any more.
                let proto = buildTheProtocol() ?? copy
                act(step, proto) { written, words in
                    // The gap is said out loud: it is the one number of this
                    // place that the person in front of the machine can check
                    // against the window of the system.
                    let gap = Date().timeIntervalSince(readAt) * 1000
                    AppLog.write("the entry of the dns proxy was read and written in \(Int(gap)) ms: the copy that was written is the one that was read")
                    // The words of the system are kept whatever came of the
                    // step: a step can work and still have been refused in
                    // its first half, and that refusal has to be said.
                    if let words { theWords = words }
                    guard written else {
                        // The system would not write the entry.
                        //
                        // The step is tried once more right now, with the
                        // entry read again: the refusal is one write wide,
                        // and the write after it goes through. When the
                        // system refuses that one as well, nothing was
                        // tried, and the next step would be refused as well.
                        if mayTryAgain {
                            AppLog.write("the system refused the write for the chance: the entry is read again and the step is tried once more")
                            tryStep(step, mayTryAgain: false, and: then)
                            return
                        }
                        results[step] = .theSystemRefused
                        refused = true
                        then()
                        return
                    }
                    let back = waitForTheProvider()
                    // The answer of the step says when the system refused one
                    // of its halves.
                    //
                    // The step was written and the provider is there, and the
                    // step was not the step that was written down: the system
                    // refused one of the halves and took the other one. That
                    // is not the same answer as a step that was written whole,
                    // and the answer has to say which half it was.
                    if let half = whichHalfWasRefused(words) {
                        results[step] = back
                            ? .theProviderIsBackAfterAHalfWasRefused(half)
                            : .theProviderIsNotBackAfterAHalfWasRefused(half)
                    } else {
                        results[step] = back ? .theProviderIsBack : .theProviderIsNotBack
                    }
                    then()
                }
            }
        }

        func stepByStep() {
            guard !refused else {
                // The entry was not touched, and the machine is where it
                // was: the chance comes again at the next look.
                done(results, true, theWords)
                return
            }
            // The steps that are given are the steps that are tried, and
            // they are tried in the order they are given.
            guard let step = nextStep(after: results, among: steps) else {
                // The provider is not there and the steps did not bring it
                // back: the entry goes off again, and the machine asks the
                // resolver of the network.
                writeOff?()
                done(results, false, theWords)
                return
            }
            tryStep(step) {
                if refused {
                    done(results, true, theWords)
                    return
                }
                // The provider is answering the machine, and the step may
                // have been refused in one of its halves: the two things are
                // apart, and the step that brought the provider back is the
                // end of the chance either way.
                if results[step]?.theProviderAnswered == true {
                    done(results, false, theWords)
                    return
                }
                stepByStep()
            }
        }

        stepByStep()
    }

    // What the system said about the halves of a step.
    //
    // The words of the system are said about one half, and the name of the
    // half goes with them: the caller has to be able to say which half it
    // was, because a step that was taken after a refused half is not the
    // step that was written down.
    //
    // It was measured on the twenty sixth of November 2026 on this machine:
    // in five chances in a row the system refused the write that turned the
    // entry off and took the write that turned it on again, and the
    // provider was back two seconds later.
    //
    // The words of the system are behind the mark of the half, and the mark
    // is read by the function below: the words are of the system, and they
    // are not to be taken apart.
    static func whatWasSaidAboutTheHalves(_ first: String?, _ second: String?) -> String? {
        var said: [String] = []
        if let first { said.append("\(Half.theFirstHalf.theMark)\(first)") }
        if let second { said.append("\(Half.theSecondHalf.theMark)\(second)") }
        return said.isEmpty ? nil : said.joined(separator: " | ")
    }

    // Which half of the step the system refused, when it refused one.
    //
    // The mark is at the front of the words, and the words of the system are
    // behind it. The words are read and not guessed: a caller must not look
    // for a half in free text of the system.
    static func whichHalfWasRefused(_ words: String?) -> Half? {
        guard let words else { return nil }
        if words.hasPrefix(Half.theFirstHalf.theMark) { return .theFirstHalf }
        if words.hasPrefix(Half.theSecondHalf.theMark) { return .theSecondHalf }
        return nil
    }

    // Does one step to the system.
    //
    // It is not private any more: the app takes the gate of the write of the
    // entry around it, and the gate is the one rule that says that one write
    // of the entry is on its way at a time. The step is a write of the entry,
    // and it has to be under the same rule as every other write of it.
    //
    // The step of the second and of the third kind has two halves, and the
    // system can refuse one of them and take the other one. The half that
    // was refused is said out loud with the words of the system, and the
    // caller is told which half it was: the step was not the step that was
    // written down, and nobody has to be told that it was.
    static func perform(step: Step,
                                manager: NEDNSProxyManager,
                                protocolToWrite: NEDNSProxyProviderProtocol?,
                                extensionIdentifier: String,
                                done: @escaping (Bool, String?) -> Void) {
        switch step {
        case .writeTheEntryOn:
            guard let proto = protocolToWrite else { done(false, nil); return }
            manager.providerProtocol = proto
            manager.isEnabled = true
            manager.saveToPreferences { error in
                let words = error.map { whatTheSystemSaid($0) }
                if error != nil {
                    AppLog.write("the entry of the dns proxy could not be written on again: \(words ?? "")", level: "WARN")
                }
                // The step of the first kind is one write, and the write is
                // the whole step: there is no half of it to name.
                done(error == nil, words)
            }
        case .turnItOffAndOn:
            guard let proto = protocolToWrite else { done(false, nil); return }
            manager.isEnabled = false
            manager.saveToPreferences { error in
                let offWords = error.map { whatTheSystemSaid($0) }
                if error != nil {
                    AppLog.write("the entry of the dns proxy could not be turned off for the chance: \(offWords ?? "")", level: "WARN")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + waitBetweenTheTwoWrites) {
                    manager.providerProtocol = proto
                    manager.isEnabled = true
                    manager.saveToPreferences { error in
                        let onWords = error.map { whatTheSystemSaid($0) }
                        if error != nil {
                            AppLog.write("the entry of the dns proxy could not be written on again: \(onWords ?? "")", level: "WARN")
                        }
                        // Both halves of the step are said: the one that
                        // turns the entry off and the one that turns it on
                        // again.
                        //
                        // The refusal of the first half used to be thrown
                        // away here: the step was told to the caller as if
                        // the system had said nothing, and the caller said
                        // that the step worked. The step can work - the
                        // entry can be on and the provider can be there -
                        // and the system can have refused the first half
                        // all the same. That refusal is said now, and the
                        // half it was is named.
                        //
                        // The second half is written whatever the first one
                        // said: the system refuses whole writes and not half
                        // steps, and the refusal of the first write is not a
                        // reason to keep the entry off. That is the answer
                        // of the measurement of the twenty sixth of November
                        // 2026: the write that turned the entry off was
                        // refused in five chances in a row, and the write
                        // that turned it on again was taken every time.
                        done(error == nil, whatWasSaidAboutTheHalves(offWords, onWords))
                    }
                }
            }
        case .takeItOutAndPutItBack:
            manager.removeFromPreferences { error in
                let outWords = error.map { whatTheSystemSaid($0) }
                if error != nil {
                    AppLog.write("the entry of the dns proxy could not be taken out for the chance: \(outWords ?? "")", level: "WARN")
                } else {
                    // The entry is out of the system now, and that is seen
                    // from the outside: the system tells the provider that
                    // the configuration was removed, and the writes of the
                    // entry are refused until it is written again.
                    //
                    // It was silent until now, and the silence is what made
                    // the night of the twenty sixth of November 2026
                    // impossible to read: the entry was taken out of the
                    // system at twenty three hours and seven minutes and
                    // nothing said that the app had done it. The line says
                    // it, and the moment of it is said too.
                    AppLog.write("the entry of the dns proxy was taken out of the system for the chance")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + waitBetweenTheTwoWrites) {
                    guard let proto = protocolToWrite else { done(false, nil); return }
                    manager.providerProtocol = proto
                    manager.localizedDescription = "ProxiRoute DNS"
                    manager.isEnabled = true
                    manager.saveToPreferences { error in
                        let onWords = error.map { whatTheSystemSaid($0) }
                        if error != nil {
                            AppLog.write("the entry of the dns proxy could not be written into the system again: \(onWords ?? "")", level: "WARN")
                        }
                        // Both halves of the step are said, the one that takes
                        // the entry out and the one that puts it back.
                        //
                        // The half that was refused is named, as in the step
                        // that turns the entry off and on again: the system
                        // can refuse to take the entry out and take the write
                        // that puts it back, and the step is then not the
                        // step that was written down.
                        done(error == nil, whatWasSaidAboutTheHalves(outWords, onWords))
                    }
                }
            }
        }
    }
}
