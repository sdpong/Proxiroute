import Foundation

// The rows of the table of the connections.
//
// The flows that are the same are one row. A program that opens three
// connections to one place has three flows, and the list showed three lines
// that said the same thing.
//
// Compiled as main.swift by run.sh.

var fails = 0
func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        fails += 1
        print("  FAIL \(what)")
    }
}

setvbuf(stdout, nil, _IONBF, 0)
print("live flow row tests:")

// ---------------------------------------------------------------- a flow

// a flow of the table
func flow(_ id: UInt64, origin: String = "machine", process: String = "Browser Helper",
          protocolName: String = "TCP", destination: String = "wsdexpri.okx.com",
          port: Int = 443, proxy: String = "SOCKS5 127.0.0.1:9991",
          up: Int64 = 100, down: Int64 = 200,
          age: TimeInterval = 10, idle: TimeInterval = 3) -> LiveFlowRows.Flow {
    return LiveFlowRows.Flow(originId: id,
                             key: LiveFlowRows.Key(origin: origin, process: process,
                                                  protocolName: protocolName,
                                                  destination: destination, port: port, proxy: proxy),
                             bytesUp: up, bytesDown: down, age: age, idle: idle)
}

// ---------------------------------------------------------------- the same flow

print("the flows that are the same are one row:")

// three connections of one program to one place
let rows = LiveFlowRows.rows(of: [flow(1), flow(2), flow(3)])
check(rows.count == 1, "three connections of a program are one row")
if let row = rows.first {
    check(row.connections == 3, "the row says how many connections it stands for")
    check(row.members == [1, 2, 3], "the row keeps the flows under it")
    check(row.bytesUp == 300, "the row counts the bytes that went up")
    check(row.bytesDown == 600, "the row counts the bytes that came down")
    check(row.key.destination == "wsdexpri.okx.com", "the row says where the traffic was going")
    check(row.key.port == 443, "the row says the port the traffic was going to")
    check(row.key.proxy == "SOCKS5 127.0.0.1:9991", "the row says which way the traffic went")
}

// the age of the row is the age of the oldest of them, the idle the time
// since the newest was heard from
let aged = LiveFlowRows.rows(of: [flow(1, age: 30, idle: 5), flow(2, age: 10, idle: 1),
                                   flow(3, age: 20, idle: 9)])
if let row = aged.first {
    check(row.age == 30, "the row is as old as the oldest flow under it")
    check(row.idle == 1, "the row was quiet as long as the newest flow under it")
}

// the flows that are not the same are rows of their own
let apart = LiveFlowRows.rows(of: [
    flow(1),
    flow(2, process: "Tabbit Browser Helper"),
    flow(3, destination: "api.x.com"),
    flow(4, port: 80),
    flow(5, proxy: "Direct"),
    flow(6, protocolName: "UDP")
])
check(apart.count == 6, "the flows that went different ways are rows of their own")

// the traffic of this machine and the traffic of a client of the network are
// never one row, even when everything else is the same
let twoPlaces = LiveFlowRows.rows(of: [flow(1, origin: "machine"), flow(2, origin: "client")])
check(twoPlaces.count == 2, "the traffic of two places is two rows")

// ---------------------------------------------------------------- the id of a row

print("the row keeps its place in the table:")

let key = LiveFlowRows.Key(origin: "machine", process: "Browser Helper", protocolName: "TCP",
                            destination: "wsdexpri.okx.com", port: 443, proxy: "SOCKS5")
let same = LiveFlowRows.Key(origin: "machine", process: "Browser Helper", protocolName: "TCP",
                             destination: "wsdexpri.okx.com", port: 443, proxy: "SOCKS5")
let other = LiveFlowRows.Key(origin: "machine", process: "Browser Helper", protocolName: "TCP",
                             destination: "wsdexpri.okx.com", port: 443, proxy: "Direct")
check(LiveFlowRows.tableId(for: key) == LiveFlowRows.tableId(for: same),
      "the same key always gets the same id")
check(LiveFlowRows.tableId(for: key) != LiveFlowRows.tableId(for: other),
      "two different keys get two different ids")

// the traffic of the clients of the network keeps its own range, and the
// traffic of this machine stays below the terminals of the gateway
let clientId = LiveFlowRows.tableId(for: LiveFlowRows.Key(origin: "client", process: "192.168.1.9",
                                                            protocolName: "TCP", destination: "api.x.com",
                                                            port: 443, proxy: "Direct"))
let machineId = LiveFlowRows.tableId(for: LiveFlowRows.Key(origin: "machine", process: "Browser Helper",
                                                            protocolName: "TCP", destination: "api.x.com",
                                                            port: 443, proxy: "Direct"))
let gatewayId = LiveFlowRows.tableId(for: LiveFlowRows.Key(origin: "gateway", process: "192.168.254.247",
                                                            protocolName: "UDP", destination: "192.168.254.254",
                                                            port: 53, proxy: "DNS"))
check(clientId & 0x8000_0000_0000_0000 == 0x8000_0000_0000_0000,
      "the rows of the clients of the network are in the range of their own")
check(gatewayId & 0x4000_0000_0000_0000 == 0x4000_0000_0000_0000,
      "the rows of the terminals of the gateway are in the range of their own")
check(machineId < gatewayId, "the rows of this machine stay below the rows of the terminals")

// ---------------------------------------------------------------- the order

print("the rows come in the order of the flows:")

// the list of the extension and of the server is sorted the newest first, and
// the rows keep that order
let ordered = LiveFlowRows.rows(of: [flow(9, destination: "a.com"),
                                     flow(4, destination: "b.com"),
                                     flow(7, destination: "a.com"),
                                     flow(2, destination: "c.com")])
check(ordered.count == 3, "the rows are the kinds of traffic there are")
check(ordered.first?.members == [9, 7], "the newest flow comes first")
check(ordered.last?.members == [2], "the oldest flow comes last")

print(fails == 0 ? "live flow row tests: ALL PASS" : "live flow row tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
