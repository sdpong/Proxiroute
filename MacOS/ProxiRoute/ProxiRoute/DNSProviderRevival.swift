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

    // What the answer of one step was.
    enum Result: Equatable {
        // the provider is answering the machine
        case theProviderIsBack
        // the provider is still not there
        case theProviderIsNotBack
        // the system would not read or write the entry: nothing was tried
        case theSystemRefused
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

    // Which step comes next when the steps are tried one after the other.
    //
    // The steps are tried in the order they are written down, and a step
    // that was tried is not tried again.
    static func nextStep(after results: [Step: Result]) -> Step? {
        for step in allSteps {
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
    static func bringItBack(extensionIdentifier: String,
                             buildTheProtocol: @escaping () -> NEDNSProxyProviderProtocol?,
                             steps: [Step] = DNSProviderRevival.allSteps,
                             waitForTheProvider: @escaping () -> Bool,
                             writeOff: (() -> Void)? = nil,
                             done: @escaping ([Step: Result], Bool) -> Void) {
        let manager = NEDNSProxyManager.shared()
        manager.loadFromPreferences { error in
            guard error == nil else {
                // The system would not let the entry be read: the
                // configuration of the network extensions is in the hands of
                // somebody else right now.
                let message = error?.localizedDescription ?? "the system did not say why"
                AppLog.write("the entry of the dns proxy could not be read for the chance: \(message)", level: "WARN")
                done([:], true)
                return
            }
            // The protocol that is written into the system is the one the
            // app has now: the policy and the list of the servers of the
            // provider have to be the ones that are current. When the app
            // has none to give, the one that is in the system is used.
            let protocolToWrite = buildTheProtocol() ?? manager.providerProtocol
            var results: [Step: Result] = [:]
            var refused = false

            func tryStep(_ step: Step, and then: @escaping () -> Void) {
                perform(step: step,
                        manager: manager,
                        protocolToWrite: protocolToWrite,
                        extensionIdentifier: extensionIdentifier) { written in
                    guard written else {
                        // The system would not write the entry: nothing was
                        // tried, and the next step would be refused as well.
                        results[step] = .theSystemRefused
                        refused = true
                        then()
                        return
                    }
                    let back = waitForTheProvider()
                    results[step] = back ? .theProviderIsBack : .theProviderIsNotBack
                    then()
                }
            }

            func stepByStep() {
                guard !refused else {
                    // The entry was not touched, and the machine is where it
                    // was: the chance comes again at the next look.
                    done(results, true)
                    return
                }
                guard let step = nextStep(after: results), steps.contains(step) else {
                    // The provider is not there and the steps did not bring it
                    // back: the entry goes off again, and the machine asks
                    // the resolver of the network.
                    writeOff?()
                    done(results, false)
                    return
                }
                tryStep(step) {
                    if refused {
                        done(results, true)
                        return
                    }
                    if results[step] == .theProviderIsBack {
                        done(results, false)
                        return
                    }
                    stepByStep()
                }
            }

            stepByStep()
        }
    }

    // Does one step to the system.
    private static func perform(step: Step,
                                manager: NEDNSProxyManager,
                                protocolToWrite: NEDNSProxyProviderProtocol?,
                                extensionIdentifier: String,
                                done: @escaping (Bool) -> Void) {
        switch step {
        case .writeTheEntryOn:
            guard let proto = protocolToWrite else { done(false); return }
            manager.providerProtocol = proto
            manager.isEnabled = true
            manager.saveToPreferences { error in
                if let error {
                    AppLog.write("the entry of the dns proxy could not be written on again: \(error.localizedDescription)", level: "WARN")
                }
                done(error == nil)
            }
        case .turnItOffAndOn:
            guard let proto = protocolToWrite else { done(false); return }
            manager.isEnabled = false
            manager.saveToPreferences { error in
                if let error {
                    AppLog.write("the entry of the dns proxy could not be turned off for the chance: \(error.localizedDescription)", level: "WARN")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + waitBetweenTheTwoWrites) {
                    manager.providerProtocol = proto
                    manager.isEnabled = true
                    manager.saveToPreferences { error in
                        if let error {
                            AppLog.write("the entry of the dns proxy could not be written on again: \(error.localizedDescription)", level: "WARN")
                        }
                        done(error == nil)
                    }
                }
            }
        case .takeItOutAndPutItBack:
            manager.removeFromPreferences { error in
                if let error {
                    AppLog.write("the entry of the dns proxy could not be taken out for the chance: \(error.localizedDescription)", level: "WARN")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + waitBetweenTheTwoWrites) {
                    guard let proto = protocolToWrite else { done(false); return }
                    manager.providerProtocol = proto
                    manager.localizedDescription = "ProxiRoute DNS"
                    manager.isEnabled = true
                    manager.saveToPreferences { error in
                        if let error {
                            AppLog.write("the entry of the dns proxy could not be written into the system again: \(error.localizedDescription)", level: "WARN")
                        }
                        done(error == nil)
                    }
                }
            }
        }
    }
}
