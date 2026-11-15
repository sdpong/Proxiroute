import Foundation

// The rows of the table of the connections.
//
// The flows that are the same are one row.
//
// A program that opens three connections to one place has three flows, and
// the list showed three lines that said the same thing. The flows that go
// the same way are one row now, and the row says how many of them there
// are.
//
// The gateway mode has its own rows already - the data plane groups the
// flows it made, and it knows the members of every row - and this is for the
// traffic of this machine and for the clients of the proxy server, which
// the extension and the server report.
//
// The bytes of the row are the bytes of the flows under it, the age is the
// age of the oldest of them, and the idle is the time since the newest of
// them was heard from.
enum LiveFlowRows {

    // What makes two flows the same.
    //
    // The same program, the same way, to the same place: that is one thing,
    // however many connections it takes.
    struct Key: Hashable {
        // where the flow comes from: "machine", "client" or "gateway"
        let origin: String
        // the program, or the terminal of the network
        let process: String
        // "TCP" or "UDP"
        let protocolName: String
        let destination: String
        let port: Int
        let proxy: String

        // The key as one text, for the id of the row.
        var text: String {
            return "\(origin)|\(process)|\(protocolName)|\(destination)|\(port)|\(proxy)"
        }
    }

    // A flow of the table, as the list has it.
    struct Flow {
        // the id of the flow in the place it comes from
        let originId: UInt64
        let key: Key
        let bytesUp: Int64
        let bytesDown: Int64
        // how long the flow has been open
        let age: TimeInterval
        // how long the flow has been quiet
        let idle: TimeInterval
    }

    // A row of the table.
    struct Row {
        // the id of the row in the table
        let id: UInt64
        let key: Key
        // the bytes of the flows under the row
        var bytesUp: Int64
        var bytesDown: Int64
        // how long the oldest flow of the row has been open
        var age: TimeInterval
        // how long the row has been quiet
        var idle: TimeInterval
        // how many flows the row stands for
        var connections: Int
        // the ids of the flows under the row, in the place they come from
        var members: [UInt64]
    }

    // The rows of the table.
    //
    // The rows come in the order the flows came in, so that the newest
    // traffic is on top: the lists of the extension, of the server and of
    // the data plane are all sorted that way already.
    static func rows(of flows: [Flow]) -> [Row] {
        var order: [Key] = []
        var rows: [Key: Row] = [:]
        for flow in flows {
            if var row = rows[flow.key] {
                // the row stands for one flow more
                row.bytesUp += flow.bytesUp
                row.bytesDown += flow.bytesDown
                row.connections += 1
                row.members.append(flow.originId)
                if flow.age > row.age { row.age = flow.age }
                if flow.idle < row.idle { row.idle = flow.idle }
                rows[flow.key] = row
            } else {
                order.append(flow.key)
                rows[flow.key] = Row(id: tableId(for: flow.key), key: flow.key,
                                      bytesUp: flow.bytesUp, bytesDown: flow.bytesDown,
                                      age: flow.age, idle: flow.idle,
                                      connections: 1, members: [flow.originId])
            }
        }
        return order.compactMap { rows[$0] }
    }

    // The id of a row in the table.
    //
    // The id is made of the key of the row and not of the ids of the flows:
    // the flows under a row come and go, and the row keeps its place in the
    // table while they do. Two different keys get two different ids.
    static func tableId(for key: Key) -> UInt64 {
        // the hash of fnv-1a: the same text always gives the same number,
        // and the numbers are spread out
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        // Every kind of flow gets a range of its own, so that a row is
        // never the flow of another kind that has the same number.
        //
        // The traffic of this machine keeps the range it always had - the
        // numbers of the extension - so that the rows of the terminals of
        // the network are still above it in the table.
        let marker: UInt64
        switch key.origin {
        case "client": marker = 0x8000_0000_0000_0000
        case "gateway": marker = 0x4000_0000_0000_0000
        default: marker = 0
        }
        return marker | (hash & 0x1FFF_FFFF_FFFF_FFFF)
    }
}
