import Foundation

// What the app knows about the table of the extension.
//
// The app asks two ways what the extension is running: over the message
// channel, which the system checks against the signature of the app - a build
// that is not signed by a developer gets no answer at all - and by reading
// the line the extension writes in the unified log, which is always there.
//
// The verdict is made of the fact of the extension and of nothing else. A
// message that did not go through says nothing about the table, and the app
// used to say that the rules were not in while they were.
//
// What is checked here:
//   - the fact of the extension settles the verdict when it says that the
//     list that was asked for is the one that is running
//   - a fact that is older than the ask settles nothing: it is about the
//     table of before the ask
//   - a fact that says that another list is running says so and settles
//     nothing: the list that was asked for can still go in
//   - a fact that comes after the verdict is settled settles nothing
//   - a new ask clears the fact of before
//   - a fact that comes before any ask settles nothing

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("rule table verdict tests:")

let momentOfTheAsk = Date(timeIntervalSince1970: 1_000_000)
let aMomentLater = momentOfTheAsk.addingTimeInterval(0.5)
let aMomentBefore = momentOfTheAsk.addingTimeInterval(-0.5)

// The fact of the extension settles the verdict.
let theVerdict = RuleTableVerdict()
check(!theVerdict.isSettled, "nothing is settled before anything is said")
theVerdict.ask(identity: "aaaa", at: momentOfTheAsk)
check(theVerdict.theListThatHasToBeRunning == "aaaa", "the list that has to be running is remembered")
check(!theVerdict.isSettled, "the ask alone settles nothing")
check(theVerdict.factArrived(identity: "aaaa", count: 26, emptyMs: 0, at: aMomentLater)
      == .confirmed(count: 26, emptyMs: 0),
      "the fact that the list that was asked for is running settles the verdict")
check(theVerdict.isSettled, "the verdict is settled")

// A fact that comes after the verdict is settled says nothing.
check(theVerdict.factArrived(identity: "aaaa", count: 26, emptyMs: 0, at: aMomentLater) == .nothing,
      "a fact that comes after the verdict is settled settles nothing")

// A fact that is older than the ask is about the table of before the ask.
let theOlderVerdict = RuleTableVerdict()
theOlderVerdict.ask(identity: "bbbb", at: momentOfTheAsk)
check(theOlderVerdict.factArrived(identity: "bbbb", count: 26, emptyMs: 0, at: aMomentBefore) == .nothing,
      "a fact that is older than the ask settles nothing")
check(!theOlderVerdict.isSettled, "the verdict is not settled by a fact of before the ask")

// A fact that says that another list is running says so, and settles nothing:
// the list that was asked for can still go in.
let theOtherVerdict = RuleTableVerdict()
theOtherVerdict.ask(identity: "cccc", at: momentOfTheAsk)
check(theOtherVerdict.factArrived(identity: "dddd", count: 26, emptyMs: 0, at: aMomentLater)
      == .anotherList(identity: "dddd"),
      "a fact of another list says that another list is running")
check(!theOtherVerdict.isSettled, "another list does not settle the verdict")
check(theOtherVerdict.factArrived(identity: "cccc", count: 26, emptyMs: 0, at: aMomentLater)
      == .confirmed(count: 26, emptyMs: 0),
      "the list that was asked for settles the verdict when it comes")

// A new ask clears the fact of before.
let theChangedVerdict = RuleTableVerdict()
theChangedVerdict.ask(identity: "eeee", at: momentOfTheAsk)
_ = theChangedVerdict.factArrived(identity: "eeee", count: 26, emptyMs: 0, at: aMomentLater)
check(theChangedVerdict.isSettled, "the verdict is settled")
theChangedVerdict.ask(identity: "ffff", at: aMomentLater)
check(!theChangedVerdict.isSettled, "a new ask takes the fact of before away")
check(theChangedVerdict.theListThatHasToBeRunning == "ffff", "the new list is the one that has to be running")

// A fact that comes before any ask settles nothing.
let theSilentVerdict = RuleTableVerdict()
check(theSilentVerdict.factArrived(identity: "gggg", count: 26, emptyMs: 0, at: aMomentLater) == .nothing,
      "a fact that comes before any ask settles nothing")
check(!theSilentVerdict.isSettled, "there is nothing to settle before an ask")

// The empty table that the extension says about is carried along with the
// fact: it is the number that says that the table was never empty.
let theTableVerdict = RuleTableVerdict()
theTableVerdict.ask(identity: "hhhh", at: momentOfTheAsk)
check(theTableVerdict.factArrived(identity: "hhhh", count: 26, emptyMs: 0, at: aMomentLater)
      == .confirmed(count: 26, emptyMs: 0),
      "the fact carries the number of the rules and the time the table was empty")

// The same list asked for again is not a new ask.
//
// The tunnel comes up, the extension writes the line about its table, and the
// app asks the same list again a moment later when it pushes the configuration
// to the extension. That second ask must not push the moment of the ask past
// the line, or the line would look like a fact about the table of before the
// ask - and the verdict would never be settled.
let theSameVerdict = RuleTableVerdict()
theSameVerdict.ask(identity: "iiii", at: momentOfTheAsk)
theSameVerdict.ask(identity: "iiii", at: aMomentLater)
check(theSameVerdict.factArrived(identity: "iiii", count: 26, emptyMs: 0, at: aMomentLater)
      == .confirmed(count: 26, emptyMs: 0),
      "the same list asked for again does not turn the line into a fact of before the ask")

// And the fact that settled the verdict is not taken away by it.
let theKeptVerdict = RuleTableVerdict()
theKeptVerdict.ask(identity: "jjjj", at: momentOfTheAsk)
_ = theKeptVerdict.factArrived(identity: "jjjj", count: 26, emptyMs: 0, at: aMomentLater)
theKeptVerdict.ask(identity: "jjjj", at: aMomentLater)
check(theKeptVerdict.isSettled, "the same list asked for again does not take the fact away")

// A different list is a new ask, and it takes the fact of before away.
let theOtherAsk = RuleTableVerdict()
theOtherAsk.ask(identity: "kkkk", at: momentOfTheAsk)
_ = theOtherAsk.factArrived(identity: "kkkk", count: 26, emptyMs: 0, at: aMomentLater)
theOtherAsk.ask(identity: "llll", at: aMomentLater)
check(!theOtherAsk.isSettled, "a different list takes the fact of before away")
