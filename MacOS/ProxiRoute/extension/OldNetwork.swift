import Foundation

// What the old network of this machine left behind.
//
// A machine that was asleep comes back with a new network: the addresses are
// new, the connections of the old one are dead, and the answers of the old
// one are about a network that is not there any more.
//
// The state that belongs to the old network is thrown away when the machine
// wakes up, so that nothing that is dead is used again and nothing that is
// old is answered with.
//
// It is thrown away when the network of the machine changes as well: a
// machine that is unplugged and plugged in again has a new network too, and
// the system says so.
//
// It was measured on the twenty second of November 2026: a machine that was
// asleep was woken up at eight in the morning, and the names of the machine
// were not answered for eleven minutes. The road of the resolvers that speak
// tls was believed to be closed from the moment of the waking, when the
// network of the machine was not there yet, and every question that came
// after that pushed the moment of the end of that window further, so the road
// was never asked again. The other road was closed too, and every name of
// the machine was left unanswered: the machine had no network, and the only
// way out was to switch the dns of the app off by hand.
//
// The window is not pushed further any more, and the connections of the old
// network are thrown away when the machine wakes up. That is what this is
// for.
enum OldNetwork {
    // The state of the old network is thrown away.
    static func forget() {
        // The connections of the resolvers that speak tls. They are bound to
        // the network that is not there any more, and they look open until
        // they are used.
        DNSOverTLS.forgetTheRoad()
        // The relays of the servers that are reached through the proxy. They
        // are held by a server that may have gone away with the sleep.
        RemoteDNS.reset()
        // The answers of the names of the old network. They are about
        // addresses that are not the addresses any more.
        DNSCache.clear()
        ProviderDiagnostics.note("the network of this machine changed: the old connections are thrown away", level: .notice)
    }
}
