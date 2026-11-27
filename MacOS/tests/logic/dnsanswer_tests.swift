import Foundation

// One write of the entry of the dns proxy, from the two halves of one write.
//
// The round 94 put a gate between the writers of the app: one write of the
// entry at a time. The round 95 found the last hole of it, and it is not a
// hole of two writers: it is a hole of one write.
//
// The read of the entry and the write that does not wait for the answer of
// the system are two halves of one write. The half that waits looks at a
// flag before it writes, and the half that does not wait sets that flag
// before it writes. The two flags were two flags of their own - "the system
// has answered" and "the entry has been written" - so a half that had
// already looked at one of them could not see the other one. When the two
// halves meet in that order, both of them write.
//
// The claim of the write is the rule that takes that order away: the claim
// is taken once, and the half that gets it writes the entry.
//
// The rules that are checked here:
//   - the system has answered, or it has not
//   - the first claim is given out, and the second one is not
//   - the claim is the same thing as the entry having been written
//   - many threads that ask for the claim at the same time: one of them
//     gets it
//   - the old two flags let both halves write, and the claim does not
//   - the instrument of the two halves is off unless a file says that it is
//     on, and it reads its two numbers
//   - the two halves of one write take the claim
//   - the two halves of one write are two methods of their own, so that the
//     instrument can hold the answer back and keep the gap open

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("dns answer tests:")

// ---------------------------------------------------------------- the answer

// The system has not answered yet.
var answered = DNSAnswered()
check(!answered.value, "the system has not answered at the beginning")

// The system has answered.
answered.value = true
check(answered.value, "the answer of the system is there")

// The claim of the write is taken once.
let first = DNSAnswered()
check(first.claimTheWriteOfTheEntry(), "the first claim is given out")
check(!first.claimTheWriteOfTheEntry(), "the second claim is not given out")
check(!first.claimTheWriteOfTheEntry(), "the third claim is not given out either")

// The claim and the flag of the written entry are the same thing.
let same = DNSAnswered()
check(!same.written, "the entry has not been written before the claim")
_ = same.claimTheWriteOfTheEntry()
check(same.written, "the claim writes the entry down")

// The claim does not say anything about the answer of the system.
let apart = DNSAnswered()
_ = apart.claimTheWriteOfTheEntry()
check(!apart.value, "the claim does not answer for the system")

// Many threads that ask for the claim at the same time: one of them gets it.
let racers = DNSAnswered()
let winners = NSLock()
var theWinners = 0
let group = DispatchGroup()
for _ in 0..<64 {
    DispatchQueue.global().async(group: group) {
        if racers.claimTheWriteOfTheEntry() {
            winners.lock()
            theWinners += 1
            winners.unlock()
        }
    }
}
group.wait()
check(theWinners == 1, "one thread out of sixty four gets the claim")

// The old two flags let both halves write.
//
// This is the hole of the round 95, in a model that is not the app: the half
// that does not wait reads the flag of the answer, the half that waits sets
// it and reads the other flag, and the half that does not wait sets that
// other flag. The order of the four lines is the order that the two halves
// of one write can have.
func theWritesOfTheOldProtocol() -> Int {
    var value = false
    var written = false
    var writes = 0
    // the half that does not wait: the system has not answered
    let theAnswerHasNotCome = !value
    // the half that waits: the answer comes, and it looks at the other flag
    value = true
    let theEntryHasNotBeenWritten = !written
    // the half that does not wait writes, and it writes it down
    if theAnswerHasNotCome {
        written = true
        writes += 1
    }
    // the half that waits writes too: it did not see the flag
    if theEntryHasNotBeenWritten {
        writes += 1
    }
    return writes
}
check(theWritesOfTheOldProtocol() == 2, "the old two flags let both halves write")

// The same order with the claim: one of them writes.
let withTheClaim = DNSAnswered()
var theWrites = 0
// the half that does not wait: the system has not answered
let theAnswerHasNotCome = !withTheClaim.value
// the half that waits: the answer comes, and it takes the claim
withTheClaim.value = true
if withTheClaim.claimTheWriteOfTheEntry() { theWrites += 1 }
// the half that does not wait writes, and it takes the claim
if theAnswerHasNotCome, withTheClaim.claimTheWriteOfTheEntry() { theWrites += 1 }
check(theWrites == 1, "the claim lets one of the two halves write")

// ------------------------------------------------------- the instrument

// The instrument is off when the file is not there.
let empty = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pr95-empty-\(UUID().uuidString)")
try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
check(DNSAnswerInstrument.theSettings(home: empty) == nil, "the instrument is off when there is no file")
check(DNSAnswerInstrument.howLongTheAnswerIsHeld(home: empty) == 0, "the answer is not held back when the instrument is off")
check(DNSAnswerInstrument.howLongTheGapIsKeptOpen(home: empty) == 0, "the gap is not kept open when the instrument is off")

// The instrument is on when the file holds its two numbers.
let folder = DNSAnswerInstrument.theFolder(home: empty)
try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let file = DNSAnswerInstrument.theFile(home: empty)
try? "6000 3000".write(to: file, atomically: true, encoding: .utf8)
let settings = DNSAnswerInstrument.theSettings(home: empty)
check(settings == DNSAnswerInstrument.Settings(theAnswerIsHeldMs: 6000, theGapIsKeptOpenMs: 3000),
      "the instrument reads its two numbers")
check(DNSAnswerInstrument.howLongTheAnswerIsHeld(home: empty) == 6000, "the answer is held back for six seconds")
check(DNSAnswerInstrument.howLongTheGapIsKeptOpen(home: empty) == 3000, "the gap is kept open for three seconds")

// A file that does not hold two numbers is no instrument.
try? "6000".write(to: file, atomically: true, encoding: .utf8)
check(DNSAnswerInstrument.theSettings(home: empty) == nil, "a file with one number is no instrument")
try? "six thousand three thousand".write(to: file, atomically: true, encoding: .utf8)
check(DNSAnswerInstrument.theSettings(home: empty) == nil, "a file with words in it is no instrument")
try? "-1 0".write(to: file, atomically: true, encoding: .utf8)
check(DNSAnswerInstrument.theSettings(home: empty) == nil, "a file with a negative number is no instrument")

// The file is read every time, and not once at the start.
try? "6000 3000".write(to: file, atomically: true, encoding: .utf8)
check(DNSAnswerInstrument.howLongTheAnswerIsHeld(home: empty) == 6000, "the instrument is on")
try? "0 0".write(to: file, atomically: true, encoding: .utf8)
check(DNSAnswerInstrument.howLongTheAnswerIsHeld(home: empty) == 0, "the instrument is turned off again")
try? FileManager.default.removeItem(at: file)
check(DNSAnswerInstrument.theSettings(home: empty) == nil, "the instrument is off when the file is taken away")

// ------------------------------------------------- the place of the rule

// The place of the rule is in the source of the app, and not in this file:
// the app is too big to be compiled into a test.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let viewModelURL = appDir.appendingPathComponent("ProxiRouteViewModel.swift")
let answerURL = appDir.appendingPathComponent("DNSAnswer.swift")
let source = (try? String(contentsOf: viewModelURL, encoding: .utf8)) ?? ""
let answer = (try? String(contentsOf: answerURL, encoding: .utf8)) ?? ""

check(!source.isEmpty, "the source of the app is there to be looked at")
check(!answer.isEmpty, "the answer of the system is in a file of its own")

if !source.isEmpty {
    // The two halves of one write take the claim of the write: that is the
    // whole of the fix.
    check(source.contains("guard answered.claimTheWriteOfTheEntry() else {"),
          "the two halves of one write take the claim of the write")

    // The two halves are two methods of their own, so that the instrument
    // can hold the answer back and keep the gap between them open.
    check(source.contains("private func theAnswerAboutTheEntry("),
          "the answer of the system is a method of its own")
    check(source.contains("private func theFallbackWritesTheEntry("),
          "the write that does not wait for the answer is a method of its own")

    // The instrument is in the two halves.
    check(source.contains("DNSAnswerInstrument.howLongTheAnswerIsHeld()"),
          "the answer of the system can be held back")
    check(source.contains("DNSAnswerInstrument.howLongTheGapIsKeptOpen()"),
          "the gap between the two halves can be kept open")

    // The source is not the build without the claim: in that build the two
    // halves look at two flags of their own.
    check(!source.contains("if answered.written {"),
          "the source is not the build without the claim")
    check(!source.contains("answered.written = true"),
          "the two halves do not set the flag of the other half")

    // The half that does not wait tells the other half that it does not
    // write: that is what the claim is for.
    check(source.contains("the answer of the system about the dns proxy entry came first"),
          "the write that does not wait tells the other half that it does not write")
}

if !answer.isEmpty {
    // The claim is in the file of the answer, and it is taken once.
    check(answer.contains("func claimTheWriteOfTheEntry() -> Bool"),
          "the claim of the write of the entry is in the file of the answer")
    check(answer.contains("if _written { return false }"),
          "the claim is given out once")
    check(answer.contains("private let lock = NSLock()"),
          "the flags of the answer are behind a lock")
}
