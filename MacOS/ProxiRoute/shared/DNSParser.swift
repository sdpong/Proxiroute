import Foundation

// Minimal DNS message parser: pulls the queried name and its A/AAAA answers.
//
// It lives in its own file because it is pure packet work: it can be compiled
// and tested without NetworkExtension, which is what the logic tests do.

// Minimal DNS message parser: pulls the queried name and its A/AAAA answers.
enum DNSParser {
    static func parse(_ data: Data) -> (domain: String, ips: [String])? {
        let b = [UInt8](data)
        guard b.count >= 12 else { return nil }

        let qdCount = Int(b[4]) << 8 | Int(b[5])
        let anCount = Int(b[6]) << 8 | Int(b[7])
        guard qdCount >= 1 else { return nil }

        var i = 12
        guard let qname = readName(b, &i), i + 4 <= b.count else { return nil }
        i += 4 // QTYPE + QCLASS

        // skip any extra questions (rare)
        if qdCount > 1 {
            for _ in 1..<qdCount {
                guard skipName(b, &i), i + 4 <= b.count else { return nil }
                i += 4
            }
        }

        var ips: [String] = []
        for _ in 0..<anCount {
            guard skipName(b, &i), i + 10 <= b.count else { break }
            let type = Int(b[i]) << 8 | Int(b[i + 1])
            let rdlen = Int(b[i + 8]) << 8 | Int(b[i + 9])
            i += 10
            guard i + rdlen <= b.count else { break }

            if type == 1, rdlen == 4 {
                ips.append("\(b[i]).\(b[i + 1]).\(b[i + 2]).\(b[i + 3])")
            } else if type == 28, rdlen == 16 {
                var parts: [String] = []
                for k in stride(from: 0, to: 16, by: 2) {
                    parts.append(String(format: "%x", Int(b[i + k]) << 8 | Int(b[i + k + 1])))
                }
                ips.append(parts.joined(separator: ":"))
            }
            i += rdlen
        }

        return ips.isEmpty ? nil : (qname.lowercased(), ips)
    }

    // How many records the answer carries, of any kind.
    //
    // It is what tells an answer that is not an address apart from no answer
    // at all. A resolver that is asked for a name and answers with the records
    // it has - a cname, a text record, a service record - has answered. The
    // question was about one kind of record and the answer carried another,
    // and that is a complete answer to the question that was asked.
    //
    // parse() cannot tell the two apart: it returns nil when there is no
    // address in the answer, and nil means the same thing for a resolver that
    // said nothing at all.
    static func answerCount(_ data: Data) -> Int {
        let b = [UInt8](data)
        guard b.count >= 12 else { return 0 }
        return Int(b[6]) << 8 | Int(b[7])
    }

    // The kind of record the question asks for.
    //
    // 1 is an address, 28 is an ipv6 address, 5 is a cname, 16 is a text
    // record. It is what tells a question about an address apart from a
    // question about something else: an answer that carries a cname and no
    // address is an incomplete answer to the first and a complete answer to
    // the second.
    static func questionType(_ data: Data) -> UInt16? {
        let b = [UInt8](data)
        guard b.count >= 12 else { return nil }
        let qdCount = Int(b[4]) << 8 | Int(b[5])
        guard qdCount >= 1 else { return nil }
        var i = 12
        guard skipName(b, &i), i + 4 <= b.count else { return nil }
        return UInt16(b[i]) << 8 | UInt16(b[i + 1])
    }

    // the name a query asks for. the DNS proxy needs it before the answer comes
    // back, to know which resolver the query belongs to and whether the name is
    // on the exclusion list.
    static func questionName(_ data: Data) -> String? {
        let b = [UInt8](data)
        guard b.count >= 12 else { return nil }

        let qdCount = Int(b[4]) << 8 | Int(b[5])
        guard qdCount >= 1 else { return nil }

        var i = 12
        guard let qname = readName(b, &i) else { return nil }
        return qname.lowercased()
    }

    // The code of a response: 0 is no error, 2 is "the server failed", 3 is
    // "no such name", 5 is "the server refuses to answer".
    //
    // It is what tells an empty answer apart from a wrong one. A resolver
    // that does not know a name answers with code 0 and no records at all,
    // and that is not the same as a resolver that says the name does not
    // exist.
    static func responseCode(_ data: Data) -> Int? {
        let b = [UInt8](data)
        guard b.count >= 12 else { return nil }
        return Int(b[3]) & 0x0F
    }

    // Does the answer carry an address of any kind?
    static func hasAddress(_ data: Data) -> Bool {
        return parse(data) != nil
    }

    // The query that a response answers.
    //
    // A response that carries no answer still has the question in it, and the
    // question is what has to be asked again somewhere else when the resolver
    // of this Mac has nothing to say. The id has to stay the same, or the
    // client will not recognize the answer that comes back.
    static func query(from response: Data) -> Data? {
        let b = [UInt8](response)
        guard b.count >= 12 else { return nil }
        let qdCount = Int(b[4]) << 8 | Int(b[5])
        guard qdCount >= 1 else { return nil }

        var i = 12
        guard skipName(b, &i), i + 4 <= b.count else { return nil }
        i += 4

        var out = [UInt8](b[0..<12])
        out[2] = 0x01                 // recursion desired
        out[3] = 0x00                 // no error
        out[6] = 0; out[7] = 0       // no answers
        out[8] = 0; out[9] = 0       // no records of the authority
        out[10] = 0; out[11] = 0     // no additional records
        out.append(contentsOf: b[12..<i])
        return Data(out)
    }

    // An answer in which every address points at one place.
    //
    // The gateway mode gives the clients of the network the address of this
    // machine, so that the filter only has to change the port of the traffic
    // and not its address. That is not a matter of taste: a filter that
    // changes an address of a packet leaves the checksum of the transport
    // wrong, and the machine throws the packet away without a word. The
    // filter may change a port - the port is not part of the checksum - and
    // nothing else.
    //
    // The answer is built again: the a records get the address of this
    // machine, the aaaa records are left out - this machine has no address of
    // that kind on this network - and everything else is left as it was.
    static func rewriteAddresses(_ data: Data, to address: String) -> Data? {
        let b = [UInt8](data)
        guard b.count >= 12 else { return nil }
        guard let newAddress = bytes(of: address), newAddress.count == 4 else { return nil }

        let qdCount = Int(b[4]) << 8 | Int(b[5])
        let anCount = Int(b[6]) << 8 | Int(b[7])
        guard qdCount >= 1 else { return nil }

        var out = [UInt8](b[0..<12])
        var i = 12

        // the question is left as it was
        for _ in 0..<qdCount {
            let start = i
            guard skipName(b, &i), i + 4 <= b.count else { return nil }
            out.append(contentsOf: b[start..<(i + 4)])
            i += 4
        }

        // the answers
        var answers: [UInt8] = []
        var kept = 0
        for _ in 0..<anCount {
            let start = i
            guard skipName(b, &i), i + 10 <= b.count else { return nil }
            let type = Int(b[i]) << 8 | Int(b[i + 1])
            let rdlen = Int(b[i + 8]) << 8 | Int(b[i + 9])
            i += 10
            guard i + rdlen <= b.count else { return nil }
            i += rdlen

            if type == 1 && rdlen == 4 {
                // the address of this machine
                answers.append(contentsOf: b[start..<(i - rdlen)])
                answers.append(contentsOf: newAddress)
                kept += 1
            } else if type == 28 {
                // an address of a kind this machine does not have here: the
                // record is left out, and the client falls back to the other
                // kind
                continue
            } else {
                answers.append(contentsOf: b[start..<i])
                kept += 1
            }
        }
        out.append(contentsOf: answers)

        // the rest of the message is left as it was
        if i < b.count {
            out.append(contentsOf: b[i...])
        }

        // the number of answers is the number that were kept
        out[6] = UInt8((kept >> 8) & 0xFF)
        out[7] = UInt8(kept & 0xFF)
        return Data(out)
    }

    // The four bytes of an address of this kind.
    static func bytes(of address: String) -> [UInt8]? {
        let parts = address.split(separator: ".")
        guard parts.count == 4 else { return nil }
        var out: [UInt8] = []
        for part in parts {
            guard let value = UInt8(part), out.count < 4 else { return nil }
            out.append(value)
        }
        return out
    }

    // reads a name into a string, following compression pointers
    private static func readName(_ b: [UInt8], _ i: inout Int) -> String? {
        var labels: [String] = []
        var j = i
        var jumped = false
        var hops = 0
        while j < b.count {
            hops += 1
            if hops > 128 { return nil }
            let len = Int(b[j])
            if len == 0 {
                if !jumped { i = j + 1 }
                break
            }
            if len & 0xC0 == 0xC0 {
                guard j + 1 < b.count else { return nil }
                if !jumped { i = j + 2 }
                jumped = true
                j = (len & 0x3F) << 8 | Int(b[j + 1])
                continue
            }
            guard j + 1 + len <= b.count else { return nil }
            labels.append(String(bytes: b[(j + 1)..<(j + 1 + len)], encoding: .utf8) ?? "")
            j += 1 + len
        }
        return labels.joined(separator: ".")
    }

    // advances the offset past a name without decoding it
    private static func skipName(_ b: [UInt8], _ i: inout Int) -> Bool {
        var j = i
        while j < b.count {
            let len = Int(b[j])
            if len == 0 { i = j + 1; return true }
            if len & 0xC0 == 0xC0 { i = j + 2; return true }
            j += 1 + len
        }
        return false
    }
}
