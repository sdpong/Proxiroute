import Foundation
import Darwin

// The helper of the gateway mode, and the descriptors it keeps.
//
// The helper runs for days and it asks the kernel what the machine looks
// like every few seconds - the app asks it, and the answer comes from two
// tools. The file handle of Foundation does not close its descriptor when it
// is let go of, so a pipe that is left alone keeps its two descriptors for
// ever. The helper would run out of descriptors within the hour, and a
// helper that cannot open a file cannot write the rules of the gateway: the
// gateway mode would stop working without saying a word.
//
// This test asks the filter of the machine what it says, a hundred times,
// through the code of the helper itself, and counts the descriptors of this
// program before and after.
//
// The tools of the filter need root to say something, and this test has no
// root: the answer of the tools does not matter here. The pipes of the tools
// are made and closed whatever the tools say.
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

// The number of the descriptors this program has open.
func openDescriptorCount() -> Int {
    let limit = min(getdtablesize(), 4096)
    var count = 0
    for descriptor in 0..<limit {
        if fcntl(descriptor, F_GETFD) != -1 { count += 1 }
    }
    return count
}

// One round first: the first run of anything opens things that stay open,
// and that is not a leak.
_ = GatewayFilter.filterEnabled()
_ = GatewayFilter.forwardingEnabled()

let before = openDescriptorCount()
for _ in 0..<100 {
    _ = GatewayFilter.filterEnabled()
    _ = GatewayFilter.forwardingEnabled()
}
let after = openDescriptorCount()

check("the descriptors of the helper do not grow", after - before <= 2)
print("       the descriptors went from \(before) to \(after)")

// ------------------------------------------------------------------ the rules
//
// The rules of the gateway take the traffic of the clients in by changing the
// port of the traffic and not its address. A filter that changes an address
// leaves the checksum of the transport wrong - the checksum carries the
// address and not the port - and the machine throws the packet away without
// a word, so the packet never reaches the program that should take it in.
//
// The rules are checked here for that one thing, and for the thing that
// comes with it: the traffic that is not the web may not go around the rules
// of the app.

let gateway = GatewayFilter.Rules(interface: "en0",
                                  address: "192.168.1.134",
                                  subnet: "192.168.1.0/24",
                                  redirectPort: 18081,
                                  ownAddresses: ["192.168.1.134", "127.0.0.1"],
                                  proxyAddresses: ["203.0.113.10"])
let gatewayLines = gateway.text.components(separatedBy: .newlines).filter { !$0.isEmpty }

// the rule that begins in a certain way
func line(_ prefix: String) -> String? {
    return gatewayLines.first { $0.hasPrefix(prefix) }
}

// the part of a rule that says where the traffic was going
func before(_ text: String) -> String {
    guard let arrow = text.range(of: " -> ") else { return "" }
    return String(text[text.startIndex..<arrow.lowerBound])
}

// the part of a rule that says where the traffic goes now
func after(_ text: String) -> String {
    guard let arrow = text.range(of: " -> ") else { return "" }
    return String(text[arrow.upperBound...])
}

// the place a part of a rule names
func place(_ text: String) -> String? {
    guard let range = text.range(of: " to ") else { return nil }
    let rest = text[range.upperBound...]
    guard let space = rest.firstIndex(of: " ") else { return String(rest) }
    return String(rest[rest.startIndex..<space])
}

// the place the traffic goes to: the part of the rule behind the arrow names
// it straight away
func destination(_ text: String) -> String? {
    let rest = text.trimmingCharacters(in: .whitespaces)
    guard let space = rest.firstIndex(of: " ") else { return String(rest) }
    return String(rest[rest.startIndex..<space])
}

let web = line("rdr pass on en0 proto tcp from 192.168.1.0/24 to 192.168.1.134 port 443")
check("the traffic of the web is taken in", web != nil)
if let web {
    check("the address of the traffic of the web is not changed",
          destination(after(web)) == "192.168.1.134")
    check("the port of the traffic of the web is changed",
          before(web).contains("port 443") && after(web).contains("port 18081"))
}

let web80 = line("rdr pass on en0 proto tcp from 192.168.1.0/24 to 192.168.1.134 port 80")
check("the traffic of the web without a name is taken in as well", web80 != nil)
if let web80 {
    check("the address of that traffic is not changed either",
          destination(after(web80)) == "192.168.1.134")
}

let dns = line("rdr pass on en0 proto udp from 192.168.1.0/24 to 192.168.1.134 port 53")
check("the dns of the clients is taken in", dns != nil)
if let dns {
    check("the address of the query is not changed", destination(after(dns)) == "192.168.1.134")
}

// The traffic that is not the web is not taken in, and it is not lost
// either.
//
// A rule that changes the address of a packet leaves the checksum of the
// transport wrong, and the machine throws such a packet away without a
// word: such a rule could only lose the traffic, never take it in. It was
// measured on the nineteenth of November - a phone of the network sent a
// hundred and forty syns to twelve places of the internet in eighteen
// seconds, and not one of them was answered.
//
// So the traffic goes out through the translation rule instead: the filter
// fixes the checksum of that one, because it changes the source of the
// packet and not its destination.
check("the traffic of the clients to any place is not redirected",
      !gatewayLines.contains("rdr pass on en0 proto tcp from 192.168.1.0/24 to any -> 192.168.1.134 port 18081"))
check("the datagrams of the clients to any place are not redirected either",
      !gatewayLines.contains("rdr pass on en0 proto udp from 192.168.1.0/24 to any -> 192.168.1.134 port 18081"))
let quic = line("rdr pass on en0 proto udp from 192.168.1.0/24 to ! 192.168.1.0/24 port 443")
check("the datagrams of the web of a client that uses another resolver are taken in", quic != nil)
if let quic {
    check("the datagrams of the web are sent to the app",
          after(quic).hasPrefix("192.168.1.134 port 18081"))
    if let nat = line("nat on en0 from 192.168.1.0/24 to any -> (en0)"),
       let indexQuic = gatewayLines.firstIndex(of: quic),
       let indexNat = gatewayLines.firstIndex(of: nat) {
        check("the datagrams of the web are taken in before the translation rule",
              indexQuic < indexNat)
    }
}
check("the traffic of the clients goes out with the address of this machine",
      gatewayLines.contains("nat on en0 from 192.168.1.0/24 to any -> (en0)"))

// the rule of the dns that names any place is there on purpose: it keeps the
// names of the clients inside, and it says in its own place what it does
check("the dns of the clients that uses another resolver is not let out",
      gatewayLines.contains("rdr pass on en0 proto udp from 192.168.1.0/24 to any port 53 -> 192.168.1.134 port 18081"))

// the traffic of the machine itself is let go of before anything else
check("the traffic of the machine is let go of first",
      gatewayLines.first == "no rdr on en0 from 192.168.1.134 to any")

// the traffic that is meant for a server on this machine is not taken in,
// and it is not taken in a second time either
check("the traffic to the machine is not redirected",
      line("no rdr on en0 to 192.168.1.134") != nil)
if let web, let again = line("no rdr on en0 to 192.168.1.134"),
   let indexWeb = gatewayLines.firstIndex(of: web),
   let indexAgain = gatewayLines.firstIndex(of: again) {
    check("the traffic of the clients is taken in before that rule", indexWeb < indexAgain)
}


// ---------------------------------------------------------------- wi-fi calling
//
// In the gateway mode the Wi-Fi Calling datagrams (UDP 500 and 4500) of the
// one phone are taken into the same gateway data plane as the web. The full
// gateway rules stay in place: the web and the dns of the clients are still
// taken over, and the WFC redirect only names the phone.
let wfcRules = GatewayFilter.Rules(interface: "en0",
                                   address: "192.168.1.134",
                                   subnet: "192.168.1.0/24",
                                   redirectPort: 18081,
                                   ownAddresses: ["192.168.1.134", "127.0.0.1"],
                                   proxyAddresses: ["203.0.113.10"],
                                   wfcClient: "192.168.1.50")
let wfcText = wfcRules.text
check("the WFC redirect of UDP 500 is written for the phone",
      wfcText.contains("rdr pass on en0 proto udp from 192.168.1.50 to ! 192.168.1.0/24 port 500 -> 192.168.1.134 port 18081"))
check("the WFC redirect of UDP 4500 is written for the phone",
      wfcText.contains("rdr pass on en0 proto udp from 192.168.1.50 to ! 192.168.1.0/24 port 4500 -> 192.168.1.134 port 18081"))
check("the WFC redirect of UDP 500 meant for this machine is written for the phone",
      wfcText.contains("rdr pass on en0 proto udp from 192.168.1.50 to 192.168.1.134 port 500 -> 192.168.1.134 port 18081"))
check("the WFC redirect of UDP 4500 meant for this machine is written for the phone",
      wfcText.contains("rdr pass on en0 proto udp from 192.168.1.50 to 192.168.1.134 port 4500 -> 192.168.1.134 port 18081"))
check("the gateway web rules stay in place beside the WFC rules",
      wfcText.contains("port 80") && wfcText.contains("port 443") && wfcText.contains("proto tcp"))
check("the gateway dns rules stay in place beside the WFC rules",
      wfcText.contains("port 53"))
check("the gateway rules still take the whole subnet in",
      wfcText.contains("from 192.168.1.0/24"))
check("the WFC rules do not take UDP 500 of the whole subnet",
      !wfcText.contains("rdr pass on en0 proto udp from 192.168.1.0/24 to ! 192.168.1.0/24 port 500"))
check("the WFC rules do not take UDP 4500 of the whole subnet",
      !wfcText.contains("rdr pass on en0 proto udp from 192.168.1.0/24 to ! 192.168.1.0/24 port 4500"))
check("the WFC rules do not translate the machine itself",
      wfcText.contains("no nat on en0 from 192.168.1.134 to any"))
check("the WFC rules keep the traffic to the machine out of the redirect",
      wfcText.contains("no rdr on en0 to 192.168.1.134"))
check("the WFC rules keep the full gateway wildcard web rule for QUIC",
      wfcText.contains("rdr pass on en0 proto udp from 192.168.1.0/24 to ! 192.168.1.0/24 port 443 -> 192.168.1.134 port 18081"))
check("the WFC rules keep the full gateway wildcard rule for TCP 443",
      wfcText.contains("rdr pass on en0 proto tcp from 192.168.1.0/24 to ! 192.168.1.0/24 port 443 -> 192.168.1.134 port 18081"))
check("the WFC rules do not write the old proxy server port",
      !wfcText.contains("port 18085"))
let wfcRequest = GatewayProtocol.Request.enable(interface: "en0",
                                                redirectPort: 18081,
                                                redirectAddress: "192.168.1.134",
                                                wfcClient: "192.168.1.50")
let wfcRequestData = (try? JSONEncoder().encode(wfcRequest)) ?? Data()
let wfcRequestText = String(decoding: wfcRequestData, as: UTF8.self)
check("the WFC request names the phone and the enable command",
      wfcRequestText.contains("\"wfcClient\":\"192.168.1.50\"") && wfcRequestText.contains("\"command\":\"enable\""))
let wfcRequestDecoded = try? JSONDecoder().decode(GatewayProtocol.Request.self, from: wfcRequestData)
check("the WFC request survives the wire",
      wfcRequestDecoded == wfcRequest && wfcRequestDecoded?.interface == "en0" && wfcRequestDecoded?.redirectPort == 18081)
var wfcAnswer = GatewayProtocol.Response.success()
wfcAnswer.supportsWFC = true
let wfcAnswerDecoded = try? JSONDecoder().decode(GatewayProtocol.Response.self,
                                                 from: (try? JSONEncoder().encode(wfcAnswer)) ?? Data())
check("the WFC capability survives the answer", wfcAnswerDecoded?.supportsWFC == true)
let oldAnswer = try? JSONDecoder().decode(GatewayProtocol.Response.self, from: Data("{\"ok\":true}".utf8))
check("an answer of an older helper has no WFC capability", oldAnswer?.supportsWFC == nil)

// ---------------------------------------------------------------------------
// Did the filter take the rules, or did it refuse them?
//
// pfctl returns 1 when it refuses a file of rules, and says the reason on the
// error output. Before, only the words were looked at, and a reason that was
// not one of the four words was not a refusal at all: the helper then said
// that the gateway was on while the filter had refused the rules.
//
// The reasons are the ones pfctl really says. The reason of a rule that
// cannot be read is said in small letters.
// ---------------------------------------------------------------------------

check("a filter that says the rules were not loaded is a refusal",
      ToolRunner.Answer(status: 0, text: "pf rules not loaded").wasRefused)

check("a rule that cannot be read is a refusal",
      ToolRunner.Answer(status: 0, text: "/var/run/x.pf:2: syntax error").wasRefused)

check("a filter that cannot be read is a refusal",
      ToolRunner.Answer(status: 0, text: "pfctl: /dev/pf: Permission denied").wasRefused)

check("a tool that was not allowed to do it is a refusal",
      ToolRunner.Answer(status: 0, text: "pfctl: Operation not permitted").wasRefused)

check("a tool that returned an error is a refusal, whatever it said",
      ToolRunner.Answer(status: 1, text: "Rules must be in order: options, normalization, queueing, translation, filtering").wasRefused)

check("a tool that said nothing and failed is a refusal",
      ToolRunner.Answer(status: 1, text: "").wasRefused)

check("a tool that did its work is not a refusal",
      !ToolRunner.Answer(status: 0, text: "rdr pass on en0 proto udp from 192.168.1.0/24 to any port 53 -> 192.168.1.134 port 18081").wasRefused)

if fails > 0 {
    print("\(fails) check(s) failed")
    exit(1)
}
print("all checks passed")
