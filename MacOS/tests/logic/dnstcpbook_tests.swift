// The road over tcp has to remember that a pair failed.
//
// The round 68 measured on this machine that the same dead proxy was asked
// over tcp seven hundred and twelve times in sixty one milliseconds, while the
// road over udp knocked on it four times and remembered. The udp road was
// asked the same question and it learned from it; the tcp road asked the same
// question seven hundred times and learned nothing.
//
// The round 109 found where that was: the road over udp keeps a list of the
// servers that did not answer and leaves them alone for a while, and the road
// over tcp reads that very list - but the road over tcp only ever wrote to it
// when the connection could not be opened at all. The answer that did not come
// in time, which is the way this road misses most often, said nothing to
// anybody.
//
// The rules that are checked here:
//   - a pair whose server was not there is left alone for a moment, and the
//     next question is not asked of it
//   - a pair that failed because the name was not answered is not left alone:
//     the tunnel was open and the server was there
//   - the wait is not for ever: the pair is asked again after the wait
//   - the wait grows with the number of failures in a row
//   - a pair that answers is not left alone, and the next failure of it is a
//     new one
//   - the memory is of the pair and not of the name: another pair of the same
//     server is asked
//   - the memory is emptied with the book
//   - the memory has a limit
//   - the limit is on the whole memory and not on one of its two rows: the
//     pairs that answered do not make it grow
//   - the memory is measured with the clock of the machine that has been up
//   - the road over tcp asks the question of the pair that is left alone
//     nowhere: the shape of the code has to say where the memory is read
//   - a server that is not there is left alone before the wait of the road
//     over tcp returns: the two ways out of that wait used to skip it

import Foundation

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("the road over tcp remembers its failures:")

let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
func source(_ name: String) -> String {
    let path = extensionDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}


// ---------------------------------------------------------------- a pair that failed is left alone

DNSTCPBook.shared.reset()

// The server was not there: the pair is left alone for the first wait.
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the connection could not be opened", ms: 0,
                        theServerIsNotThere: true)
check(DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53"),
      "a pair whose server was not there is left alone for a moment")

// Another pair of the same server is not the pair that failed.
check(!DNSTCPBook.shared.isLeftAlone(pair: "relay -> 1.1.1.1:53"),
      "the memory is of the pair and not of the server")

// A pair that was never asked is not left alone.
check(!DNSTCPBook.shared.isLeftAlone(pair: "relay -> 8.8.8.8:53"),
      "a pair that was never asked is not left alone")

// ---------------------------------------------------------------- the wait is not for ever

// The wait of the first failure is three seconds: the pair is asked again
// after it.
check(!DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53",
                                      now: Date().timeIntervalSince1970 + 3.5),
      "the pair is asked again after the wait of the first failure")

// ---------------------------------------------------------------- the wait grows with the failures

DNSTCPBook.shared.reset()
// The clock of the memory is the clock of the machine that has been up.
let now = ProcessInfo.processInfo.systemUptime

// one failure: the wait is three seconds
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the connection could not be opened", ms: 0,
                        theServerIsNotThere: true)
check(DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53", now: now + 2.5),
      "one failure in a row: the pair is left alone for three seconds")
check(!DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53", now: now + 3.5),
      "one failure in a row: the pair is asked again after three seconds")

// two failures in a row: the wait is ten seconds
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the connection could not be opened", ms: 0,
                        theServerIsNotThere: true)
check(DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53", now: now + 9.5),
      "two failures in a row: the pair is left alone for ten seconds")
check(!DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53", now: now + 10.5),
      "two failures in a row: the pair is asked again after ten seconds")

// three failures in a row: the wait is thirty seconds
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the connection could not be opened", ms: 0,
                        theServerIsNotThere: true)
check(DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53", now: now + 29.5),
      "three failures in a row: the pair is left alone for thirty seconds")
check(!DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53", now: now + 30.5),
      "three failures in a row: the pair is asked again after thirty seconds")

// ---------------------------------------------------------------- a pair that answers is asked

DNSTCPBook.shared.reset()

// the pair failed and then answered: it is not left alone any more
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the connection could not be opened", ms: 0,
                        theServerIsNotThere: true)
check(DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53"),
      "the pair that failed is left alone")
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: true, reason: nil, ms: 120)
check(!DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53"),
      "a pair that answered is not left alone")

// and the next failure of it is a new one: the wait is the first one again
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the connection could not be opened", ms: 0,
                        theServerIsNotThere: true)
check(DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53", now: now + 2.5),
      "the next failure of a pair that answered is a new one: the wait is three seconds")
check(!DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53", now: now + 3.5),
      "the next failure of a pair that answered is a new one: it is asked after three seconds")

// ---------------------------------------------------------------- the failure of a name is not the failure of the server

// A pair that failed because the server is not there is left alone: the
// server is gone, and the next name must not pay a timeout for it.
//
// A pair that failed because the name was not answered is not left alone:
//// the tunnel was open and the server was there, and the next name may well
// be answered by it. This is the difference the road over udp makes as well:
// a server that could not be reached is left alone, and a server that got
// the question and had no answer for it is asked again.
DNSTCPBook.shared.reset()
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the answer did not come in time", ms: 0)

check(!DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53"),
      "a pair that failed because the name was not answered is not left alone")

DNSTCPBook.shared.reset()
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the connection could not be opened", ms: 0,
                        theServerIsNotThere: true)
check(DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53"),
      "a pair that failed because the server is not there is left alone")

// ---------------------------------------------------------------- the clock of the memory

// The clock of the memory is the clock of the machine that has been up, and
// not the clock of the wall: the wall can be moved by hand, and a wait that
// is measured with it can be made longer or shorter from the outside.
let tcpSource = source("Socks5DNSOverTCP.swift")
check(tcpSource.contains("ProcessInfo.processInfo.systemUptime"),
      "the memory of the road over tcp is measured with the clock of the machine that has been up")
check(!tcpSource.contains("failedAt[pair] = Date().timeIntervalSince1970"),
      "the memory of the road over tcp is not measured with the clock of the wall")

// ---------------------------------------------------------------- the memory has a limit

// The memory is a memory and not a store: the pair that has been failing the
// longest is dropped when the list is full. Without a limit the memory would
// grow with every name that ever failed, and the names of a machine are many.
DNSTCPBook.shared.reset()
for i in 0..<80 {
    DNSTCPBook.shared.note(pair: "relay -> 10.0.0.\(i):53", answered: false,
                            reason: "the connection could not be opened", ms: 0,
                            theServerIsNotThere: true)
}
// The pairs that were there first are not remembered any more: they are asked
// again, because the memory is full and the oldest is dropped.
check(!DNSTCPBook.shared.isLeftAlone(pair: "relay -> 10.0.0.0:53"),
      "the oldest pair is dropped when the memory is full")
// and the ones that failed last are still remembered
check(DNSTCPBook.shared.isLeftAlone(pair: "relay -> 10.0.0.79:53"),
      "the pair that failed last is still remembered")

// ---------------------------------------------------------------- the limit is on the whole memory

// The limit has to be on the memory and not on one of its two rows.
//
// The memory is made of two rows: the row of the pairs that are left alone
// and the row of the failures in a row. The row of the failures in a row used
// to be written as a zero for every pair that answered, and a zero is still a
// row: so a pair that never failed at all got a row of its own, and the
// memory grew with every name of the machine while the limit did not see it.
// The limit was on one row and the memory was two rows.
//
// The book that keeps what every pair did is a different thing and it is not
// in this test: that one grows with the names of the machine and it is meant
// to.
DNSTCPBook.shared.reset()
for i in 0..<80 {
    DNSTCPBook.shared.note(pair: "relay -> 10.0.0.\(i):53", answered: false,
                            reason: "the connection could not be opened", ms: 0,
                            theServerIsNotThere: true)
}
let afterFailures = DNSTCPBook.shared.sizeOfTheMemory()
check(afterFailures.leftAlone == 64,
      "the memory that is full holds 64 pairs of the ones that failed")
check(afterFailures.failures == afterFailures.leftAlone,
      "the two rows of the memory hold the same pairs: the row of the failures in a row is not bigger than the row of the pairs that are left alone")

// and the pairs that answered and never failed do not get a row at all
DNSTCPBook.shared.reset()
for i in 0..<80 {
    DNSTCPBook.shared.note(pair: "relay -> 10.0.1.\(i):53", answered: true, reason: nil, ms: 120)
}
let afterAnswers = DNSTCPBook.shared.sizeOfTheMemory()
check(afterAnswers.leftAlone == 0,
      "the memory does not grow with the pairs that answered: it holds none of them")
check(afterAnswers.failures == 0,
      "the row of the failures in a row does not grow with the pairs that answered either")

// and a pair that failed and then answered is forgotten by both rows
DNSTCPBook.shared.reset()
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the connection could not be opened", ms: 0,
                        theServerIsNotThere: true)
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: true, reason: nil, ms: 120)
let afterAnswer = DNSTCPBook.shared.sizeOfTheMemory()
check(afterAnswer.leftAlone == 0,
      "a pair that answered is not in the memory any more")
check(afterAnswer.failures == 0,
      "the row of the failures in a row forgets the pair that answered as well")

// and the next failure of it is the first one again, not the second
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the connection could not be opened", ms: 0,
                        theServerIsNotThere: true)
check(DNSTCPBook.shared.sizeOfTheMemory().failures == 1,
      "the next failure of a pair that answered is the first failure in a row")

// and the shape of the code says it: the answer takes the row out of it, it
// does not write a zero into it
check(tcpSource.contains("failuresInARow.removeValue(forKey: pair)"),
      "the pair that answered is taken out of the row of the failures in a row")
check(!tcpSource.contains("failuresInARow[pair] = 0"),
      "the row of the failures in a row is not written with a zero: a zero is still a row")

// ---------------------------------------------------------------- the shape of the code

// The memory has to be read where the question goes out, and not only
// written where the failure is: a memory that is written and never read is
// not a memory.
let tcp = source("Socks5DNSOverTCP.swift")
let remote = source("RemoteDNS.swift")

check(tcp.contains("isLeftAlone(pair:"),
      "the road over tcp asks the memory before it asks the question")
check(tcp.contains("DNSTCPBook.shared.isLeftAlone(pair: pair)"),
      "the memory is read with the pair of the question")
// The memory is read before the connection is opened: a pair that is left
// alone must not cost a timeout.
let readAt = tcp.range(of: "isLeftAlone(pair: pair)")
let openAt = tcp.range(of: "openTCP(host:")
if let readAt = readAt, let openAt = openAt {
    check(readAt.lowerBound < openAt.lowerBound,
          "the memory is read before the connection is opened")
} else {
    check(false, "the memory is read before the connection is opened")
}
// The failure is written down where it happens, so that the memory and the
// count of the failures are the same event.
check(tcp.contains("failedAt[pair] = ProcessInfo.processInfo.systemUptime"),
      "the failure is written into the memory where it happens")
// The failure of a name and the failure of the server are told apart: only
// the second one leaves the pair alone.
check(tcp.contains("theServerIsNotThere: Bool = false"),
      "the book of the road over tcp tells the failure of a name from the failure of a server")
check(tcp.contains("if theServerIsNotThere {"),
      "only the failure of the server leaves the pair alone")
// The memory is emptied with the book.
check(tcp.contains("failedAt.removeAll()"),
      "the memory is emptied with the book")
// The road over udp has the same thing, and it is the thing the road over tcp
// did not have. The two are named the same way on purpose: the road over tcp
// is the fallback of the road over udp, and a fallback that does not learn
// from the failure of its road asks the dead one again and again.
check(remote.contains("pausedUntil"),
      "the road over udp keeps the servers that did not answer")
check(remote.contains("func pause(_ endpoint: Socks5RelayEndpoint)"),
      "the road over udp has a way of leaving a server alone")

// The two ways out of the wait of the road over tcp have to say that the
// server is not there before they return: the note was after them, so a
// server that was not there was not left alone when the answer came in the
// meantime or when the deadline was reached.
//
// The two places are in the same loop: the note of the server that is not
// there, and the two ways out of the wait. The order of the two is the thing
// that is checked.
let waitLoop = remote.range(of: "while group.wait(timeout: .now() + 0.02)")
// The places inside that loop: the file has one way out of the wait before
// the loop and one inside it, and the one that matters is the one inside.
var pauseInLoop: Range<String.Index>?
var earlyInLoop: Range<String.Index>?
if let waitLoop = waitLoop {
    pauseInLoop = remote.range(of: "if outcome.isGone { RemoteDNS.pause(server) }",
                               range: waitLoop.upperBound..<remote.endIndex)
    earlyInLoop = remote.range(of: "if box.value != nil { return }",
                               range: waitLoop.upperBound..<remote.endIndex)
}
if let waitLoop = waitLoop, let pauseInLoop = pauseInLoop, let earlyInLoop = earlyInLoop {
    check(pauseInLoop.lowerBound > waitLoop.lowerBound && pauseInLoop.lowerBound < earlyInLoop.lowerBound,
          "the server that is not there is left alone before the wait of the road over tcp returns")
} else {
    check(false, "the server that is not there is left alone before the wait of the road over tcp returns")
}

// ---------------------------------------------------------------- one failure is counted once

// The note that leaves a server alone was moved into the wait of the road
// over tcp, and that wait can go round many times: every twenty milliseconds
// it asks whether the answer is there.  So the same failure could be counted
// again and again, and each count would push the wait of that server further
// out.
//
// It is not counted again: a server that is already left alone is not left
// alone for longer, and the count of the failures in a row is only moved when
// the server is not left alone at that moment.  The shape of the code is
// checked here so that the property does not disappear with a refactoring.
check(remote.contains("if let until = pausedUntil[endpoint], until > now { return }"),
      "a server that is already left alone is not left alone for longer: one failure is counted once")

// The early return is only the thing that stops the count if the window of
// the server is longer than the wait of the road over tcp.  If the window
// ended while the road was still waiting, the next turn of that wait would
// count the same failure again.
//
// The two numbers are read out of the source and compared here: a check that
// only looks for the line of the early return says that it is there, and not
// that it is the thing that stops the count.
func seconds(after marker: String, in text: String) -> Double? {
    guard let at = text.range(of: marker) else { return nil }
    let tail = text[at.upperBound...]
    let digits = tail.prefix { $0.isNumber || $0 == "." }
    return digits.isEmpty ? nil : Double(String(digits))
}
let pauseForBlock109 = remote.components(separatedBy: "private static func pauseFor").last ?? ""
let firstWait109 = seconds(after: "case 1: return ", in: pauseForBlock109)
let openWait109 = seconds(after: "static let openWait: TimeInterval = ", in: remote)
let answerWait109 = seconds(after: "static let answerWait: TimeInterval = ", in: remote)
check(firstWait109 != nil && openWait109 != nil && answerWait109 != nil,
      "the wait of a server that is left alone and the wait of the road over tcp can be read out of the source")
if let first = firstWait109, let open = openWait109, let answer = answerWait109 {
    let budget = open + answer + 0.5
    check(first > budget,
          "the window of a server that is left alone (\(first) seconds) is longer than the wait of the road over tcp (\(budget) seconds): one failure cannot be counted twice")
}

// ---------------------------------------------------------------- the memory is emptied with the book

DNSTCPBook.shared.reset()
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the connection could not be opened", ms: 0,
                        theServerIsNotThere: true)
check(DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53"),
      "the pair is left alone")
DNSTCPBook.shared.reset()
check(!DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53"),
      "the memory is emptied with the book")

// ---------------------------------------------------------------- the memory is of the pair

// The road over tcp asks four resolvers of the same server. They are four
// pairs, and one pair that failed does not say anything about the other three.
DNSTCPBook.shared.reset()
DNSTCPBook.shared.note(pair: "relay -> 9.9.9.9:53", answered: false,
                        reason: "the connection could not be opened", ms: 0,
                        theServerIsNotThere: true)
check(DNSTCPBook.shared.isLeftAlone(pair: "relay -> 9.9.9.9:53"),
      "the pair that failed is left alone")
for other in ["relay -> 223.5.5.5:53", "relay -> 8.8.8.8:53", "relay -> 1.1.1.1:53"] {
    check(!DNSTCPBook.shared.isLeftAlone(pair: other),
          "the other pair of the same server is asked: \(other)")
}

print("the road over tcp remembers its failures: ok")
