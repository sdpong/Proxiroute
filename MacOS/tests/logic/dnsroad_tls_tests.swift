// The road of the resolvers that speak tls, and the number of connections
// that a question of the machine opens on it.
//
// The question of the round 74: the extension said that the resolver did not
// answer in time, again and again, while the same machine answered the same
// resolver over the same code in a hundred and fifty milliseconds.
//
// The capture of the wire said what actually happened: the tls handshake went
// through - the greeting of the client went out, the flight of the resolver
// came back, the client said that it was finished - and the question was
// never put on the connection. One second and a tenth later the connection
// was closed. The resolver had waited for the question that never came.
//
// The sample of the threads of the extension said where the state that says
// "the connection is open" was delivered: on the same lane as the walk of the
// path of the network. And every new connection makes that walk, and the
// walk goes over every connection the process has open.
//
// The extension opened six connections for every question, and ten thousand
// eight hundred and forty connections in two and a half minutes - seventy
// two of them every second - and seventy three per cent of them went to the
// three resolvers that this machine cannot reach at all.
//
// This file says:
//   - the resolvers that can only be reached through a proxy are not on the
//     road that is asked from here
//   - the road is walked one resolver at a time
//   - the others are asked at the same time only when the first one did not
//     answer
//   - the time until the connection is open is measured
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// ------------------------------------------------- the road that is asked from here

// The resolvers of the policy: the one that answers from here, and the three
// that are asked through the proxy.
let wanted = ["223.5.5.5", "8.8.8.8", "1.1.1.1", "9.9.9.9"]
let road = DNSOverTLS.roadFromHere(wanted)

t("the road of the resolvers that speak tls does not hold a resolver that can only be reached through a proxy",
  !road.contains { $0.address == "8.8.8.8" })
t("the road of the resolvers that speak tls does not hold a resolver that can only be reached through a proxy (the second one)",
  !road.contains { $0.address == "1.1.1.1" })
t("the road of the resolvers that speak tls does not hold a resolver that can only be reached through a proxy (the third one)",
  !road.contains { $0.address == "9.9.9.9" })
t("the road holds the resolver that can be reached from here",
  road.contains { $0.address == "223.5.5.5" })
t("the road holds one resolver of the four that were asked for", road.count == 1)
t("the first resolver of the road is the one that answers in about ten milliseconds",
  road.first?.address == "223.5.5.5")

// The road of the program: the three that are reached from here.
let roadOfProgram = DNSOverTLS.roadFromHere(DNSOverTLS.direct)
t("the road of the program holds three resolvers", roadOfProgram.count == 3)
t("the road of the program holds the resolver of AliDNS",
  roadOfProgram.contains { $0.address == "223.5.5.5" })
t("the road of the program holds the resolver of the other side of AliDNS",
  roadOfProgram.contains { $0.address == "223.6.6.6" })
t("the road of the program holds the resolver of dot.pub",
  roadOfProgram.contains { $0.address == "1.12.12.12" })

// The resolver that is only reachable through the proxy is still known under
// its name: the road through the proxy asks it under that name.
t("the resolver that is asked through the proxy is still known under its name",
  DNSOverTLS.endpoints(for: ["8.8.8.8"]).first?.name == "dns.google")

// ------------------------------------------------- the walk of the road

// The walk is counted here: the asker is given to it, so that the test can
// see how many resolvers a question opens a connection on.
//
// This is the whole of the fault of the round 74: the road was walked all at
// once, and a question of the machine opened six connections.
//
// The walk of the rest of the road happens on more than one lane at the
// same time, so the counting of it is done under a lock: two lanes that
// write the same array at the same time do not write it, they break it.
// That is not a guess: this test was killed by a segmentation fault on the
// 29th of November 2026 (the report of the crash is in the evidence of the
// round 105), in the middle of the append of the second lane.
let walkLock = NSLock()
var asked: [String] = []
func noteAsked(_ address: String) {
    walkLock.lock()
    asked.append(address)
    walkLock.unlock()
}
func theWalk() -> [String] {
    walkLock.lock()
    defer { walkLock.unlock() }
    return asked
}
let answer = Data([0x2A])
let got = DNSOverTLS.askFirst(query: Data([0x01]), endpoints: roadOfProgram,
                               timeout: 1.2, restTimeout: 0.8, untilAllGiveUp: true,
                               askOne: { endpoint, _ in
                                   noteAsked(endpoint.address)
                                   return answer
                               })
t("the question is answered", got != nil)
t("the answer is the answer of the first resolver", got?.endpoint.address == "223.5.5.5")
t("the road is asked one resolver at a time", theWalk().count == 1)
t("the only resolver that was asked is the first one of the road",
  theWalk().count == 1 && theWalk().first == "223.5.5.5")

// The first resolver does not answer: the others are asked, at the same time.
let walkLockAfter = NSLock()
var askedAfter: [String] = []
func noteAskedAfter(_ address: String) {
    walkLockAfter.lock()
    askedAfter.append(address)
    walkLockAfter.unlock()
}
func theWalkAfter() -> [String] {
    walkLockAfter.lock()
    defer { walkLockAfter.unlock() }
    return askedAfter
}
// The wait of the road ends with the first answer, and the other lanes are
// still on their way: the answer of one resolver does not say that the
// others have written their names down yet. So the count is read after a
// bounded wait for the lanes to finish. The wait is bounded, so a lane that
// never comes cannot make this test hang: it makes the count small, and the
// check below says so.
//
// This is the same kind of fault as the crash of the 29th of November 2026,
// one step further on: the road is walked on more than one lane, and the
// test has to wait for the lanes instead of assuming they are done.
func waitForTheWalk(_ wanted: Int, seconds: Double) {
    let until = Date().addingTimeInterval(seconds)
    while theWalkAfter().count < wanted && Date() < until {
        usleep(2000)
    }
}
let gotAfter = DNSOverTLS.askFirst(query: Data([0x01]), endpoints: roadOfProgram,
                                   timeout: 1.2, restTimeout: 0.8, untilAllGiveUp: true,
                                   askOne: { endpoint, _ in
                                       noteAskedAfter(endpoint.address)
                                       if endpoint.address == "1.12.12.12" { return answer }
                                       return nil
                                   })
t("the question is answered by one of the others", gotAfter != nil)
t("the answer is the answer of the resolver that answered",
  gotAfter?.endpoint.address == "1.12.12.12")
t("the first resolver was asked first", theWalkAfter().first == "223.5.5.5")
// the lanes are waited for before the count is read
waitForTheWalk(roadOfProgram.count, seconds: 2.0)
t("every resolver of the road was asked when the first one did not answer",
  theWalkAfter().count == roadOfProgram.count)

// ------------------------------------------------- the shape of the program

let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let sharedDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_SHARED"] ?? "")

func source(_ dir: URL, _ name: String) -> String {
    (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
}

let dnsOverTLSSource = source(sharedDir, "DNSOverTLS.swift")
let dnsProviderSource = source(extensionDir, "DNSProxyProvider.swift")
let gatewayChannelSource = source(appDir, "GatewayDNSChannel.swift")

t("the extension asks the resolvers that can be reached from here",
  dnsProviderSource.contains("DNSOverTLS.roadFromHere("))
t("the app asks the resolvers that can be reached from here",
  gatewayChannelSource.contains("DNSOverTLS.roadFromHere("))
t("the time until the connection is open is measured",
  dnsOverTLSSource.contains("opened.mark("))
t("the number that was called the opening is the time until the connection was open",
  dnsOverTLSSource.contains("opened.never ? -1 : opened.value"))
// An opening that never was is not an opening of no time at all.
//
// It was "0 ms" until the round 75, and a number that says zero when nothing
// happened is a number that lies: it made the whole thing look like a slow
// network, and nobody counted the connections.
t("an opening that never was is counted apart, and not as no time at all",
  dnsOverTLSSource.contains("noteNeverOpened"))
t("the road can tell that a connection never opened",
  dnsOverTLSSource.contains("var never: Bool"))

// The reading of the sources has to prove that it read the file it means.
t("the source that is read is the road of the program",
  dnsOverTLSSource.contains("enum DNSOverTLS"))
t("the source that is read is the dns proxy",
  dnsProviderSource.contains("class DNSProxyProvider"))
t("the source that is read is the channel of the dns of the app",
  gatewayChannelSource.contains("enum GatewayDNSChannel") || gatewayChannelSource.contains("class GatewayDNSChannel"))

print(fails == 0 ? "  all the checks of the road of the tls passed" : "  \(fails) check(s) failed")
if fails > 0 { exit(1) }
