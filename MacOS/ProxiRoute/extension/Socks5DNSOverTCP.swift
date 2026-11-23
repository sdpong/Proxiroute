import Foundation

// A dns question that is asked through the proxy over tcp.
//
// The udp road of a proxy loses packets.
//
// Measured on this machine on the 17th of November 2026, with the very same
// question asked over the very same relay, one question at a time:
//
//   8.8.8.8     17 of 30 answered   56.7%
//   1.1.1.1     18 of 30 answered   60.0%
//   223.5.5.5   26 of 30 answered   86.7%
//   9.9.9.9     27 of 30 answered   90.0%
//
// The same questions over tcp through the same relay:
//
//   8.8.8.8     30 of 30 answered  100%
//   1.1.1.1     30 of 30 answered  100%
//   9.9.9.9     30 of 30 answered  100%
//
// (223.5.5.5 does not answer dns over tcp on that road at all. A resolver that
// does not answer is a resolver that is asked again over udp.)
//
// The udp road stays the fast one - it answers in fifty milliseconds most of
// the time, the tcp road needs five hundred - so it is the road that is asked
// first. This one is the road that is taken when the udp one says nothing:
// the same question is asked again, and this time over a tunnel of its own.
//
// The question travels as a dns message with its two byte length in front,
// which is what dns over tcp is.
final class Socks5DNSOverTCP {
    private let endpoint: Socks5RelayEndpoint
    // what to do when the server is not there at all
    //
    // A question that goes to a server that cannot be reached says one thing
    // about the server and nothing about the name. The caller has to know it:
    // otherwise the next name asks the same server again and waits for it
    // again, and the names that a server that is there could answer never get
    // asked.
    private let onTheServerIsNotThere: (() -> Void)?

    init(endpoint: Socks5RelayEndpoint, onTheServerIsNotThere: (() -> Void)? = nil) {
        self.endpoint = endpoint
        self.onTheServerIsNotThere = onTheServerIsNotThere
    }

    // Asks one resolver one question and waits for the answer.
    //
    // nil when there was no answer: the resolver does not know the name, the
    // server refused the tunnel, or the answer did not come in time.
    //
    // The connection is opened for this one question and closed again: a dns
    // question over tcp is a connection of its own, and there is nothing that
    // could be kept for the next question.
    func ask(query: Data, destination: String, port: UInt16, timeout: TimeInterval) -> Data? {
        guard let control = Socks5UDPRelay.openTCP(host: endpoint.host,
                                                   port: endpoint.port,
                                                   timeout: timeout) else {
            // The line is not written every time: a server that is not there
            // is asked again by every name until it is left alone, and a line
            // for every one of them fills the log with the same sentence.
            ProviderDiagnostics.note("Socks5 tcp dns: cannot open a connection to \(endpoint.label)",
                                     atMostEvery: 30, key: "tcpgone:\(endpoint.label)")
            // the server is not there: the caller has to know it
            onTheServerIsNotThere?()
            return nil
        }
        defer { Darwin.close(control.socket) }
        let socket = control.socket
        let deadline = Socks5UDPRelay.deadline(in: timeout)

        // the greeting: the methods this client is able to do
        let wantsPassword = !endpoint.username.isEmpty
        var greeting: [UInt8] = wantsPassword ? [0x05, 0x02, 0x00, 0x02] : [0x05, 0x01, 0x00]
        guard Socks5UDPRelay.writeAll(socket, bytes: &greeting) else { return nil }
        guard let methodReply = Socks5UDPRelay.readExactly(socket, count: 2, deadline: deadline),
              methodReply.count == 2, methodReply[0] == 0x05 else {
            ProviderDiagnostics.note("Socks5 tcp dns: \(endpoint.label) did not answer the greeting",
                                     atMostEvery: 30, key: "tcpgreet:\(endpoint.label)")
            return nil
        }
        let method = methodReply[1]
        if method == 0xFF {
            // the server does not accept any method this client knows
            ProviderDiagnostics.note("Socks5 tcp dns: \(endpoint.label) accepts no method this client knows",
                                     atMostEvery: 30, key: "tcpmethod:\(endpoint.label)")
            return nil
        }
        if method == 0x02 {
            // the name and the password (RFC 1929)
            var auth: [UInt8] = [0x01]
            auth.append(UInt8(min(endpoint.username.utf8.count, 255)))
            auth.append(contentsOf: Array(endpoint.username.utf8.prefix(255)))
            auth.append(UInt8(min(endpoint.password.utf8.count, 255)))
            auth.append(contentsOf: Array(endpoint.password.utf8.prefix(255)))
            guard Socks5UDPRelay.writeAll(socket, bytes: &auth) else { return nil }
            guard let authReply = Socks5UDPRelay.readExactly(socket, count: 2, deadline: deadline),
                  authReply.count == 2, authReply[1] == 0x00 else {
                ProviderDiagnostics.note("Socks5 tcp dns: \(endpoint.label) refused the name and the password",
                                         atMostEvery: 30, key: "tcppass:\(endpoint.label)")
                return nil
            }
        }

        // the request: connect to the resolver
        guard var request = Socks5DNSOverTCP.connectRequest(destination: destination, port: port) else {
            ProviderDiagnostics.note("Socks5 tcp dns: cannot ask \(destination):\(port)",
                                     atMostEvery: 30, key: "tcpask:\(endpoint.label):\(destination)")
            return nil
        }
        guard Socks5UDPRelay.writeAll(socket, bytes: &request) else { return nil }
        guard let head = Socks5UDPRelay.readExactly(socket, count: 4, deadline: deadline),
              head.count == 4, head[0] == 0x05 else {
            ProviderDiagnostics.note("Socks5 tcp dns: \(endpoint.label) did not answer the request for a tunnel",
                                     atMostEvery: 30, key: "tcpreq:\(endpoint.label)")
            return nil
        }
        guard head[1] == 0x00 else {
            // the server refused the tunnel
            //
            // A server that does not let a tunnel go to the port of a resolver
            // is not rare: the port 53 is one of the ports a proxy is asked to
            // keep shut. The udp road is still there, and the question is
            // asked there.
            ProviderDiagnostics.note("Socks5 tcp dns: \(endpoint.label) refused the tunnel to \(destination):\(port) with \(head[1])",
                                     atMostEvery: 30, key: "tcprefuse:\(endpoint.label):\(destination)")
            return nil
        }
        // the address that comes with the answer is of no use here, but it has
        // to be read all the same, or the message of the resolver would be
        // read as the answer
        switch head[3] {
        case 0x01:
            guard Socks5UDPRelay.readExactly(socket, count: 6, deadline: deadline) != nil else { return nil }
        case 0x03:
            guard let lengthByte = Socks5UDPRelay.readExactly(socket, count: 1, deadline: deadline),
                  lengthByte.count == 1,
                  Socks5UDPRelay.readExactly(socket, count: Int(lengthByte[0]) + 2, deadline: deadline) != nil else { return nil }
        case 0x04:
            guard Socks5UDPRelay.readExactly(socket, count: 18, deadline: deadline) != nil else { return nil }
        default:
            return nil
        }

        // the question, with its two byte length in front
        var message: [UInt8] = [UInt8((query.count >> 8) & 0xFF), UInt8(query.count & 0xFF)]
        message.append(contentsOf: query)
        guard Socks5UDPRelay.writeAll(socket, bytes: &message) else { return nil }

        // the answer
        guard let lengthBytes = Socks5UDPRelay.readExactly(socket, count: 2, deadline: deadline),
              lengthBytes.count == 2 else { return nil }
        let length = (Int(lengthBytes[0]) << 8) | Int(lengthBytes[1])
        guard length > 0,
              let answer = Socks5UDPRelay.readExactly(socket, count: length, deadline: deadline),
              answer.count == length else { return nil }
        // the answer has to be about the question that was asked: the id of a
        // dns message is what says so, and an answer with another id belongs
        // to another question
        guard query.count >= 2, answer.count >= 2,
              answer[0] == query[0], answer[1] == query[1] else {
            ProviderDiagnostics.note("Socks5 tcp dns: the answer of \(destination):\(port) is about another question",
                                     atMostEvery: 30, key: "tcpwrong:\(endpoint.label):\(destination)")
            return nil
        }
        return answer
    }

    // The request that opens a tunnel to a place.
    //
    // The address of a resolver is a number, so the request carries it as a
    // number. A name is carried as a name as well, for the case that a
    // resolver is configured by name.
    private static func connectRequest(destination: String, port: UInt16) -> [UInt8]? {
        var request: [UInt8] = [0x05, 0x01, 0x00]
        var v4 = in_addr()
        if inet_pton(AF_INET, destination, &v4) == 1 {
            request.append(0x01)
            withUnsafeBytes(of: &v4) { request.append(contentsOf: $0) }
        } else {
            var v6 = in6_addr()
            if inet_pton(AF_INET6, destination, &v6) == 1 {
                request.append(0x04)
                withUnsafeBytes(of: &v6) { request.append(contentsOf: $0) }
            } else {
                let name = Array(destination.utf8)
                guard !name.isEmpty, name.count <= 255 else { return nil }
                request.append(0x03)
                request.append(UInt8(name.count))
                request.append(contentsOf: name)
            }
        }
        request.append(UInt8((port >> 8) & 0xFF))
        request.append(UInt8(port & 0xFF))
        return request
    }
}
