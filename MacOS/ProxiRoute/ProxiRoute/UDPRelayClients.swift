import Foundation

// The clients that asked for a target.
//
// The relay of the app is the server of the udp half of a socks5 udp
// association. Every association of the extension is a client of its own, and
// two of them can ask for the same destination at the same time - two
// programs that talk to the same server, or one program that opens a socket
// per question.
//
// The relay used to remember one client and no more: the address of the
// client was written over with the address of the one that spoke last, and
// the answers of the first one went to the second one. Neither of them got
// the answer it was waiting for.
//
// The table keeps every client that asked for a target, and the answer goes
// to all of them. The relay cannot tell the answers apart - the header of a
// datagram carries the destination and nothing else - and every client knows
// whether the answer is its own.
//
// The table is a value with no door to the machine in it, so that it can be
// looked at and tried without a socket and without a network.
struct UDPRelayClients<Client: Hashable> {

    // the clients of each target, in the order they asked
    private var clients: [String: [Client]] = [:]

    // A client asked for a target.
    //
    // The client is put at the end of the list of that target, and it is not
    // put there twice: a client that sends many datagrams to the same place
    // asks once and not once per datagram.
    mutating func note(_ client: Client, for target: String) {
        if var list = clients[target] {
            if !list.contains(client) {
                list.append(client)
                clients[target] = list
            }
            return
        }
        clients[target] = [client]
    }

    // The clients that asked for a target.
    func clients(for target: String) -> [Client] {
        return clients[target] ?? []
    }

    // The table is emptied.
    mutating func removeAll() {
        clients.removeAll()
    }
}
