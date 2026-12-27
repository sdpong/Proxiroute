import Foundation

// The name a client says in the first handshake.
//
// The gateway mode gives the clients of the network the address of this
// machine, so that the filter only has to change the port of the traffic and
// not its address. The consequence is that the traffic arrives without saying
// where it was going: the client asked for a name, and the name became an
// address of this machine.
//
// The name is said once, in the first message the client sends: the handshake
// of tls carries it in the clear, in the extension that is called the server
// name. The name of the host is what the rules are matched against, and what
// a proxy server is asked for, so it is worth the few lines it takes to read
// it out.
//
// The file is on its own because it is pure packet work: it can be compiled
// and tested without NetworkExtension, which is what the logic tests do.
enum TLSClientHello {

    // The name the client says, if it says one.
    //
    // The data is the beginning of a tls stream: a record with a handshake in
    // it, and in the handshake the greeting of the client.
    static func serverName(in data: Data) -> String? {
        let b = [UInt8](data)
        var i = 0

        // the record: the kind, the version, how long the rest is
        guard b.count >= 5, b[i] == 0x16 else { return nil }
        i += 1
        i += 2
        let recordLength = Int(b[i]) << 8 | Int(b[i + 1])
        i += 2
        guard recordLength > 0, b.count >= i + recordLength else { return nil }

        // the handshake: the greeting of the client
        guard b.count >= i + 4, b[i] == 0x01 else { return nil }
        return serverName(inHandshake: Data(b[i..<(i + recordLength)]))
    }

    // The name in a handshake message without the record around it.
    //
    // QUIC carries the same tls ClientHello inside CRYPTO frames of an
    // Initial packet, with no tls record header in front of it.
    static func serverName(inHandshake data: Data) -> String? {
        let b = [UInt8](data)
        var i = 0
        guard b.count >= 4, b[i] == 0x01 else { return nil }
        i += 1
        let helloLength = (Int(b[i]) << 16) | (Int(b[i + 1]) << 8) | Int(b[i + 2])
        i += 3
        guard helloLength > 0, b.count >= i + helloLength else { return nil }

        // the version and the random
        i += 2 + 32

        // the session
        guard i < b.count else { return nil }
        let sessionLength = Int(b[i])
        i += 1 + sessionLength

        // the cipher suites
        guard i + 2 <= b.count else { return nil }
        let suitesLength = Int(b[i]) << 8 | Int(b[i + 1])
        i += 2 + suitesLength

        // the ways of compressing
        guard i < b.count else { return nil }
        let compressionLength = Int(b[i])
        i += 1 + compressionLength

        // the extensions
        guard i + 2 <= b.count else { return nil }
        let extensionsLength = Int(b[i]) << 8 | Int(b[i + 1])
        i += 2
        let end = i + extensionsLength
        guard end <= b.count else { return nil }

        while i + 4 <= end {
            let type = Int(b[i]) << 8 | Int(b[i + 1])
            let length = Int(b[i + 2]) << 8 | Int(b[i + 3])
            i += 4
            guard i + length <= end else { return nil }
            if type == 0 {
                return name(in: b, from: i, to: i + length)
            }
            i += length
        }
        return nil
    }

    // The name inside the extension that carries it.
    private static func name(in b: [UInt8], from start: Int, to end: Int) -> String? {
        var i = start
        // the list of the names
        guard i + 2 <= end else { return nil }
        let listLength = Int(b[i]) << 8 | Int(b[i + 1])
        i += 2
        guard i + listLength <= end else { return nil }
        let listEnd = i + listLength

        // the entries of the list: the kind of the name, and the name
        while i + 3 <= listEnd {
            let kind = b[i]
            let length = Int(b[i + 1]) << 8 | Int(b[i + 2])
            i += 3
            guard i + length <= listEnd else { return nil }
            // kind 0 is the name of the host; the others are not names a rule
            // can be matched against
            if kind == 0 {
                guard length > 0 else { return nil }
                return String(bytes: b[i..<(i + length)], encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            i += length
        }
        return nil
    }
}
