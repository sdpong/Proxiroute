import Foundation
import CommonCrypto
import CryptoKit

// WP01: optional passphrase encryption for exported profiles.
//
// The default export is redacted: it carries CredentialRef values and no
// password. A user who wants to move a profile with its secrets can encrypt
// the redacted JSON with a passphrase. The envelope is still JSON so the
// importer can recognise it by `format` before asking for the passphrase.
enum ProfileEncryption {
    static let format = "proxiroute-encrypted-profile"
    static let version = 1
    static let defaultIterations = 120_000
    static let minimumPassphraseLength = 1

    enum EncryptionError: Error, Equatable {
        case emptyPassphrase
        case notEncrypted
        case unsupportedFormat
        case wrongPassphrase
        case brokenPayload
        case cryptoFailed
    }

    struct Envelope: Codable, Equatable {
        var format: String
        var version: Int
        var kdf: String
        var iterations: Int
        var salt: String
        var nonce: String
        var ciphertext: String
        var tag: String
    }

    static func isEncrypted(_ data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (obj["format"] as? String) == format
    }

    static func encrypt(_ plaintext: Data, passphrase: String, iterations: Int = defaultIterations) throws -> Data {
        guard passphrase.count >= minimumPassphraseLength else { throw EncryptionError.emptyPassphrase }
        guard iterations > 0 else { throw EncryptionError.cryptoFailed }
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        let nonce = AES.GCM.Nonce()
        let sealed: AES.GCM.SealedBox
        do {
            sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        } catch {
            throw EncryptionError.cryptoFailed
        }
        let envelope = Envelope(format: format,
                                version: version,
                                kdf: "PBKDF2-HMAC-SHA256",
                                iterations: iterations,
                                salt: salt.base64EncodedString(),
                                nonce: Data(nonce).base64EncodedString(),
                                ciphertext: sealed.ciphertext.base64EncodedString(),
                                tag: sealed.tag.base64EncodedString())
        return try JSONEncoder().encode(envelope)
    }

    static func decrypt(_ data: Data, passphrase: String) throws -> Data {
        guard !passphrase.isEmpty else { throw EncryptionError.emptyPassphrase }
        guard isEncrypted(data) else { throw EncryptionError.notEncrypted }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw EncryptionError.brokenPayload
        }
        guard envelope.format == format, envelope.version == version,
              envelope.kdf == "PBKDF2-HMAC-SHA256", envelope.iterations > 0 else {
            throw EncryptionError.unsupportedFormat
        }
        guard let salt = Data(base64Encoded: envelope.salt),
              let nonceData = Data(base64Encoded: envelope.nonce),
              let ciphertext = Data(base64Encoded: envelope.ciphertext),
              let tag = Data(base64Encoded: envelope.tag),
              let nonce = try? AES.GCM.Nonce(data: nonceData) else {
            throw EncryptionError.brokenPayload
        }
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: envelope.iterations)
        guard let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag) else {
            throw EncryptionError.brokenPayload
        }
        do {
            return try AES.GCM.open(box, using: key)
        } catch {
            throw EncryptionError.wrongPassphrase
        }
    }

    private static func deriveKey(passphrase: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        var derived = [UInt8](repeating: 0, count: 32)
        let passwordBytes = Array(passphrase.utf8)
        let saltBytes = Array(salt)
        let rc = passwordBytes.withUnsafeBufferPointer { pwBuf in
            saltBytes.withUnsafeBufferPointer { saltBuf in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     pwBuf.baseAddress?.withMemoryRebound(to: Int8.self, capacity: passwordBytes.count) { $0 },
                                     passwordBytes.count,
                                     saltBuf.baseAddress?.withMemoryRebound(to: UInt8.self, capacity: saltBytes.count) { $0 },
                                     saltBytes.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                     UInt32(iterations),
                                     &derived,
                                     derived.count)
            }
        }
        guard rc == kCCSuccess else { throw EncryptionError.cryptoFailed }
        return SymmetricKey(data: Data(derived))
    }
}
