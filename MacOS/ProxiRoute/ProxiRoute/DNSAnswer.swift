import Foundation

// The answer of the system about the entry of the dns proxy.
//
// The read of the entry and the write that does not wait for the answer of
// the system are two halves of one write. One of them writes the entry and
// the other one does not: the one that has written it says so, and the
// other one sees it and leaves the entry alone.
//
// The two halves do not always run on the same queue, and the flags of the
// answer are read and written from both of them. They are behind a lock, so
// that a flag is never half written.
//
// The lock does not make the two halves see each other: the half that waits
// has to look at a flag and the half that does not wait has to set it, and
// the two of them have to do that in the wrong order for both of them to
// write. The claim of the write is what takes that order away: the claim is
// taken once, and the half that gets it writes the entry.
final class DNSAnswered {
    // The lock of the answer.
    private let lock = NSLock()
    // the system has answered
    private var _value = false
    // the entry has been written
    private var _written = false

    /// The system has answered about the entry of the dns proxy.
    ///
    /// The write that does not wait for the answer of the system asks this:
    /// the write is not needed when the system has answered, because the
    /// system says what is there.
    var value: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _value
        }
        set {
            lock.lock()
            _value = newValue
            lock.unlock()
        }
    }

    /// The entry of the dns proxy has been written.
    ///
    /// It is the state behind the claim of the write.
    var written: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _written
        }
        set {
            lock.lock()
            _written = newValue
            lock.unlock()
        }
    }

    /// Takes the write of the entry of the dns proxy.
    ///
    /// The first one that takes it writes the entry. The one that comes
    /// after it does not get it, and it does not write.
    ///
    /// This is the whole of the fix of the round 95: the two halves of one
    /// write used to look at two flags of their own, and a half that had
    /// already looked at one of them could not see the other one.
    func claimTheWriteOfTheEntry() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if _written { return false }
        _written = true
        return true
    }
}

// The instrument of the two halves of one write.
//
// The two halves meet in a narrow gap: the half that waits has to look at a
// flag, and the half that does not wait has to set it, and the two of them
// have to do that in the wrong order for both of them to write.
//
// The program does not open that gap on its own, and this instrument opens
// it, so that the two halves can be seen meeting: it holds the answer of
// the system back, and it keeps the gap open long enough for the answer to
// land inside it.
//
// It is off unless a file says that it is on, and the file is read every
// time the entry of the dns proxy is about to be written.
enum DNSAnswerInstrument {
    /// The file that says that the instrument is on.
    ///
    /// It holds two numbers: how many milliseconds the answer of the system
    /// is held back, and how many milliseconds the gap between the two
    /// halves is kept open.
    static let fileName = "instrument-the-two-halves.txt"

    /// The folder of the app in the home of the user.
    static func theFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        return home.appendingPathComponent("Library/Application Support/ProxiRoute")
    }

    /// The file that says that the instrument is on.
    static func theFile(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        return theFolder(home: home).appendingPathComponent(fileName)
    }

    /// The two numbers of the instrument.
    struct Settings: Equatable {
        /// How many milliseconds the answer of the system is held back.
        var theAnswerIsHeldMs: Int
        /// How many milliseconds the gap between the two halves is kept open.
        var theGapIsKeptOpenMs: Int
    }

    /// The settings of the instrument, or nothing when it is off.
    ///
    /// The file is read every time, and not once at the start: the
    /// instrument is turned on and off between two runs of the app, and the
    /// app is not started again for it.
    static func theSettings(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Settings? {
        guard let text = try? String(contentsOf: theFile(home: home), encoding: .utf8) else { return nil }
        let numbers = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" })
        guard numbers.count >= 2,
              let held = Int(numbers[0]),
              let gap = Int(numbers[1]),
              held >= 0, gap >= 0 else { return nil }
        return Settings(theAnswerIsHeldMs: held, theGapIsKeptOpenMs: gap)
    }

    /// How many milliseconds the answer of the system is held back.
    ///
    /// Zero means that the instrument is off, and that the answer of the
    /// system is used the moment it comes.
    static func howLongTheAnswerIsHeld(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int {
        return theSettings(home: home)?.theAnswerIsHeldMs ?? 0
    }

    /// How many milliseconds the gap between the two halves is kept open.
    ///
    /// Zero means that the instrument is off, and that the gap is as wide as
    /// the two lines of code that make it.
    static func howLongTheGapIsKeptOpen(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int {
        return theSettings(home: home)?.theGapIsKeptOpenMs ?? 0
    }
}
