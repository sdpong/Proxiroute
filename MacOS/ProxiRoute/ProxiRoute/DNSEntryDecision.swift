import Foundation

// What the entry of the dns proxy has to be, and when it is decided.
//
// The decision belongs to the write and not to the reading.
//
// The reading of the entry can take a second while the system is busy - it
// was seen to take 800 and 927 milliseconds on this machine - and in that
// second the provider can go away and the app can decide that the entry
// goes off. A write that is already on its way lands with the decision of
// the reading, and it writes the entry on against the decision that was
// just taken.
//
// It was measured on the twenty seventh of November 2026 on this machine:
// the app decided at 07:04:25.002 that the entry goes off - the provider
// was not there and the machine had no name - and the write that began at
// 07:04:25.012 was still the one of the reading, which said the opposite.
// The entry was written on, and the machine went on asking a provider that
// was not there.
enum DNSEntryDecision {

    // The state of the app that decides what the entry has to be.
    struct State {

        // The switch of the person: the dns of this app is wanted.
        var isDNSEnabled: Bool

        // The hold of the fallback: the machine could not get an answer for
        // a name, and the entry goes off while the way out is tried again.
        var dnsOnHold: Bool

        // The hold of the book of the provider: the provider of the dns
        // proxy is not there.
        var providerIsHolding: Bool

        // What the entry of the dns proxy has to be: on, or off.
        //
        // The entry is on when the person wants the dns of this app, the
        // fallback is not holding it off, and the provider is not holding it
        // off. Any one of the three being against it is enough to turn the
        // entry off.
        var whatTheEntryHasToBe: Bool {
            isDNSEnabled && !dnsOnHold && !providerIsHolding
        }
    }

    // The decision that goes with a write.
    //
    // The state is asked for at the moment of the write: the door is called
    // when the write goes, and not when the entry was read. A test can say
    // so - the state is changed between the reading and the write, and the
    // write follows the new state.
    static func whatTheEntryHasToBe(askedNow: () -> State) -> Bool {
        askedNow().whatTheEntryHasToBe
    }
}
