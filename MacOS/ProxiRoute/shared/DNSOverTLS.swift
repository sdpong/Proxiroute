import Foundation
import Network
import Security

// A name that is asked of a resolver over tls.
//
// The names of the terminals of the network must not go out in plain text, and
// neither must the names that the programs of this machine ask about. A
// question that is asked of the resolver of the network leaves the machine
// with the name in it, and the network sees it: every name is a name the
// network knows.
//
// The question is therefore asked of the resolvers of the policy over tls. The
// name is inside the encrypted part from the first byte to the last, and the
// only thing the network sees is a connection to a resolver.
//
// A resolver that speaks tls is told by the name its certificate carries, and
// the name is the one that is said in the handshake. The table below says
// which name belongs to which address.
//
// The name matters in more than one way: a resolver that is asked under a
// name its certificate does not carry refuses the question. It was measured
// on this machine on the 20th of November 2026 - the resolver of AliDNS
// answers under "dns.alidns.com" and refuses every question that is asked
// under "dot.alidns.com", with the same address and the same port.
enum DNSOverTLS {

    // One resolver that can be asked over tls.
    struct Endpoint {
        // where the connection goes
        let address: String
        // the name the certificate of the resolver carries, and the name the
        // resolver is asked under
        let name: String
        let port: Int

        var label: String { "\(name) (\(address):\(port))" }
    }

    // The port of dns over tls.
    static let port = 853

    // The resolvers that are known to speak dns over tls.
    //
    // The name is the one the certificate carries. It is not the name of the
    // address, and it is not always the name the service is usually called
    // by: the resolvers of AliDNS answer under "dns.alidns.com".
    private static let known: [String: String] = [
        "223.5.5.5": "dns.alidns.com",
        "223.6.6.6": "dns.alidns.com",
        "1.12.12.12": "dot.pub",
        "1.12.12.13": "dot.pub",
        "119.29.29.29": "dot.pub",
        "8.8.8.8": "dns.google",
        "8.8.4.4": "dns.google",
        "1.1.1.1": "cloudflare-dns.com",
        "1.0.0.1": "cloudflare-dns.com",
        "9.9.9.9": "dns.quad9.net",
        "149.112.112.112": "dns.quad9.net",
    ]

    // The resolvers that can be asked over tls and are reachable without a
    // proxy.
    //
    // They are the ones that can hold the place of the resolver of the
    // network: the question goes out encrypted, and the answer comes back
    // encrypted, and the network sees nothing but a connection to a resolver.
    //
    // Measured on this machine on the 20th of November 2026, with the name of
    // the certificate in the handshake:
    //
    //   223.5.5.5   dns.alidns.com    answers in about 9 ms
    //   223.6.6.6   dns.alidns.com    answers in about 5 ms
    //   1.12.12.12  dot.pub            answers in about 30 ms
    //
    // 8.8.8.8, 9.9.9.9 and 1.1.1.1 are in the table of the names above, but
    // they are not reachable from this machine without a proxy: they are the
    // resolvers that are asked through the proxy, not the ones that are asked
    // from here.
    static let direct = ["223.5.5.5", "223.6.6.6", "1.12.12.12"]

    // The resolvers of the policy that can be asked over tls.
    //
    // A resolver that is not in the table is left out: it cannot be asked
    // under a name that is not known, and a name that is not checked is a
    // name that is not worth anything.
    static func endpoints(for resolvers: [String]) -> [Endpoint] {
        var out: [Endpoint] = []
        for resolver in resolvers {
            let host = resolver.trimmingCharacters(in: .whitespaces)
            guard !host.isEmpty else { continue }
            // an address with a port of its own is still the address of the
            // resolver: the port of tls is the port of tls
            let address = host.split(separator: ":").first.map(String.init) ?? host
            guard let name = DNSOverTLS.known[address] else { continue }
            if out.contains(where: { $0.address == address }) { continue }
            out.append(Endpoint(address: address, name: name, port: DNSOverTLS.port))
        }
        return out
    }

    // Asks one resolver one question over tls.
    //
    // The answer is nil when the resolver did not answer in time, or when the
    // tls of the handshake did not go through. Nothing is asked of the
    // resolver of the network when this is nil: the caller decides what to
    // do, and the name must not go out in plain text on the way.
    static func ask(query: Data, endpoint: Endpoint, timeout: TimeInterval) -> Data? {
        let tls = NWProtocolTLS.Options()
        // The name the resolver is asked under. The certificate is checked
        // against it, and a resolver that is asked under another name refuses
        // the question.
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, endpoint.name)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())

        let host = NWEndpoint.Host(endpoint.address)
        guard let port = NWEndpoint.Port(rawValue: UInt16(endpoint.port)) else { return nil }
        let connection = NWConnection(host: host, port: port, using: parameters)

        let answer = Answer()
        let finished = DispatchSemaphore(value: 0)
        let queue = DispatchQueue(label: "com.sdpong.proxiroute.gateway.dns.tls")

        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                // the question, with its two byte length in front: that is
                // what dns over tcp is, and dns over tls is the same inside
                // the tls
                var framed = Data()
                framed.append(UInt8((query.count >> 8) & 0xFF))
                framed.append(UInt8(query.count & 0xFF))
                framed.append(query)
                connection.send(content: framed, completion: .contentProcessed { error in
                    if error != nil {
                        finished.signal()
                        return
                    }
                    DNSOverTLS.receive(connection: connection, into: Data(),
                                             answer: answer, finished: finished)
                })
            case .failed, .cancelled:
                finished.signal()
            default:
                break
            }
        }
        connection.start(queue: queue)

        let waited = finished.wait(timeout: .now() + timeout)
        connection.cancel()
        guard waited == .success else { return nil }
        return answer.value
    }

    // The answer comes in.
    //
    // It comes in pieces, and the two bytes in front say how long the whole
    // of it is: the pieces are put together until there are enough of them.
    private static func receive(connection: NWConnection, into carried: Data,
                                 answer: Answer, finished: DispatchSemaphore) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65535) { data, _, isComplete, error in
            var buffer = carried
            if let data, !data.isEmpty {
                buffer.append(data)
            }
            if buffer.count >= 2 {
                let start = buffer.startIndex
                let length = (Int(buffer[start]) << 8) | Int(buffer[start + 1])
                if buffer.count >= 2 + length {
                    answer.set(Data(buffer[(start + 2)..<(start + 2 + length)]))
                    finished.signal()
                    return
                }
            }
            if error != nil || isComplete {
                finished.signal()
                return
            }
            DNSOverTLS.receive(connection: connection, into: buffer,
                                      answer: answer, finished: finished)
        }
    }

    // The answer of one resolver.
    //
    // The first answer is the answer: a question that is asked of several
    // resolvers gets several answers, and the first one that comes is the one
    // that is used.
    private final class Answer {
        private let lock = NSLock()
        private var stored: Data?

        func set(_ data: Data) {
            lock.lock()
            if stored == nil { stored = data }
            lock.unlock()
        }

        var value: Data? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }
}
