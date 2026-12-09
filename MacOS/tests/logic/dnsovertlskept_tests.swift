import Foundation

// The kept connections of the road that speaks tls.
//
// The account is the round 67 (report 30.67.11): "the pool: `poolSize = 2`,
// and the old connection that timed out is not asked again on a new
// connection".
//
// A connection that was kept open may be dead without saying so: the other
// side closed it and this machine did not hear it. A question that is put on
// it and never answered is a question that is lost, while the resolver
// itself may be answering everybody else.
//
// The rules that are checked here:
//   - the question gets only the first part of its time on the old
//     connection, and the rest is for a new connection
//   - when the old connection stays silent, the question goes on a new
//     connection with the time that is left
//   - when there is no time left, the question is lost - and it is said so
//   - the two parts together are the budget of the question, and not more
//   - the source of the road really asks again on a new connection when the
//     old one timed out

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("the kept connections of the road:")

// ------------------------------------------------------------- the share of the time

check(DNSOverTLSKept.firstShare(ofBudget: 2) == 1,
      "a question of two seconds waits one second on a connection that was kept open")
check(DNSOverTLSKept.firstShare(ofBudget: 10) == 5,
      "a question of ten seconds waits five seconds on a connection that was kept open")
check(DNSOverTLSKept.firstShare(ofBudget: 0.4) == 0.2,
      "a question of four tenths waits a fifth of a second: the floor is there")
check(DNSOverTLSKept.firstShare(ofBudget: 0.2) == 0.2,
      "a question of a fifth of a second waits all of it: the floor does not make it longer")
check(DNSOverTLSKept.firstShare(ofBudget: 0.1) == 0.1,
      "a question of a tenth of a second waits all of it")
check(DNSOverTLSKept.firstShare(ofBudget: 0) == 0,
      "a question without time gets no time on the old connection")
check(DNSOverTLSKept.firstShare(ofBudget: -1) == 0,
      "a question with a negative time gets no time on the old connection")

// ------------------------------------------------- what happens when it stays silent

switch DNSOverTLSKept.nextAfterSilence(budget: 2, waited: 1) {
case .askOnNewConnection(let left):
    check(left == 1, "the question goes on a new connection with the second that is left")
default:
    check(false, "the question goes on a new connection with the second that is left")
}

switch DNSOverTLSKept.nextAfterSilence(budget: 2, waited: 1.95) {
case .giveUp:
    check(true, "a question with a twentieth of a second left is lost")
default:
    check(false, "a question with a twentieth of a second left is lost")
}

switch DNSOverTLSKept.nextAfterSilence(budget: 2, waited: 2) {
case .giveUp:
    check(true, "a question that waited for all of its time is lost")
default:
    check(false, "a question that waited for all of its time is lost")
}

switch DNSOverTLSKept.nextAfterSilence(budget: 2, waited: 1.9) {
case .giveUp:
    check(true, "a question with exactly a tenth of a second left is lost: the tenth is not enough")
default:
    check(false, "a question with exactly a tenth of a second left is lost: the tenth is not enough")
}

switch DNSOverTLSKept.nextAfterSilence(budget: 2, waited: 1.89) {
case .askOnNewConnection(let left):
    check(left > 0.1, "a question with a little more than a tenth left goes on a new connection")
default:
    check(false, "a question with a little more than a tenth left goes on a new connection")
}

// ------------------------------------------------------- the two parts are the budget

let share = DNSOverTLSKept.firstShare(ofBudget: 2)
let waited = share
switch DNSOverTLSKept.nextAfterSilence(budget: 2, waited: waited) {
case .askOnNewConnection(let left):
    check(abs((share + left) - 2) < 0.0001,
          "the old connection and the new one together have the budget of the question")
    check(left <= 1,
          "the new connection never gets more than what was left")
default:
    check(false, "the old connection and the new one together have the budget of the question")
}

// ------------------------------------------------------------- the source of the road

// The decision above is proved on its own, but the road has to use it: the
// question that is put on a connection that was kept open has to go on a new
// connection when that connection stays silent.
//
// The source is read here, so that a change that leaves the decision alone
// and forgets the road is caught by this test too.
let sharedDir: URL
if let tests = ProcessInfo.processInfo.environment["PROXIRoute_TESTS"] {
    sharedDir = URL(fileURLWithPath: tests)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/shared")
} else {
    sharedDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/shared")
}
func source(_ name: String) -> String {
    let path = sharedDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
let road = source("DNSOverTLS.swift")
check(!road.isEmpty, "the source of the road is there")
check(road.contains("DNSOverTLSKept.firstShare(ofBudget: timeout)"),
      "the question on a connection that was kept open gets only the first part of its time")
check(road.contains("DNSOverTLSKept.nextAfterSilence(budget: timeout"),
      "the road asks what to do when the connection that was kept open stays silent")
check(road.contains("case .askOnNewConnection(let left):"),
      "the road asks the question again on a new connection")
check(road.contains("case .giveUp:"),
      "the road says that the question is lost when there is no time left")
// The old text of the account: the timeout of a kept connection threw the
// question away. It must not be there any more.
check(!road.contains("case .timedOut:\n                kept.kill()\n                return nil"),
      "the timeout of a kept connection does not throw the question away any more")

print("the kept connections of the road: ok")
