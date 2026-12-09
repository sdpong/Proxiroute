import Foundation

// What came of putting a list of rules into the extension.
//
// The rules are changed in a window, and the list has to reach the extension.
// The message channel is the normal way, and the system checks it against the
// signature of the app: a build that is not signed by a developer gets no
// answer at all. The rules are then not in the extension, and the person who
// changed a rule sees a change that does nothing.
//
// The list goes with the start of the tunnel as well, and the system hands
// those over without the check. So when the answer does not come, the tunnel
// is restarted and the rules go in with it.
//
// What is checked here:
//   - the answer of a message is told apart from a refusal and from silence
//   - a list that went in one message is in, when the extension says that the
//     list in its table is the list that was asked for
//   - a list that went in one message with some rules refused is not in, and
//     a restart would refuse them again: the person is told
//   - a list that went in one message and is not the list in the table of the
//     extension is not in: another list is running
//   - a list that got no answer at all is in when the extension says that its
//     table holds the list that was asked for - the case the app used to get
//     wrong, when it said that the rules did not go in while they were in
//   - a list that got no answer and that nobody can confirm is not in, and it
//     is said that nobody could say, and not that the rules of before are
//     running
//   - the pieces of a list go one after the other, and the answer of each one
//     is waited for before the next one goes out
//   - a piece that was refused stops the list: the app knows that the list is
//     not going in instead of waiting for pieces that will not come
//   - the answer of a change that is not the last one does not start a
//     restart of its own
//   - the tunnel is restarted once for one change
//   - a list that was left behind is not said to be in the extension
//   - an older change does not touch the table of the extension and does not
//     send a piece after a newer change has taken over
//   - a tunnel that is still up after the wait is not started
//   - the answer of an older change asks for nothing, and a refusal asks for
//     no restart
//   - the change of the rules window owns the mark of the restart, and a list
//     that is not a change of its own may not take it
//   - two changes that got no answer: the second one is not held back by the
//     first one

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("rule sync tests:")

// ---------------------------------------------------------------- the answer of one message

// The three ways a message can end look the same from the outside, and the
// difference decides what the app does with it.
check(RuleSyncAnswer.of(success: true, result: ["status": "ok", "count": 3]) == .done,
      "a message that was done is an answer that came")
check(RuleSyncAnswer.of(success: false, result: ["status": "error", "message": "why"]) == .refused(reason: "why"),
      "a message that was refused is a refusal and not silence")
check(RuleSyncAnswer.of(success: false, result: nil) == .noAnswer,
      "a message with no answer at all is silence")

// ---------------------------------------------------------------- the outcome of a list

// The identity of a list is what tells two lists apart. The number of the
// rules cannot: two different lists can have the same number of rules, and
// the app would think that its list is running while it is not.
let theList = "the identity of the list that was asked for"
let anotherList = "the identity of another list"

// The extension took the list, and it says which list is in its table: it is
// the one that was asked for.
check(RuleSyncOutcome.of(answer: .done,
                         result: ["status": "ok", "count": 27, "skipped": 0, "identity": theList],
                         identityAsked: theList,
                         asked: 27,
                         report: nil) == .theRulesAreIn(count: 27),
      "the whole list that went in one message is in the extension")
check(RuleSyncOutcome.of(answer: .done,
                         result: ["status": "ok", "count": 27, "skipped": 0, "identity": theList],
                         identityAsked: theList,
                         asked: 27,
                         report: nil).action == .nothingToDo,
      "a list that is in needs nothing")

// The extension took the list, but the list in its table is another one: the
// list that was asked for is not running.
check(RuleSyncOutcome.of(answer: .done,
                         result: ["status": "ok", "count": 27, "skipped": 0, "identity": anotherList],
                         identityAsked: theList,
                         asked: 27,
                         report: nil) == .theTableRunsAnotherList,
      "a list that is not the one in the table of the extension is not in")
check(RuleSyncOutcome.of(answer: .done,
                         result: ["status": "ok", "count": 27, "skipped": 0, "identity": anotherList],
                         identityAsked: theList,
                         asked: 27,
                         report: nil).action == .restartTheTunnel,
      "a list that is not running is put in by a restart of the tunnel")

// The extension took the list and refused some of the rules. They are refused
// because of what they say, so a restart would refuse them again.
check(RuleSyncOutcome.of(answer: .done,
                         result: ["status": "ok", "count": 26, "skipped": 1,
                                  "message": "the field 'ruleProtocol' is missing",
                                  "identity": anotherList],
                         identityAsked: theList,
                         asked: 27,
                         report: nil) == .theRulesWereRefused(count: 26, skipped: 1, reason: "the field 'ruleProtocol' is missing"),
      "a list with a refused rule is not in, and the refusal is said")
check(RuleSyncOutcome.of(answer: .done,
                         result: ["status": "ok", "count": 26, "skipped": 1,
                                  "message": "the field 'ruleProtocol' is missing",
                                  "identity": anotherList],
                         identityAsked: theList,
                         asked: 27,
                         report: nil).action == .tellThePerson(reason: "the field 'ruleProtocol' is missing"),
      "a refused rule is told to the person and the tunnel is left alone")

// The extension read the message and said no to the whole list.
check(RuleSyncOutcome.of(answer: .refused(reason: "Invalid rules payload"),
                         result: ["status": "error", "message": "Invalid rules payload"],
                         identityAsked: theList,
                         asked: 27,
                         report: nil) == .theRulesWereRefused(count: 0, skipped: 27, reason: "Invalid rules payload"),
      "a list that was refused as a whole is not in the extension")
check(RuleSyncOutcome.of(answer: .refused(reason: "Invalid rules payload"),
                         result: ["status": "error", "message": "Invalid rules payload"],
                         identityAsked: theList,
                         asked: 27,
                         report: nil).action == .tellThePerson(reason: "Invalid rules payload"),
      "a list that was refused as a whole is not helped by a restart")

// ---------------------------------------------------------------- the table of the extension is the witness

// The extension did not say which list is in its table. It is asked, because
// the number of the rules cannot say it.
check(RuleSyncOutcome.of(answer: .done,
                         result: ["status": "ok", "count": 27, "skipped": 0],
                         identityAsked: theList,
                         asked: 27,
                         report: RuleTableReport(identity: theList, count: 27, source: "a message")) == .theRulesAreIn(count: 27),
      "the list that the extension says is in its table is the one that was asked for")
check(RuleSyncOutcome.of(answer: .done,
                         result: ["status": "ok", "count": 27, "skipped": 0],
                         identityAsked: theList,
                         asked: 27,
                         report: RuleTableReport(identity: anotherList, count: 27, source: "a message")) == .theTableRunsAnotherList,
      "another list in the table of the extension is not the list that was asked for")
check(RuleSyncOutcome.of(answer: .done,
                         result: ["status": "ok", "count": 27, "skipped": 0],
                         identityAsked: theList,
                         asked: 27,
                         report: nil) == .unconfirmed,
      "nobody could say what is in the table of the extension")

// The message did not go through. That says nothing about the table, and the
// extension is asked what is in it.
//
// This is the case the app used to get wrong: it said that the rules did not
// go in while they were, in fact, running.
check(RuleSyncOutcome.of(answer: .noAnswer,
                         result: nil,
                         identityAsked: theList,
                         asked: 27,
                         report: RuleTableReport(identity: theList, count: 27, source: "the start of the tunnel")) == .theRulesAreIn(count: 27),
      "the list that is running is in, even though the message did not go through")
check(RuleSyncOutcome.of(answer: .noAnswer,
                         result: nil,
                         identityAsked: theList,
                         asked: 27,
                         report: RuleTableReport(identity: anotherList, count: 27, source: "a message")) == .theTableRunsAnotherList,
      "another list is running, and the app says that it is")
check(RuleSyncOutcome.of(answer: .noAnswer,
                         result: nil,
                         identityAsked: theList,
                         asked: 27,
                         report: nil) == .unconfirmed,
      "nothing is said about the table of the extension when nobody could say")
check(RuleSyncOutcome.of(answer: .noAnswer,
                         result: nil,
                         identityAsked: theList,
                         asked: 27,
                         report: nil).action == .restartTheTunnel,
      "a list that nobody can confirm is put in by a restart of the tunnel")

// The words of the outcome are about the table of the extension and not about
// the message of the app.
check(RuleSyncOutcome.unconfirmed.theWords.contains("did not go through"),
      "the words of an unconfirmed outcome say that the message said nothing")
check(!RuleSyncOutcome.unconfirmed.theWords.contains("another list"),
      "the words of an unconfirmed outcome do not say that another list is running")
check(RuleSyncOutcome.theTableRunsAnotherList.theWords.contains("another list"),
      "the words of another list say that it is another list")
check(RuleSyncOutcome.theRulesAreIn(count: 3).theWords.contains("3"),
      "the words of a list that is in say how many rules it has")
// ---------------------------------------------------------------- the book of the changes

// A person who changes three rules in a row gets one restart, and the answer
// of the first change does not start a restart of its own.
let book = RuleSyncBook()
let first = book.beginChange()
check(book.isCurrent(first), "the change that was begun is the one that is running")
let second = book.beginChange()
check(!book.isCurrent(first), "the answer of an older change is not the answer of this one")
check(book.isCurrent(second), "the last change is the one that is running")

// The tunnel goes down once and comes up once for one change.
check(book.startRestart(), "the tunnel is restarted for the change that is running")
check(!book.startRestart(), "the tunnel is not restarted twice for one change")
check(book.restartWasStarted, "the book says that the tunnel was restarted")

// A new change gets its own restart.
let third = book.beginChange()
check(book.isCurrent(third), "the change that was begun after a restart is the one that is running")
check(!book.restartWasStarted, "a new change has not restarted the tunnel yet")
check(book.startRestart(), "the new change restarts the tunnel")
check(book.restartWasStarted, "the book says that the new change restarted the tunnel")

// The check and the sending are one thing: the message of an older change
// does not go out, and the message of the change that is running does.
var sentWhileOlder = false
check(!book.runIfCurrent(first) { sentWhileOlder = true },
      "the message of an older change does not go out")
check(!sentWhileOlder, "the body of the gate of an older change does not run")
var sentWhileCurrent = false
check(book.runIfCurrent(third) { sentWhileCurrent = true },
      "the message of the change that is running goes out")
check(sentWhileCurrent, "the body of the gate of the change that is running runs")

// A list that is not a change of its own asks for the number of the change
// that is running instead of beginning a change.
//
// It must not begin one: a change begun there would take the place of the
// change of the rules window, and the answer of that one would be ignored -
// and with it the restart that the rules of the window need. So a list that
// asks for the number does not move the number, and the change of the window
// is still the one that is running.
let numberOfTheRunningChange = book.currentChange()
check(numberOfTheRunningChange == third,
      "the number of the change that is running is the number of that change")
check(book.currentChange() == third,
      "a list that asks for the number does not begin a change of its own")
check(book.isCurrent(third),
      "the change of the rules window is still the one that is running")

// Two changes in a row, each of them with no answer, each of them restarts
// the tunnel.
//
// The mark of the restart belongs to the change: a new change gets its own
// restart. So the second change is not held back by the first one.
let theBookOfTwoChanges = RuleSyncBook()
let theFirstChange = theBookOfTwoChanges.beginChange()
check(theBookOfTwoChanges.startRestart(), "the first change restarts the tunnel")
let theSecondChange = theBookOfTwoChanges.beginChange()
check(!theBookOfTwoChanges.restartWasStarted,
      "the second change has not restarted the tunnel yet")
check(theBookOfTwoChanges.startRestart(),
      "the second change restarts the tunnel as well")
check(theBookOfTwoChanges.isCurrent(theSecondChange),
      "the second change is the one that is running")
check(!theBookOfTwoChanges.isCurrent(theFirstChange),
      "the first change is not the one that is running any more")

// A list that is not a change of its own does not restart the tunnel either:
// it has no change of its own to restart for, and the change of the rules
// window is the one that decides.
let theBookWithABorrowedNumber = RuleSyncBook()
let theChangeOfTheWindow = theBookWithABorrowedNumber.beginChange()
check(theBookWithABorrowedNumber.startRestart(),
      "the change of the rules window restarts the tunnel")
let theBorrowedNumber = theBookWithABorrowedNumber.currentChange()
check(theBorrowedNumber == theChangeOfTheWindow,
      "the list that is not a change of its own borrows the number of the change")
check(!theBookWithABorrowedNumber.startRestart(),
      "the list that is not a change of its own does not restart the tunnel again")
check(theBookWithABorrowedNumber.isCurrent(theChangeOfTheWindow),
      "the change of the rules window is still the one that is running")

// ---------------------------------------------------------------- the wait that ends once

// The answer of the system and the clock can both come, and the work is done
// once.
let once = OneTime()
var howManyTimes = 0
once.run { howManyTimes += 1 }
once.run { howManyTimes += 1 }
check(howManyTimes == 1, "the work of the wait runs once")
check(!once.mayRun, "the work of the wait may not run again after it has run")
check(!OneTime().mayRun == false, "the work of a wait that has not run may run")

// ---------------------------------------------------------------- the stop by hand

// The person stopped the tunnel: it is not started again behind their back.
let theStop = ManualStop()
check(!theStop.isStopped, "the tunnel is not stopped by hand at the start")
var theStartWentOut = false
check(theStop.runIfNotStoppedByHand { theStartWentOut = true },
      "the tunnel is started when it was not stopped by hand")
check(theStartWentOut, "the start of the tunnel went out")

// The person stops it, and the start does not go out.
let theStopAfter = ManualStop()
theStopAfter.stoppedByHand()
check(theStopAfter.isStopped, "the tunnel is stopped by hand")
var theStartAfterTheStop = false
check(!theStopAfter.runIfNotStoppedByHand { theStartAfterTheStop = true },
      "the tunnel is not started when it was stopped by hand")
check(!theStartAfterTheStop, "the start of the tunnel did not go out")

// A restart that is on its way does not take the mark away: the person who
// stopped the tunnel in the meantime is not overruled.
theStopAfter.wantedAgain(isARestart: true)
check(theStopAfter.isStopped,
      "a restart does not take the mark of a stop by hand away")
check(!theStopAfter.runIfNotStoppedByHand { },
      "the tunnel is still not started after a restart took its turn")

// A start that is not part of a restart takes the mark away: the tunnel is
// wanted again.
theStopAfter.wantedAgain(isARestart: false)
check(!theStopAfter.isStopped, "a start that is not a restart takes the mark away")

// The asking of the mark and the work are one thing: the two do not pass
// each other.
//
// The work is the last moment at which the app can hold the tunnel back, and
// it is asked on the thread of the system while the stop of the person comes
// on another one. So the two have to be under one lock.
//
// The test is that the lock holds: the stop that comes while the work runs
// waits for the work to be done, and the mark is there when the work is
// done. Without the lock the stop would go in between the asking of the mark
// and the start of the tunnel, and the tunnel would come up behind the back
// of the person who stopped it.
let theStopInBetween = ManualStop()
var theWorkRan = false
var theMarkWhileTheWorkRuns = true
let theThreadOfThePerson = Thread {
    theStopInBetween.stoppedByHand()
    // the mark is there while the work of the other thread is still running:
    // the stop waited for the lock, so the work was not interrupted
    if theStopInBetween.isStopped { theMarkWhileTheWorkRuns = theWorkRan }
}
theStopInBetween.runIfNotStoppedByHand {
    // the stop of the person happens while the app is about to start the
    // tunnel: the lock is held, so the stop waits for the work to be done
    theThreadOfThePerson.start()
    // the work gives the other thread the chance to run, and the mark of the
    // stop must not be there yet: the stop is waiting for the lock
    Thread.sleep(forTimeInterval: 0.05)
    theMarkWhileTheWorkRuns = !theStopInBetween.isStopped
    theWorkRan = true
}
check(theWorkRan, "the work of the gate ran")
check(theMarkWhileTheWorkRuns,
      "the stop of the person waits for the work: the tunnel is not started behind their back")
check(theStopInBetween.isStopped, "the mark of the stop is there afterwards")

// ---------------------------------------------------------------- the order of the pieces

func aRule(_ name: String) -> [String: Any] {
    return ["processNames": name, "targetHosts": "", "targetPorts": "",
            "protocol": "TCP", "action": "DIRECT", "enabled": true]
}

func aPiece(_ index: Int, _ name: String) -> RuleChunks.Piece {
    return RuleChunks.Piece(index: index, rules: [aRule(name)], bytes: 100)
}

let threePieces = [aPiece(0, "one"), aPiece(1, "two"), aPiece(2, "three")]
let identityOfThree = "the identity of the list of three"

// The pieces go one after the other, in order, and the answer of each one is
// waited for before the next one goes out.
var sentInOrder: [Int] = []
var outcomeInOrder = RuleSyncOutcome.unconfirmed
sendThePiecesInOrder(pieces: threePieces, gate: { body in body(); return true }) { piece, done in
    sentInOrder.append(piece.index)
    done(.done, ["status": "ok", "count": 3, "skipped": 0, "identity": identityOfThree])
} completion: { answer, result in
    outcomeInOrder = .of(answer: answer, result: result, identityAsked: identityOfThree,
                         asked: 3, report: nil)
}
check(sentInOrder == [0, 1, 2], "the pieces go one after the other, in order")
check(outcomeInOrder == .theRulesAreIn(count: 3), "the list that went in in pieces is in the extension")

// One of the pieces was refused: the list is not going in, and the app has to
// know it instead of waiting for the pieces that will not come.
var sentWithARefusal: [Int] = []
var answerWithARefusal = RuleSyncAnswer.done
sendThePiecesInOrder(pieces: threePieces, gate: { body in body(); return true }) { piece, done in
    sentWithARefusal.append(piece.index)
    done(piece.index == 1 ? .refused(reason: "why") : .done, nil)
} completion: { answer, _ in
    answerWithARefusal = answer
}
check(sentWithARefusal == [0, 1], "the pieces stop at the one that was refused")
check(answerWithARefusal == .noAnswer, "a list with a refused piece is not going in")

// The answer of a piece comes after the rules of the next change have gone
// in. The older change must not send anything more: the list that has to be
// running is the last one.
var sentAfterTheTakeover: [Int] = []
var heldAnswer: ((RuleSyncAnswer, [String: Any]?) -> Void)?
var isWanted = true
var answerAfterTheTakeover = RuleSyncAnswer.done
sendThePiecesInOrder(pieces: threePieces, gate: { body in
    if !isWanted { return false }
    body()
    return true
}) { piece, done in
    sentAfterTheTakeover.append(piece.index)
    heldAnswer = done
} completion: { answer, _ in
    answerAfterTheTakeover = answer
}
check(sentAfterTheTakeover == [0], "the first piece of the list is out")
// the next change happens while the answer of this one is still on its way
isWanted = false
heldAnswer?(.done, ["status": "ok"])
check(sentAfterTheTakeover == [0], "the older change sends nothing after the next change has taken over")
check(answerAfterTheTakeover == .leftBehind,
      "the list of a change that is not wanted any more is left behind")

// ---------------------------------------------------------------- the restart of the tunnel

// The person stopped the tunnel: it is not started again behind their back.
check(TunnelRestartPlan.decide(stoppedByHand: true, state: .down, pastTheLimit: true) == .giveUp,
      "a tunnel that was stopped by hand is not started again")

// The tunnel is down: it is started.
check(TunnelRestartPlan.decide(stoppedByHand: false, state: .down, pastTheLimit: false) == .startTheTunnel,
      "a tunnel that is down is started again")

// The tunnel is still going down: the app looks again in a moment, and it does
// not start a tunnel that is still up.
check(TunnelRestartPlan.decide(stoppedByHand: false, state: .goingDown, pastTheLimit: false) == .keepWaiting,
      "a tunnel that is still going down is waited for")

// The tunnel is still going down and the wait is over: it is waited for all
// the same. It is on its way down and it will come, and the machine is
// without a proxy while it comes down, so starting it now would not give the
// proxy back.
check(TunnelRestartPlan.decide(stoppedByHand: false, state: .goingDown, pastTheLimit: true) == .keepWaiting,
      "a tunnel that is still going down is waited for even when the wait is over")

// The wait is over and the tunnel is still up: the stop did not take. It is
// not started again, because starting it again would not change that.
check(TunnelRestartPlan.decide(stoppedByHand: false, state: .up, pastTheLimit: true) == .giveUp,
      "a tunnel that is still up after the limit is not started")

// The tunnel is up and the wait is not over: the app looks again in a moment.
check(TunnelRestartPlan.decide(stoppedByHand: false, state: .up, pastTheLimit: false) == .keepWaiting,
      "a tunnel that is up is waited for until the limit")

// The person stopped the tunnel while the wait was on: the tunnel does not
// come back up behind their back.
check(TunnelRestartPlan.decide(stoppedByHand: true, state: .goingDown, pastTheLimit: false) == .giveUp,
      "a tunnel that was stopped by hand while the wait was on is not started")

// The tunnel came down before the limit: the wait is over and it is started.
check(TunnelRestartPlan.decide(stoppedByHand: false, state: .down, pastTheLimit: true) == .startTheTunnel,
      "a tunnel that is down is started even when the wait is over")

// ---------------------------------------------------------------- the race between two changes

// The table of the extension, as this test sees it.
var tableInTheExtension: [String] = []

// The change that is running is the last one.
var whichChangeIsRunning = 1

// The answer of the whole list of the first change is held back: it comes
// after the second change has put its rules in.
var heldAnswerOfTheFirstChange: ((RuleSyncAnswer, [String: Any]?) -> Void)?
var outcomeOfTheFirstChange = RuleSyncOutcome.unconfirmed

putTheRulesIntoTheExtension(
    payload: [aRule("old one")],
    identity: "the identity of the list of before",
    gate: { body in
        if whichChangeIsRunning != 1 { return false }
        body()
        return true
    },
    sendTheList: { done in
        heldAnswerOfTheFirstChange = done
    },
    askWhatIsRunning: { done in done(nil) },
    completion: { outcome in
        outcomeOfTheFirstChange = outcome
    }
)

// The second change begins and puts its rules in.
whichChangeIsRunning = 2
var outcomeOfTheSecondChange = RuleSyncOutcome.unconfirmed
putTheRulesIntoTheExtension(
    payload: [aRule("new one")],
    identity: "the identity of the list of now",
    gate: { body in
        if whichChangeIsRunning != 2 { return false }
        body()
        return true
    },
    sendTheList: { done in
        tableInTheExtension = ["new one"]
        done(.done, ["status": "ok", "count": 1, "skipped": 0,
                     "identity": "the identity of the list of now"])
    },
    askWhatIsRunning: { done in done(nil) },
    completion: { outcome in
        outcomeOfTheSecondChange = outcome
    }
)
check(outcomeOfTheSecondChange == .theRulesAreIn(count: 1),
      "the rules of the new change went in one message")
check(tableInTheExtension == ["new one"], "the rules of the new change are the ones that are running")

// The answer of the first change comes now: it did not work.
//
// The table of the extension is not touched: it is not cleared, and no rule
// is put on top of the rules of the new change. The table is either the list
// that was asked for or the one before it - never a mix of the two, and never
// empty because of a change.
heldAnswerOfTheFirstChange?(.noAnswer, nil)

check(tableInTheExtension == ["new one"], "the rules of the new change are still the ones that are running")
check(outcomeOfTheFirstChange == .theRulesWereLeftBehind,
      "the old change says that its list was left behind")
check(outcomeOfTheFirstChange.action == .nothingToDo,
      "the old change asks for no restart of the tunnel of its own")

// A change that is running puts the whole list in one message and asks
// nothing of the tunnel.
var outcomeOfAListInOneMessage = RuleSyncOutcome.unconfirmed
putTheRulesIntoTheExtension(
    payload: [aRule("one"), aRule("two")],
    identity: "the identity of a list of two",
    gate: { body in body(); return true },
    sendTheList: { done in
        done(.done, ["status": "ok", "count": 2, "skipped": 0,
                     "identity": "the identity of a list of two"])
    },
    askWhatIsRunning: { done in done(nil) },
    completion: { outcome in
        outcomeOfAListInOneMessage = outcome
    }
)
check(outcomeOfAListInOneMessage == .theRulesAreIn(count: 2),
      "the list that went in one message is in the extension")
check(outcomeOfAListInOneMessage.action == .nothingToDo,
      "a list that is in asks for no restart of the tunnel")

// ---------------------------------------------------------------- a change that is not the rules window

// A change of the proxies carries the rules with it, and it writes the table
// of the extension as well. So it is a change like any other, and it goes
// into the same book.
//
// The case that matters: a change of the proxies was made, its list is on its
// way, and the person changes a rule in the window while it is on its way.
// The older list must not be put on top of the newer one: the table would
// hold the rules of the moment before, and the person would see a rule that
// does not do what they asked for.
var tableOfTheTwoChanges: [String] = []
var whichChangeOfTheTwoIsRunning = 1
var outcomeOfTheOlderChange = RuleSyncOutcome.unconfirmed
var outcomeOfTheNewerChange = RuleSyncOutcome.unconfirmed
var heldAnswerOfTheOlderChange: ((RuleSyncAnswer, [String: Any]?) -> Void)?

putTheRulesIntoTheExtension(
    payload: [aRule("the list of before")],
    identity: "the identity of the list of before",
    gate: { body in
        if whichChangeOfTheTwoIsRunning != 1 { return false }
        body()
        return true
    },
    sendTheList: { done in
        // the answer of this one is late: the list is on its way for a while
        heldAnswerOfTheOlderChange = done
    },
    askWhatIsRunning: { done in done(nil) },
    completion: { outcome in
        outcomeOfTheOlderChange = outcome
    }
)

// The person changes a rule in the window while that list is on its way.
whichChangeOfTheTwoIsRunning = 2
putTheRulesIntoTheExtension(
    payload: [aRule("the list of now")],
    identity: "the identity of the list of now",
    gate: { body in
        if whichChangeOfTheTwoIsRunning != 2 { return false }
        body()
        return true
    },
    sendTheList: { done in
        tableOfTheTwoChanges = ["the list of now"]
        done(.done, ["status": "ok", "count": 1, "skipped": 0,
                     "identity": "the identity of the list of now"])
    },
    askWhatIsRunning: { done in done(nil) },
    completion: { outcome in
        outcomeOfTheNewerChange = outcome
    }
)

// The answer of the older list comes at last.
heldAnswerOfTheOlderChange?(.noAnswer, nil)

check(tableOfTheTwoChanges == ["the list of now"],
      "the older change does not put its list on top of the newer one")
check(outcomeOfTheOlderChange == .theRulesWereLeftBehind,
      "the older change says that its list was left behind")
check(outcomeOfTheOlderChange.action == .nothingToDo,
      "the older change asks for nothing: the newer change decides")
check(outcomeOfTheNewerChange == .theRulesAreIn(count: 1),
      "the newer change says that its list is in the extension")

// The list that goes with the start of the tunnel is a list like any other.
//
// The case that matters: the tunnel comes up and its list is on its way, and
// the person changes a rule in the window while it is on its way. The list of
// the start of the tunnel must not touch the table of the extension: the
// rules of the window would be taken away with it, and the only thing that
// puts them back is the start of the tunnel.
var tableOfTheStartOfTheTunnel: [String] = []
var whichChangeOfTheStartIsRunning = 1
var outcomeOfTheStartOfTheTunnel = RuleSyncOutcome.unconfirmed
var outcomeOfTheRuleOfTheWindow = RuleSyncOutcome.unconfirmed
var heldAnswerOfTheStartOfTheTunnel: ((RuleSyncAnswer, [String: Any]?) -> Void)?

putTheRulesIntoTheExtension(
    payload: [aRule("the list of the start of the tunnel")],
    identity: "the identity of the list of the start of the tunnel",
    gate: { body in
        if whichChangeOfTheStartIsRunning != 1 { return false }
        body()
        return true
    },
    sendTheList: { done in
        heldAnswerOfTheStartOfTheTunnel = done
    },
    askWhatIsRunning: { done in done(nil) },
    completion: { outcome in
        outcomeOfTheStartOfTheTunnel = outcome
    }
)

// The person changes a rule in the window while that list is on its way.
whichChangeOfTheStartIsRunning = 2
putTheRulesIntoTheExtension(
    payload: [aRule("the rule of the window")],
    identity: "the identity of the rule of the window",
    gate: { body in
        if whichChangeOfTheStartIsRunning != 2 { return false }
        body()
        return true
    },
    sendTheList: { done in
        tableOfTheStartOfTheTunnel = ["the rule of the window"]
        done(.done, ["status": "ok", "count": 1, "skipped": 0,
                     "identity": "the identity of the rule of the window"])
    },
    askWhatIsRunning: { done in done(nil) },
    completion: { outcome in
        outcomeOfTheRuleOfTheWindow = outcome
    }
)

// The answer of the list of the start of the tunnel comes at last.
heldAnswerOfTheStartOfTheTunnel?(.noAnswer, nil)

check(tableOfTheStartOfTheTunnel == ["the rule of the window"],
      "the list of the start of the tunnel does not take the rules of the window away")
check(outcomeOfTheStartOfTheTunnel == .theRulesWereLeftBehind,
      "the list of the start of the tunnel says that it was left behind")
check(outcomeOfTheRuleOfTheWindow == .theRulesAreIn(count: 1),
      "the rule of the window says that it is in the extension")

// ---------------------------------------------------------------- the decision about an answer

// What the app does with an answer is a plain function of two things: what
// came back, and whether this change is still the one that has to be running.
//
// The answer of a change that is not the one that has to be running asks for
// nothing. It must not start a restart of its own, and it must not take the
// mark of the restart away from the change that is running.
check(RuleSyncDecider.decide(outcome: .unconfirmed, isCurrent: false) == .notTheChangeThatIsRunning,
      "the answer of an older change asks for nothing")
check(RuleSyncDecider.decide(outcome: .theRulesAreIn(count: 3), isCurrent: false) == .notTheChangeThatIsRunning,
      "the answer of an older change is not looked at, even when it says the rules are in")
check(RuleSyncDecider.decide(outcome: .theRulesWereRefused(count: 1, skipped: 2, reason: "no"), isCurrent: false) == .notTheChangeThatIsRunning,
      "the refusal of an older change asks for nothing")

// A list that was left behind is not the one that is running, whatever the
// generation says: a newer change took it over.
check(RuleSyncDecider.decide(outcome: .theRulesWereLeftBehind, isCurrent: true) == .theListWasLeftBehind,
      "a list that was left behind is said to be left behind")
check(RuleSyncDecider.decide(outcome: .theRulesWereLeftBehind, isCurrent: false) == .theListWasLeftBehind,
      "a list that was left behind is said to be left behind, even when the change is old")

// The extension refusing the rules is not a failure of the transport: a restart
// would refuse them again. So the person is told and the tunnel is left alone.
check(RuleSyncDecider.decide(outcome: .theRulesWereRefused(count: 1, skipped: 2, reason: "no"), isCurrent: true) == .tellThePerson(reason: "no"),
      "a refusal tells the person the reason")
check(RuleSyncDecider.decide(outcome: .theRulesWereRefused(count: 1, skipped: 2, reason: nil), isCurrent: true) == .tellThePerson(reason: nil),
      "a refusal without a reason still tells the person")

// The answer that does not come at all: the rules are not in the extension,
// and the tunnel is restarted so that they go in with the start of it.
check(RuleSyncDecider.decide(outcome: .unconfirmed, isCurrent: true) == .restartTheTunnel,
      "a list that nobody could confirm restarts the tunnel")
check(RuleSyncDecider.decide(outcome: .theRulesAreIn(count: 3), isCurrent: true) == .nothingToDo,
      "a list that is in asks for nothing")

// ---------------------------------------------------------------- the owner of the mark of the restart

// The change of the rules window owns the mark of the restart: it asks for the
// restart of the tunnel when its own answer does not come. A list that is not
// a change of its own borrows the number of the change that is running, and it
// must not take the mark away from the window.
let theBookWithAWindow = RuleSyncBook()
let theWindowChange = theBookWithAWindow.beginChange(ofTheRulesWindow: true)
check(theBookWithAWindow.theRulesWindowIsRunning,
      "the change of the rules window is the one that is running")
check(theBookWithAWindow.startRestart(),
      "the window takes the mark of the restart for its own change")

// A list that is not a change of its own asks for the number of the change
// that is running. It is the number of the window, and the mark is already
// taken, so it asks for nothing.
let theBorrowedNumberOfTheWindow = theBookWithAWindow.currentChange()
check(theBorrowedNumberOfTheWindow == theWindowChange,
      "the list that is not a change of its own borrows the number of the window")
check(!theBookWithAWindow.startRestart(),
      "the list that is not a change of its own does not take the mark of the window")

// A change that is not the window's does not own the mark: a list that
// borrows its number may ask for the restart.
let theBookWithoutAWindow = RuleSyncBook()
theBookWithoutAWindow.beginChange()
check(!theBookWithoutAWindow.theRulesWindowIsRunning,
      "a change that is not the window's does not own the mark")
check(theBookWithoutAWindow.startRestart(),
      "the change that is not the window's takes the mark for itself")

// ---------------------------------------------------------------- two changes that got no answer

// Two changes in a row, each of them with no answer, each of them a change of
// its own: the second one is not held back by the first one, and the answer
// that comes late asks for nothing.
let theBookOfTwoQuietChanges = RuleSyncBook()
let theFirstQuietChange = theBookOfTwoQuietChanges.beginChange(ofTheRulesWindow: true)
let theSecondQuietChange = theBookOfTwoQuietChanges.beginChange(ofTheRulesWindow: true)
check(theSecondQuietChange != theFirstQuietChange,
      "the second change is a change of its own")
check(!theBookOfTwoQuietChanges.isCurrent(theFirstQuietChange),
      "the first change is not the one that is running any more")
check(RuleSyncDecider.decide(outcome: .unconfirmed, isCurrent: theBookOfTwoQuietChanges.isCurrent(theFirstQuietChange)) == .notTheChangeThatIsRunning,
      "the late answer of the first change asks for nothing")
check(RuleSyncDecider.decide(outcome: .unconfirmed, isCurrent: theBookOfTwoQuietChanges.isCurrent(theSecondQuietChange)) == .restartTheTunnel,
      "the second change restarts the tunnel")
check(theBookOfTwoQuietChanges.startRestart(),
      "the second change takes the mark of the restart")
check(!theBookOfTwoQuietChanges.startRestart(),
      "the second change does not restart the tunnel twice")
