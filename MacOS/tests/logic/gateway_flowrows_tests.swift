import Foundation

// The rows of the table of the terminals of the network.
//
// The flows that are the same are one row. A phone that asks a resolver for a
// name asks with a new port every time, and every one of those questions is a
// flow of its own: the list of the window showed a line for every one of
// them, and the list of a busy terminal was a wall of the same line.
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
print("gateway flow row tests:")

// ---------------------------------------------------------------- a flow

// a flow of a terminal
func flow(_ id: UInt64, client: String = "192.168.254.247",
          protocolName: String = "UDP", destination: String = "192.168.254.205",
          port: Int = 53, proxy: String = "DNS",
          up: Int64 = 0, down: Int64 = 0,
          started: TimeInterval = 0, last: TimeInterval = 0) -> GatewayDataPlane.GatewayFlow {
    let now = Date()
    return GatewayDataPlane.GatewayFlow(id: id, client: client,
                                       protocolName: protocolName,
                                       destination: destination, port: port, proxy: proxy,
                                       bytesUp: up, bytesDown: down,
                                       startedAt: now.addingTimeInterval(started),
                                       lastActivity: now.addingTimeInterval(last))
}

// ---------------------------------------------------------------- the same flow

print("the flows that are the same are one row:")

// thirty questions of one terminal for one resolver: the pile of lines the
// window used to show
var pile: [GatewayDataPlane.GatewayFlow] = []
var expectedUp: Int64 = 0
var expectedDown: Int64 = 0
var oldest = Date.distantFuture
var newest = Date.distantPast
for index in 1...30 {
    let one = flow(UInt64(index), up: Int64(index), down: Int64(index * 2),
                   started: TimeInterval(-index), last: TimeInterval(index))
    pile.append(one)
    expectedUp += Int64(index)
    expectedDown += Int64(index * 2)
    if one.startedAt < oldest { oldest = one.startedAt }
    if one.lastActivity > newest { newest = one.lastActivity }
}
let rows = GatewayDataPlane.rows(of: pile)
check(rows.count == 1, "thirty questions of a terminal are one row")
if let row = rows.first {
    check(row.connections == 30, "the row says how many questions it stands for")
    check(row.members.count == 30, "the row keeps the flows under it")
    check(row.bytesUp == expectedUp, "the row counts the bytes that went up")
    check(row.bytesDown == expectedDown, "the row counts the bytes that came down")
    check(row.client == "192.168.254.247", "the row carries the address of the terminal")
    check(row.protocolName == "UDP", "the row says which protocol it is")
    check(row.destination == "192.168.254.205", "the row says where the traffic was going")
    check(row.port == 53, "the row says the port the traffic was going to")
    check(row.proxy == "DNS", "the row says which way the traffic went")
    // the oldest question started the row, the newest was heard from last
    check(abs(row.startedAt.timeIntervalSince(oldest)) < 0.001,
          "the row starts when the oldest question started")
    check(abs(row.lastActivity.timeIntervalSince(newest)) < 0.001,
          "the row was heard from when the newest question was")
}

// the questions of a terminal that go to different places are different rows
let apart: [GatewayDataPlane.GatewayFlowRow] = GatewayDataPlane.rows(of: [
    flow(1),
    flow(2, destination: "192.168.254.1"),
    flow(3, port: 5353),
    flow(4, proxy: "Direct"),
    flow(5, protocolName: "TCP")
])
check(apart.count == 5, "the questions that went different ways are different rows")

// two terminals are told apart by their address
let twoTerminals: [GatewayDataPlane.GatewayFlowRow] = GatewayDataPlane.rows(of: [
    flow(1),
    flow(2, client: "192.168.254.248")
])
check(twoTerminals.count == 2, "two terminals have a row of their own")

// ---------------------------------------------------------------- the id of a row

print("the row keeps its place in the table:")

let key = GatewayDataPlane.GatewayFlowKey(client: "192.168.254.247", protocolName: "UDP",
                                          destination: "192.168.254.205", port: 53, proxy: "DNS")
let same = GatewayDataPlane.GatewayFlowKey(client: "192.168.254.247", protocolName: "UDP",
                                            destination: "192.168.254.205", port: 53, proxy: "DNS")
let other = GatewayDataPlane.GatewayFlowKey(client: "192.168.254.247", protocolName: "UDP",
                                            destination: "192.168.254.205", port: 53, proxy: "Direct")
check(GatewayDataPlane.GatewayFlowRow.id(for: key) == GatewayDataPlane.GatewayFlowRow.id(for: same),
      "the same key always gets the same id")
check(GatewayDataPlane.GatewayFlowRow.id(for: key) != GatewayDataPlane.GatewayFlowRow.id(for: other),
      "two different keys get two different ids")
check(GatewayDataPlane.GatewayFlowRow.id(for: key) != 0, "the id of a row is not nothing")

// the ids of many rows do not tread on one another: a terminal that talks to
// many places has a row for every one of them
var manyIds: Set<UInt64> = Set()
for index in 0..<500 {
    let other = GatewayDataPlane.GatewayFlowKey(client: "192.168.254.247", protocolName: "UDP",
                                                destination: "192.168.254.205", port: 53,
                                                proxy: "DNS-\(index)")
    manyIds.insert(GatewayDataPlane.GatewayFlowRow.id(for: other))
}
check(manyIds.count == 500, "five hundred rows have five hundred ids")

// the id of a row is not the id of a flow of the window: the flows are
// counted from one, and the rows are made of the key
check(GatewayDataPlane.GatewayFlowRow.id(for: key) & 0x3FFF_FFFF_FFFF_FFFF != 0,
      "the id of a row is in the range of the rows")

// ---------------------------------------------------------------- the order

print("the rows come in the order of the flows:")

let ordered: [GatewayDataPlane.GatewayFlowRow] = GatewayDataPlane.rows(of: [
    flow(1),
    flow(2, client: "192.168.254.248"),
    flow(3)
])
check(ordered.count == 2, "two rows for two kinds of traffic")
check(ordered.first?.client == "192.168.254.247", "the row of the first flow comes first")

// a row that stands for one flow is one flow
let single: [GatewayDataPlane.GatewayFlowRow] = GatewayDataPlane.rows(of: [flow(9)])
check(single.count == 1 && single.first?.connections == 1, "one flow is one row")

print(fails == 0 ? "gateway flow row tests: ALL PASS" : "gateway flow row tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
