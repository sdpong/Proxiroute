import Foundation

// The queue of the provider, and the queue of the relay.
//
// The account of this is the round 114 (the first item of the queue of the
// round 114): the provider hands its questions to a queue, and that queue had
// no width and no number: how many questions were waiting in it at the same
// time was never measured, and a question that went in was waited for by a
// thread that was held until the whole round trip was over.
//
// Measured on this machine with two hundred names at the same time, before
// the change: the queue held a thousand four hundred and twenty nine
// questions at the same time, and a question waited thirteen seconds in the
// middle for a thread to take it up.
//
// The rules that are checked here:
//   - the queue counts the questions that are in it, and how many were there
//     at the same time
//   - the queue has a width, and the question that does not fit in it is
//     refused
//   - a question that leaves makes room for another one
//   - the wait of a question is counted, and said in the middle, at the
//     ninetieth and at the most
//   - and the source says so: the road of the other side of the world is not
//     waited for on the thread that asks it

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("the queue of the provider:")

// ------------------------------------------------------------------ the width

let gate = DNSQueueGate(name: "the queue of the test", width: 2)

check(gate.width == 2,
      "the queue has the width it was given")

let first = gate.enter()
check(first != nil,
      "the first question goes in")
let second = gate.enter()
check(second != nil,
      "the second question goes in")
let third = gate.enter()
check(third == nil,
      "the third question does not fit in the queue and is refused")

// The depth of the queue is the number of the questions that are in it.
let summary = gate.summary()
check(summary.contains("2 were in it at the same time at the most"),
      "the queue says how many questions were in it at the same time")
check(summary.contains("1 were refused"),
      "the queue says how many questions it refused")

// A question that leaves makes room for another one.
gate.leave()
check(gate.enter() != nil,
      "the question that leaves makes room for another one")

// The book of the queue can be emptied, so that the tests do not count each
// other.
gate.reset()
check(gate.summary().contains("0 question(s) went in"),
      "the book of the queue can be emptied")

print("the wait of a question:")

// ---------------------------------------------------------------- the waiting

let timed = DNSQueueGate(name: "the queue of the waiting", width: DNSQueueGate.unlimited)
let at = timed.enter()
timed.start(at: at!)
timed.leave()
check(timed.summary().contains("they waited"),
      "the queue says how long the questions waited")

// The percentiles of a list of times.
check(DNSQueuePercent.middle(of: [1, 2, 3, 4]) == 2000,
      "the middle of four times is the second of them")
check(DNSQueuePercent.atNinety(of: [1, 2, 3, 4]) == 4000,
      "the ninetieth of four times is the last of them: the nearest rank is used")
check(DNSQueuePercent.most(of: [1, 2, 3, 4]) == 4000,
      "the most of four times is the last of them")
check(DNSQueuePercent.middle(of: []) == 0,
      "a list with no times has no middle")
let hundred = (1 ... 100).map { Double($0) }
check(DNSQueuePercent.atNinety(of: hundred) == 90000,
      "the ninetieth of a hundred times is the ninetieth of them")
check(DNSQueuePercent.middle(of: [7]) == 7000,
      "a list of one time is its own middle")

print("the widths of the two queues:")

check(DNSQueueGate.width > 0,
      "the queue of the provider has a width")
check(DNSQueueGate.remoteWidth > 0,
      "the questions of the other side of the world have a width")
check(DNSQueueGate.remoteWidth < DNSQueueGate.width,
      "the width of the questions of the other side of the world is the tighter one")
check(DNSQueueGate.relayWidth == DNSQueueGate.remoteWidth * 2,
      "the queue of the relay is twice as wide: two pairs of a name are asked at the same time")

print("the source:")

// ------------------------------------------------------------------ the source

let extensionDir: URL
if let dir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] {
    extensionDir = URL(fileURLWithPath: dir)
} else {
    extensionDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/extension")
}
func source(_ name: String) -> String {
    let path = extensionDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
let provider = source("DNSProxyProvider.swift")
let relay = source("RemoteDNS.swift")
check(!provider.isEmpty, "the source of the provider is there")
check(!relay.isEmpty, "the source of the relay is there")

// The question of the other side of the world is not waited for on the thread
// that asks it.
//
// The waiting was the disease: every question held a thread for the whole
// round trip, and the pool of threads of a machine is not endless.
check(!provider.contains("group.wait"),
      "the provider does not wait for an answer on the thread that asks it")
check(provider.contains("answerTimer.asyncAfter"),
      "the end of the budget of a question is counted on a queue of its own")
check(provider.contains("DNSProviderAnswerPlan.firstStep("),
      "the order of the ways to answer a name is the one that was there")

// The queue of the provider has a width, and the question that does not fit
// in it is not asked at all.
let providerEnters = provider.components(separatedBy: "DNSQueueGate.provider.enter()").count - 1
check(providerEnters == 2,
      "the provider puts a question in the queue of the provider in two places")
check(provider.contains("guard let dispatchedAt = DNSQueueGate.provider.enter() else {"),
      "the provider asks the gate before it puts a question in the queue")
check(provider.contains("the queue of the provider is full"),
      "the provider says out loud that the queue was full")

// The questions of the other side of the world have a width of their own:
// they are the ones that hold a place in the queue for the whole round trip.
check(provider.contains("guard let remoteAt = DNSQueueGate.remoteRoad.enter() else {"),
      "the provider asks the width of the questions of the other side of the world")
check(provider.contains("too many questions of the other side of the world"),
      "the provider says out loud that there were already enough questions on their way")
check(provider.contains("DNSQueueGate.remoteRoad.start(at: remoteAt)"),
      "the questions of the other side of the world are counted when they start")

// The end of the budget is counted after the widths have been asked.
//
// A question that was not asked has no budget to run out of, and a budget
// that runs out anyway would answer the program a second time: the answer
// of the question that was refused, and the answer of the budget.
let theRemoteQuestion = provider.components(separatedBy: "private func answerRemotely(query: Data").last ?? ""
let widthAt = theRemoteQuestion.range(of: "DNSQueueGate.remoteRoad.enter()")?.lowerBound
let budgetAt = theRemoteQuestion.range(of: "answerTimer.asyncAfter")?.lowerBound
check(widthAt != nil && budgetAt != nil && widthAt! < budgetAt!,
      "the end of the budget is counted after the widths have been asked")
check(provider.contains("guard pending.give(nil) else { return }"),
      "the end of the budget answers the program only once")
check(provider.contains("guard pending.give(answer) else { return }"),
      "the answer that comes after the budget is dropped")

// The queue of the relay has a width too.
let relayEnters = relay.components(separatedBy: "DNSQueueGate.relay.enter()").count - 1
check(relayEnters == 2,
      "the relay puts a question in the queue of the relay in two places")
check(relay.contains("guard let queuedAt = DNSQueueGate.relay.enter() else {"),
      "the relay asks the gate before it puts a question in the queue")
check(relay.contains("the queue of the relay is full"),
      "the relay says out loud that the queue was full")

// The gate is counted and said.
check(provider.contains("DNSQueueGate.provider.summary()"),
      "the provider says what the queue of the provider was")
check(provider.contains("DNSQueueGate.remoteRoad.summary()"),
      "the provider says what the questions of the other side of the world were")
check(provider.contains("DNSQueueGate.relay.summary()"),
      "the provider says what the queue of the relay was")

print("the length of the queue:")

// The length of the queue and the number of questions the queue holds are two
// numbers, and they are not the same thing.
//
// A question that a thread has taken up is in the queue of the provider, but
// it is not waiting in it: the queue it waits in is the one of the thread that
// is not there yet. The account asks for the number of questions that were
// waiting, so that number is counted apart.
//
// Measured on this machine, before the change: the queue of the provider held
// a thousand four hundred and twenty nine questions at the same time, and
// three hundred and eighteen of the questions of the other side of the world
// were still waiting for a thread when the load was over. The two numbers
// were one number, and the second one was the disease.
let length = DNSQueueGate(name: "the queue of the length", width: DNSQueueGate.unlimited)
let one = length.enter()!
length.start(at: one)
let two = length.enter()!
let three = length.enter()!
let lengthSummary = length.summary()
check(lengthSummary.contains("3 were in it at the same time at the most"),
      "the queue says how many questions it holds in all")
check(lengthSummary.contains("2 were waiting for a thread at the same time at the most"),
      "the queue says how many of them were waiting for a thread")

// A question that leaves makes the queue shorter.
let shorter = DNSQueueGate(name: "the queue of the shorter", width: DNSQueueGate.unlimited)
shorter.enter()
shorter.enter()
shorter.start(at: Date())
shorter.leave()
shorter.leave(started: false)
check(!shorter.summary().contains("of them are still in it"),
      "a question that leaves makes the queue shorter")

// A question that got a thread is not waiting for one any more.
//
// The number that is said is the most that were waiting at the same time,
// and it does not go down: a question that waited a moment was waiting a
// moment. What has to stay small is the number of the questions that are
// waiting at the same time - five questions in a row that each got a thread
// must not leave four of them waiting.
let started = DNSQueueGate(name: "the queue of the started", width: DNSQueueGate.unlimited)
for _ in 0 ..< 5 {
    let at = started.enter()!
    started.start(at: at)
    started.leave()
}
check(started.summary().contains("1 were waiting for a thread at the same time at the most"),
      "a question that got a thread is not waiting in the queue any more")

// A question that was refused further down the road never got a thread: it
// was waiting for one until it left.
let refused = DNSQueueGate(name: "the queue of the refused", width: DNSQueueGate.unlimited)
for _ in 0 ..< 5 {
    refused.enter()
    refused.leave(started: false)
}
check(refused.summary().contains("1 were waiting for a thread at the same time at the most"),
      "a question that never got a thread is not waiting for one any more")

print("the point of the road of the resolvers that speak tls:")

// The point where the questions of the road of the resolvers that speak tls
// are handed out is counted apart.
//
// Before the change the gate of the provider counted those questions and the
// questions of the other side of the world together, so its numbers could not
// say how many of them there were. The account asks for three places, and
// this is one of them.
//
// The gate of this place is a gate of a measurement: it counts and it turns
// nobody away. The width of the provider is the door, and this gate does not
// open a second one.
check(DNSQueueGate.tlsRoad.width == DNSQueueGate.unlimited,
      "the gate of the road of the resolvers that speak tls refuses nobody")
let measured = DNSQueueGate(name: "the gate of a measurement", width: 1)
check(measured.enterAndCount() != nil,
      "a gate of a measurement takes the question in")
check(measured.enterAndCount() != nil,
      "a gate of a measurement takes the next one in as well")
check(measured.summary().contains("2 were in it at the same time at the most"),
      "a gate of a measurement counts what went in")
check(!measured.summary().contains("were refused"),
      "a gate of a measurement refuses nobody")

// And the source says so.
check(provider.contains("DNSQueueGate.tlsRoad.enterAndCount()"),
      "the provider counts the questions of the road of the resolvers that speak tls apart")
check(provider.contains("DNSQueueGate.tlsRoad.start(at: tlsAt)"),
      "the questions of the road of the resolvers that speak tls are counted when they start")
check(provider.contains("DNSQueueGate.tlsRoad.summary()"),
      "the provider says what the questions of the road of the resolvers that speak tls were")
check(provider.contains("DNSQueueGate.provider.leave(started: false)"),
      "the place in the queue is given back when the question never got a thread")

// The question that the provider turned away is not counted as waiting in the
// queue of the road of the resolvers that speak tls: it was not put in it.
let overTheRoads = provider.components(separatedBy: "private func answerOverTheRoads").last ?? ""
let providerWidthAt = overTheRoads.range(of: "DNSQueueGate.provider.enter()")?.lowerBound
let tlsAt = overTheRoads.range(of: "DNSQueueGate.tlsRoad.enterAndCount()")?.lowerBound
check(providerWidthAt != nil && tlsAt != nil && providerWidthAt! < tlsAt!,
      "the width of the provider is asked before the question is counted in the queue of the road of the resolvers that speak tls")
