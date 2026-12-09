import Foundation

// The clock of the roads.
//
// The account of the round 114 (report 30.99.29): the fallback of the dns
// was measured by nobody, because the log could not say when the two roads
// were dark together, and the lines() that said that a name was answered were
// written at most every thirty seconds.
//
// What is checked here:
//
//   - the moment the two roads are dark together is a moment of its own, and
//     it is not the moment the clock of the grace starts
//   - a stretch of darkness that ended because a road answered and a stretch
//     that ended because the belief of a road was over are told apart
//   - a belief that ended by itself is seen even when no question came in
//     between, and a road that fails again after that opens a new stretch
//   - the numbers of the lines() go one after the other without a gap, and the
//     counters of the checkpoints are the counters of that stretch
//   - the result of a write of the machine is paired with the write it
//     belongs to, and a result of a run that is over is not counted in the
//     run that came after it
//   - a message is the answer of a question only when its number, its flags
//     and the question that is in it say so

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

// ------------------------------------------------------------------ the lines()

// The lines() are written from many threads at the same time, so the table of
// them is under a lock of its own: a table that two threads write at once
// loses a line, and the test would be measuring the table and not the clock.
let linesLock = NSLock()
var stored: [String] = []
DNSRoadClock.setWriter { line in
    linesLock.lock()
    stored.append(line)
    linesLock.unlock()
}

// the lines() that were written, in the order they were written
func lines() -> [String] {
    linesLock.lock(); defer { linesLock.unlock() }
    return stored
}

// the lines() of one kind, in the order they were written
func lines(of kind: String) -> [String] {
    lines().filter { $0.contains("kind=\(kind) ") }
}

func resetLines() {
    linesLock.lock()
    stored = []
    linesLock.unlock()
}

// the value of a key of a line
func value(_ key: String, of line: String) -> String? {
    for piece in line.split(separator: " ") {
        if piece.hasPrefix("\(key)=") {
            return String(piece.dropFirst(key.count + 1))
        }
    }
    return nil
}

// the clock of the tests starts here
DNSRoadClock.shared.beginSession()
resetLines()

print("the clock of the roads:")

// -------------------------------------------------- the moment the roads are dark

DNSRoadClock.shared.observe(tlsDark: false, remoteDark: false)
check(lines(of: "dark").isEmpty,
      "no road is dark: there is no moment of darkness")

DNSRoadClock.shared.observe(tlsDark: true, remoteDark: false)
check(lines(of: "dark").isEmpty,
      "one road is dark: the two roads are not dark together")

DNSRoadClock.shared.observe(tlsDark: true, remoteDark: true)
check(lines(of: "dark").count == 1,
      "the two roads are dark together: the moment is written down")
check(value("tls", of: lines(of: "dark")[0]) == "1"
      && value("remote", of: lines(of: "dark")[0]) == "1",
      "the moment says which roads are dark")

// the same look again says nothing new
DNSRoadClock.shared.observe(tlsDark: true, remoteDark: true)
check(lines(of: "dark").count == 1,
      "the two roads are dark together and stay so: the moment is not written twice")

// -------------------------------------------------------------- a road answers

DNSRoadClock.shared.noteAnswer(road: .tls, verified: true)
check(lines(of: "answer").count == 1,
      "an answer came in: it is written down")
check(value("verified", of: lines(of: "answer")[0]) == "1",
      "the answer that was checked against its question is marked as checked")
check(value("road", of: lines(of: "answer")[0]) == "tls",
      "the answer says which road it came in on")

DNSRoadClock.shared.observe(tlsDark: false, remoteDark: true)
check(lines(of: "light").count == 1,
      "a road answered: the stretch of darkness is over")
check(value("why", of: lines(of: "light")[0]) == "answered",
      "the stretch ended because a road answered")

// --------------------------------------- a belief that ended by itself

DNSRoadClock.shared.observe(tlsDark: true, remoteDark: true)
check(lines(of: "dark").count == 2,
      "the two roads are dark together again: a new stretch of darkness")

DNSRoadClock.shared.observe(tlsDark: true, remoteDark: false)
check(lines(of: "light").count == 2,
      "the belief of the other road was over: the stretch of darkness is over")
check(value("why", of: lines(of: "light")[1]) == "belief-ended",
      "the stretch ended because the belief was over and not because of an answer")

// --------------------------------- the expiry that nobody looked at

// The stretch of darkness goes on, and the belief of a road is over after
// ten seconds. Nothing comes in between, and the next look says that the
// roads are dark together again - because the road that failed again is dark
// again.
//
// The stretch of darkness that is over has to be over all the same, and the
// road that fails again has to open a new one.
DNSRoadClock.shared.observe(tlsDark: true, remoteDark: true)
let before = lines(of: "dark").count
check(before == 3,
      "the two roads are dark together a third time")

// the belief of the other road is over and nobody looked at it
DNSRoadClock.shared.observe(tlsDark: true, remoteDark: false)
check(lines(of: "light").count == 3,
      "the belief that ended by itself is seen at the next look")
check(lines(of: "dark").count == before,
      "the stretch that was over is not written down again")

DNSRoadClock.shared.observe(tlsDark: true, remoteDark: true)
check(lines(of: "dark").count == before + 1,
      "the road that failed again opens a new stretch of darkness")
check(lines(of: "light").count == 3,
      "the new stretch is not closed again")

// ----------------------- the real memory of a road, and the expiry of it

// The belief of a road is over after ten seconds, and it is the memory of
// the road that says so - not the clock of the roads. The two have to be
// asked the same question.
var road = DNSRoadBook()
let memory = DNSNetworkFallback.Memory()
let start = 1000.0
road.noteClosed(now: start)
memory.noteFailure(now: start)
check(road.isClosed(now: start + 1) && memory.isDark(now: start + 1),
      "the memory of a road that failed a moment ago says that it is dark")

// the belief of the road is over, and nobody looked at it
check(road.isClosed(now: start + 9) && memory.isDark(now: start + 9),
      "nine seconds later the road is still believed to be dark")
check(road.isClosed(now: start + 11) == false && memory.isDark(now: start + 11) == false,
      "eleven seconds later the road is not believed to be dark any more")

// the road fails again: a new stretch of darkness
let again = start + 12
road.noteClosed(now: again)
memory.noteFailure(now: again)
check(road.isClosed(now: again) && memory.isDark(now: again),
      "the road that fails again is dark again")

// ------------------------------------- the expiry of a belief, in the real path
//
// The stretch of darkness goes on, and the belief of a road is over after
// ten seconds. No question comes in between, and the road that fails again
// in the background is dark again - so the next look says that the two roads
// are dark together, and the stretch of darkness that was over has to be
// over all the same.
resetLines()
DNSRoadClock.shared.beginSession()
var book = DNSRoadBook()
let far = DNSNetworkFallback.Memory()
let moment = 5000.0
book.noteClosed(now: moment)
far.noteFailure(now: moment)
DNSRoadClock.shared.observe(tlsDark: book.isClosed(now: moment),
                            remoteDark: far.isDark(now: moment))
check(lines(of: "dark").count == 1,
      "the two roads are dark together: the stretch of darkness begins")

// the belief of both roads is over, and nobody looked at it
let later = moment + 30
DNSRoadClock.shared.observe(tlsDark: book.isClosed(now: later),
                            remoteDark: far.isDark(now: later))
check(lines(of: "light").count == 1,
      "the belief that ended by itself ends the stretch of darkness")
check(value("why", of: lines(of: "light")[0]) == "belief-ended",
      "the stretch ended because the belief was over and not because of an answer")

// the road fails again in the background: a new stretch of darkness
book.noteClosed(now: later)
far.noteFailure(now: later)
DNSRoadClock.shared.observe(tlsDark: book.isClosed(now: later),
                            remoteDark: far.isDark(now: later))
check(lines(of: "dark").count == 2,
      "the road that failed again in the background opens a new stretch of darkness")
check(value("known", of: lines(of: "dark")[1]) == "1",
      "the moment of the new stretch is known")

// ------------------------------------------------ the numbers of the lines()

func numbers(of all: [String]) -> [Int] {
    all.compactMap { line in
        guard line.contains("kind=checkpoint ") == false else { return nil }
        return value("seq", of: line).flatMap { Int($0) }
    }
}

// the numbers go one after the other without a gap
func consecutive(_ numbers: [Int]) -> Bool {
    for index in 1..<max(numbers.count, 1) {
        guard numbers[index] == numbers[index - 1] + 1 else { return false }
    }
    return true
}

func moments(of all: [String]) -> [UInt64] {
    all.compactMap { line in
        guard line.contains("kind=checkpoint ") == false else { return nil }
        return value("t", of: line).flatMap { UInt64($0) }
    }
}

check(numbers(of: lines()).count == lines().count,
      "every line but the checkpoints has a number")
check(consecutive(numbers(of: lines())),
      "the numbers of the lines() go one after the other without a gap")
check(moments(of: lines()) == moments(of: lines()).sorted(),
      "the moments of the lines() do not go backwards")

// ------------------------------------------------------------ the counters

let beforeCheckpoint = lines().count
DNSRoadClock.shared.checkpoint()
let checkpoint = lines()[beforeCheckpoint]
check(value("kind", of: checkpoint) == "checkpoint",
      "the checkpoint is a line of its own")
let tlsAnswers = lines(of: "answer").filter {
    value("road", of: $0) == "tls" && value("verified", of: $0) == "1"
}.count
let unverifiedAnswers = lines(of: "answer").filter {
    value("verified", of: $0) == "0"
}.count
check(value("tls", of: checkpoint) == String(tlsAnswers),
      "the checkpoint says how many answers came in on the road of the tls")
check(value("unverified", of: checkpoint) == String(unverifiedAnswers),
      "the checkpoint says how many answers could not be checked")
check(value("last", of: checkpoint) == String(numbers(of: lines()).count),
      "the checkpoint says the number of the last event")

DNSRoadClock.shared.noteAnswer(road: .remote, verified: false, why: "id-mismatch")
let second = lines().count
DNSRoadClock.shared.checkpoint()
check(value("unverified", of: lines()[second]) == "1",
      "an answer that could not be checked is counted apart")
check(value("verified", of: lines(of: "answer").last!) == "0",
      "the answer that could not be checked is not counted as an answer")

// --------------------------------------------------------- the machine answers

let token = "0123456789abcdef0123456789abcdef"
let askedAt = lines().count
DNSRoadClock.shared.noteMachineAsked(entry: "grace-order", qid: 0x1234,
                                     key: DNSRoadClock.key(of: "\(token).\(DNSRoadClock.measurementDomain)"))
check(lines()[askedAt].contains("kind=ask-machine"),
      "the machine was asked: it is written down")
check(value("entry", of: lines()[askedAt]) == "grace-order",
      "the line says where the machine was asked from")
check(value("qid", of: lines()[askedAt]) == "1234",
      "the line says the number of the question of the client")
check(value("q", of: lines()[askedAt]) == token,
      "the line says the token of the question of the measurement")
check(DNSRoadClock.key(of: "www.apple.com") == "-",
      "the name of a real question has no key, and it is not written down either")
check(DNSRoadClock.key(of: "\(token).other.test") == "-",
      "only the questions of the measurement have a key")

let submittedAt = lines().count
let written = DNSRoadClock.shared.noteMachineSubmitted(
    entry: "grace-order", cached: false, qid: 0x1234,
    key: DNSRoadClock.key(of: "\(token).\(DNSRoadClock.measurementDomain)"))
check(lines()[submittedAt].contains("kind=answer-machine"),
      "the answer of the machine is written down before it is written")
check(value("cached", of: lines()[submittedAt]) == "0",
      "the line says that the answer was not out of the cache")
check(value("token", of: lines()[submittedAt]) == written,
      "the line carries the token of the write")

let resultAt = lines().count
DNSRoadClock.shared.noteMachineResult(written, ok: true)
check(lines()[resultAt].contains("kind=answer-machine-result"),
      "the result of the write is written down")
check(value("token", of: lines()[resultAt]) == written,
      "the result of the write carries the token of the write")
check(value("ok", of: lines()[resultAt]) == "1",
      "the result of the write says that it worked")

let strayAt = lines().count
DNSRoadClock.shared.noteMachineResult("999999-1", ok: true)
check(lines().count == strayAt,
      "a result of a write that is not there is not written down")

// --------------------------------------------------------- the run and the next

let oldSession = value("s", of: lines()[0])
DNSRoadClock.shared.beginSession()
resetLines()
DNSRoadClock.shared.checkpoint()
check(value("s", of: lines()[0]) != oldSession,
      "a new run of the provider has a session of its own")
check(value("tls", of: lines()[0]) == "0",
      "the counters of the new run start at nothing")
check(value("dark", of: lines()[0]) == "0",
      "the stretch of darkness of the run that is over is not the stretch of this one")

// The result of a write of the run that is over is not counted in this one.
//
// The old write stays pending: its result has not come back yet.  The new
// run gives out the same number - the numbers of a run start again at one -
// and the old result comes back afterwards.
resetLines()
DNSRoadClock.shared.beginSession()
let oldToken = DNSRoadClock.shared.noteMachineSubmitted(
    entry: "grace-order", cached: false, qid: 0x4444, key: token)
let oldNumber = value("seq", of: lines().last!)!
resetLines()
DNSRoadClock.shared.beginSession()
let newToken = DNSRoadClock.shared.noteMachineSubmitted(
    entry: "grace-order", cached: false, qid: 0x4444, key: token)
let newNumber = value("seq", of: lines().last!)!
check(oldNumber == newNumber,
      "the two runs give out the same number for the write")
check(oldToken != newToken,
      "the token of the new run is not the token of the old one, though the number is the same")
let beforeStray2 = lines().count
DNSRoadClock.shared.noteMachineResult(oldToken, ok: true)
check(lines().count == beforeStray2,
      "the result of the old write does not answer the write of the new run")

// a new run that begins with the two roads already dark cannot say when
// they became dark together
resetLines()
DNSRoadClock.shared.observe(tlsDark: true, remoteDark: true)
check(lines(of: "dark").count == 1,
      "the two roads are dark together: the moment is written down")
check(value("known", of: lines(of: "dark")[0]) == "0",
      "the moment of the first stretch of a run is not known")

resetLines()
DNSRoadClock.shared.observe(tlsDark: false, remoteDark: false)
DNSRoadClock.shared.observe(tlsDark: true, remoteDark: true)
check(value("known", of: lines(of: "dark")[0]) == "1",
      "the moment of a stretch that began after a look is known")

// Two questions of a client with the same number of the dns message and two
// different tokens, and the results come back in the wrong order: the result
// of one write must not be taken for the result of the other.
let firstWrite = DNSRoadClock.shared.noteMachineSubmitted(
    entry: "grace-order", cached: false, qid: 0x3333,
    key: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
let secondWrite = DNSRoadClock.shared.noteMachineSubmitted(
    entry: "grace-order", cached: false, qid: 0x3333,
    key: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
check(firstWrite != secondWrite,
      "the two writes of the client have two different tokens")
let resultsAt = lines().count
DNSRoadClock.shared.noteMachineResult(secondWrite, ok: true)
DNSRoadClock.shared.noteMachineResult(firstWrite, ok: false)
let results = Array(lines()[resultsAt...])
check(results.count == 2, "the two results are written down")
check(value("token", of: results[0]) == secondWrite
      && value("ok", of: results[0]) == "1",
      "the result that came back first is the result of the write it belongs to")
check(value("token", of: results[1]) == firstWrite
      && value("ok", of: results[1]) == "0",
      "the write that failed says so, and it is not the other write that failed")

// An answer of a run that is over is not written down in the run that came
// after it, even when it comes in late.
resetLines()
DNSRoadClock.shared.beginSession()
let lateSession = DNSRoadClock.shared.sessionToken()
let lateAt = lines().count
DNSRoadClock.shared.noteAnswer(road: .tls, verified: true, token: lateSession)
check(lines().count == lateAt + 1,
      "the answer of a question of this run is written down")
DNSRoadClock.shared.beginSession()
let afterRun = lines().count
DNSRoadClock.shared.noteAnswer(road: .tls, verified: true, token: lateSession)
check(lines().count == afterRun,
      "an answer of a run that is over is not written down in the run that came after it")

// ------------------------------------------------------- the answer of a question

// A question, and the answer of it.
func message(id: UInt16, flags: UInt16, questions: Int, type: UInt16, klass: UInt16,
             name: [UInt8], cut: Bool = false) -> Data {
    var out: [UInt8] = []
    out.append(UInt8(id >> 8)); out.append(UInt8(id & 0xFF))
    out.append(UInt8(flags >> 8)); out.append(UInt8(flags & 0xFF))
    out.append(UInt8(questions >> 8)); out.append(UInt8(questions & 0xFF))
    out += [0, 0, 0, 0, 0, 0]
    out += name
    out.append(UInt8(type >> 8)); out.append(UInt8(type & 0xFF))
    out.append(UInt8(klass >> 8)); out.append(UInt8(klass & 0xFF))
    if cut && out.count > 14 { out.removeLast(out.count - 14) }
    return Data(out)
}

let name: [UInt8] = [1, 97, 4, 116, 101, 115, 116, 0]
let theQuestion = message(id: 0x2222, flags: 0x0100, questions: 1, type: 1, klass: 1, name: name)
let theAnswer = message(id: 0x2222, flags: 0x8180, questions: 1, type: 1, klass: 1, name: name)

check(DNSRoadClock.isTheAnswer(of: theQuestion, theAnswer),
      "the answer of the question is the answer of the question")
check(DNSRoadClock.isTheAnswer(of: theQuestion, theQuestion) == false,
      "a question is not the answer of a question")
check(DNSRoadClock.isTheAnswer(of: theQuestion,
        message(id: 0x2223, flags: 0x8180, questions: 1, type: 1, klass: 1, name: name)) == false,
      "an answer with another number is not the answer of the question")
check(DNSRoadClock.isTheAnswer(of: theQuestion,
        message(id: 0x2222, flags: 0x0100, questions: 1, type: 1, klass: 1, name: name)) == false,
      "a message whose flags do not say that it is an answer is not an answer")
check(DNSRoadClock.isTheAnswer(of: theQuestion,
        message(id: 0x2222, flags: 0x8180, questions: 2, type: 1, klass: 1, name: name)) == false,
      "a message that carries two questions is not the answer of the question")
check(DNSRoadClock.isTheAnswer(of: theQuestion,
        message(id: 0x2222, flags: 0x8180, questions: 0, type: 1, klass: 1, name: name)) == false,
      "a message that carries no question is not the answer of the question")
check(DNSRoadClock.isTheAnswer(of: theQuestion,
        message(id: 0x2222, flags: 0x8180, questions: 1, type: 28, klass: 1, name: name)) == false,
      "an answer to another type is not the answer of the question")
check(DNSRoadClock.isTheAnswer(of: theQuestion,
        message(id: 0x2222, flags: 0x8180, questions: 1, type: 1, klass: 3, name: name)) == false,
      "an answer to another class is not the answer of the question")
check(DNSRoadClock.isTheAnswer(of: theQuestion,
        message(id: 0x2222, flags: 0x8180, questions: 1, type: 1, klass: 1,
                name: [1, 98, 4, 116, 101, 115, 116, 0])) == false,
      "an answer to another name is not the answer of the question")
check(DNSRoadClock.isTheAnswer(of: theQuestion,
        message(id: 0x2222, flags: 0x8180, questions: 1, type: 1, klass: 1,
                name: [1, 65, 4, 116, 101, 115, 116, 0])) == true,
      "the name of a dns question does not care about the case")
check(DNSRoadClock.isTheAnswer(of: theQuestion,
        message(id: 0x2222, flags: 0x8180, questions: 1, type: 1, klass: 1,
                name: name, cut: true)) == false,
      "a message whose question was cut in half is not the answer of the question")
check(DNSRoadClock.isTheAnswer(of: message(id: 0x2222, flags: 0x0100, questions: 1,
                                            type: 1, klass: 1, name: name, cut: true),
                                theAnswer) == false,
      "a question that was cut in half is not the question of an answer")

// --------------------------------------------------------- the order and the clock

// The lines() are written under a lock, so the numbers of the lines() and the
// moments of the lines() are in the same order even when many threads write at
// the same time.
// only the lines of this run are looked at: the run before it had numbers
// of its own
resetLines()
let answersBefore = lines(of: "answer").filter {
    value("road", of: $0) == "tls" && value("verified", of: $0) == "1"
}.count
let many = DispatchQueue(label: "clock.test.many", attributes: .concurrent)
let group = DispatchGroup()
for _ in 0..<8 {
    group.enter()
    DispatchQueue.global().async {
        for _ in 0..<25 {
            DNSRoadClock.shared.noteAnswer(road: .tls, verified: true)
        }
        group.leave()
    }
}
for _ in 0..<4 {
    group.enter()
    DispatchQueue.global().async {
        for _ in 0..<10 {
            DNSRoadClock.shared.checkpoint()
        }
        group.leave()
    }
}
group.wait()

let afterMany = lines()
let numbersAfter = numbers(of: afterMany)
check(consecutive(numbersAfter),
      "the numbers of the lines() go one after the other without a gap when many threads write")
check(moments(of: afterMany) == moments(of: afterMany).sorted(),
      "the moments of the lines() do not go backwards when many threads write")
// the checkpoint is taken when everything is quiet, and it says how many
// answers came in since the run began
let atEnd = lines().count
DNSRoadClock.shared.checkpoint()
let lastCheckpoint = lines()[atEnd]
let answeredLines = lines(of: "answer").filter {
    value("road", of: $0) == "tls" && value("verified", of: $0) == "1"
}.count - answersBefore
check(value("tls", of: lastCheckpoint) == String(answeredLines),
      "the checkpoint counts every answer that came in")
check(value("last", of: lastCheckpoint) == String(numbersAfter.last!),
      "the checkpoint says the number of the last event")

// the state of the roads and the answers at the same time
let mixed = DispatchGroup()
for _ in 0..<4 {
    mixed.enter()
    DispatchQueue.global().async {
        for _ in 0..<20 {
            DNSRoadClock.shared.observe(tlsDark: true, remoteDark: true)
            DNSRoadClock.shared.observe(tlsDark: false, remoteDark: false)
        }
        mixed.leave()
    }
}
mixed.wait()
let afterMixed = numbers(of: lines())
check(consecutive(afterMixed),
      "the numbers of the lines() go one after the other without a gap when the state changes")

// ------------------------------------------------------- the identity of a run
//
// A run of the provider has to be told apart from the run that came before
// it, even when the clock reads the same thing twice and even when the
// clock cannot be read at all.  The clock is a reading of its own here, so
// that the two cases can be made at all.

func sessionOfALine(_ line: String) -> String? {
    for token in line.split(separator: " ") where token.hasPrefix("s=") {
        return String(token.dropFirst(2))
    }
    return nil
}

// two runs that begin in the same microsecond
resetLines()
DNSRoadClock.setClockForTheTest { 987_654_321 }
DNSRoadClock.shared.beginSession()
let sameFirstToken = DNSRoadClock.shared.sessionToken()
let sameFirstAt = lines().count
DNSRoadClock.shared.noteAnswer(road: .tls, verified: true, token: sameFirstToken)
check(lines().count == sameFirstAt + 1, "the answer of the run is written down")
let sameFirstSession = sessionOfALine(lines()[sameFirstAt])
DNSRoadClock.shared.beginSession()
let sameSecondToken = DNSRoadClock.shared.sessionToken()
let sameSecondAt = lines().count
DNSRoadClock.shared.noteAnswer(road: .tls, verified: true, token: sameSecondToken)
check(lines().count == sameSecondAt + 1, "the answer of the run is written down")
let sameSecondSession = sessionOfALine(lines()[sameSecondAt])
check(sameFirstToken != sameSecondToken,
      "two runs that begin in the same microsecond have two different tokens")
check(sameFirstSession != nil && sameSecondSession != nil
      && sameFirstSession != sameSecondSession,
      "two runs that begin in the same microsecond have two different sessions")
check(DNSRoadClock.shared.isCurrent(sameSecondToken),
      "the token of the run that is going on is the token of that run")
check(DNSRoadClock.shared.isCurrent(sameFirstToken) == false,
      "the token of the run that is over is not the token of the run that came after it")

// two runs that begin while the clock cannot be read
resetLines()
DNSRoadClock.setClockForTheTest { nil }
DNSRoadClock.shared.beginSession()
let brokenFirstToken = DNSRoadClock.shared.sessionToken()
let brokenFirstAt = lines().count
DNSRoadClock.shared.noteAnswer(road: .tls, verified: true, token: brokenFirstToken)
check(lines().count == brokenFirstAt + 1, "the answer of the run is written down")
let brokenFirstSession = sessionOfALine(lines()[brokenFirstAt])
DNSRoadClock.shared.beginSession()
let brokenSecondToken = DNSRoadClock.shared.sessionToken()
let brokenSecondAt = lines().count
DNSRoadClock.shared.noteAnswer(road: .tls, verified: true, token: brokenSecondToken)
check(lines().count == brokenSecondAt + 1, "the answer of the run is written down")
let brokenSecondSession = sessionOfALine(lines()[brokenSecondAt])
check(brokenFirstToken != brokenSecondToken,
      "two runs that begin while the clock is broken have two different tokens")
check(brokenFirstSession != nil && brokenSecondSession != nil
      && brokenFirstSession != brokenSecondSession,
      "two runs that begin while the clock is broken have two different sessions")
check(DNSRoadClock.shared.isCurrent(brokenFirstToken) == false,
      "the token of the run that is over is not the token of the run that came after it"
        + " when the clock is broken")

// a run that began while the clock was broken says so, even when the clock
// comes back afterwards
DNSRoadClock.setClockForTheTest { 555_000_111 }
let brokenAt = lines().count
DNSRoadClock.shared.noteAnswer(road: .tls, verified: true, token: brokenSecondToken)
check(lines().count == brokenAt + 1, "the answer of the run is written down")
check(lines()[brokenAt].contains("start=failed") == true,
      "a run that began while the clock was broken says so in its lines")
DNSRoadClock.setClockForTheTest(nil)
DNSRoadClock.shared.beginSession()
let healthyToken = DNSRoadClock.shared.sessionToken()
let healthyAt = lines().count
DNSRoadClock.shared.noteAnswer(road: .tls, verified: true, token: healthyToken)
check(lines().count == healthyAt + 1, "the answer of the run is written down")
check(lines()[healthyAt].contains("start=failed") == false,
      "a run that began with a clock that reads does not say that the clock was broken")

print("the clock of the roads is ok")
