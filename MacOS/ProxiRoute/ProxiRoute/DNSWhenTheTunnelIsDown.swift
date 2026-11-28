import Foundation

// What the app does while the tunnel is down.
//
// The book of the diagnosis has the account C11, and the report of the round
// of the thirtieth of November 2026 says it there (30.82.12): while the
// tunnel is down the app has to keep looking at the entry of the dns proxy,
// and it must not write the entry on and must not give the provider a chance
// then.
//
// The way that account says it does not hold any more, and it was looked at
// today before anything was written down here: stopProxy() is only called
// when the app goes away (the applicationShouldTerminate of the app delegate
// and the deinit of the view model), and the timer that looks at the entry of
// the dns proxy is only stopped when the dns is turned off or when the app
// goes away. So the app looks at the entry every fifteen seconds and asks
// the machine whether it can get a name every thirty seconds while the
// tunnel is down, exactly as it does when the tunnel is up. The same was
// true in the round of the eighty second (commit 86b3f36).
//
// What is left of the account C11 is open, and it looks different today.
// The way out of the provider of the dns proxy is the tunnel, so the
// provider cannot answer while the tunnel is down. The app gave it the
// chance anyway, and the chance is the writing of the entry of the dns proxy
// on again. So the entry was written on, the dns of the machine pointed at a
// provider that has no way out, and the machine went into the dark. Then the
// hold wrote the entry off again, and the names of the machine came back
// from the router in plain text. That going back and forth is the shake.
// And every one of those chances was counted as a failure, so the clock of
// the chance grew for a chance that could not have worked.
//
// So the gate is here, and it says three things:
//   - the entry is looked at while the tunnel is down, and the machine is
//     asked whether it can get a name: the machine must not be left in the
//     dark, and the hold of the book of the provider still writes the entry
//     off when the machine has no name
//   - the entry is not written on while the tunnel is down: that write
//     points the dns of the machine at a provider without a way out, and
//     the machine goes into the dark
//   - the provider is not given a chance while the tunnel is down: the
//     chance is the writing of the entry on, and a chance that cannot work
//     must not be counted
//
// The gate is closed only when the tunnel has been up and went down. A
// tunnel that has never been up is the start of the app, and the way out of
// the hold of the book of the provider has to work there: the chain of the
// round of the eighty ninth would be broken otherwise.
//
// The clock of the chance is not moved by this gate. The tunnel moves it:
// see theTunnelCameBack() of DNSProviderChance.
//
// The gate itself says nothing. The lines of the log are said by the app at
// the two events - the tunnel goes down and the tunnel comes back - and the
// two of them are said once each. The gate can hold for hours, and a line
// that is said on every look of the app would fill the log with the same
// words again and again.
struct DNSWhenTheTunnelIsDown {

    // Has the tunnel been up?
    //
    // Only a tunnel that has been up can go down. A tunnel that was never
    // there is the start of the app, and the gate stays open there.
    private(set) var hasTheTunnelBeenUp = false

    // Is the tunnel down right now?
    private(set) var isTheTunnelDown = false

    init(hasTheTunnelBeenUp: Bool = false, isTheTunnelDown: Bool = false) {
        self.hasTheTunnelBeenUp = hasTheTunnelBeenUp
        self.isTheTunnelDown = isTheTunnelDown
    }

    // The tunnel is up.
    //
    // The gate is open again, and the tunnel has been up: from now on it can
    // go down, and the gate is closed when it does.
    //
    // It says whether the tunnel came back: it was down, and it is up again.
    // The app says that out loud only then, and not on every start of the
    // tunnel - a line of the log that is said on every start is not the line
    // of an event any more.
    mutating func theTunnelCameUp() -> Bool {
        let itCameBack = isTheTunnelDown
        hasTheTunnelBeenUp = true
        isTheTunnelDown = false
        return itCameBack
    }

    // The tunnel is down.
    //
    // The gate is closed only when the tunnel has been up before. A tunnel
    // that was never up does not close it.
    //
    // It says whether the gate has just been closed: the tunnel has been up
    // and it is not up any more. The app says that out loud only then.
    //
    // The app looks at the tunnel every ten seconds, and it looks at it for
    // as long as the tunnel is down. A line that is said on every one of
    // those looks is not the line of an event: a tunnel that is down for an
    // hour would put three hundred and sixty lines of the same words into
    // the log, and the log is read for what happened, not for what is.
    mutating func theTunnelWentDown() -> Bool {
        let theGateWasClosed = isTheGateClosed
        isTheTunnelDown = true
        return !theGateWasClosed && isTheGateClosed
    }

    // Can the entry of the dns proxy be written on?
    //
    // No while the tunnel is down: the write points the dns of the machine
    // at a provider that cannot answer, and the machine goes into the dark.
    var canTheEntryBeWrittenOn: Bool {
        return !isTheGateClosed
    }

    // Can the provider be given a chance?
    //
    // No while the tunnel is down: the chance is the writing of the entry on
    // again, and a chance that cannot work must not be counted as a failure.
    var canTheProviderBeGivenAChance: Bool {
        return !isTheGateClosed
    }

    // Is the gate closed?
    //
    // Only a tunnel that has been up and went down closes it.
    private var isTheGateClosed: Bool {
        return hasTheTunnelBeenUp && isTheTunnelDown
    }
}
