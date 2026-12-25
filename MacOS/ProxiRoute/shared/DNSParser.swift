import Foundation
#if canImport(Darwin)
import Darwin
#endif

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

    // Is this message a response?
    //
    // It is the question the extension asks the road of the other side of the
    // world: "did anything answer at all?". A message that came back with the
    // bit of a response set is an answer, whatever it holds - a name that does
    // not exist, a name that has no address of the kind that was asked for, a
    // name that is there with a text record and nothing else.
    //
    // The parser cannot say that: parse() returns nothing when there is no
    // address in the answer, and nothing means the same thing for a resolver
    // that said nothing at all.
    static func isAResponse(_ data: Data) -> Bool {
        let b = [UInt8](data)
        guard b.count >= 12 else { return false }
        // the bit that says "this is a response" and not a question
        guard b[2] & 0x80 != 0 else { return false }
        // a response carries the question it answers
        let qdCount = Int(b[4]) << 8 | Int(b[5])
        return qdCount >= 1
    }

    // The answer of the road of the other side of the world, read out of the
    // message that came back.
    //
    // nil when the road said nothing at all. An answer that carries no address
    // is an answer: the name has no address of the kind that was asked for, or
    // the question was about a record that is not an address - and the far side
    // of the world says so, and that is the truth.
    //
    // Measured on the twenty third of November 2026: the road of the other
    // side of the world answered in a hundred and fifty milliseconds, and the
    // answer was thrown away because it carried no address - and the answer of
    // the resolver of this Mac was written back instead, which is the very leak
    // the road is there to prevent. It happened ninety seven times in
    // thirteen minutes of the machine.
    static func remoteAnswer(_ data: Data) -> (name: String?, addresses: [String])? {
        guard isAResponse(data) else { return nil }
        if let parsed = parse(data) { return (parsed.domain, parsed.ips) }
        return (questionName(data), [])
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

    // The name of a kind of question.
    //
    // The kind of a question is a number, and a number in a log says nothing
    // to the person who reads it: "asking foo.example" and "asking foo.example"
    // are two different questions that the log cannot tell apart. These are the
    // names the internet gives them.
    static func typeName(_ type: UInt16) -> String {
        switch type {
        case 1: return "A"
        case 2: return "NS"
        case 5: return "CNAME"
        case 6: return "SOA"
        case 12: return "PTR"
        case 13: return "HINFO"
        case 15: return "MX"
        case 16: return "TXT"
        case 24: return "SIG"
        case 25: return "KEY"
        case 28: return "AAAA"
        case 29: return "LOC"
        case 33: return "SRV"
        case 35: return "NAPTR"
        case 39: return "DNAME"
        case 41: return "OPT"
        case 43: return "DS"
        case 48: return "DNSKEY"
        case 52: return "TLSA"
        case 64: return "SVCB"
        case 65: return "HTTPS"
        case 99: return "SPF"
        case 257: return "CAA"
        default: return "TYPE\(type)"
        }
    }

    // The name of the kind of a question, read out of a packet.
    //
    // A packet that says nothing about a question gets a name of its own, so
    // that the log never says "asking foo.example" without saying what was
    // asked.
    static func questionTypeName(_ data: Data) -> String {
        guard let type = questionType(data) else { return "?" }
        return typeName(type)
    }

    // Whether the name is one that a resolver can answer.
    //
    // A hostname is made of labels of letters, digits and dashes, separated by
    // dots. An underscore is not in the standard, but every service discovery
    // name uses it, so it is allowed here.
    //
    // A name that carries anything else is not a name at all:
    // "https://im.dingtalk.com" is a url that was handed to the resolver by
    // mistake. No resolver on earth answers it - the resolver of this machine
    // waits three seconds and says nothing, and the resolvers on the other
    // side of the world do not know it either.
    static func isAnswerableName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.isEmpty { return false }
        // an ipv6 literal is a name of its own kind
        if isIPv6Literal(lower) { return true }
        for ch in lower {
            if ch.isLetter || ch.isNumber { continue }
            if ch == "." || ch == "-" || ch == "_" { continue }
            return false
        }
        // an empty label is a name with two dots in a row
        if lower.contains("..") { return false }
        return true
    }

    // Whether the name is an ipv6 literal: hex digits, colons and dots only.
    private static func isIPv6Literal(_ name: String) -> Bool {
        guard name.contains(":") else { return false }
        var sawHex = false
        for ch in name {
            if ch.isHexDigit { sawHex = true; continue }
            if ch == ":" || ch == "." { continue }
            return false
        }
        return sawHex
    }

    // The address that a reverse lookup asks about.
    //
    // "109.0.168.192.in-addr.arpa" asks about 192.168.0.109, and the ip6 form
    // asks about an ipv6 address the same way round. nil when the name is not
    // a reverse lookup at all.
    //
    // The labels of a reverse lookup are numbers, but the resolver of this
    // machine does not always hand them over as plain numbers. It builds the
    // name out of the parts of the address and out of the part that names the
    // domain, and the two are put together with a space in between, so the
    // last number of the address arrives with a space in front of it:
    // "1.1.168. 192.in-addr.arpa" asks about 192.168.1.1. Measured on this
    // machine: every reverse lookup that the resolver of this machine hands
    // over carries that space, while the same query on its way to the
    // resolvers of the world carries none.
    //
    // So a number is read with the invisible marks taken away, and only
    // marks that carry no meaning - a space, a tab, a control mark - are
    // taken away. A label that carries a letter is not a number, and the
    // name is not a reverse lookup then.
    static func reverseLookupAddress(_ name: String) -> String? {
        let lower = name.lowercased()
        if lower.hasSuffix(".in-addr.arpa") {
            let prefix = String(lower.dropLast(".in-addr.arpa".count))
            let labels = prefix.split(separator: ".").map(String.init)
            guard labels.count >= 4 else { return nil }
            let octets = labels.suffix(4).compactMap { decimalNumber($0) }
            guard octets.count == 4, octets.allSatisfy({ $0 >= 0 && $0 <= 255 }) else { return nil }
            return octets.reversed().map(String.init).joined(separator: ".")
        }
        if lower.hasSuffix(".ip6.arpa") {
            let prefix = String(lower.dropLast(".ip6.arpa".count))
            let nibbles = prefix.split(separator: ".").map(String.init)
            guard nibbles.count == 32 else { return nil }
            var hex = ""
            for nibble in nibbles {
                guard let digit = hexDigit(nibble) else { return nil }
                hex.append(digit)
            }
            guard hex.count == 32 else { return nil }
            // the nibbles are written the other way round
            let back = String(hex.reversed())
            let parts = stride(from: 0, to: 32, by: 4).map { String(back.dropFirst($0).prefix(4)) }
            return parts.joined(separator: ":")
        }
        return nil
    }

    // A number written in decimal, with the marks that carry no meaning taken
    // away.
    //
    // nil when the label carries anything that is not a number and not a mark
    // of that kind, and nil when what is left of it is not a number of an
    // address.
    private static func decimalNumber(_ label: String) -> Int? {
        var digits = ""
        var marks = 0
        for ch in label {
            if ch.isASCII && ch.isNumber {
                digits.append(ch)
                continue
            }
            guard isMark(ch) else { return nil }
            marks += 1
            guard marks <= 2 else { return nil }
        }
        guard !digits.isEmpty, digits.count <= 3, let value = Int(digits) else { return nil }
        return value
    }

    // A single digit of a hexadecimal address, with the marks that carry no
    // meaning taken away.
    private static func hexDigit(_ label: String) -> Character? {
        var digit: Character?
        var marks = 0
        for ch in label {
            if ch.isASCII && ch.isHexDigit {
                if digit != nil { return nil }
                digit = ch
                continue
            }
            guard isMark(ch) else { return nil }
            marks += 1
            guard marks <= 2 else { return nil }
        }
        return digit
    }

    // A mark that carries no meaning: a space, a tab, a control mark.
    //
    // Two of them at most. A label that is mostly something else is not a
    // number that was written with marks in it, it is something else.
    private static func isMark(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first?.value else { return false }
        return ch.isWhitespace || scalar < 0x20 || scalar == 0x7f
    }

    // The answer that says the name does not exist.
    //
    // It carries the question of the query back, so the program knows which
    // question the answer is about, and the id of the query, so the program
    // recognizes the answer as its own.
    static func nameError(_ query: Data) -> Data? {
        return DNSParser.failure(query, code: 3)
    }

    // The answer that says the resolver could not answer.
    //
    // The code "no such name" is for a name that does not exist. A resolver
    // that could not be reached - or that was not asked at all, because the
    // name must not leave the machine - is a different thing, and the program
    // that asked has to be able to tell them apart: one of them is worth
    // trying again, the other one never will be.
    static func serverFailure(_ query: Data) -> Data? {
        return DNSParser.failure(query, code: 2)
    }

    // The answer that says the question could not be answered.
    private static func failure(_ query: Data, code: UInt8) -> Data? {
        let b = [UInt8](query)
        guard b.count >= 12 else { return nil }
        let qdCount = Int(b[4]) << 8 | Int(b[5])
        guard qdCount >= 1 else { return nil }
        var i = 12
        guard skipName(b, &i), i + 4 <= b.count else { return nil }
        let questionEnd = i + 4
        guard questionEnd <= b.count else { return nil }
        var out: [UInt8] = []
        out += [b[0], b[1]]                          // the id of the query
        out += [0x80 | (b[2] & 0x01), 0x80 | code]   // a response, and the code
        out += [b[4], b[5]]                          // one question
        out += [0x00, 0x00, 0x00, 0x00, 0x00, 0x00]  // no answer, no authority, nothing else
        out += b[12..<questionEnd]                   // the question itself
        return Data(out)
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

    // The number of a message.
    //
    // The program that asked recognizes its answer by it: an answer with the
    // number of another question is thrown away without being read.
    static func id(of data: Data) -> UInt16? {
        let b = [UInt8](data)
        guard b.count >= 12 else { return nil }
        return (UInt16(b[0]) << 8) | UInt16(b[1])
    }

    // The same message with another number.
    //
    // An answer that was kept from an earlier question carries the number of
    // that question. It is given the number of the question it is used for,
    // so that the program that asked now recognizes it as its own.
    static func setID(_ data: Data, to id: UInt16) -> Data? {
        var b = [UInt8](data)
        guard b.count >= 12 else { return nil }
        b[0] = UInt8((id >> 8) & 0xFF)
        b[1] = UInt8(id & 0xFF)
        return Data(b)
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

    // The time a client may keep the address of this machine.
    //
    // The address of this machine can change: the lease of the network is
    // given to another machine, or the network is another network. A client
    // that keeps the address it was given keeps an address that is nobody's,
    // and its traffic goes nowhere until the answer it holds is old enough
    // to be asked for again.
    //
    // It was measured on the nineteenth of November: a client was given
    // 192.168.254.205 with a time of three hundred seconds, and the machine
    // had been on 192.168.1.57 a quarter of an hour before. The client went
    // on talking to an address that was nobody's for five minutes.
    //
    // The time of the upstream is not raised by this: an answer that may be
    // kept for a second is still an answer that may be kept for a second.
    //
    // The cost of a short time is a question more often: every question of a
    // client is asked of the resolvers of the policy again. It was measured
    // on the same day - see the report of the thirty-fifth round.
    static let clientTTL: UInt32 = 10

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
    // machine and a short time, the aaaa records are left out when this
    // machine has no address of that kind on this network, and everything
    // else is left as it was.
    static func rewriteAddresses(_ data: Data, to address: String) -> Data? {
        if bytes(of: address) != nil {
            return rewriteAddresses(data, toIPv4: address, toIPv6: nil)
        }
        if ipv6Bytes(of: address) != nil {
            return rewriteAddresses(data, toIPv4: nil, toIPv6: address)
        }
        return nil
    }

    // An answer in which the addresses of both families point at one place
    // of this machine.
    //
    // The gateway mode redirects the traffic of an ipv4 client to the ipv4
    // address of this machine and the traffic of an ipv6 client to its ipv6
    // address. A family that this machine has no address of is given as nil:
    // its records are left out, and the client falls back to the other kind.
    //
    // A record of a family that is not rewritten keeps its place and its
    // time: only the address records of the two kinds are rebuilt.
    static func rewriteAddresses(_ data: Data, toIPv4 ipv4: String?, toIPv6 ipv6: String?) -> Data? {
        let b = [UInt8](data)
        guard b.count >= 12 else { return nil }
        let new4 = ipv4.flatMap { bytes(of: $0) }
        let new6 = ipv6.flatMap { ipv6Bytes(of: $0) }
        if ipv4 != nil && new4 == nil { return nil }
        if ipv6 != nil && new6 == nil { return nil }
        guard new4 != nil || new6 != nil else { return nil }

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

            let newAddress: [UInt8]?
            if type == 1 && rdlen == 4 {
                newAddress = new4
            } else if type == 28 && rdlen == 16 {
                newAddress = new6
            } else {
                answers.append(contentsOf: b[start..<i])
                kept += 1
                continue
            }

            guard let newAddress else {
                // an address of a kind this machine does not have here: the
                // record is left out, and the client falls back to the other
                // kind
                continue
            }
            // The name, the kind and the class are left as they were.
            answers.append(contentsOf: b[start..<(i - rdlen - 6)])
            // The time is the time of this machine and not the time of the
            // upstream: the answer of the upstream was made for a place that
            // does not move, and this one does.
            //
            // The four bytes of the time are the four before the length of
            // the address.
            let upstream = UInt32(b[i - rdlen - 6]) << 24
                | UInt32(b[i - rdlen - 5]) << 16
                | UInt32(b[i - rdlen - 4]) << 8
                | UInt32(b[i - rdlen - 3])
            let ttl = min(upstream, DNSParser.clientTTL)
            answers.append(UInt8((ttl >> 24) & 0xFF))
            answers.append(UInt8((ttl >> 16) & 0xFF))
            answers.append(UInt8((ttl >> 8) & 0xFF))
            answers.append(UInt8(ttl & 0xFF))
            // The length of the address is the one it had.
            answers.append(contentsOf: b[(i - rdlen - 2)..<(i - rdlen)])
            answers.append(contentsOf: newAddress)
            kept += 1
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

    // The sixteen bytes of an ipv6 address.
    static func ipv6Bytes(of address: String) -> [UInt8]? {
        var storage = in6_addr()
        let ok = address.withCString { inet_pton(AF_INET6, $0, &storage) }
        guard ok == 1 else { return nil }
        return withUnsafeBytes(of: &storage) { Array($0) }
    }

    // An address in one written form.
    //
    // An ipv6 address can be written in more than one way, and two texts that
    // name the same place have to be the same key in the map of the names
    // and in the rules of the clients.
    static func canonicalAddress(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let v4 = bytes(of: trimmed), v4.count == 4 {
            return trimmed
        }
        var storage = in6_addr()
        guard trimmed.withCString({ inet_pton(AF_INET6, $0, &storage) }) == 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let shown = withUnsafePointer(to: &storage) { pointer in
            buffer.withUnsafeMutableBufferPointer { bytes in
                inet_ntop(AF_INET6, pointer, bytes.baseAddress, socklen_t(bytes.count))
            }
        }
        guard shown != nil else { return nil }
        return String(cString: buffer)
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
