import Foundation
import CryptoKit
import CommonCrypto

// The name a client says in the first datagrams of QUIC.
//
// The gateway mode gives the clients of the network the address of this
// machine, so the traffic of the web arrives without the name of the place it
// wants. For tcp the name is read from the tls handshake. A quic connection
// begins with an Initial packet whose payload is a tls ClientHello, protected
// with keys derived from the connection id of the packet itself. The keys are
// not a secret: anyone who sees the packet derives them from the same bytes,
// and the name is in the ClientHello behind them.
//
// A modern ClientHello (with a post-quantum key share, for example) does not
// fit in one datagram. The client puts it into CRYPTO frames of several
// Initial packets, and the frames name their offsets in one stream. The
// stream below keeps the pieces until the greeting is whole and then reads
// the name out of it.
//
// This file is pure packet work: it can be compiled and tested without
// NetworkExtension, and the tests hand it packets made by a real client.
enum QUICInitial {

    // The version numbers whose packet protection is known here: QUIC v1
    // (RFC 9001) and QUIC v2 (RFC 9369).
    private static let version1: UInt32 = 0x0000_0001
    private static let version2: UInt32 = 0x6b33_43cf

    private struct Layout {
        let salt: [UInt8]
        let keyLabel: String
        let ivLabel: String
        let hpLabel: String
    }

    private static let layout1 = Layout(
        salt: [0x38, 0x76, 0x2c, 0xf7, 0xf5, 0x59, 0x34, 0xb3, 0x4d, 0x17, 0x9a, 0xe6,
               0xa4, 0xc8, 0x0c, 0xad, 0xcc, 0xbb, 0x7f, 0x0a],
        keyLabel: "quic key", ivLabel: "quic iv", hpLabel: "quic hp")

    private static let layout2 = Layout(
        salt: [0x0d, 0xed, 0xe3, 0xde, 0xf7, 0x00, 0xa6, 0xdb, 0x81, 0x93, 0x81, 0xbe,
               0x6e, 0x26, 0x9d, 0xcb, 0xf9, 0xbd, 0x2e, 0xd9],
        keyLabel: "quicv2 key", ivLabel: "quicv2 iv", hpLabel: "quicv2 hp")

    // The largest greeting that is kept for one flow. A ClientHello is a few
    // kilobytes at most; a broken stream must not grow without a bound.
    private static let streamLimit = 65536

    // The answer of one datagram for the stream of a flow.
    enum Status: Equatable {
        // The datagram is not the beginning of a quic connection.
        case notQUIC
        // It is quic, and the greeting is not whole yet.
        case waiting
        // The greeting is whole and names this place.
        case name(String)
    }

    // The pieces of the greeting of one flow.
    struct Stream {
        private var segments: [(offset: Int, data: Data)] = []
        private var started = false
        private var resolved: String?

        // One more datagram of the flow.
        mutating func add(datagram: Data) -> Status {
            let scan = QUICInitial.scan(datagram)
            if let scan {
                if scan.isInitial {
                    started = true
                }
                if !scan.fragments.isEmpty {
                    for fragment in scan.fragments {
                        add(offset: fragment.offset, data: fragment.data)
                    }
                }
            }
            if let name = resolved {
                return .name(name)
            }
            if started {
                if let name = greetingName() {
                    resolved = name
                    return .name(name)
                }
                return .waiting
            }
            return .notQUIC
        }

        private mutating func add(offset: Int, data: Data) {
            guard offset >= 0, offset <= QUICInitial.streamLimit, !data.isEmpty else { return }
            guard offset + data.count <= QUICInitial.streamLimit else { return }
            if segments.contains(where: { $0.offset == offset && $0.data == data }) { return }
            segments.append((offset: offset, data: data))
            segments.sort { $0.offset < $1.offset }
        }

        // The bytes from the start of the stream that are all there.
        private func contiguous() -> Data {
            var out = Data()
            var expecting = 0
            for segment in segments {
                if segment.offset > expecting { break }
                let end = segment.offset + segment.data.count
                guard end > expecting else { continue }
                let start = expecting - segment.offset
                out.append(segment.data.subdata(in: start..<segment.data.count))
                expecting = end
                if out.count > QUICInitial.streamLimit { break }
            }
            return out
        }

        private func greetingName() -> String? {
            let crypto = contiguous()
            guard crypto.count >= 4 else { return nil }
            let b = [UInt8](crypto.prefix(4))
            guard b[0] == 0x01 else { return nil }
            let length = Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
            guard length > 0, crypto.count >= 4 + length else { return nil }
            return TLSClientHello.serverName(inHandshake: Data(crypto.prefix(4 + length)))
        }
    }

    // The name the client says in one datagram, when the whole greeting is in
    // it. The stream above is the way for a greeting that is split up.
    static func serverName(in data: Data) -> String? {
        var stream = Stream()
        if case .name(let name) = stream.add(datagram: data) {
            return name
        }
        return nil
    }

    // MARK: - one packet

    private struct Scan {
        let isInitial: Bool
        let fragments: [(offset: Int, data: Data)]
    }

    // The CRYPTO pieces of the first packet of a datagram, if the datagram
    // begins with a QUIC Initial packet of a version known here. A datagram
    // that is not one of those is nil.
    private static func scan(_ data: Data) -> Scan? {
        let b = [UInt8](data)
        guard b.count >= 7 else { return nil }

        // The bits of the long header: the header form, the fixed bit, and the
        // type. Only an Initial packet carries the ClientHello. The two
        // versions number the types differently: Initial is 0 in version 1
        // and 1 in version 2.
        let first = b[0]
        guard first & 0x80 != 0, first & 0x40 != 0 else { return nil }

        let version = UInt32(b[1]) << 24 | UInt32(b[2]) << 16 | UInt32(b[3]) << 8 | UInt32(b[4])
        let layout: Layout
        let initialType: UInt8
        switch version {
        case version1:
            layout = layout1
            initialType = 0
        case version2:
            layout = layout2
            initialType = 1
        default:
            return nil
        }
        guard (first >> 4) & 0x03 == initialType else { return nil }

        var i = 5
        guard i < b.count else { return nil }
        let dcidLength = Int(b[i])
        i += 1
        guard dcidLength > 0, i + dcidLength <= b.count else { return nil }
        let dcid = Data(b[i..<(i + dcidLength)])
        i += dcidLength

        guard i < b.count else { return nil }
        let scidLength = Int(b[i])
        i += 1
        guard i + scidLength <= b.count else { return nil }
        i += scidLength

        guard let token = varint(b, i) else { return nil }
        i = token.next
        guard token.value <= UInt64(b.count - i) else { return nil }
        i += Int(token.value)

        guard let length = varint(b, i) else { return nil }
        i = length.next
        let pnOffset = i
        guard length.value >= 20, length.value <= UInt64(b.count - i) else { return nil }
        let payloadEnd = i + Int(length.value)

        // The keys of the client's Initial packet, from the connection id.
        let initialSecret = hmac(key: Data(layout.salt), data: dcid)
        let clientSecret = hkdfExpand(prk: initialSecret,
                                      info: labelInfo("tls13 client in", length: 32), length: 32)
        let key = [UInt8](hkdfExpand(prk: clientSecret,
                                     info: labelInfo("tls13 " + layout.keyLabel, length: 16), length: 16))
        let iv = [UInt8](hkdfExpand(prk: clientSecret,
                                    info: labelInfo("tls13 " + layout.ivLabel, length: 12), length: 12))
        let hp = [UInt8](hkdfExpand(prk: clientSecret,
                                    info: labelInfo("tls13 " + layout.hpLabel, length: 16), length: 16))

        // The sample starts four bytes after the packet number field, and it
        // is masked with one block of AES-ECB under the header key.
        guard pnOffset + 4 + 16 <= payloadEnd else { return nil }
        let sample = Array(b[(pnOffset + 4)..<(pnOffset + 20)])
        guard let mask = aesECB(sample, key: hp), mask.count >= 16 else { return nil }

        // The protection of the first byte hides the length of the packet
        // number in its two lowest bits.
        let firstUnmasked = b[0] ^ (mask[0] & 0x0f)
        let pnLength = Int(firstUnmasked & 0x03) + 1
        guard pnOffset + pnLength <= payloadEnd else { return nil }
        var packetNumber: UInt64 = 0
        for j in 0..<pnLength {
            packetNumber = (packetNumber << 8) | UInt64(b[pnOffset + j] ^ mask[1 + j])
        }

        var header = Array(b[0..<(pnOffset + pnLength)])
        header[0] = firstUnmasked
        for j in 0..<pnLength {
            header[pnOffset + j] = b[pnOffset + j] ^ mask[1 + j]
        }

        let cipherStart = pnOffset + pnLength
        guard cipherStart + 16 <= payloadEnd else { return nil }
        let ciphertext = Data(b[cipherStart..<(payloadEnd - 16)])
        let tag = Data(b[(payloadEnd - 16)..<payloadEnd])

        var nonce = iv
        for j in 0..<8 {
            let shift = UInt64(8 * (7 - j))
            nonce[4 + j] ^= UInt8((packetNumber >> shift) & 0xff)
        }

        guard let sealed = try? AES.GCM.SealedBox(nonce: try AES.GCM.Nonce(data: Data(nonce)),
                                                  ciphertext: ciphertext, tag: tag),
              let plain = try? AES.GCM.open(sealed, using: SymmetricKey(data: Data(key)),
                                            authenticating: Data(header)) else {
            return nil
        }

        let fragments = cryptoFragments([UInt8](plain))
        guard let fragments else { return nil }
        return Scan(isInitial: true, fragments: fragments)
    }

    // The frames: padding and pings carry nothing, acknowledgements and
    // connection closes carry no greeting, and the greeting is in CRYPTO.
    private static func cryptoFragments(_ plainBytes: [UInt8]) -> [(offset: Int, data: Data)]? {
        var p = 0
        var fragments: [(offset: Int, data: Data)] = []
        while p < plainBytes.count {
            guard let frame = varint(plainBytes, p) else { return nil }
            p = frame.next
            switch frame.value {
            case 0x00, 0x01:
                // padding and ping, with no body
                break
            case 0x02, 0x03:
                // ACK, and ACK with the three counters of ECN
                guard let largest = varint(plainBytes, p) else { return nil }
                p = largest.next
                guard let delay = varint(plainBytes, p) else { return nil }
                p = delay.next
                guard let ranges = varint(plainBytes, p) else { return nil }
                p = ranges.next
                guard let firstRange = varint(plainBytes, p) else { return nil }
                p = firstRange.next
                guard ranges.value <= 1000 else { return nil }
                for _ in 0..<ranges.value {
                    guard let gap = varint(plainBytes, p) else { return nil }
                    p = gap.next
                    guard let span = varint(plainBytes, p) else { return nil }
                    p = span.next
                }
                if frame.value == 0x03 {
                    for _ in 0..<3 {
                        guard let ecn = varint(plainBytes, p) else { return nil }
                        p = ecn.next
                    }
                }
            case 0x06:
                // CRYPTO: the offset, the length, and the bytes of the stream
                guard let offset = varint(plainBytes, p) else { return nil }
                p = offset.next
                guard let length = varint(plainBytes, p) else { return nil }
                p = length.next
                guard length.value <= UInt64(plainBytes.count - p) else { return nil }
                guard offset.value <= UInt64(streamLimit) else { return nil }
                let part = Data(plainBytes[p..<(p + Int(length.value))])
                p += Int(length.value)
                if !part.isEmpty {
                    fragments.append((offset: Int(offset.value), data: part))
                }
            default:
                return nil
            }
        }
        return fragments
    }

    // MARK: - the bytes of the packet

    private struct Varint {
        let value: UInt64
        let next: Int
    }

    // A variable length integer: the two highest bits say how many bytes it
    // takes, and the rest of the bits are the number.
    private static func varint(_ b: [UInt8], _ start: Int) -> Varint? {
        guard start >= 0, start < b.count else { return nil }
        let length = 1 << Int(b[start] >> 6)
        guard start + length <= b.count else { return nil }
        var value = UInt64(b[start] & 0x3f)
        if length > 1 {
            for k in 1..<length {
                value = (value << 8) | UInt64(b[start + k])
            }
        }
        return Varint(value: value, next: start + length)
    }

    // MARK: - the protection of the packet

    private static func hmac(key: Data, data: Data) -> Data {
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    // HKDF-Expand with the info of a tls label: the length, "tls13 " and the
    // name, and an empty context.
    private static func labelInfo(_ label: String, length: Int) -> Data {
        let bytes = Array(label.utf8)
        var info = Data([UInt8((length >> 8) & 0xff), UInt8(length & 0xff), UInt8(bytes.count)])
        info.append(contentsOf: bytes)
        info.append(0)
        return info
    }

    private static func hkdfExpand(prk: Data, info: Data, length: Int) -> Data {
        var output = Data()
        var previous = Data()
        var counter: UInt8 = 1
        while output.count < length {
            var input = Data()
            input.append(previous)
            input.append(info)
            input.append(counter)
            previous = hmac(key: prk, data: input)
            output.append(previous)
            counter = counter &+ 1
        }
        return Data(output.prefix(length))
    }

    // One block of AES-ECB under the header protection key. CommonCrypto is
    // the one that has the bare block cipher: CryptoKit wants a mode.
    private static func aesECB(_ block: [UInt8], key: [UInt8]) -> [UInt8]? {
        guard block.count == 16, key.count == 16 else { return nil }
        var out = [UInt8](repeating: 0, count: 16)
        var moved = 0
        let status = block.withUnsafeBytes { blockRaw -> CCCryptorStatus in
            key.withUnsafeBytes { keyRaw -> CCCryptorStatus in
                var outMutable = out
                let result = CCCrypt(CCOperation(kCCEncrypt),
                                     CCAlgorithm(kCCAlgorithmAES),
                                     CCOptions(kCCOptionECBMode),
                                     keyRaw.baseAddress, key.count, nil,
                                     blockRaw.baseAddress, block.count,
                                     &outMutable, outMutable.count, &moved)
                out = outMutable
                return result
            }
        }
        guard status == kCCSuccess, moved == 16 else { return nil }
        return out
    }
}
