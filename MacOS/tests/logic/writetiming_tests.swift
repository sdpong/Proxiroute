// The four moments of one write, and the times between them.
//
// The time of a write is two times and not one: the time the system took to
// answer, and the time the app was busy before it got round to the answer.
// The number that was written down before this one - the time of the write -
// is the sum of them, and a sum cannot be told apart.
//
// It was measured on the twenty sixth of November 2026 on this machine: a
// refusal of the system was written down as twelve thousand and twenty nine
// milliseconds, and there was nothing in the log that said how much of it was
// the system and how much of it was the app.
//
// The four moments are the answer to that: the write is handed over to the
// system, the system answers, the answer is given to the main queue, and the
// main queue comes round to the answer. Every one of them is read with the
// clock that only goes forward.
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func ok(_ name: String, _ condition: Bool) {
    if !condition {
        fails += 1
        print("  FAIL \(name)")
    } else {
        print("  ok   \(name)")
    }
}

setvbuf(stdout, nil, _IONBF, 0)

// A millisecond is a million nanoseconds.
let ms: UInt64 = 1_000_000

// The write of the twenty sixth of November 2026: the system took 12029 ms
// to answer, and the app came round to the answer 28 ms later.
let theWrite = AppLog.WriteTiming(handedOverAt: 1_000_000_000,
                                  answeredAt: 1_000_000_000 + 12_029 * ms,
                                  dispatchedAt: 1_000_000_000 + 12_029 * ms,
                                  inTheMainBlockAt: 1_000_000_000 + (12_029 + 28) * ms,
                                  theCallbackWasOnTheMainThread: false)

ok("the time of the system is the time from the handover to the answer",
   theWrite.ofTheSystem() == 12_029)
ok("the time of the app is the time from the dispatch to the main block",
   theWrite.ofTheApp() == 28)
ok("the time of the handover is the time from the answer to the dispatch",
   theWrite.ofTheHandover() == 0)
ok("the whole time is the sum of the three",
   theWrite.ofTheWhole() == 12_029 + 28)

// The queue of the main thread was busy for a while after the answer came in:
// the time of the app grows and the time of the system does not.
let theQueueWasBusy = AppLog.WriteTiming(handedOverAt: theWrite.handedOverAt,
                                         answeredAt: theWrite.answeredAt,
                                         dispatchedAt: theWrite.dispatchedAt,
                                         inTheMainBlockAt: theWrite.inTheMainBlockAt + 300 * ms,
                                         theCallbackWasOnTheMainThread: theWrite.theCallbackWasOnTheMainThread)
ok("a busier main queue does not change the time of the system",
   theQueueWasBusy.ofTheSystem() == theWrite.ofTheSystem())
ok("a busier main queue does not change the time of the handover",
   theQueueWasBusy.ofTheHandover() == theWrite.ofTheHandover())
ok("a busier main queue makes the time of the app longer",
   theQueueWasBusy.ofTheApp() == theWrite.ofTheApp() + 300)
ok("a busier main queue makes the whole time longer",
   theQueueWasBusy.ofTheWhole() == theWrite.ofTheWhole() + 300)

// The system was slow to answer: the time of the system grows and the time of
// the app does not. This is the pair that tells the two apart.
let theSystemWasSlow = AppLog.WriteTiming(handedOverAt: theWrite.handedOverAt,
                                           answeredAt: theWrite.answeredAt + 500 * ms,
                                           dispatchedAt: theWrite.dispatchedAt + 500 * ms,
                                           inTheMainBlockAt: theWrite.inTheMainBlockAt + 500 * ms,
                                           theCallbackWasOnTheMainThread: theWrite.theCallbackWasOnTheMainThread)
ok("a slower system does not change the time of the app",
   theSystemWasSlow.ofTheApp() == theWrite.ofTheApp())
ok("a slower system makes the time of the system longer",
   theSystemWasSlow.ofTheSystem() == theWrite.ofTheSystem() + 500)
ok("a slower system makes the whole time longer",
   theSystemWasSlow.ofTheWhole() == theWrite.ofTheWhole() + 500)

// A pair of readings in the wrong order is a pair that cannot be right, and it
// is said as zero instead of as a number that is not true.
let backwards = AppLog.WriteTiming(handedOverAt: 5 * ms,
                                   answeredAt: 4 * ms,
                                   dispatchedAt: 3 * ms,
                                   inTheMainBlockAt: 2 * ms,
                                   theCallbackWasOnTheMainThread: true)
ok("a pair of readings in the wrong order is said as zero",
   backwards.ofTheSystem() == 0 && backwards.ofTheApp() == 0
   && backwards.ofTheHandover() == 0 && backwards.ofTheWhole() == 0)

// The line that is written down says the two times apart, and it says on
// which thread the answer of the system came.
let theLine = theWrite.theLine(of: "on", from: "the write", theError: nil)
ok("the line says the time of the system", theLine.contains("12029 ms"))
ok("the line says the time of the app", theLine.contains("28 ms later"))
ok("the line says the time of the handover", theLine.contains("waited 0 ms"))
ok("the line says on which thread the answer came",
   theLine.contains("main thread: no"))
let theLineOfTheCallbackOnTheMainThread = AppLog.WriteTiming(handedOverAt: 0, answeredAt: 0,
                                                             dispatchedAt: 0, inTheMainBlockAt: 0,
                                                             theCallbackWasOnTheMainThread: true)
    .theLine(of: "on", from: "the write", theError: nil)
ok("the line says that the answer came on the main thread",
   theLineOfTheCallbackOnTheMainThread.contains("main thread: yes"))

// The refusal of the system is said with the domain and the code of it:
// "permission denied" on its own does not say who refused and why.
let theLineOfTheRefusal = theWrite.theLine(of: "on", from: "the write",
                                            theError: "permission denied [domain: NEPreferencesErrorDomain, code: 1]")
ok("the line of a refusal says the error of it", theLineOfTheRefusal.contains("permission denied"))
ok("the line of a refusal says the domain of it", theLineOfTheRefusal.contains("domain: NEPreferencesErrorDomain"))
ok("the line of a refusal says the code of it", theLineOfTheRefusal.contains("code: 1"))
ok("the line of a write that was taken has no brackets", !theLine.contains("["))

// The shape of the program: the four moments are read where the write is
// made, and the times are worked out by the type and not by the caller.
func sourceOf(_ name: String) -> String? {
    guard let folder = ProcessInfo.processInfo.environment["PROXIRoute_APP"] else { return nil }
    let path = folder + "/" + name
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
    return text
}

if let viewModel = sourceOf("ProxiRouteViewModel.swift") {
    ok("the app reads the moment the write is handed over",
       viewModel.contains("let handedOverAt = AppLog.MonotonicClock.now()"))
    ok("the app reads the moment the answer came in",
       viewModel.contains("let answeredAt = AppLog.MonotonicClock.now()"))
    ok("the app reads the moment the answer was given to the main queue",
       viewModel.contains("let dispatchedAt = AppLog.MonotonicClock.now()"))
    ok("the app reads the moment the main queue came round to it",
       viewModel.contains("let inTheMainBlockAt = AppLog.MonotonicClock.now()"))
    ok("the app says on which thread the answer came",
       viewModel.contains("Thread.isMainThread"))
    ok("the app builds the four moments",
       viewModel.contains("AppLog.WriteTiming("))
    ok("the app says the refusal with the domain and the code of it",
       viewModel.contains("DNSProviderRevival.whatTheSystemSaid"))
    ok("the line of the old time of the write is still there",
       viewModel.contains("the dns proxy entry was written"))
    ok("the app does not work the times out by itself",
       !viewModel.contains("AppLog.MonotonicClock.milliseconds(since:"))
} else {
    print("ok   the sources of the app are not here, the shape cannot be checked")
}

if let cli = sourceOf("CLIRunner.swift") {
    ok("the tool reads the moment the write is handed over",
       cli.contains("let handedOverAt = AppLog.MonotonicClock.now()"))
    ok("the tool reads the moment the answer came in",
       cli.contains("let answeredAt = AppLog.MonotonicClock.now()"))
    ok("the tool reads the moment the answer was given to the main queue",
       cli.contains("let dispatchedAt = AppLog.MonotonicClock.now()"))
    ok("the tool reads the moment the main queue came round to it",
       cli.contains("let inTheMainBlockAt = AppLog.MonotonicClock.now()"))
    ok("the tool says on which thread the answer came",
       cli.contains("Thread.isMainThread"))
    ok("the tool builds the four moments", cli.contains("AppLog.WriteTiming("))
    ok("the tool does not work the times out by itself",
       !cli.contains("AppLog.MonotonicClock.milliseconds(since:"))
} else {
    print("ok   the sources of the tool are not here, the shape cannot be checked")
}

if fails == 0 { print("writetiming tests: ALL PASS") } else { print("writetiming tests: \(fails) FAIL") }
exit(fails == 0 ? 0 : 1)
