import Foundation
import NetworkExtension

// What happens to the entry of the dns proxy when the app goes away.
//
// The entry of the dns proxy is a thing of the system, and the system keeps it
// when the app that wrote it is gone. It was measured on this machine on the
// twenty fifth of November 2026: the app was taken away with the signal that
// macOS uses when it reclaims a menu bar app that has no window - SIGKILL,
// which nothing can catch - and the entry was still turned on a second later.
// Nothing in the app could turn it off: the signal does not arrive, and the
// app is gone.
//
// The entry being on means that the names of this machine go to the provider
// of this app. The provider lives in the system extension, and the extension
// does outlive the app - but the app is the one that knows whether the
// machine can get a name at all, and when it is gone nobody is watching.
//
// So the entry goes off when the app goes away. The names of the machine are
// then asked of the resolver of the network, in plain text - but they are
// there, and that is the difference between a machine that is slow and a
// machine that has no name.
//
// There are three ways for the app to go away, and all three are covered:
//
//   - the person quits the app: the app is told, and it turns the entry off
//     before it goes.
//   - the app is killed with a signal that it can catch (SIGTERM, SIGINT,
//     SIGHUP): the app catches it and turns the entry off before it goes.
//   - the app is killed with a signal that it cannot catch (SIGKILL - which is
//     what macOS uses when it reclaims a menu bar app, and what a crash is):
//     the launch agent of the app is the one that turns the entry off, because
//     it is the only part of the app that is still there.
enum DNSExitBook {

    // What the book says.
    nonisolated enum Action: Equatable {
        // there is nothing of ours that is on: nothing is written
        case nothing
        // the entry of this app is there and it is on: it has to go off
        case turnItOff
    }

    // What has to be done with the entry of the dns proxy when the app goes
    // away.
    //
    // entryIsThere: is the entry of this app in the system at all?
    // entryIsOn: is that entry turned on?
    //
    // Only the entry of this app is ever touched. The entry of another app
    // carries another provider bundle id, and it is left alone.
    static func decide(entryIsThere: Bool, entryIsOn: Bool) -> Action {
        guard entryIsThere, entryIsOn else { return .nothing }
        return .turnItOff
    }

    // How long the write of the entry is given before the app goes anyway.
    //
    // An app that is going away cannot wait for ever, and an entry that was
    // not written is no worse than an entry that was written too late: the
    // agent of the launch writes it off in at most twenty seconds, and the
    // app turns it on again when it comes up.
    static let writeWait: TimeInterval = 3

    // Turns the entry of the dns proxy off, and says whether it was turned
    // off.
    //
    // The wait is bounded. The system does not always answer about the entry:
    // it answers in 0 to 9 milliseconds when it is not busy, and it was seen
    // to take from 12 to 86 seconds while it was changing the configuration
    // of the proxy. An app that is going away cannot wait for that.
    static func turnItOff(extensionIdentifier: String,
                          timeout: TimeInterval = writeWait,
                          done: @escaping (Bool) -> Void) {
        let lock = NSLock()
        var finished = false
        // The answer comes once. The write of the system and the wait that
        // gives up both want to be the last word, and only one of them is.
        let finish: (Bool) -> Void = { turnedOff in
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return }
            finished = true
            done(turnedOff)
        }

        let manager = NEDNSProxyManager.shared()
        manager.loadFromPreferences { error in
            if let error = error {
                AppLog.write("the dns proxy entry could not be read while the app was going away: \(error.localizedDescription)", level: "WARN")
                finish(false)
                return
            }
            let ours = manager.providerProtocol?.providerBundleIdentifier == extensionIdentifier
            guard decide(entryIsThere: ours, entryIsOn: manager.isEnabled) == .turnItOff else {
                // There is nothing of ours that is on: the entry of another app
                // is left alone, and an entry of ours that is already off is
                // left as it is.
                finish(false)
                return
            }
            manager.isEnabled = false
            manager.saveToPreferences { error in
                if let error = error {
                    AppLog.write("the dns proxy entry could not be turned off while the app was going away: \(error.localizedDescription)", level: "WARN")
                    finish(false)
                    return
                }
                AppLog.write("the dns proxy entry was turned off while the app was going away")
                finish(true)
            }
        }

        // The wait is over and the system did not answer: the app goes
        // anyway. An entry that is still on is the state the app cannot do
        // anything about, and the agent of the launch is the one that does.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
            finish(false)
        }
    }
}

// The going away of the app.
//
// The entry of the dns proxy must not be left on when the app is gone - see
// DNSExitBook. The app cannot catch the signal that macOS uses when it
// reclaims a menu bar app, but it can catch the ones that a person sends by
// hand, and it is told when the person quits it.
enum AppExit {

    // The signals that are caught.
    //
    // SIGTERM is what a script or a person sends, SIGINT is what Ctrl-C
    // sends, and SIGHUP is what the closing of a terminal sends. None of them
    // is the signal that macOS uses when it reclaims a menu bar app - that
    // one is SIGKILL, and nothing can catch it - but the entry of the dns
    // proxy must not be left on in these cases either.
    static let signals = [SIGTERM, SIGINT, SIGHUP]

    // The sources of the signals. They have to be kept: a source that
    // nothing holds is cancelled, and a cancelled source catches nothing.
    private static var sources: [DispatchSourceSignal] = []

    // Catches the signals that mean "you are going away".
    //
    // The entry of the dns proxy goes off first, and the app goes after it -
    // or when the wait of the write is over.
    static func catchTheSignals(extensionIdentifier: String) {
        for number in signals {
            // The signal is ignored by the default handler, so that the
            // source below is the one that hears it. This is the way the
            // command line of the app does it.
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                DNSExitBook.turnItOff(extensionIdentifier: extensionIdentifier) { _ in
                    exit(0)
                }
            }
            source.resume()
            sources.append(source)
        }
    }
}
