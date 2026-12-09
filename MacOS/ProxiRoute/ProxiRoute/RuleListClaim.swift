import Foundation

// The generations of the list of the rules, and whether a change that began in
// one of them may still be written.
//
// The rules window writes the whole list, so a list that changed after the
// window read it would be written over. The window therefore compares the list
// a change began in with the list that is in the preferences now.
//
// Comparing the lists is not enough. A profile that was switched and switched
// back leaves a list that reads exactly the same, while the app took another
// list in between: the extension and the gateway were told about that other
// list, and the window that still shows the first one knows nothing of it. So
// the app counts the times it takes a list in - at the places where it really
// does that - and a change is written only in the generation it began in.

// How many times the app took a list of rules in since it started.
//
// It is read from the main thread and written from the main thread as well,
// but the lock is there for the places that are not: the count must not be
// torn in two by two threads that are not the main one.
final class RuleListGenerations {
    private let lock = NSLock()
    private var count = 0

    // The generation of now.
    var now: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    // A list was taken in: the next generation begins, and this is its number.
    @discardableResult
    func aListWasTakenIn() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

// Whether a change of the rules may be written.
enum RuleListClaim {

    // Whether two lists are the same list.
    //
    // The lists are compared as they are, with every field and in order. The
    // values are strings and switches, and a comparison of the bridged arrays
    // says whether every rule of the one is equal to the rule at the same
    // place of the other. The name of a rule and its id are part of what would
    // be written over, so they are part of the comparison.
    static func theSameList(_ one: [[String: Any]], _ other: [[String: Any]]) -> Bool {
        return (one as NSArray).isEqual(other as NSArray)
    }

    // Whether the change that began in one list may be written now.
    //
    // Three generations have to be one generation - the one the change began
    // in, the one the window read its list in, and the one of now - and three
    // lists have to be one list: the list the change began in, the list the
    // window read, and the list that is in the preferences now.
    //
    // A change that began in nothing (the window was not read for it) is not
    // written either: there is no list it was made for.
    static func mayBeWritten(generationWhenItBegan: Int,
                             generationTheWindowRead: Int,
                             generationNow: Int,
                             listWhenItBegan: [[String: Any]]?,
                             listTheWindowRead: [[String: Any]],
                             listNow: [[String: Any]]) -> Bool {
        guard let listWhenItBegan else { return false }
        guard generationWhenItBegan == generationNow,
              generationTheWindowRead == generationNow else { return false }
        return theSameList(listWhenItBegan, listNow) && theSameList(listTheWindowRead, listNow)
    }
}

// What became of a save of the rules window.
//
// A save is one list, and everything that is carried under it is that list:
// the rules that go to the gateway, the identity the extension is asked about,
// and the rules that go to the extension. When another program replaces the
// list in the preferences in the middle of it, the rest of the save stops: the
// list that is there now was not written by this save.
enum TheFateOfTheSave: Equatable {
    // The list of the save was still the list in the preferences when it was
    // put to the gateway and when the app went on with it.
    //
    // It does not say that the extension is running it: there may be no
    // tunnel, the tunnel may be bound to another build of the extension, and
    // the extension may refuse the list.
    case itWentThrough
    // The list of the save was replaced before anything was given to the
    // gateway: nothing was carried anywhere.
    case replacedBeforeTheGateway
    // The gateway was given the list of the save, and the list was replaced
    // afterwards: nothing was sent to the extension under this save.
    case replacedAfterTheGateway
}
