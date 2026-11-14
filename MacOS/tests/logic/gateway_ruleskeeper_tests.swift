import Foundation

// The keeper of the rules of the gateway.
//
// The rules of the filter belong to the machine, and the machine takes its own
// rules back when the network comes and goes: macOS reads /etc/pf.conf again
// when the network changes, and the rules of the gateway go with them. The
// helper remembers that it put them there, the app remembers that the helper
// said the gateway is on, and the filter is still on and the forwarding is
// still on - but the traffic of the clients is not redirected any more, and
// it goes straight to the router of the network.
//
// The helper can ask the filter what is really in it, and this keeper is what
// decides what is done with the answer. The keeper is careful on purpose:
//
//   - putting the rules back reads the rules of the filter again, and the
//     filter forgets the connections that are open when it does. So the rules
//     are only put back when they are really gone.
//   - a question that cannot be believed must not put them back over and over.
//
// Compiled as main.swift by run.sh.

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

// A moment to start from.
let start = Date(timeIntervalSince1970: 1_700_000_000)

// ---------------------------------------------------------------------------
// The rules are there: nothing is to be done.
// ---------------------------------------------------------------------------

var keeper = RulesKeeper()
check("the rules are there: nothing is to be done",
      keeper.decide(rulesInPlace: true, now: start) == .nothing)

// ---------------------------------------------------------------------------
// One miss is not enough.
// ---------------------------------------------------------------------------

var oneMiss = RulesKeeper()
let first = oneMiss.decide(rulesInPlace: false, now: start)
check("one miss is not enough to put the rules back", first == .wait)

// ---------------------------------------------------------------------------
// Two misses in a row: the rules are put back.
// ---------------------------------------------------------------------------

var twoMisses = RulesKeeper()
_ = twoMisses.decide(rulesInPlace: false, now: start)
let second = twoMisses.decide(rulesInPlace: false, now: start.addingTimeInterval(5))
check("two misses in a row put the rules back", second == .putBack)

// ---------------------------------------------------------------------------
// The rules are put back at most once in half a minute.
// ---------------------------------------------------------------------------

var throttled = RulesKeeper()
_ = throttled.decide(rulesInPlace: false, now: start)
_ = throttled.decide(rulesInPlace: false, now: start.addingTimeInterval(5))
// the attempt was at start + 5
let tooSoon = throttled.decide(rulesInPlace: false, now: start.addingTimeInterval(20))
check("the rules are not put back again straight away", tooSoon == .wait)
let afterTheWait = throttled.decide(rulesInPlace: false, now: start.addingTimeInterval(40))
check("the rules are put back again after the wait", afterTheWait == .putBack)

// ---------------------------------------------------------------------------
// The rules being there again starts the count of the misses at zero.
// ---------------------------------------------------------------------------

var counted = RulesKeeper()
_ = counted.decide(rulesInPlace: false, now: start)
_ = counted.decide(rulesInPlace: true, now: start.addingTimeInterval(5))
let afterTheyWereThere = counted.decide(rulesInPlace: false, now: start.addingTimeInterval(10))
check("the rules being there again starts the count of the misses at zero",
      afterTheyWereThere == .wait)

// ---------------------------------------------------------------------------
// A question that lies is not believed for a while.
// ---------------------------------------------------------------------------

var lied = RulesKeeper()
_ = lied.decide(rulesInPlace: false, now: start)
_ = lied.decide(rulesInPlace: false, now: start.addingTimeInterval(5))
// the rules were put back, and the question still says they are gone
lied.noteTheRulesWerePutBack(rulesInPlaceAfterwards: false, now: start.addingTimeInterval(6))
let notBelieved = lied.decide(rulesInPlace: false, now: start.addingTimeInterval(10))
check("a question that still says the rules are gone is not believed", notBelieved == .doNotBelieve)

// and it is asked again after a while
let believedAgain = lied.decide(rulesInPlace: false, now: start.addingTimeInterval(1900))
check("the question is asked again after a while", believedAgain == .wait)

// ---------------------------------------------------------------------------
// A question that was right is believed again.
// ---------------------------------------------------------------------------

var toldTheTruth = RulesKeeper()
_ = toldTheTruth.decide(rulesInPlace: false, now: start)
_ = toldTheTruth.decide(rulesInPlace: false, now: start.addingTimeInterval(5))
toldTheTruth.noteTheRulesWerePutBack(rulesInPlaceAfterwards: true, now: start.addingTimeInterval(6))
let believed = toldTheTruth.decide(rulesInPlace: false, now: start.addingTimeInterval(10))
check("a question that was right is believed again", believed == .wait)

// ---------------------------------------------------------------------------
// The rules are not put back over and over when they are never there.
//
// This is the case that matters most: a question that is wrong in a way that
// cannot be seen would put the rules back every half a minute, and every time
// the connections that are open are dropped.
// ---------------------------------------------------------------------------

var never = RulesKeeper()
var putBacks = 0
var now = start
for _ in 0..<120 {                       // an hour of looks, one every 30 seconds
    let decision = never.decide(rulesInPlace: false, now: now)
    if decision == .putBack {
        putBacks += 1
        // the rules are put back, and the question says they are still gone
        never.noteTheRulesWerePutBack(rulesInPlaceAfterwards: false, now: now)
    }
    now = now.addingTimeInterval(30)
}
check("the rules are not put back over and over when the question is wrong",
      putBacks <= 2)
check("the rules are put back at least once when they are really gone", putBacks >= 1)

// ---------------------------------------------------------------------------
// The rules are really gone: they are put back, and the question is believed.
// ---------------------------------------------------------------------------

var reallyGone = RulesKeeper()
var again = 0
now = start
for _ in 0..<120 {
    let decision = reallyGone.decide(rulesInPlace: false, now: now)
    if decision == .putBack {
        again += 1
        // the rules are put back and the filter says that they are there
        reallyGone.noteTheRulesWerePutBack(rulesInPlaceAfterwards: true, now: now)
    }
    now = now.addingTimeInterval(30)
}
check("the rules are put back again and again when they are really gone",
      again >= 3)

if fails > 0 {
    print("\(fails) check(s) failed")
    exit(1)
}
print("all checks passed")
