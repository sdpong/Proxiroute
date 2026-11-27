import Foundation

// One write of the entry of the dns proxy at a time.
//
// The system lets the write that lands first win, and the one that lands
// second is refused with "configuration is stale" - the copy it carries is
// old, because the first write changed the configuration underneath it.
//
// The app writes the entry from several places, and two of them can be on
// their way at the same time: the rewrite and the provider, the check and
// the chance. When that happens, the app is the one that makes its own copy
// stale, and the write that carries the decision of the app is the one that
// is refused.
//
// So: one write at a time. A request that comes while a write is on its way
// is not a second write - it is a note that somebody wants the entry
// written, and it is written after the write that is on its way.
//
// It was measured on the twenty seventh of November 2026 on this machine:
// the app decided at 07:17:02.969 that the entry goes off, the write of the
// rewrite landed at 07:17:03.047 and the system took it, and the write of
// the provider landed at 07:17:03.044 and the system refused it with
// "configuration is stale" - the write that carried the decision of the app
// was the one that was refused.
struct EntryWriteGate {

    // A write of the entry is on its way: from the reading of the entry to
    // the answer of the system about the write.
    private(set) var aWriteIsOnItsWay = false

    // Somebody wants the entry written while a write is on its way.
    private(set) var aWriteIsWanted = false

    // The attempt of the write that was wanted.
    //
    // The attempt counts how many times a write that the system refused has
    // been tried again. The one that has been tried the most is the one that
    // goes next: a write that starts over every time would try for ever.
    private(set) var theAttemptThatIsWanted = 0

    // How many writes have been let go of the gate.
    //
    // The number tells which write is the one on its way now. A timer that
    // was set for an earlier write must not let go of a later one.
    private(set) var theNumberOfTheWrite = 0

    // Somebody wants the entry of the dns proxy to be written.
    //
    // The answer says whether this one may go: it may when no write is on
    // its way. When a write is on its way, the want is written down and the
    // answer is no - the write that is on its way has to finish first.
    mutating func wants(attempt: Int) -> Bool {
        if aWriteIsOnItsWay {
            aWriteIsWanted = true
            theAttemptThatIsWanted = max(theAttemptThatIsWanted, attempt)
            return false
        }
        aWriteIsOnItsWay = true
        theNumberOfTheWrite += 1
        return true
    }

    // A write of the entry is over.
    //
    // The answer is the attempt of the write that was wanted, when somebody
    // wanted one while the write that is over was on its way. It is nil when
    // nobody wanted one.
    mutating func theWriteIsOver() -> Int? {
        aWriteIsOnItsWay = false
        guard aWriteIsWanted else { return nil }
        aWriteIsWanted = false
        let attempt = theAttemptThatIsWanted
        theAttemptThatIsWanted = 0
        return attempt
    }

    // Is the write with this number still the one on its way?
    //
    // It is the question a timer asks before it lets go of the gate: a
    // timer that was set for a write that is over must not let go of the
    // write that came after it.
    func isStillOnItsWay(number: Int) -> Bool {
        return aWriteIsOnItsWay && number == theNumberOfTheWrite
    }
}
