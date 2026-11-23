// DNSStatusLine: the line the extension writes about the DNS proxy, and the way
// the app reads it back. Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// what the extension writes
let line = DNSStatusWriter.make(running: true,
                              road: true,
                              queries: 12,
                              answers: 11,
                              names: 7,
                              lastName: "api.dia.es",
                              lastAddresses: "0.0.0.56")
t("the line starts with the tag", line.hasPrefix("DNSStatus "))
t("the line says it is running", line.contains("running"))
t("the line says that the road is there", line.contains("road light"))

// what the app reads back
guard let status = DNSStatus.parse(line) else {
    t("the line is read back", false)
    exit(1)
}
t("the line is read back", true)
t("the state comes back", status.running)
t("the state of the road comes back", status.roadOpen)
t("the number of queries comes back", status.queries == 12)
t("the number of answers comes back", status.answers == 11)
t("the number of names comes back", status.names == 7)
t("the last name comes back", status.lastName == "api.dia.es")
t("the last addresses come back", status.lastAddresses == "0.0.0.56")

// a provider that has not answered anything yet
let empty = DNSStatusWriter.make(running: true,
                               road: false,
                               queries: 0,
                               answers: 0,
                               names: 0,
                               lastName: "",
                               lastAddresses: "")
guard let emptyStatus = DNSStatus.parse(empty) else {
    t("an empty status is read back", false)
    exit(1)
}
t("an empty status is read back", true)
t("an empty status has no name", emptyStatus.lastName.isEmpty)
t("an empty status has no addresses", emptyStatus.lastAddresses.isEmpty)
t("a road that did not answer is dark", emptyStatus.roadOpen == false)

// a provider that stopped
let stopped = DNSStatusWriter.make(running: false,
                                 road: false,
                                 queries: 3,
                                 answers: 2,
                                 names: 1,
                                 lastName: "api.dia.es",
                                 lastAddresses: "0.0.0.56")
guard let stoppedStatus = DNSStatus.parse(stopped) else {
    t("a stopped status is read back", false)
    exit(1)
}
t("a stopped status is read back", true)
t("a stopped status says so", stoppedStatus.running == false)

// an ipv6 answer has colons in it, the line must survive it
let six = DNSStatusWriter.make(running: true,
                              road: true,
                              queries: 1,
                              answers: 1,
                              names: 1,
                              lastName: "api.dia.es",
                              lastAddresses: "fd00:696e::ffff:0:38")
guard let sixStatus = DNSStatus.parse(six) else {
    t("an ipv6 answer is read back", false)
    exit(1)
}
t("an ipv6 answer is read back", sixStatus.lastAddresses == "fd00:696e::ffff:0:38")

// a line that is not a status line is not read as one
t("another line is not a status", DNSStatus.parse("Connection TCP Dia -> 0.0.0.56:443 via SOCKS5 127.0.0.1:9991 (rule 16)") == nil)
t("an empty line is not a status", DNSStatus.parse("") == nil)

// the newest status out of a list of log lines
let lines = [
    ExtensionLogReader.Line(date: Date(), text: "DNSStatus running road dark queries 1 answers 1 names 1 last a.test -> 1.1.1.1", connection: nil, flowEvent: nil, proxyTotals: nil, level: "INFO"),
    ExtensionLogReader.Line(date: Date(), text: "DNSStatus running road light queries 9 answers 8 names 4 last b.test -> 2.2.2.2", connection: nil, flowEvent: nil, proxyTotals: nil, level: "INFO")
]
guard let newest = DNSStatus.newest(in: lines) else {
    t("the newest status is found", false)
    exit(1)
}
t("the newest status is found", newest.queries == 9 && newest.lastName == "b.test")
t("the newest status says that the road is there", newest.roadOpen)
t("a list without a status gives nothing", DNSStatus.newest(in: []) == nil)

// The line that says that the road of the extension opened.
//
// It is the line the app watches while it tries the way out of the machine:
// the machine is in the dark while the entry of the dns proxy is on and that
// road is not there, and the try does not have to sit out the whole of its
// interval when the road opens.
guard let roadLight = ExtensionLogReader.parseRoad("DNS road: light") else {
    t("the road that is there is read", false)
    exit(1)
}
t("the road that is there is read", roadLight.open)
guard let roadDark = ExtensionLogReader.parseRoad("DNS road: dark") else {
    t("the road that is not there is read", false)
    exit(1)
}
t("the road that is not there is read", roadDark.open == false)
t("another line is not a road", ExtensionLogReader.parseRoad("DNS: the road of the resolvers that speak tls is still closed") == nil)
t("an empty line is not a road", ExtensionLogReader.parseRoad("") == nil)

// and the line is read out of a line of the log
//
// The lines of the log come in the shape the tool writes them in, and the
// road is read out of the text of the line.
func logLine(_ text: String) -> ExtensionLogReader.Line? {
    let raw = "2026-11-23 16:15:47.114 Df com.sdpong.proxiroute.extension[64317:6e4fe]"
        + " [com.sdpong.proxiroute.extension:provider] \(text)"
    return ExtensionLogReader.parseCompact(raw)
}
guard let roadLine = logLine("DNS road: light") else {
    t("a line of the log is read", false)
    exit(1)
}
t("a line of the log is read", true)
t("the road of a line of the log is read", roadLine.roadEvent?.open == true)
guard let darkLine = logLine("DNS road: dark") else {
    t("the road of the first line of the log is read", false)
    exit(1)
}
t("the road of the first line of the log is read", darkLine.roadEvent?.open == false)
t("a line of the log that says nothing about the road has no road",
  logLine("DNS: the road of the resolvers that speak tls is still closed")?.roadEvent == nil)

print(fails == 0 ? "dns status tests: ALL PASS" : "dns status tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
