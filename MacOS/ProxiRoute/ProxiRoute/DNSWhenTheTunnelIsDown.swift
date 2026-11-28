import Foundation

// What the app knows about the tunnel while it is down.
//
// The book of the diagnosis has the account C11, and the report of the round
// of the twenty eighth of November 2026 says it there (30.92.2): while the
// tunnel is down the app has to keep looking at the entry of the dns proxy,
// and it must not write the entry on and must not give the provider a chance
// then.
//
// The first half of that is what the app does, and it did it already: the
// timer that looks at the entry is only stopped when the dns of the person is
// turned off or when the app goes away, so the app looks at the entry every
// fifteen seconds and asks the machine every thirty, tunnel or no tunnel.
//
// The second half was a mistake, and it is taken back here. It was written
// on the premise that the provider cannot answer while the tunnel is down -
// its way out is the tunnel - and that premise is false.
//
// What was measured on this machine on the twenty eighth of November 2026
// (the report of the round of the hundredth, 30.93.2): while the app
// believed the tunnel to be down - the session of the tunnel of the system
// said disconnected, and the app said "the tunnel is down" - the provider of
// the dns proxy answered the question of the app about a name that was new
// every time, over the door that does not go through the tunnel
// (dns.alidns.com 223.5.5.5:853 over tls), three times, the first one a
// fifth of a second after the tunnel went down. The entry of the dns proxy
// was on at that moment - the system said so.
//
// So the gate of the round 99 is taken back: while the tunnel is down the
// entry is written on as it is at any other time, and the provider is given
// its chance as it is at any other time. The gate was not only useless: it
// kept the app from putting the entry back on, so the names of the machine
// went to the resolver of the network in plain text for as long as the
// tunnel was down - and the provider was there, answering.
//
// What is left of this type is the memory of the tunnel: the app says the
// two events out loud, once each, so that the next round can measure them.
struct DNSWhenTheTunnelIsDown {

    // Is the tunnel down right now?
    private(set) var isTheTunnelDown = false

    init(isTheTunnelDown: Bool = false) {
        self.isTheTunnelDown = isTheTunnelDown
    }

    // The tunnel is up.
    //
    // It says whether the tunnel came back: it was down, and it is up again.
    // The app says that out loud only then, and not on every start of the
    // tunnel - a line of the log that is said on every start is not the line
    // of an event any more.
    mutating func theTunnelCameUp() -> Bool {
        let itCameBack = isTheTunnelDown
        isTheTunnelDown = false
        return itCameBack
    }

    // The tunnel is down.
    //
    // It says whether the tunnel has just gone down. The app says that out
    // loud only then.
    //
    // The app looks at the tunnel every ten seconds, and it looks at it for
    // as long as the tunnel is down. A line that is said on every one of
    // those looks is not the line of an event: a tunnel that is down for an
    // hour would put three hundred and sixty lines of the same words into the
    // log, and the log is read for what happened, not for what is.
    mutating func theTunnelWentDown() -> Bool {
        let itWentDown = !isTheTunnelDown
        isTheTunnelDown = true
        return itWentDown
    }
}
