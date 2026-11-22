// The road of the resolvers that speak tls, and the waking of the machine.
//
// A machine that was asleep was woken up on the twenty second of November
// 2026, and the names of the machine were not answered for eleven minutes.
// The machine had no network, and the only way out was to switch the dns of
// the app off by hand.
//
// The road of the resolvers that speak tls was found closed at the moment of
// the waking, when the network of the machine was not there yet. Every
// question that came after that pushed the moment of the end of that window
// further, because the window was set again by every failure - and a waking
// machine asks for names all the time. So the road was never asked again.
//
// The app did not have the fault, and it uses the same code: the app only
// asks when a client asks, and there is no stream of questions to keep the
// window open. That is what told the two apart.
//
// This file says:
//   - the window of a road that is closed is not pushed further by the
//     failures that come while it is closed
//   - a road is asked again when the window is over, even while the
//     questions keep coming
//   - the road is asked again at once when the network of the machine changes
//   - the waking of the machine throws the state of the old network away
//   - the app asks the dns proxy whether it answers again and again
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// ------------------------------------------------- the window of the road

var book = DNSRoadBook()
t("the road is open before anything happened", !book.isClosed(now: 100))
book.noteClosed(now: 100)
t("the road is closed after a failure", book.isClosed(now: 100))
t("the road is closed right up to the end of the window", book.isClosed(now: 100 + DNSRoadBook.closedMemory - 0.01))
t("the road is open when the window is over", !book.isClosed(now: 100 + DNSRoadBook.closedMemory))

// a failure that comes while the road is already closed
book.noteClosed(now: 100 + 1)
t("a failure while the road is closed does not push the window further",
  !book.isClosed(now: 100 + DNSRoadBook.closedMemory))

// the questions keep coming
//
// The order is the order of the program: the question asks the road when it
// is not believed to be closed, and the failure of the road is written down
// every time - whether the road was asked or not. That second half is the
// fault: a question that did not ask the road wrote the window further, and
// a machine that keeps asking kept the road closed for ever.
var busy = DNSRoadBook()
busy.noteClosed(now: 1000)
var asked = 0
for second in 1...60 {
    let now = 1000 + Double(second)
    if !busy.isClosed(now: now) { asked += 1 }
    busy.noteClosed(now: now)
}
t("the road is asked again while the questions keep coming", asked > 0)
t("the road is asked again once in every \(Int(DNSRoadBook.closedMemory)) seconds of questions",
  asked >= 60 / Int(DNSRoadBook.closedMemory) - 1)

// the road answers
var answered = DNSRoadBook()
answered.noteClosed(now: 2000)
t("the road was closed", answered.isClosed(now: 2000))
answered.noteOpen(now: 2001)
t("the road is open after an answer", !answered.isClosed(now: 2001))
t("the time of the road being closed is counted", answered.secondsClosed(now: 2001) > 0)
t("the time of the road being closed is the time it was closed",
  abs(answered.secondsClosed(now: 2001) - 1) < 0.001)

// the network changes
var changed = DNSRoadBook()
changed.noteClosed(now: 3000)
t("the road was closed before the network changed", changed.isClosed(now: 3000))
changed.forget()
t("the road is asked again at once when the network changed", !changed.isClosed(now: 3000))

// ------------------------------------------------- the old rule, written out

// The rule of the program before the twenty second of November 2026, written
// out here, so that the test can prove that it would have caught it: the
// window was set again by every failure, and a machine that keeps asking
// kept the road closed for ever.
struct OldRoad {
    private(set) var closedUntil: TimeInterval = 0
    mutating func noteClosed(now: TimeInterval) { closedUntil = now + DNSRoadBook.closedMemory }
    func isClosed(now: TimeInterval) -> Bool { closedUntil > now }
}

var old = OldRoad()
old.noteClosed(now: 100)
old.noteClosed(now: 101)
t("the old rule would have kept the road closed past the end of the window", old.isClosed(now: 100 + DNSRoadBook.closedMemory))
var oldAsked = 0
var oldLoop = OldRoad()
oldLoop.noteClosed(now: 1000)
for second in 1...60 {
    let now = 1000 + Double(second)
    if !oldLoop.isClosed(now: now) { oldAsked += 1 }
    oldLoop.noteClosed(now: now)
}
t("the old rule would never have asked the road again", oldAsked == 0)

// ------------------------------------------------- the program itself

// The road of the program is the one that is used, and not only the book.
DNSOverTLS.noteRoadClosed(now: 5000)
t("the road of the program is closed after a failure", DNSOverTLS.roadIsClosed(now: 5000))
DNSOverTLS.noteRoadClosed(now: 5001)
t("the road of the program is asked again when the window is over",
  !DNSOverTLS.roadIsClosed(now: 5000 + DNSRoadBook.closedMemory))
DNSOverTLS.noteRoadOpen(now: 5002)
t("the road of the program is open after an answer", !DNSOverTLS.roadIsClosed(now: 5002))

DNSOverTLS.noteRoadClosed(now: 6000)
t("the road of the program was closed before the network changed", DNSOverTLS.roadIsClosed(now: 6000))
DNSOverTLS.forgetTheRoad()
t("the road of the program is asked again at once when the network changed",
  !DNSOverTLS.roadIsClosed(now: 6000))

// ------------------------------------------------- the shape of the program

let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let sharedDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_SHARED"] ?? "")

func source(_ dir: URL, _ name: String) -> String {
    (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
}

// the body of a function, so that a body that is empty can be told apart
// from a body that says something
func body(after marker: String, in text: String) -> String {
    guard let range = text.range(of: marker) else { return "" }
    let rest = text[range.upperBound...]
    guard let open = rest.firstIndex(of: "{") else { return "" }
    var depth = 0
    var index = open
    while index < rest.endIndex {
        if rest[index] == "{" { depth += 1 }
        if rest[index] == "}" {
            depth -= 1
            if depth == 0 { return String(rest[open...index]) }
        }
        index = rest.index(after: index)
    }
    return ""
}

let dnsOverTLSSource = source(sharedDir, "DNSOverTLS.swift")
let roadBookSource = source(sharedDir, "DNSRoadBook.swift")
let oldNetworkSource = source(extensionDir, "OldNetwork.swift")
let appProxySource = source(extensionDir, "AppProxyProvider.swift")
let dnsProviderSource = source(extensionDir, "DNSProxyProvider.swift")
let watcherSource = source(extensionDir, "InterfaceWatcher.swift")
let viewModelSource = source(appDir, "ProxiRouteViewModel.swift")

t("the memory of the road is a value of its own", !roadBookSource.isEmpty)
t("the program asks the book of the road", dnsOverTLSSource.contains("road.noteClosed(now: now)"))
t("the program does not set the end of the window itself",
  !dnsOverTLSSource.contains("closedUntil = now +"))
t("the book of the road does not push the window further",
  roadBookSource.contains("guard closedUntil <= now else"))

t("the waking of the machine is not empty", !body(after: "override func wake()", in: appProxySource).isEmpty)
t("the waking of the machine throws the old network away",
  body(after: "override func wake()", in: appProxySource).contains("OldNetwork.forget()"))

t("the state of the old network is thrown away in a file of its own", !oldNetworkSource.isEmpty)
t("the old network takes the connections of the resolvers with it",
  oldNetworkSource.contains("DNSOverTLS.forgetTheRoad()"))
t("the old network takes the relays of the proxy servers with it",
  oldNetworkSource.contains("RemoteDNS.reset()"))
t("the old network takes the answers of the names with it",
  oldNetworkSource.contains("DNSCache.clear()"))

t("the dns proxy watches the network of the machine",
  dnsProviderSource.contains("InterfaceWatcher.shared.onChange"))
t("the watcher tells its listener that the network changed",
  watcherSource.contains("if changed { block?() }"))
t("the watcher is told who wants to know", watcherSource.contains("func onChange("))

t("the app asks the dns proxy again and again",
  !viewModelSource.contains("guard dnsProxyAnswers != true else { return }"))
t("the app does not write the entry of the dns proxy on every question",
  viewModelSource.contains("dnsRewriteInterval"))
t("the app throws the old network away when the network changes",
  viewModelSource.contains("DNSOverTLS.forgetTheRoad()"))

// The reading of the sources has to prove that it read the file it means.
//
// A check that says "this text is not in there" passes when the file was
// never read at all, and a test that passes for the wrong reason is worse
// than a test that fails. So each file that is read is proved to be the one
// that is read, by a line of it that only that file has.
t("the source that is read is the road of the program",
  dnsOverTLSSource.contains("enum DNSOverTLS"))
t("the source that is read is the book of the road",
  roadBookSource.contains("struct DNSRoadBook"))
t("the source that is read is the provider of the machine",
  appProxySource.contains("class AppProxyProvider"))
t("the source that is read is the dns proxy",
  dnsProviderSource.contains("class DNSProxyProvider"))
t("the source that is read is the watcher of the interfaces",
  watcherSource.contains("final class InterfaceWatcher"))
t("the source that is read is the old network",
  oldNetworkSource.contains("enum OldNetwork"))
t("the source that is read is the view model of the app",
  viewModelSource.contains("class ProxiRouteViewModel"))

print(fails == 0 ? "  all the checks of the road passed" : "  \(fails) check(s) failed")
if fails > 0 { exit(1) }
