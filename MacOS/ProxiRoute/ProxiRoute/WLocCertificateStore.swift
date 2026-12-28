import Foundation
import Security
import CryptoKit

enum WLocCertificateError: Error {
    case invalidHosts
    case fileSystem(String)
    case openssl(step: String, output: String)
    case missingFile(String)
    case profile(String)
    case tlsIdentity(String)

    var message: String {
        switch self {
        case .invalidHosts:
            return "At least one valid WLOC host name is required."
        case .fileSystem(let reason):
            return reason
        case .openssl(let step, let output):
            return output.isEmpty ? "openssl \(step) failed" : "openssl \(step): \(output)"
        case .missingFile(let name):
            return "The certificate file \(name) is missing."
        case .profile(let reason):
            return reason
        case .tlsIdentity(let reason):
            return reason
        }
    }
}

struct WLocCertificateMaterial {
    let rootCertificateDER: Data
    let mobileConfig: Data
    let fingerprint: String
}

// The local certificate authority of the WLOC portal.
//
// The root CA is generated once and kept, so the fingerprint the phone trusts
// does not change every time the app starts. The leaf certificate covers the
// WLOC hosts and is packaged with the root into proxy.p12 for the HTTPS proxy
// of the later phase. The private key and the password of the p12 never leave
// the private directory of the app and are never put on the portal.
final class WLocCertificateStore {

    let directory: URL
    private let openssl = "/usr/bin/openssl"

    init(directory: URL? = nil) {
        self.directory = directory ?? WLocCertificateStore.defaultDirectory()
    }

    static func defaultDirectory() -> URL {
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ProxiRoute/WLoc", isDirectory: true)
    }

    func ensureCertificates(hosts rawHosts: [String]) throws -> WLocCertificateMaterial {
        let hosts = WLocProtocol.normalizedHosts(rawHosts)
        guard !hosts.isEmpty, WLocProtocol.invalidHosts(in: rawHosts).isEmpty else {
            throw WLocCertificateError.invalidHosts
        }
        try prepareDirectory()
        let configURL = url("openssl.cnf")
        let formatURL = url("format.txt")
        let format = (try? String(contentsOf: formatURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let formatIsCurrent = format == "2"
        let caKey = url("ca.key")
        let caPem = url("ca.pem")
        let caDer = url("ca.der")
        let caExists = formatIsCurrent
            && FileManager.default.fileExists(atPath: caKey.path)
            && FileManager.default.fileExists(atPath: caPem.path)
        if !caExists {
            try write(Data(configuration(commonName: "ProxiRoute WLoc Root CA",
                                         hosts: hosts).utf8),
                      to: configURL, permissions: 0o600)
            try generateRootCA(configURL: configURL)
            try write(Data("2".utf8), to: formatURL, permissions: 0o600)
        } else if !FileManager.default.fileExists(atPath: caDer.path) {
            try runOpenSSL(["x509", "-in", caPem.path, "-outform", "DER", "-out", caDer.path])
        }
        try write(Data(configuration(commonName: hosts.first ?? "gs-loc.apple.com",
                                     hosts: hosts).utf8),
                  to: configURL, permissions: 0o600)

        let signature = hosts.joined(separator: ",")
        let signatureURL = url("hosts.txt")
        let storedSignature = (try? String(contentsOf: signatureURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let identityNames = ["server.key", "server.pem", "proxy.p12", "p12.password"]
        let identityExists = identityNames.allSatisfy {
            FileManager.default.fileExists(atPath: url($0).path)
        }
        if !(identityExists && storedSignature == signature) {
            try generateServerIdentity(configURL: configURL)
            try write(Data(signature.utf8), to: signatureURL, permissions: 0o600)
        }

        let rootDER: Data
        do {
            rootDER = try Data(contentsOf: caDer)
        } catch {
            throw WLocCertificateError.missingFile("ca.der")
        }
        guard !rootDER.isEmpty else {
            throw WLocCertificateError.missingFile("ca.der")
        }
        let fingerprint = sha256Hex(rootDER)
        let profile = try makeMobileConfig(rootDER: rootDER, fingerprint: fingerprint)
        return WLocCertificateMaterial(rootCertificateDER: rootDER,
                                       mobileConfig: profile,
                                       fingerprint: fingerprint)
    }

    private func url(_ name: String) -> URL {
        return directory.appendingPathComponent(name, isDirectory: false)
    }

    private func prepareDirectory() throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw WLocCertificateError.fileSystem("The WLOC certificate directory could not be created.")
        }
        try setPermissions(0o700, directory)
    }

    private func configuration(commonName: String, hosts: [String]) -> String {
        let altNames = hosts.enumerated().map { index, host in
            "DNS.\(index + 1) = \(host)"
        }.joined(separator: "\n")
        return """
        [req]
        distinguished_name = req_distinguished_name
        prompt = no

        [req_distinguished_name]
        C = CN
        O = ProxiRoute
        OU = ProxiRoute WLoc
        CN = \(commonName)

        [root_ca]
        basicConstraints = critical,CA:TRUE
        keyUsage = critical,keyCertSign,cRLSign
        subjectKeyIdentifier = hash
        authorityKeyIdentifier = keyid:always

        [server_cert]
        basicConstraints = critical,CA:FALSE
        keyUsage = critical,digitalSignature,keyEncipherment
        extendedKeyUsage = serverAuth
        subjectKeyIdentifier = hash
        authorityKeyIdentifier = keyid,issuer
        subjectAltName = @alt_names

        [alt_names]
        \(altNames)
        """
    }

    private func generateRootCA(configURL: URL) throws {
        let caKey = url("ca.key")
        let caPem = url("ca.pem")
        let caDer = url("ca.der")
        for name in ["ca.key", "ca.pem", "ca.der", "ca.srl",
                     "server.key", "server.csr", "server.pem",
                     "proxy.p12", "p12.password", "hosts.txt"] {
            try? FileManager.default.removeItem(at: url(name))
        }
        try runOpenSSL(["genrsa", "-out", caKey.path, "2048"])
        try setPermissions(0o600, caKey)
        try runOpenSSL([
            "req", "-x509", "-new", "-nodes", "-key", caKey.path,
            "-sha256", "-days", "3650", "-out", caPem.path,
            "-extensions", "root_ca", "-config", configURL.path
        ])
        try setPermissions(0o644, caPem)
        try runOpenSSL(["x509", "-in", caPem.path, "-outform", "DER", "-out", caDer.path])
    }

    private func generateServerIdentity(configURL: URL) throws {
        let serverKey = url("server.key")
        let serverCSR = url("server.csr")
        let serverPem = url("server.pem")
        let p12 = url("proxy.p12")
        let passwordURL = url("p12.password")
        let caPem = url("ca.pem")
        let caKey = url("ca.key")
        let caSerial = url("ca.srl")
        try? FileManager.default.removeItem(at: serverCSR)
        try? FileManager.default.removeItem(at: serverPem)
        try? FileManager.default.removeItem(at: p12)

        try runOpenSSL(["genrsa", "-out", serverKey.path, "2048"])
        try setPermissions(0o600, serverKey)
        try runOpenSSL([
            "req", "-new", "-key", serverKey.path, "-out", serverCSR.path,
            "-config", configURL.path
        ])
        let secret = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        try write(Data(secret.utf8), to: passwordURL, permissions: 0o600)
        try runOpenSSL([
            "x509", "-req", "-in", serverCSR.path,
            "-CA", caPem.path, "-CAkey", caKey.path,
            "-CAserial", caSerial.path, "-CAcreateserial",
            "-out", serverPem.path, "-days", "825", "-sha256",
            "-extensions", "server_cert", "-extfile", configURL.path
        ])
        try setPermissions(0o644, serverPem)
        try runOpenSSL([
            "pkcs12", "-export", "-inkey", serverKey.path,
            "-in", serverPem.path, "-certfile", caPem.path,
            "-out", p12.path,
            "-name", "ProxiRoute WLoc Proxy",
            "-caname", "ProxiRoute WLoc Root CA",
            "-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-3DES",
            "-macalg", "sha1", "-passout", "file:\(passwordURL.path)"
        ])
        try setPermissions(0o600, p12)
        try? FileManager.default.removeItem(at: serverCSR)
    }

    private func runOpenSSL(_ arguments: [String]) throws {
        let step = arguments.first ?? "openssl"
        guard let answer = ToolRunner.run(openssl, arguments) else {
            throw WLocCertificateError.openssl(step: step, output: "openssl could not be started")
        }
        guard answer.succeeded else {
            let text = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
            throw WLocCertificateError.openssl(step: step, output: String(text.suffix(400)))
        }
    }

    func loadTLSIdentityChain() throws -> [Any] {
        let p12Data: Data
        let password: String
        do {
            p12Data = try Data(contentsOf: url("proxy.p12"))
            password = try String(contentsOf: url("p12.password"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            throw WLocCertificateError.missingFile("proxy.p12")
        }
        var imported: CFArray?
        let status = SecPKCS12Import(
            p12Data as CFData,
            [kSecImportExportPassphrase as String: password] as CFDictionary,
            &imported)
        guard status == errSecSuccess,
              let items = imported as? [[String: Any]],
              let first = items.first,
              let rawIdentity = first[kSecImportItemIdentity as String] else {
            throw WLocCertificateError.tlsIdentity("The proxy identity could not be imported (\(status)).")
        }
        let identity = rawIdentity as! SecIdentity
        var chain: [Any] = [identity]
        var leaf: SecCertificate?
        _ = SecIdentityCopyCertificate(identity, &leaf)
        if let certificates = first[kSecImportItemCertChain as String] as? [SecCertificate] {
            for certificate in certificates {
                if let leaf, CFEqual(certificate, leaf) { continue }
                chain.append(certificate)
            }
        }
        return chain
    }

    private func makeMobileConfig(rootDER: Data, fingerprint: String) throws -> Data {
        let suffix = String(fingerprint.prefix(16)).lowercased()
        let identifier = "com.sdpong.ProxiRoute.wloc.rootca.\(suffix)"
        let certificatePayload: [String: Any] = [
            "PayloadType": "com.apple.security.root",
            "PayloadVersion": 1,
            "PayloadIdentifier": identifier + ".certificate",
            "PayloadUUID": WLocCertificateStore.stableUUID(seed: "certificate:" + fingerprint),
            "PayloadDisplayName": "ProxiRoute WLoc Root CA",
            "PayloadDescription": "ProxiRoute WLoc root certificate for authorized testing.",
            "PayloadCertificateFileName": WLocProtocol.caCertificateFileName,
            "PayloadContent": rootDER
        ]
        let profile: [String: Any] = [
            "PayloadContent": [certificatePayload],
            "PayloadDescription": "Trust the ProxiRoute WLoc root certificate for authorized Wi-Fi Calling location testing. This profile does not change carrier E911 data or the real GPS position.",
            "PayloadDisplayName": "ProxiRoute WLoc Root CA",
            "PayloadIdentifier": identifier,
            "PayloadOrganization": "ProxiRoute",
            "PayloadRemovalDisallowed": false,
            "PayloadScope": "User",
            "PayloadType": "Configuration",
            "PayloadUUID": WLocCertificateStore.stableUUID(seed: "profile:" + fingerprint),
            "PayloadVersion": 1
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: profile,
                                                              format: .xml,
                                                              options: 0) else {
            throw WLocCertificateError.profile("The configuration profile could not be encoded.")
        }
        return data
    }

    private static func stableUUID(seed: String) -> String {
        var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        let parts = [
            String(hex.prefix(8)),
            String(hex.dropFirst(8).prefix(4)),
            String(hex.dropFirst(12).prefix(4)),
            String(hex.dropFirst(16).prefix(4)),
            String(hex.dropFirst(20).prefix(12))
        ]
        return parts.joined(separator: "-")
    }

    private func sha256Hex(_ data: Data) -> String {
        return SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
    }

    private func write(_ data: Data, to url: URL, permissions: Int) throws {
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw WLocCertificateError.fileSystem("\(url.lastPathComponent) could not be written.")
        }
        try setPermissions(permissions, url)
    }

    private func setPermissions(_ mode: Int, _ url: URL) throws {
        do {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        } catch {
            throw WLocCertificateError.fileSystem("The permissions of \(url.lastPathComponent) could not be set.")
        }
    }
}
