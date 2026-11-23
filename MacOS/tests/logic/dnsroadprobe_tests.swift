// The check of the road that goes on in the background, and the moment the
// road of the extension opened.
//
// The question that finds the road closed must not pay for the finding again,
// and again, and again. So the check goes on in the background: the question
// that follows finds the answer of the check waiting for it.
//
// It is measured on this machine on the 23rd of November 2026: the network
// was ready three seconds after the wi-fi came back, and the road of the
// extension was still closed eighty one seconds later. The try of the way out
// of the machine asks a few questions and then gives up, and a check that
// looks for the road once would never find it.
//
// The fault that was found in the round 75: the check came back to start
// itself again, and the guard that says "one check at a time" stopped it at
// once. The check went on for one round and then stopped for ever, and the
// road of the extension was never looked for again until the next question of
// the machine came. The check is a chain now, and the chain does not go
// through that guard.
//
// Compiled as main.swift by run.sh.

import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// ---------------------------------------------------------------- the chain

// The check goes on until the road answers.
//
// The road answers at the fourth question: the check has to ask four times,
// and it has to come back three times to do it.
var asked = 0
DNSOverTLS.startRoadProbe(
    askingTheRoad: {
        asked += 1
        return asked >= 4
    },
    comingBackAfter: { _, body in body() },
    isOpen: { false })
t("the check of the road goes on until the road answers", asked == 4)

// The check comes back, and it comes back after the time it is given.
//
// Three seconds: the road of the machine was measured to be awake two and a
// half seconds after the network of the machine came back.
var waits: [TimeInterval] = []
var askedForTheWait = 0
DNSOverTLS.startRoadProbe(
    askingTheRoad: {
        askedForTheWait += 1
        return askedForTheWait >= 2
    },
    comingBackAfter: { seconds, body in waits.append(seconds); body() },
    isOpen: { false })
t("the check of the road comes back", waits.count == 1)
t("the check of the road waits three seconds", waits.first == DNSOverTLS.probeInterval)
t("the check of the road waits three seconds", DNSOverTLS.probeInterval == 3)

// A road that is already known to be open needs no check at all.
var askedWhenOpen = 0
DNSOverTLS.startRoadProbe(
    askingTheRoad: { askedWhenOpen += 1; return false },
    comingBackAfter: { _, body in body() },
    isOpen: { true })
t("a road that is open is not asked", askedWhenOpen == 0)

// Only one check goes on at a time.
//
// A second one would ask the same question of the same resolvers and learn
// nothing new, and the road is the same for everybody on this machine.
var firstAsks = 0
var secondAsks = 0
var pending: (() -> Void)?
DNSOverTLS.startRoadProbe(
    askingTheRoad: {
        firstAsks += 1
        return firstAsks >= 2
    },
    comingBackAfter: { _, body in pending = body },
    isOpen: { false })
t("the check asked the road once", firstAsks == 1)
DNSOverTLS.startRoadProbe(
    askingTheRoad: { secondAsks += 1; return true },
    comingBackAfter: { _, body in body() },
    isOpen: { false })
t("only one check of the road goes on at a time", secondAsks == 0)
pending?()
t("the check that was going on came back and went on", firstAsks == 2)

// The check has an end.
//
// A check that never ends is a check that asks a road that is not there for
// ever, and the end of it is the number of rounds.
var endlessAsks = 0
DNSOverTLS.startRoadProbe(
    askingTheRoad: { endlessAsks += 1; return false },
    comingBackAfter: { _, body in body() },
    isOpen: { false },
    rounds: 5)
t("the check of the road has an end", endlessAsks == 5)

// The check asks one resolver, and not all of them.
//
// Every new connection makes the network framework walk its path again, and
// the walk goes over every connection the process has open. The state that
// says "the connection is open" is delivered on that walk, so the more
// connections there are, the later that state comes - and a question that is
// put on the connection too late never goes out at all.
//
// The check has to know one thing: whether the road is there. One resolver
// says it, and one connection is enough.
var askedForTheCheck: [String] = []
var pendingCheck: (() -> Void)?
DNSOverTLS.startRoadProbe(
    query: Data(),
    endpoints: [
        DNSOverTLS.Endpoint(address: "223.5.5.5", name: "dns.alidns.com", port: 853),
        DNSOverTLS.Endpoint(address: "223.6.6.6", name: "dns.alidns.com", port: 853),
        DNSOverTLS.Endpoint(address: "1.12.12.12", name: "dot.pub", port: 853)
    ],
    asking: { endpoint, _ in askedForTheCheck.append(endpoint.address); return nil },
    comingBackAfter: { _, body in pendingCheck = body })
t("the check of the road asks one resolver", askedForTheCheck.count == 1)
t("the check of the road asks the resolver that is first", askedForTheCheck.first == "223.5.5.5")
t("the check of the road comes back", pendingCheck != nil)

// The number of the opening that never was is counted, and it is not counted
// as no time at all.
//
// The number of the opening said "0 ms" on the twenty third of November 2026
// while the connection was never open: a number that lies is worse than no
// number, and this one was the number that made the whole thing look like
// "the network is slow".
let costs = DNSCosts.shared
costs.noteNeverOpened()
t("the number of the opening that never was is counted",
  costs.summary().contains("1 never saw the connection open"))

// ------------------------------------------------- the moment the road opened

// The moment the road of the extension opened is kept, and not a flag.
//
// A road that opened before the last question does not make the next question
// any more likely to be answered, and the try would ask the machine over and
// over without waiting for anything.
let roadState = ExtensionRoadState()
t("the road of the extension has not opened yet", roadState.opened == nil)
let moment = Date(timeIntervalSince1970: 1_700_000_000)
roadState.noteOpened(at: moment)
t("the moment the road of the extension opened is kept", roadState.opened == moment)
let later = Date(timeIntervalSince1970: 1_700_000_100)
roadState.noteOpened(at: later)
t("the last moment is the one that is kept", roadState.opened == later)
roadState.forget()
t("the road of the extension is forgotten", roadState.opened == nil)

// ------------------------------------------------------------------ the app

// The app watches the road of the extension while it tries the way out of the
// machine: the machine is in the dark while the entry of the dns proxy is on
// and that road is not there, and the try does not have to sit out the whole
// of its wait when the road opens.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let viewModelSource = (try? String(contentsOf: appDir.appendingPathComponent("ProxiRouteViewModel.swift"),
                                    encoding: .utf8)) ?? ""
t("the source of the app is there", !viewModelSource.isEmpty)
t("the try of the way out watches the road of the extension",
  viewModelSource.contains("roadOpenedAt:"))
t("the app forgets the road of the extension when the proxy is turned off",
  viewModelSource.contains("roadOfTheExtension.forget()"))

let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
let providerSource = (try? String(contentsOf: extensionDir.appendingPathComponent("DNSProxyProvider.swift"),
                                  encoding: .utf8)) ?? ""
t("the source of the extension is there", !providerSource.isEmpty)
t("the extension says when its road is there", providerSource.contains("DNS road: light"))
t("the extension says when its road is not there", providerSource.contains("DNS road: dark"))

// The share of the time the road was believed closed cannot be more than a
// hundred per cent.
//
// It was 1814 % on the twenty third of November 2026: the memory of the road
// belongs to the process of the extension and outlives the provider, and the
// two were divided by each other.
t("the share of the closed road is not more than a hundred per cent",
  providerSource.contains("min(DNSOverTLS.roadClosedSeconds(), since)"))

if fails == 0 {
    print("the check of the road tests: ALL PASS")
} else {
    print("the check of the road tests:", fails, "FAILED")
    exit(1)
}
