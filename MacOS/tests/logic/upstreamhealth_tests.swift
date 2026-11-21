// UpstreamHealth: the memory of the servers of the policy.
//
// The extension keeps this memory for the servers it asks, and the app of the
// gateway mode had none of its own: the dead servers were asked again with
// every question, and every one of those questions cost a connection that was
// refused and a line in the log.
//
// The memory is here now, and this file says what it does.
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// a memory of its own, so that the tests do not touch the one of the program
func fresh() -> UpstreamHealth { return UpstreamHealth() }

// ------------------------------------------------------------------ the name of a server

t("the name of a server is its host and its port",
  UpstreamHealth.name(of: "10.0.0.1", port: 1080) == "10.0.0.1:1080")
t("two servers with the same host and the same port are one server",
  UpstreamHealth.name(of: "10.0.0.1", port: 1080) == UpstreamHealth.name(of: "10.0.0.1", port: 1080))
t("the same host with another port is another server",
  UpstreamHealth.name(of: "10.0.0.1", port: 1080) != UpstreamHealth.name(of: "10.0.0.1", port: 1081))

// ------------------------------------------------------------------ a server that is there

let health = fresh()
let alive = UpstreamHealth.name(of: "10.0.0.1", port: 1080)
t("a server that was never asked is not left alone", !health.isPaused(alive, now: 100))
health.noteReached(alive)
t("a server that gave a relay is not left alone", !health.isPaused(alive, now: 100))
t("a server that gave a relay is asked", health.asked([alive], now: 100) == [alive])

// ------------------------------------------------------------------ a server that is gone

let gone = UpstreamHealth.name(of: "10.0.0.2", port: 1080)
health.noteGone(gone, now: 100)
t("a server that is not there is left alone", health.isPaused(gone, now: 100))
t("a server that is not there is not asked", health.asked([alive, gone], now: 100) == [alive])
t("a server that is not there is left alone for the first wait of \(Int(UpstreamHealth.waits[0])) seconds",
  health.isPaused(gone, now: 100 + UpstreamHealth.waits[0] - 1))
t("a server that is not there is asked again after the wait",
  !health.isPaused(gone, now: 100 + UpstreamHealth.waits[0]))

// ------------------------------------------------------------------ the wait grows

let growing = UpstreamHealth.name(of: "10.0.0.3", port: 1080)
let grown = fresh()
grown.noteGone(growing, now: 100)
t("the first wait of a server that is not there is \(Int(UpstreamHealth.waits[0])) seconds",
  grown.isPaused(growing, now: 100 + UpstreamHealth.waits[0] - 1))
grown.noteGone(growing, now: 100 + UpstreamHealth.waits[0])
t("the second wait of a server that is not there is \(Int(UpstreamHealth.waits[1])) seconds",
  grown.isPaused(growing, now: 100 + UpstreamHealth.waits[0] + UpstreamHealth.waits[1] - 1))
t("the second wait is longer than the first",
  UpstreamHealth.waits[1] > UpstreamHealth.waits[0])
grown.noteGone(growing, now: 100 + UpstreamHealth.waits[0] + UpstreamHealth.waits[1])
t("the third wait of a server that is not there is \(Int(UpstreamHealth.waits[2])) seconds",
  grown.isPaused(growing, now: 100 + UpstreamHealth.waits[0] + UpstreamHealth.waits[1] + UpstreamHealth.waits[2] - 1))
t("the wait does not grow for ever",
  UpstreamHealth.waits[UpstreamHealth.waits.count - 1] == 30)

// a server that is left alone is not left alone for longer
let steady = UpstreamHealth.name(of: "10.0.0.4", port: 1080)
let steadyHealth = fresh()
steadyHealth.noteGone(steady, now: 100)
let firstWait = steadyHealth.asked([steady], now: 100)
t("a server that is left alone is asked when it is the only one", firstWait == [steady])
steadyHealth.noteGone(steady, now: 100)
t("a server that is left alone is not left alone for longer",
  steadyHealth.isPaused(steady, now: 100 + UpstreamHealth.waits[0] - 1))

// ------------------------------------------------------------------ every server is left alone

let allGone = ["10.0.1.1:1080", "10.0.1.2:1080", "10.0.1.3:1080"]
let allHealth = fresh()
for name in allGone { allHealth.noteGone(name, now: 100) }
t("when every server is left alone, they are all asked again",
  allHealth.asked(allGone, now: 100).count == allGone.count)

// ------------------------------------------------------------------ the order

let orderHealth = fresh()
let first = UpstreamHealth.name(of: "10.0.2.1", port: 1080)
let second = UpstreamHealth.name(of: "10.0.2.2", port: 1080)
let third = UpstreamHealth.name(of: "10.0.2.3", port: 1080)
orderHealth.noteReached(second)
t("the server that gave a relay is asked before the ones that were never reached",
  orderHealth.asked([first, second, third], now: 100).first == second)
t("the order of the ones that were never reached is the order they were given in",
  orderHealth.asked([first, second, third], now: 100) == [second, first, third])

// ------------------------------------------------------------------ the server comes back

let back = UpstreamHealth.name(of: "10.0.3.1", port: 1080)
let backHealth = fresh()
backHealth.noteGone(back, now: 100)
t("a server that is not there is left alone", backHealth.isPaused(back, now: 100))
backHealth.noteReached(back)
t("a server that comes back is not left alone any more", !backHealth.isPaused(back, now: 100))
t("the next failure of a server that came back is a new one",
  backHealth.isPaused(back, now: 100) == false)

// ------------------------------------------------------------------ it is there but it gives no relay

let noRelay = UpstreamHealth.name(of: "10.0.4.1", port: 1080)
let noRelayHealth = fresh()
noRelayHealth.noteGone(noRelay, now: 100)
noRelayHealth.noteThereButNoRelay(noRelay)
t("a server that is there but gives no relay is not left alone",
  !noRelayHealth.isPaused(noRelay, now: 100))
t("a server that is there but gives no relay is asked at once",
  noRelayHealth.asked([noRelay], now: 100) == [noRelay])

// ------------------------------------------------------------------ everything is forgotten

let forgotten = fresh()
forgotten.noteReached(alive)
forgotten.noteGone(gone, now: 100)
forgotten.reset()
t("the servers that gave a relay are forgotten", !forgotten.isPaused(alive, now: 100))
t("the servers that were not there are forgotten", !forgotten.isPaused(gone, now: 100))

if fails == 0 { print("the health of the servers: ALL PASS") } else { exit(1) }
