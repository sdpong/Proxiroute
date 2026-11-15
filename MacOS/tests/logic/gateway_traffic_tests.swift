import Foundation
import Darwin

// The traffic of the terminals of the network, as the window shows it.
//
// The gateway mode carries the traffic of the terminals of the network in
// this program, and the window shows it per source: every terminal has a line
// of its own, and the terminals are told apart by their address.
//
// The test opens a real connection through the data plane: the plane is
// asked where the connection was going (the answer is given by a test
// answerer), it takes the connection in, it looks at the first message of
// the client, and it carries the bytes to a place that is really there.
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

// the lines are written as they come: the test waits for the flow of the
// terminal, and a line that is kept in a buffer is a line that is not there
// when it is needed
setvbuf(stdout, nil, _IONBF, 0)

// ---------------------------------------------------------------- a place that is really there

// a server that says hello and keeps the connection open
let server = socket(AF_INET, SOCK_STREAM, 0)
var reuse: Int32 = 1
setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
var serverAddress = sockaddr_in()
serverAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
serverAddress.sin_family = sa_family_t(AF_INET)
serverAddress.sin_port = UInt16(0).bigEndian
serverAddress.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
let bound = withUnsafePointer(to: &serverAddress) { pointer -> Int32 in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
        bind(server, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
}
check(bound == 0, "the test server is bound")
listen(server, 8)
var serverPortNumber: UInt16 = 0
var serverAddressLength = socklen_t(MemoryLayout<sockaddr_in>.size)
withUnsafeMutablePointer(to: &serverAddress) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
        _ = getsockname(server, generic, &serverAddressLength)
    }
}
serverPortNumber = UInt16(bigEndian: serverAddress.sin_port)
check(serverPortNumber != 0, "the test server has a port")

// the server answers in a thread of its own
let serverThread = Thread {
    let client = accept(server, nil, nil)
    guard client >= 0 else { return }
    var buffer = [UInt8](repeating: 0, count: 4096)
    let count = recv(client, &buffer, buffer.count, 0)
    if count > 0 {
        _ = send(client, buffer, count, 0)
    }
    // the connection is kept open for a while, so that the flow of the
    // terminal can be seen in the window while it is there
    Thread.sleep(forTimeInterval: 3)
    Darwin.close(client)
}
serverThread.stackSize = 256 * 1024
serverThread.start()

// ---------------------------------------------------------------- the plane

let plane = GatewayDataPlane()
plane.lookupHandler = { _, _, _, _, _ in
    var answer = GatewayProtocol.Response.success()
    answer.originalAddress = "127.0.0.1"
    answer.originalPort = Int(serverPortNumber)
    return answer
}
// no rule names anything: the traffic goes straight out
plane.update(rules: [], proxies: [], chains: [:], options: GatewayRouting.Options())

let planePort = 18099
switch plane.start(port: planePort, address: "127.0.0.1") {
case .success:
    print("  ok   the plane is listening")
case .failure(let failure):
    check(false, "the plane is listening: \(failure.reason)")
    exit(1)
}

// ---------------------------------------------------------------- a terminal of the network

// the terminal connects and says which place it wants
let terminal = socket(AF_INET, SOCK_STREAM, 0)
var terminalAddress = sockaddr_in()
terminalAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
terminalAddress.sin_family = sa_family_t(AF_INET)
terminalAddress.sin_port = UInt16(planePort).bigEndian
terminalAddress.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
let connected = withUnsafePointer(to: &terminalAddress) { pointer -> Int32 in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
        connect(terminal, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
}
check(connected == 0, "the terminal is connected")

let request = "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
_ = request.withCString { pointer in
    send(terminal, pointer, strlen(pointer), 0)
}

// the flow of the terminal shows up in the window
var snapshot = plane.trafficSnapshot()
var waited = 0
while snapshot.flows.isEmpty && waited < 40 {
    Thread.sleep(forTimeInterval: 0.1)
    waited += 1
    snapshot = plane.trafficSnapshot()
}
check(!snapshot.flows.isEmpty, "the flow of the terminal shows up")

if let flow = snapshot.flows.first {
    check(flow.client == "127.0.0.1", "the flow carries the address of the terminal")
    check(flow.protocolName == "TCP", "the flow says which protocol it is")
    check(flow.proxy == "Direct", "the flow says which proxy it went through")
    check(flow.destination == "127.0.0.1", "the flow says where it was going")
    check(flow.port == Int(serverPortNumber), "the flow says the port it was going to")
    check(flow.bytesUp > 0, "the flow counts the bytes that went up")
    check(flow.bytesDown > 0, "the flow counts the bytes that came down")
    check(flow.startedAt <= Date(), "the flow knows when it started")
}

// the total of the terminal is the traffic of the flow
check(!snapshot.totals.isEmpty, "the total of the terminal shows up")
if let total = snapshot.totals.first {
    check(total.client == "127.0.0.1", "the total carries the address of the terminal")
    check(total.proxy == "Direct", "the total says which proxy it went through")
    check(total.connections == 1, "the total counts the connections")
    check(total.bytesUp > 0, "the total counts the bytes that went up")
    check(total.bytesDown > 0, "the total counts the bytes that came down")
}

// two terminals are told apart by their address
var second = socket(AF_INET, SOCK_STREAM, 0)
withUnsafePointer(to: &terminalAddress) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
        _ = connect(second, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
}
_ = request.withCString { pointer in
    send(second, pointer, strlen(pointer), 0)
}
waited = 0
while plane.trafficSnapshot().flows.count < 2 && waited < 40 {
    Thread.sleep(forTimeInterval: 0.1)
    waited += 1
}
let withTwo = plane.trafficSnapshot()
check(withTwo.flows.count == 2, "two connections are two flows")

// the window shows the flows that are the same as one row
//
// Two connections of one terminal to one place are the same thing, and the
// list of the window shows them as one line that says how many they are.
let rows = plane.flowRows()
check(rows.count == 1, "two connections of a terminal are one row")
if let row = rows.first {
    check(row.connections == 2, "the row says how many connections it stands for")
    check(row.members.count == 2, "the row keeps the flows under it")
    check(row.client == "127.0.0.1", "the row carries the address of the terminal")
    check(row.proxy == "Direct", "the row says which proxy it went through")
    check(row.bytesUp > 0, "the row counts the bytes that went up")
}

// the row of the terminal can be ended from the window: the whole row is
// closed, and not only one of the lines under it
if let row = rows.first {
    for member in row.members {
        plane.terminate(flow: member)
    }
}

// the flow of a terminal can be ended from the window
if let flow = withTwo.flows.first {
    plane.terminate(flow: flow.id)
}
waited = 0
while plane.trafficSnapshot().flows.count >= 2 && waited < 40 {
    Thread.sleep(forTimeInterval: 0.1)
    waited += 1
}
check(plane.trafficSnapshot().flows.count < 2, "the flow of a terminal can be ended")

// when the connection is over, what it carried goes into the total
Darwin.close(terminal)
Darwin.close(second)
waited = 0
while plane.trafficSnapshot().flows.isEmpty == false && waited < 40 {
    Thread.sleep(forTimeInterval: 0.1)
    waited += 1
}
let closed = plane.trafficSnapshot()
check(closed.flows.isEmpty, "the flows of the terminals are gone when they are over")
check(!closed.totals.isEmpty, "the totals keep what the terminals carried")
if let total = closed.totals.first {
    check(total.bytesUp > 0, "the total keeps the bytes that went up")
    check(total.bytesDown > 0, "the total keeps the bytes that came down")
}

plane.stop()
Darwin.close(server)

print(fails == 0 ? "gateway traffic tests: ALL PASS" : "gateway traffic tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
