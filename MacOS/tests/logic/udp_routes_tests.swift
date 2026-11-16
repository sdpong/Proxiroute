import Foundation

// The table of the udp routes: which socket asked for which destination.
//
// The relay answers with the address of the destination and with nothing else,
// so the answer of a destination cannot be given to one socket: it goes to
// every socket that asked for that destination, and each of them keeps the
// answer that is its own.
//
// The table used to keep one socket per destination, and the second socket
// that asked for the same destination took the place of the first one. The
// first one never heard anything again.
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

// A destination of the test.
struct Target: Hashable {
    let host: String
    let port: UInt16
}

let nameserver: Target = Target(host: "1.1.1.1", port: 53)
let other: Target = Target(host: "8.8.8.8", port: 53)

// ---------------------------------------------------------------------------
// One socket asks: the answer goes to it.
// ---------------------------------------------------------------------------

var table = UDPRouteTable<Target, Int>()
table.ask(1, for: nameserver)
check("the socket that asked is the one that gets the answer",
      table.clients(for: nameserver) == [1])

// ---------------------------------------------------------------------------
// Two sockets ask for the same destination: both of them get the answer.
//
// This is the heart of the thing. The old table kept one socket per
// destination, so the second ask took the place of the first one and the
// first socket waited for ever.
// ---------------------------------------------------------------------------

table.ask(2, for: nameserver)
check("two sockets that asked for the same destination both get the answer",
      table.clients(for: nameserver) == [1, 2])
check("a destination nobody asked for has no socket",
      table.clients(for: other).isEmpty)

// ---------------------------------------------------------------------------
// The order of the asks is kept: the socket that asked first is the first
// one, and the answer goes to the sockets in the order they asked.
// ---------------------------------------------------------------------------

var ordered = UDPRouteTable<Target, Int>()
ordered.ask(7, for: nameserver)
ordered.ask(3, for: nameserver)
check("the order of the asks is kept", ordered.clients(for: nameserver) == [7, 3])

// ---------------------------------------------------------------------------
// A socket that asks again is not put in the list twice.
// ---------------------------------------------------------------------------

table.ask(2, for: nameserver)
check("a socket that asks again is not in the list twice",
      table.clients(for: nameserver) == [1, 2])

// ---------------------------------------------------------------------------
// A socket that asks for a second place is in both lists.
// ---------------------------------------------------------------------------

table.ask(1, for: other)
check("a socket that asked for a second place is in both lists",
      table.clients(for: nameserver) == [1, 2] && table.clients(for: other) == [1])

// ---------------------------------------------------------------------------
// A socket that is gone is taken off every place it asked for.
// ---------------------------------------------------------------------------

table.remove(1)
check("the socket that is gone is not in the list of its first place",
      table.clients(for: nameserver) == [2])
check("the socket that is gone is not in the list of its second place",
      table.clients(for: other).isEmpty)
check("the place of a socket that was the last one of it is gone too",
      table.count == 1)

// ---------------------------------------------------------------------------
// The table can be emptied.
// ---------------------------------------------------------------------------

table.removeAll()
check("the table can be emptied", table.clients(for: nameserver).isEmpty && table.count == 0)

// ---------------------------------------------------------------------------
// The table does not grow for ever.
//
// A program that talks to a thousand places through one association would
// otherwise make the table grow for as long as the program runs.
// ---------------------------------------------------------------------------

var big = UDPRouteTable<Target, Int>()
let limit = UDPRouteTable<Target, Int>.limit
let many = (0..<(limit + 20)).map { Target(host: "host\($0).example", port: 443) }
for (index, target) in many.enumerated() {
    big.ask(index, for: target)
}
check("the table keeps at most its limit of places", big.count == limit)
check("the oldest place is the one that goes", big.clients(for: many[0]).isEmpty)
check("the newest place is still there", big.clients(for: many[many.count - 1]) == [many.count - 1])

// ---------------------------------------------------------------------------
// The wiring: the answer really goes to the sockets, and not to one of them.
//
// A table that is right but is not the one the extension uses is worth
// nothing, so the lines of the extension are looked at here.
// ---------------------------------------------------------------------------

func callsIt(_ source: String, _ call: String) -> Bool {
    for line in source.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        if trimmed.contains(call) { return true }
    }
    return false
}

let extensionSources = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? ""
let providerSource = (try? String(contentsOfFile: extensionSources + "/AppProxyProvider.swift",
                                   encoding: .utf8)) ?? ""

check("the socket that asks is put into the table",
      callsIt(providerSource, "association.routes.ask(ObjectIdentifier(client.flow)"))
check("the answer is given to the sockets that asked for that destination",
      callsIt(providerSource, "self.udpSockets(forHost: destHost, port: destPort, in: association)"))
check("the sockets are taken off the table when they are gone",
      callsIt(providerSource, "association.routes.remove(ObjectIdentifier(client.flow))"))
check("the old table that kept one socket per destination is gone",
      !callsIt(providerSource, "association.routes[UDPAssociation.HostPort("))
check("the old lookup of one socket is gone",
      !callsIt(providerSource, "self.udpClient(forHost: destHost, port: destPort, in: association)"))

if fails == 0 {
    print("udp routes tests: ALL PASS")
} else {
    print("udp routes tests: \(fails) FAILED")
    exit(1)
}
