import Foundation

// The table that says which socket asked for which destination.
//
// The relay answers with the address of the destination and with nothing
// else: the header of the answer says where the datagram was going, and not
// which socket it came from. Two sockets of the same program that ask the
// same destination therefore get answers that cannot be told apart.
//
// The table keeps every socket that asked for a destination, and the answer
// goes to all of them. Each of them looks at the answer and keeps the one
// that is its own: a dns answer carries the id of the question, a quic
// packet carries the id of the connection, and a program that asked for
// nothing gets nothing.
//
// The table used to keep one socket per destination. The second socket that
// asked for the same destination took the place of the first one, and the
// first one never got its answer again - it waited for ever, and the program
// that owned it asked again and again. A program that opens a socket per
// question is common, and every one of its sockets after the first one was
// left waiting. The answer went to whichever socket had asked last, and the
// one that had asked first heard nothing at all.
//
// The table is a value with no door to the machine in it, so that it can be
// looked at and tried without a tunnel and without a network.
struct UDPRouteTable<Destination: Hashable, Client: Hashable> {

    // How many destinations are kept at once.
    //
    // A program that talks to a thousand places through one association would
    // otherwise make the table grow for as long as the program runs. The
    // oldest destination is let go of when the table is full: the answer of a
    // destination that is let go of is dropped, and the program asks again -
    // which is what a program does when an answer takes too long.
    static var limit: Int { return 256 }

    // the sockets that asked for each destination, in the order they asked
    private var routes: [Destination: [Client]] = [:]
    // the destinations in the order they were asked for, so that the oldest one
    // is the one that is let go of
    private var order: [Destination] = []

    // The sockets that asked for a destination.
    //
    // The order is the order in which they asked: the socket that asked first
    // is the first one, and the answer goes to all of them in that order.
    func clients(for destination: Destination) -> [Client] {
        return routes[destination] ?? []
    }

    // How many destinations the table holds.
    var count: Int { return routes.count }

    // A socket asked for a destination.
    //
    // The socket is put at the end of the list of that destination, and it is
    // not put there twice: a socket that sends many datagrams to the same
    // place asks once and not once per datagram.
    mutating func ask(_ client: Client, for destination: Destination) {
        if var list = routes[destination] {
            if !list.contains(client) {
                list.append(client)
                routes[destination] = list
            }
            return
        }
        routes[destination] = [client]
        order.append(destination)
        // the table is full: the oldest destination goes
        while order.count > UDPRouteTable.limit {
            let oldest = order.removeFirst()
            routes.removeValue(forKey: oldest)
        }
    }

    // A socket is gone: it is taken off every destination it asked for.
    //
    // The destinations it is the last one of go with it: a destination that
    // nobody asked for any more is not a destination of this association.
    mutating func remove(_ client: Client) {
        guard !routes.isEmpty else { return }
        var empty: [Destination] = []
        for destination in order {
            guard let list = routes[destination] else { continue }
            let kept = list.filter { $0 != client }
            if kept.count == list.count { continue }
            if kept.isEmpty {
                empty.append(destination)
            } else {
                routes[destination] = kept
            }
        }
        if !empty.isEmpty {
            order.removeAll { empty.contains($0) }
            for destination in empty { routes.removeValue(forKey: destination) }
        }
    }

    // The table is emptied.
    mutating func removeAll() {
        routes.removeAll()
        order.removeAll()
    }
}
