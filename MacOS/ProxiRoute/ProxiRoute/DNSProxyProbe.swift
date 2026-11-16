import Foundation
import Darwin

// Asks whether the dns proxy of this app is really answering the dns of this
// machine.
//
// The system decides when the dns proxy is called. It has been seen that after
// a new version of the extension is put in place, the system keeps the
// configuration and never calls the provider at all: the entry is there, the
// provider is installed, and nobody told it to begin. The queries of the
// machine then go past it, the names of the network are not known, and no
// window says anything about it.
//
// The shared container cannot be used to ask: the extension runs as root and
// keeps its container in the home of root, and the app keeps its own in the
// home of the person. The two are two different places.
//
// So the app asks the proxy itself.
//
// How: it sends something that is not a name. This dns proxy refuses a thing
// that is not a name at once, and the answer it makes carries no record at
// all. The resolver of the machine answers the same question with FORMERR, or
// with "no such name" and the record of the zone that says so. One of those
// two has something in it, and this one has nothing at all. That difference is
// the mark of who answered.
enum DNSProxyProbe {
    // The name that is not a name. A resolver never asks anybody about it.
    static let probeName = "alive?probe.proxiroute"

    // Is the dns proxy answering the dns of this machine?
    static func isAnswering(timeout: TimeInterval = 2) -> Bool {
        guard let answer = ask(timeout: timeout) else { return false }
        return isOurAnswer(answer)
    }

    // Is this answer the one of this dns proxy?
    //
    // It refused a thing that is not a name, and it made the refusal itself:
    // the code says the name does not exist, and there is not one record in
    // the answer, none in the authority part, and nothing else.
    //
    // The resolver of the machine answers the same question with FORMERR, or
    // with "no such name" and the record of the zone that says so. One of
    // those two has something in it, and this one has nothing at all.
    static func isOurAnswer(_ answer: [UInt8]) -> Bool {
        guard answer.count >= 12 else { return false }
        guard answer[2] & 0x80 != 0 else { return false }   // QR: this is an answer
        guard Int(answer[3] & 0x0F) == 3 else { return false } // the name does not exist
        // no record in the answer, none in the authority part, nothing else
        for byte in answer[6..<12] where byte != 0 { return false }
        return true
    }

    // Sends the question to the resolver of this machine and waits for the
    // answer.
    private static func ask(timeout: TimeInterval) -> [UInt8]? {
        let query = makeQuery(name: probeName)
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(53).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }

        var waiting = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &waiting, socklen_t(MemoryLayout<timeval>.size))

        let sent = query.withUnsafeBytes { send(fd, $0.baseAddress, query.count, 0) }
        guard sent == query.count else { return nil }

        var buffer = [UInt8](repeating: 0, count: 1024)
        let got = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, 1024, 0) }
        guard got >= 4 else { return nil }
        return Array(buffer[0..<got])
    }

    // The question, in the bytes of a dns message.
    private static func makeQuery(name: String) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes += [0x12, 0x34]                          // the id
        bytes += [0x01, 0x00]                          // a standard question, and it wants the answer
        bytes += [0x00, 0x01]                          // one question
        bytes += [0x00, 0x00, 0x00, 0x00, 0x00, 0x00]  // no answer, no authority, nothing else
        for label in name.split(separator: ".") {
            bytes.append(UInt8(label.utf8.count))
            bytes += Array(label.utf8)
        }
        bytes.append(0)                               // the end of the name
        bytes += [0x00, 0x01]                          // an address
        bytes += [0x00, 0x01]                          // of the internet
        return bytes
    }
}
