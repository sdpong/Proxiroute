import Foundation

// The state of the entry of the dns proxy, and the number of the writes of it
// that had been made when the state was taken.
//
// Why a state of its own and not the object of the system: the app reads the
// entry of the dns proxy and writes it through one object of the system, and
// every read fills that object with the state it found and every write
// changes it. It was measured on the twenty seventh of November 2026 on this
// machine that two NEDNSProxyManager.shared() are one object, and that a
// NEDNSProxyManager() that the app makes itself is that same object too - so
// the framework gives one object and not one object per reader.
//
// A reader that comes late therefore cannot tell how old the state in that
// object is: it sees the state that the last read or the last write that
// landed left in it. That was the hole of the account C30: the half that
// waits for the answer of the system, when the answer came late, looked at
// the object and could see a state that was older than the write that had
// been made in the meantime.
//
// So the state is taken out of the object at the moment the answer of the
// system lands, and it is given the number of the writes of the entry that
// had been made by then. The number is the only clock that a read and a write
// share: it does not say when they happened, it says how many writes stand
// between them.
//
// The number is in one place only: the book of the entry of the dns proxy.
// There is no second counter, and no second place that remembers what the
// state of the entry is.
struct DNSEntryState: Equatable {

    // The entry of the dns proxy is the one of this app.
    //
    // The entry of this app and the entry of another app look the same to
    // the system, and macOS has one slot for the dns proxy: only ours is
    // ever spoken about.
    var isOurs: Bool

    // The entry of the dns proxy is on.
    var isOn: Bool

    // How many writes of the entry of the dns proxy had been made when this
    // state was taken.
    //
    // It is the number of the book at that moment. A state that has a number
    // that is behind the number of the book is old: a write of the entry has
    // landed since the state was taken.
    var theNumberOfTheWrites: Int
}

// The book of the entry of the dns proxy.
//
// One entry, one number of writes, one newest state.
//
// The number of the writes is the single source of how far the entry has come:
// it is here and nowhere else, and the state of the entry is remembered here
// and nowhere else. The state that the object of the system holds is not a
// second copy of it - that object is filled by every read and every write of
// the app, and nobody can say how old what is in it is.
//
// The book is behind a lock. The reads of the entry land on the queue of the
// system and the writes land on the queue of the app, and they are not the
// same queue.
final class DNSEntryBook {

    // The book of the entry of the dns proxy that the app uses.
    //
    // The entry of the dns proxy is one slot in the system and the app is one
    // process: there is one book, and not one book per reader.
    static let shared = DNSEntryBook()

    // The lock of the book.
    private let lock = NSLock()

    // How many writes of the entry of the dns proxy have landed.
    private var _theNumberOfTheWrites = 0

    // The newest state of the entry that is known.
    //
    // It is never old: every state that is put in the book is given the
    // number of the book at that moment, and a write that lands brings the
    // number up and puts the state it produced there with it.
    private var _theNewestState: DNSEntryState?

    /// How many writes of the entry of the dns proxy have landed.
    var theNumberOfTheWrites: Int {
        lock.lock()
        defer { lock.unlock() }
        return _theNumberOfTheWrites
    }

    /// The state of the entry of the dns proxy as the object of the system
    /// holds it now.
    ///
    /// It is called at the moment the answer of the system lands, and not
    /// when the decision is taken: the object is filled by every read of the
    /// app, and the state has to be taken out of it while it is the state
    /// that this read found.
    ///
    /// The state is given the number of the writes that have landed, and it
    /// is put in the book: the book is the one place that says what the state
    /// of the entry is.
    func theStateOfTheEntry(isOurs: Bool, isOn: Bool) -> DNSEntryState {
        lock.lock()
        defer { lock.unlock() }
        let state = DNSEntryState(isOurs: isOurs, isOn: isOn,
                                  theNumberOfTheWrites: _theNumberOfTheWrites)
        _theNewestState = state
        return state
    }

    /// A write of the entry of the dns proxy has landed.
    ///
    /// The number of the writes goes up, and the state that the write
    /// produced is the state of the entry: the system took the write, so the
    /// entry is what the app wrote.
    ///
    /// The number goes up only when the write has landed. A write that the
    /// system refused did not change the entry, and a state that was taken
    /// before it is not old because of it.
    func aWriteHasLanded(isOurs: Bool, isOn: Bool) {
        lock.lock()
        defer { lock.unlock() }
        _theNumberOfTheWrites += 1
        _theNewestState = DNSEntryState(isOurs: isOurs, isOn: isOn,
                                        theNumberOfTheWrites: _theNumberOfTheWrites)
    }

    /// Is the entry of the dns proxy on in the system, as it was last known?
    ///
    /// It is the newest state that is known: a read of the entry puts it in
    /// the book, and so does a write that lands. It can be up to thirty
    /// seconds old - the check of the entry comes every thirty seconds - and
    /// a state that is old is still better than the state that the app wants.
    ///
    /// The state that the app wants is a different thing, and it is not the
    /// one to ask the provider about: the app may have decided that the entry
    /// goes off - the hold of the provider is open - while the system has the
    /// entry on, and it is the system that calls the provider. It was
    /// measured on this machine on the thirtieth of November 2026 that the
    /// difference was the whole of a window of five minutes: the chance of
    /// the provider wrote the entry on again at 21:34:21, and the app
    /// believed that the entry was off, so it never asked the provider
    /// whether it answered.
    var theEntryIsOnInTheSystem: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _theNewestState?.isOn ?? false
    }

    /// Is this state old?
    ///
    /// It is old when a write of the entry has landed since it was taken: the
    /// entry is not what it says any more.
    ///
    /// A state that has the number of the book is not old, and a state that
    /// has a number that is ahead of the book is not old either: the number
    /// only goes up, and a state that is ahead of it is a state of a write
    /// that the book has not been told about yet.
    func isOld(_ state: DNSEntryState) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return state.theNumberOfTheWrites < _theNumberOfTheWrites
    }

    /// The state of the entry that a decision is to be taken from.
    ///
    /// The state that is held is the one of the read that made it. When a
    /// write of the entry has landed since, that state is old, and the state
    /// of the book is the one to use: the write that landed put the state it
    /// produced there.
    ///
    /// The state of the book is never old, so the state that comes out of
    /// here is never old either: the write that brought the number of the
    /// writes up put its own state there with it, and a state that is taken
    /// out of the object of the system afterwards cannot be older than that.
    func theStateToDecideFrom(theStateThatIsHeld: DNSEntryState) -> DNSEntryState {
        lock.lock()
        defer { lock.unlock() }
        if theStateThatIsHeld.theNumberOfTheWrites < _theNumberOfTheWrites {
            return _theNewestState ?? theStateThatIsHeld
        }
        return theStateThatIsHeld
    }
}
