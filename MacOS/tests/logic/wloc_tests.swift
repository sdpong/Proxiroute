import Foundation
import Darwin
import Security

// The WLOC phase one: host list, PAC file, settings, LAN address selection,
// the local root CA and the HTTP portal that hands out the PAC, the profile
// and the root certificate. Compiled as main.swift by run.sh.

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("  FAIL \(name)")
    }
}

func check(_ ok: Bool, _ name: String) {
    check(name, ok)
}

setvbuf(stdout, nil, _IONBF, 0)

// ---------------------------------------------------------------- hosts and PAC

print("the hosts of the WLOC protocol:")

check(WLocProtocol.normalizeHost(" GS-Loc.Apple.COM. ") == "gs-loc.apple.com",
      "a host is trimmed, lowercased and loses its trailing dot")
check(WLocProtocol.normalizeHost("gsp-ssl.ls.apple.com") == "gsp-ssl.ls.apple.com",
      "the gsp host of the gateway list is a valid host")
check(WLocProtocol.normalizeHost("localhost") == nil,
      "a name without a dot is not a WLOC host")
check(WLocProtocol.normalizeHost("gs-loc.apple.com.evil\"") == nil,
      "a host with a quote is refused")
check(WLocProtocol.normalizeHost("gs-loc..apple.com") == nil,
      "a host with an empty label is refused")
check(WLocProtocol.normalizeHost("-bad.apple.com") == nil,
      "a label starting with a hyphen is refused")
check(WLocProtocol.normalizeHost("bad-.apple.com") == nil,
      "a label ending with a hyphen is refused")
check(WLocProtocol.normalizeHost("bad/apple.com") == nil,
      "a host with a slash is refused")
check(WLocProtocol.normalizeHost("") == nil, "an empty host is refused")

let splitHosts = WLocProtocol.splitHosts("gs-loc.apple.com, GS-LOC-CN.apple.com; gsp-ssl.ls.apple.com  extra.apple.com")
check(splitHosts.count == 4, "the host field is split on commas, semicolons and spaces")
check(WLocProtocol.normalizedHosts(["GS-Loc.Apple.com", "gs-loc.apple.com", "bad host"])
      == ["gs-loc.apple.com"], "the normalized host list dedupes and drops invalid entries")
check(WLocProtocol.invalidHosts(in: ["gs-loc.apple.com", "bad host", " "]) == ["bad host"],
      "the invalid entries are named")
check(WLocProtocol.invalidHosts(in: ["gs-loc.apple.com"]).isEmpty,
      "a valid host list has no invalid entries")

let pac = WLocProtocol.pacScript(proxyHost: "192.168.254.205", proxyPort: 18083,
                                  hosts: ["GS-Loc.Apple.com", "gs-loc-cn.apple.com"])
check(pac != nil, "a PAC script is generated for a valid address and host list")
if let pac {
    check(pac.contains("host === \"gs-loc.apple.com\""),
          "the PAC matches the exact WLOC host")
    check(pac.contains("dnsDomainIs(host, \".gs-loc.apple.com\")"),
          "the PAC matches subdomains after a dot, not a suffix of another name")
    check(pac.contains("dnsDomainIs(host, \".gs-loc-cn.apple.com\")"),
          "the second WLOC host is in the PAC")
    check(pac.contains("return \"PROXY 192.168.254.205:18083; DIRECT\";"),
          "the PAC sends WLOC hosts to the proxy port with a DIRECT fallback")
    check(pac.contains("return \"DIRECT\";"),
          "every other request of the phone stays DIRECT")
    check(!pac.contains("gs-loc.apple.com.evil"), "no other name is added to the PAC")
}
check(WLocProtocol.pacScript(proxyHost: "192.168.1.2\"; alert(1); //", proxyPort: 18083,
                              hosts: ["gs-loc.apple.com"]) == nil,
      "a proxy address that would break the PAC string is refused")
check(WLocProtocol.pacScript(proxyHost: "192.168.1.2", proxyPort: 0,
                              hosts: ["gs-loc.apple.com"]) == nil,
      "a port of zero is refused")
check(WLocProtocol.pacScript(proxyHost: "192.168.1.2", proxyPort: 70000,
                              hosts: ["gs-loc.apple.com"]) == nil,
      "a port above 65535 is refused")
check(WLocProtocol.pacScript(proxyHost: "192.168.1.2", proxyPort: 18083,
                              hosts: ["bad host"]) == nil,
      "an empty normalized host list is refused")

check(WLocProtocol.route(forPath: "/") == .status, "the root of the portal is the status page")
check(WLocProtocol.route(forPath: "/wloc.pac") == .pac, "the PAC path is served")
check(WLocProtocol.route(forPath: "/wloc.pac?token=1") == .pac, "the query string is ignored")
check(WLocProtocol.route(forPath: "/wloc-ca.mobileconfig") == .mobileConfig,
      "the profile path is served")
check(WLocProtocol.route(forPath: "/wloc-ca.cer") == .caCertificate,
      "the root certificate path is served")
check(WLocProtocol.route(forPath: "/wloc-ca.key") == .notFound,
      "a private file name is never a route")
check(WLocProtocol.route(forPath: "/../wloc.pac") == .notFound,
      "a path traversal is not a route")

check(WLocProtocol.hostMatches("gs-loc.apple.com", hosts: WLocProtocol.defaultHosts),
      "an exact WLOC host matches")
check(WLocProtocol.hostMatches("edge.gs-loc.apple.com", hosts: WLocProtocol.defaultHosts),
      "a subdomain of a WLOC host matches")
check(!WLocProtocol.hostMatches("gs-loc.apple.com.evil.org", hosts: WLocProtocol.defaultHosts),
      "a suffix of another name does not match")
check(!WLocProtocol.hostMatches("evilgs-loc.apple.com", hosts: WLocProtocol.defaultHosts),
      "a name that only ends with the host name does not match")
check(WLocProtocol.isWLocPath("/clls/wloc"), "the WLOC path is recognized")
check(WLocProtocol.isWLocPath("/clls/wloc?foo=1"), "the WLOC path with a query is recognized")
check(!WLocProtocol.isWLocPath("/clls/wloc/extra"), "another path under WLOC is not the endpoint")

// ---------------------------------------------------------------- settings

print("the settings of the portal:")

let suiteName = "com.sdpong.ProxiRoute.wloc.tests.\(UUID().uuidString)"
if let defaults = UserDefaults(suiteName: suiteName) {
    defaults.removePersistentDomain(forName: suiteName)
    let loaded = WLocSettings.load(from: defaults)
    check(loaded == WLocSettings(), "an empty preference store gives the default settings")
    check(loaded.hosts == WLocProtocol.defaultHosts,
          "the default host list is the WLOC host list")
    check(loaded.port == 18888, "the default virtual PAC proxy port is 18888")

    var changed = WLocSettings()
    changed.enabled = true
    changed.hosts = ["GS-LOC.APPLE.COM", "gs-loc.apple.com", " example.apple.com "]
    let normalized = changed.normalized()
    check(normalized.hosts == ["gs-loc.apple.com", "example.apple.com"],
          "normalizing a settings list lowercases and dedupes the hosts")
    normalized.save(to: defaults)
    let reloaded = WLocSettings.load(from: defaults)
    check(reloaded == normalized, "the settings round trip through the preferences")
    check(reloaded.enabled,
          "the saved enabled flag comes back")
    defaults.removePersistentDomain(forName: suiteName)
} else {
    check("a preference suite could be made", false)
}

var badSettings = WLocSettings()
badSettings.hosts = []
check(badSettings.problem() == .hosts, "an empty host list is refused")
badSettings.hosts = ["gs-loc.apple.com", "bad host"]
check(badSettings.problem() == .hosts, "an invalid host entry is refused")
badSettings.hosts = WLocProtocol.defaultHosts
check(badSettings.problem() == nil, "the default settings have no problem")
check(badSettings.lockedLocation() == nil, "the location rewrite is off by default")

var locationSettings = WLocSettings()
locationSettings.rewriteLocation = true
locationSettings.latitude = 39.9042
locationSettings.longitude = 116.4074
locationSettings.altitude = 10
locationSettings.horizontalAccuracy = 4
locationSettings.verticalAccuracy = 10
check(locationSettings.problem() == nil, "valid location settings have no problem")
check(locationSettings.lockedLocation() == WLocLockedLocation(latitude: 39.9042,
                                                              longitude: 116.4074,
                                                              altitude: 10,
                                                              horizontalAccuracy: 4,
                                                              verticalAccuracy: 10),
      "the locked location is built from the settings")
var badLocation = locationSettings
badLocation.latitude = 91
check(badLocation.problem() == .location, "a latitude above 90 is refused")
badLocation = locationSettings
badLocation.longitude = -181
check(badLocation.problem() == .location, "a longitude below -180 is refused")
badLocation = locationSettings
badLocation.horizontalAccuracy = -1
check(badLocation.problem() == .location, "a negative horizontal accuracy is refused")
badLocation = locationSettings
badLocation.altitude = Double.nan
check(badLocation.problem() == .location, "a NaN altitude is refused")
var badPort = locationSettings
badPort.port = 0
check(badPort.problem() == .port, "a zero PAC proxy port is refused")
badPort.port = 65536
check(badPort.problem() == .port, "a PAC proxy port above 65535 is refused")

let oldSettingsJSON = Data("{\"enabled\":true,\"portalPort\":18082,\"proxyPort\":18083,\"hosts\":[\"gs-loc.apple.com\"]}".utf8)
if let oldSettings = try? JSONDecoder().decode(WLocSettings.self, from: oldSettingsJSON) {
    check(oldSettings.enabled && oldSettings.hosts == ["gs-loc.apple.com"],
          "a settings blob without the location fields still decodes")
    check(!oldSettings.rewriteLocation && oldSettings.latitude == 39.9042,
          "the missing location fields get safe defaults")
    check(oldSettings.port == 18888,
          "a settings blob without the port field gets the default virtual PAC proxy port")
    check((try? JSONEncoder().encode(oldSettings)) != nil,
          "the decoded settings encode again")
} else {
    check("an older settings blob decodes", false)
}

// ---------------------------------------------------------------- LAN address

print("the LAN address of the portal:")

let entries = [
    LocalAddresses.Entry(address: "198.18.0.1", name: "utun4"),
    LocalAddresses.Entry(address: "169.254.10.20", name: "en7"),
    LocalAddresses.Entry(address: "10.0.0.8", name: "en5"),
    LocalAddresses.Entry(address: "192.168.254.205", name: "en0"),
    LocalAddresses.Entry(address: "192.168.1.9", name: "awdl0"),
    LocalAddresses.Entry(address: "172.16.0.4", name: "bridge0")
]
check(!WLocNetwork.isEligible(entries[0]), "the utun address of the app is not a LAN address")
check(!WLocNetwork.isEligible(entries[1]), "a link-local address is not a LAN address")
check(!WLocNetwork.isEligible(entries[4]), "awdl is not a LAN address")
check(!WLocNetwork.isEligible(entries[5]), "a bridge is not a LAN address")
check(WLocNetwork.isEligible(entries[3]), "the Wi-Fi address is a LAN address")
check(WLocNetwork.chooseLANAddress(entries: entries) == "192.168.254.205",
      "en0 is preferred over the other interfaces")
check(WLocNetwork.chooseLANAddress(entries: entries, preferredInterface: "en5") == "10.0.0.8",
      "the gateway interface is preferred over en0")
check(WLocNetwork.chooseLANAddress(entries: entries, preferredInterface: "utun4") == "192.168.254.205",
      "a preferred interface that is not eligible is skipped")
check(WLocNetwork.chooseLANAddress(entries: [entries[0], entries[1], entries[4]]) == nil,
      "no eligible address gives no address")

// ---------------------------------------------------------------- certificate store

print("the certificate store:")

let tempDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent("proxiroute-wloc-test-\(UUID().uuidString)", isDirectory: true)
defer { try? FileManager.default.removeItem(at: tempDirectory) }
let store = WLocCertificateStore(directory: tempDirectory)

func mode(of url: URL) -> Int? {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.posixPermissions] as? Int).map { $0 & 0o777 }
}

var material: WLocCertificateMaterial?
do {
    material = try store.ensureCertificates(hosts: WLocProtocol.defaultHosts)
    check("the certificates are generated", true)
} catch {
    check("the certificates are generated: \(error)", false)
}

if let material {
    check(!material.rootCertificateDER.isEmpty, "the root CA DER is not empty")
    check(material.fingerprint.count == 64
          && material.fingerprint.allSatisfy { $0.isHexDigit || ("A"..."F").contains($0) },
          "the root CA fingerprint is a SHA-256 hex string")
    check(mode(of: tempDirectory) == 0o700, "the certificate directory is 0700")
    for name in ["ca.key", "ca.pem", "ca.der", "server.key", "server.pem",
                 "proxy.p12", "p12.password", "openssl.cnf", "format.txt"] {
        check(FileManager.default.fileExists(atPath: store.directory.appendingPathComponent(name).path),
              "\(name) is in the certificate directory")
    }
    if let caAnswer = ToolRunner.run("/usr/bin/openssl",
                                     ["x509", "-in", store.directory.appendingPathComponent("ca.pem").path,
                                      "-noout", "-subject"]),
       let serverAnswer = ToolRunner.run("/usr/bin/openssl",
                                         ["x509", "-in", store.directory.appendingPathComponent("server.pem").path,
                                          "-noout", "-subject"]) {
        check(caAnswer.succeeded && caAnswer.text.contains("ProxiRoute WLoc Root CA"),
              "the root CA subject names the root CA")
        check(serverAnswer.succeeded && serverAnswer.text.contains("CN=gs-loc.apple.com"),
              "the server certificate subject names the WLOC host")
        check(caAnswer.text != serverAnswer.text,
              "the root CA and the server certificate have different subjects")
    } else {
        check("openssl can read the certificate subjects", false)
    }
    do {
        let chain = try store.loadTLSIdentityChain()
        var leaf: SecCertificate?
        let identity = chain.first as! SecIdentity
        let status = SecIdentityCopyCertificate(identity, &leaf)
        check(chain.count == 2 && status == errSecSuccess && leaf != nil,
              "the proxy identity chain has the identity and the root CA")
    } catch {
        check("the proxy identity chain loads: \(error)", false)
    }
    check(mode(of: store.directory.appendingPathComponent("ca.key")) == 0o600,
          "the CA private key is 0600")
    check(mode(of: store.directory.appendingPathComponent("server.key")) == 0o600,
          "the server private key is 0600")
    check(mode(of: store.directory.appendingPathComponent("proxy.p12")) == 0o600,
          "the p12 is 0600")
    check(mode(of: store.directory.appendingPathComponent("p12.password")) == 0o600,
          "the p12 password file is 0600")

    if let plist = try? PropertyListSerialization.propertyList(from: material.mobileConfig,
                                                                 options: [],
                                                                 format: nil) as? [String: Any],
       let payloads = plist["PayloadContent"] as? [[String: Any]],
       let first = payloads.first {
        check(plist["PayloadType"] as? String == "Configuration",
              "the mobileconfig is a configuration profile")
        check(plist["PayloadScope"] as? String == "User",
              "the mobileconfig is for the user scope")
        check((plist["PayloadIdentifier"] as? String)?.contains("com.sdpong.ProxiRoute.wloc.rootca") == true,
              "the mobileconfig has a ProxiRoute identifier")
        check(first["PayloadType"] as? String == "com.apple.security.root",
              "the profile installs a root certificate")
        check(first["PayloadContent"] as? Data == material.rootCertificateDER,
              "the profile carries the root CA DER")
        check(first["PayloadUUID"] as? String != nil && plist["PayloadUUID"] as? String != nil,
              "the profile and its payload have UUIDs")
        let profileText = String(decoding: material.mobileConfig, as: UTF8.self)
        check(!profileText.contains("applicationaccess"),
              "the phase one profile has no application access restriction")
        check(!profileText.contains("allowOTAPKIUpdates"),
              "the phase one profile does not disable OTA PKI updates")
    } else {
        check("the mobileconfig is a valid property list", false)
    }

    let caDER = material.rootCertificateDER
    let caKeyBefore = try? Data(contentsOf: store.directory.appendingPathComponent("ca.key"))
    var second: WLocCertificateMaterial?
    do {
        second = try store.ensureCertificates(hosts: WLocProtocol.defaultHosts)
    } catch {
        check("the second load succeeds: \(error)", false)
    }
    if let second {
        check(second.fingerprint == material.fingerprint,
              "the root CA fingerprint stays the same across loads")
        check(second.rootCertificateDER == caDER, "the root CA DER stays the same across loads")
        check(second.mobileConfig == material.mobileConfig,
              "the mobileconfig is deterministic for the same root CA")
        let caKeyAfter = try? Data(contentsOf: store.directory.appendingPathComponent("ca.key"))
        check(caKeyBefore != nil && caKeyAfter == caKeyBefore,
              "the CA private key is not regenerated")
    }

    let serverPem = store.directory.appendingPathComponent("server.pem")
    let firstServerPem = try? Data(contentsOf: serverPem)
    if let answer = ToolRunner.run("/usr/bin/openssl",
                                   ["x509", "-in", serverPem.path, "-noout", "-text"]) {
        check(answer.succeeded && answer.text.contains("DNS:gs-loc.apple.com")
              && answer.text.contains("DNS:gs-loc-cn.apple.com")
              && answer.text.contains("DNS:gsp-ssl.ls.apple.com"),
              "the server certificate covers the WLOC hosts")
        check(answer.text.contains("CA:FALSE") && answer.text.contains("TLS Web Server Authentication"),
              "the server certificate is a server certificate, not a CA")
    } else {
        check("openssl can read the server certificate", false)
    }

    let p12 = store.directory.appendingPathComponent("proxy.p12")
    let passwordURL = store.directory.appendingPathComponent("p12.password")
    if let p12Data = try? Data(contentsOf: p12),
       let password = try? String(contentsOf: passwordURL, encoding: .utf8) {
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        check(p12Data.count > 1000 && trimmed.count >= 32,
              "the p12 and its password were written")
        if let answer = ToolRunner.run("/usr/bin/openssl",
                                       ["pkcs12", "-info", "-noout", "-in", p12.path,
                                        "-passin", "file:\(passwordURL.path)"]) {
            check(answer.succeeded, "openssl reads the p12 with the stored password")
        } else {
            check("openssl can read the p12", false)
        }
    } else {
        check("the p12 and its password exist", false)
    }

    var changedHosts: WLocCertificateMaterial?
    do {
        changedHosts = try store.ensureCertificates(hosts: ["gs-loc.apple.com", "extra.apple.com"])
    } catch {
        check("the certificates can be regenerated for another host list: \(error)", false)
    }
    if let changedHosts {
        check(changedHosts.fingerprint == material.fingerprint,
              "a host list change keeps the root CA")
        let secondServerPem = try? Data(contentsOf: serverPem)
        check(firstServerPem != nil && secondServerPem != firstServerPem,
              "a host list change regenerates the server certificate")
        if let answer = ToolRunner.run("/usr/bin/openssl",
                                       ["x509", "-in", serverPem.path, "-noout", "-text"]) {
            check(answer.text.contains("DNS:extra.apple.com"),
                  "the regenerated server certificate covers the new host")
        }
    }
}

do {
    _ = try store.ensureCertificates(hosts: ["bad host"])
    check("an invalid host list is refused by the certificate store", false)
} catch WLocCertificateError.invalidHosts {
    check("an invalid host list is refused by the certificate store", true)
} catch {
    check("an invalid host list gives the invalid host error: \(error)", false)
}
check(!WLocCertificateError.invalidHosts.message.isEmpty,
      "the certificate error gives a message for the window")

// ---------------------------------------------------------------- portal content

print("the portal content:")

func splitResponse(_ data: Data) -> (head: String, body: Data)? {
    guard let range = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
    let head = String(decoding: data[data.startIndex..<range.lowerBound], as: UTF8.self)
    let body = Data(data[range.upperBound..<data.endIndex])
    return (head, body)
}

let fakePac = Data("function FindProxyForURL(url, host) { return \"DIRECT\"; }".utf8)
let fakeProfile = Data("<?xml version=\"1.0\"?><plist>fake profile</plist>".utf8)
let fakeCertificate = Data([0x30, 0x82, 0x01, 0x02, 0x03])
let fakeFingerprint = String(repeating: "A", count: 64)
let content = WLocPortalContent(pac: fakePac,
                                mobileConfig: fakeProfile,
                                certificate: fakeCertificate,
                                fingerprint: fakeFingerprint,
                                port: 18888)

func portalResponse(_ raw: String) -> (head: String, body: Data)? {
    guard let request = WLocPortalHTTP.parseRequest(Data(raw.utf8)) else { return nil }
    return splitResponse(content.response(for: request))
}

if let split = portalResponse("GET / HTTP/1.1\r\nHost: 192.168.254.205:18888\r\nConnection: close\r\n\r\n") {
    check(split.head.hasPrefix("HTTP/1.1 200 OK"), "the status page is 200")
    check(split.head.contains("Content-Type: text/html; charset=utf-8"),
          "the status page is HTML")
    let html = String(decoding: split.body, as: UTF8.self)
    check(html.contains("ProxiRoute WLOC Portal"), "the status page names the portal")
    check(html.contains("/wloc-ca.mobileconfig") && html.contains("/wloc-ca.cer")
          && html.contains("/wloc.pac"), "the status page links the three downloads")
    check(html.contains(fakeFingerprint), "the status page shows the CA fingerprint")
    check(html.contains("18888"), "the status page shows the shared proxy port")
    check(html.contains("E911") && html.contains("authorized"),
          "the status page carries the notice")
} else {
    check("the status page answers", false)
}

if let split = portalResponse("GET /wloc.pac?token=1 HTTP/1.1\r\nHost: 192.168.254.205:18888\r\nConnection: close\r\n\r\n") {
    check(split.head.hasPrefix("HTTP/1.1 200 OK"), "the PAC is 200")
    check(split.head.contains("Content-Type: application/x-ns-proxy-autoconfig"),
          "the PAC has the PAC content type")
    check(split.head.contains("Content-Length: \(fakePac.count)"),
          "the PAC has the right length")
    check(split.body == fakePac, "the PAC body is what the portal was given")
} else {
    check("the PAC answers", false)
}

if let split = portalResponse("GET /wloc-ca.mobileconfig HTTP/1.1\r\nHost: 192.168.254.205:18888\r\nConnection: close\r\n\r\n") {
    check(split.head.hasPrefix("HTTP/1.1 200 OK"), "the mobileconfig is 200")
    check(split.head.contains("Content-Type: application/x-apple-aspen-config"),
          "the mobileconfig has the Apple profile content type")
    check(split.head.contains("Content-Disposition: attachment; filename=\"ProxiRoute-WLoc-Root-CA.mobileconfig\""),
          "the mobileconfig is an attachment")
    check(split.body == fakeProfile, "the mobileconfig body is what the portal was given")
} else {
    check("the mobileconfig answers", false)
}

if let split = portalResponse("GET /wloc-ca.cer HTTP/1.1\r\nHost: 192.168.254.205:18888\r\nConnection: close\r\n\r\n") {
    check(split.head.hasPrefix("HTTP/1.1 200 OK"), "the root CA is 200")
    check(split.head.contains("Content-Type: application/x-x509-ca-cert"),
          "the root CA has the certificate content type")
    check(split.body == fakeCertificate, "the root CA body is what the portal was given")
} else {
    check("the root CA answers", false)
}

if let split = portalResponse("GET /missing HTTP/1.1\r\nHost: 192.168.254.205:18888\r\nConnection: close\r\n\r\n") {
    check(split.head.hasPrefix("HTTP/1.1 404 Not Found"), "an unknown path is 404")
} else {
    check("an unknown path answers", false)
}

if let split = portalResponse("POST /wloc.pac HTTP/1.1\r\nHost: 192.168.254.205:18888\r\nConnection: close\r\n\r\n") {
    check(split.head.hasPrefix("HTTP/1.1 405 Method Not Allowed"), "a POST is 405")
    check(split.head.contains("Allow: GET, HEAD"), "a POST is told what is allowed")
} else {
    check("a POST answers", false)
}

if let split = portalResponse("HEAD /wloc.pac HTTP/1.1\r\nHost: 192.168.254.205:18888\r\nConnection: close\r\n\r\n") {
    check(split.head.hasPrefix("HTTP/1.1 200 OK"), "a HEAD is 200")
    check(split.head.contains("Content-Length: \(fakePac.count)"),
          "a HEAD carries the length of the GET body")
    check(split.body.isEmpty, "a HEAD carries no body")
} else {
    check("a HEAD answers", false)
}

check(WLocPortalHTTP.parseRequest(Data("GET /wloc.pac HTTP/1.1\r\nHost: x\r\n\r\n".utf8))
      == WLocPortalHTTP.Request(method: "GET", path: "/wloc.pac"),
      "the request line is parsed")
check(WLocPortalHTTP.parseRequest(Data("get /wloc.pac HTTP/1.1\r\n\r\n".utf8))?.method == "GET",
      "the method is uppercased")
check(WLocPortalHTTP.parseRequest(Data("GET /wloc.pac?x=1 HTTP/1.1\r\n\r\n".utf8))?.path == "/wloc.pac",
      "the query string is left out of the path")
check(WLocPortalHTTP.parseRequest(Data("not a request\r\n\r\n".utf8)) == nil,
      "a malformed request line is refused")
check(WLocPortalHTTP.parseRequest(Data("GET http://example.com/ HTTP/1.1\r\n\r\n".utf8)) == nil,
      "an absolute target is refused")
check(WLocPortalHTTP.escapeHTML("<a&\"b>") == "&lt;a&amp;&quot;b&gt;",
      "the status page escapes HTML")

// ---------------------------------------------------------------- WLOC response builder

print("the WLOC response builder:")

func testUInt16(_ value: UInt16) -> Data {
    return Data([UInt8((value >> 8) & 0xff), UInt8(value & 0xff)])
}

func testUInt32(_ value: UInt32) -> Data {
    return Data([UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff),
                 UInt8((value >> 8) & 0xff), UInt8(value & 0xff)])
}

func testVarint(_ value: UInt64) -> Data {
    var remaining = value
    var out = Data()
    repeat {
        var byte = UInt8(remaining & 0x7f)
        remaining >>= 7
        if remaining != 0 { byte |= 0x80 }
        out.append(byte)
    } while remaining != 0
    return out
}

func testVarintField(_ number: Int, _ value: Int64) -> Data {
    var out = testVarint(UInt64((number << 3) | 0))
    out.append(testVarint(UInt64(bitPattern: value)))
    return out
}

func testLengthField(_ number: Int, _ value: Data) -> Data {
    var out = testVarint(UInt64((number << 3) | 2))
    out.append(testVarint(UInt64(value.count)))
    out.append(value)
    return out
}

func testARPCPayload(version: UInt16 = 1,
                     locale: String = "en_US",
                     app: String = "com.apple.locationd",
                     os: String = "17.0",
                     payload: Data) -> Data {
    var out = testUInt16(version)
    for text in [locale, app, os] {
        let bytes = Data(text.utf8)
        out.append(testUInt16(UInt16(bytes.count)))
        out.append(bytes)
    }
    out.append(testUInt32(1))
    out.append(testUInt32(UInt32(payload.count)))
    out.append(payload)
    return out
}

struct TestField {
    let number: Int
    let wireType: Int
    let value: Data
    let varint: UInt64
}

func testReadVarint(_ data: Data, offset: inout Int) -> UInt64? {
    var result: UInt64 = 0
    var shift: UInt64 = 0
    while true {
        guard offset < data.count, shift < 64 else { return nil }
        let byte = data[offset]
        offset += 1
        result |= UInt64(byte & 0x7f) << shift
        if byte & 0x80 == 0 { return result }
        shift += 7
    }
}

func testParseFields(_ data: Data) -> [TestField]? {
    var fields: [TestField] = []
    var offset = 0
    while offset < data.count {
        guard let tag = testReadVarint(data, offset: &offset) else { return nil }
        let number = Int(tag >> 3)
        let wireType = Int(tag & 7)
        guard number > 0 else { return nil }
        var value = Data()
        var varint: UInt64 = 0
        switch wireType {
        case 0:
            guard let parsed = testReadVarint(data, offset: &offset) else { return nil }
            varint = parsed
        case 2:
            guard let length = testReadVarint(data, offset: &offset),
                  length <= UInt64(data.count - offset) else { return nil }
            let count = Int(length)
            value = data.subdata(in: offset..<(offset + count))
            offset += count
        default:
            return nil
        }
        fields.append(TestField(number: number,
                                wireType: wireType,
                                value: value,
                                varint: varint))
    }
    return fields
}

func checkBuildError(_ name: String,
                     _ raw: Data,
                     _ location: WLocLockedLocation,
                     _ expected: WLocBuildError) {
    do {
        _ = try WLocResponseBuilder.buildResponseBody(fromRequestBody: raw, location: location)
        check(name, false)
    } catch let error as WLocBuildError {
        check(error == expected, name)
    } catch {
        check(name, false)
    }
}

let builderLocation = WLocLockedLocation(latitude: 39.9042,
                                         longitude: -122.4194,
                                         altitude: -5,
                                         horizontalAccuracy: 4,
                                         verticalAccuracy: 10)
let requestBSSID = "aa:bb:cc:dd:ee:ff"
let oldLocation = testVarintField(1, 123)
let requestDevice = testLengthField(1, Data(requestBSSID.utf8)) + testLengthField(2, oldLocation)
var requestProto = Data()
requestProto.append(testLengthField(2, requestDevice))
requestProto.append(testVarintField(3, 7))
requestProto.append(testVarintField(4, 2))
requestProto.append(testLengthField(5, Data("com.apple.locationd".utf8)))
requestProto.append(testLengthField(33, testLengthField(1, Data("17.0".utf8))))
let requestARPC = testARPCPayload(payload: requestProto)

if let response = try? WLocResponseBuilder.buildResponseBody(fromRequestBody: requestARPC,
                                                              location: builderLocation) {
    let prefix = Array(response.prefix(8))
    check(prefix == [0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00],
          "the response begins with the WLOC envelope prefix")
    if response.count >= 10 {
        let declared = (Int(response[8]) << 8) | Int(response[9])
        check(declared == response.count - 10, "the response length matches the protobuf body")
        let body = response.subdata(in: 10..<response.count)
        if let fields = testParseFields(body) {
            let wifiFields = fields.filter { $0.number == 2 && $0.wireType == 2 }
            check(wifiFields.count == 1, "the response has one WiFi device")
            check(!fields.contains(where: { $0.number == 3 || $0.number == 4 || $0.number == 33 }),
                  "the count and device type fields are removed")
            check(fields.contains(where: { $0.number == 5 && $0.value == Data("com.apple.locationd".utf8) }),
                  "the app bundle id is kept")
            if let wifi = wifiFields.first?.value,
               let deviceFields = testParseFields(wifi) {
                check(deviceFields.contains(where: { $0.number == 1 && $0.value == Data(requestBSSID.utf8) }),
                      "the BSSID of the request is kept")
                let locations = deviceFields.filter { $0.number == 2 && $0.wireType == 2 }
                check(locations.count == 1, "the old location is replaced, not duplicated")
                if let locationData = locations.first?.value,
                   let locationFields = testParseFields(locationData) {
                    var values: [Int: UInt64] = [:]
                    for field in locationFields where field.wireType == 0 {
                        values[field.number] = field.varint
                    }
                    check(values[1] == UInt64(bitPattern: Int64((39.9042 * 100_000_000).rounded())),
                          "the latitude is encoded in 1e-7 degrees")
                    check(values[2] == UInt64(bitPattern: Int64((-122.4194 * 100_000_000).rounded())),
                          "the negative longitude is encoded as int64")
                    check(values[3] == 4 && values[6] == 10,
                          "the accuracy values are encoded")
                    check(values[4] == 3 && values[5] == UInt64(bitPattern: Int64(-5)),
                          "the fixed field 4 and the altitude are encoded")
                    check(values[11] == 63 && values[12] == 467,
                          "the motion activity fields are encoded")
                } else {
                    check("the location message parses", false)
                }
            } else {
                check("the WiFi device message parses", false)
            }
        } else {
            check("the response protobuf parses", false)
        }
    }
} else {
    check("the WLOC response is built from the request", false)
}

checkBuildError("an empty request body is refused", Data(), builderLocation, .emptyBody)
checkBuildError("a truncated ARPC header is refused", Data([0x00, 0x01]), builderLocation, .arpcTruncated)
let invalidLengthARPC = Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                              0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x64])
checkBuildError("an ARPC payload longer than the body is refused",
                invalidLengthARPC, builderLocation, .arpcInvalidLength)
var invalidStringARPC = Data([0x00, 0x01])
invalidStringARPC.append(testUInt16(1))
invalidStringARPC.append(0xff)
checkBuildError("an invalid ARPC string is refused",
                invalidStringARPC, builderLocation, .arpcInvalidString)
checkBuildError("a request without WiFi devices is refused",
                testARPCPayload(payload: testLengthField(5, Data("com.apple.locationd".utf8))),
                builderLocation, .noWifiDevices)
checkBuildError("a malformed protobuf is refused",
                testARPCPayload(payload: Data([0x12, 0x05, 0x01])),
                builderLocation, .protobufInvalid)

// ---------------------------------------------------------------- proxy HTTP parsing

print("the proxy HTTP parsing:")

let connect = WLocProxyHTTP.parseConnectRequest(
    Data("CONNECT gs-loc.apple.com:443 HTTP/1.1\r\nHost: gs-loc.apple.com:443\r\n\r\n".utf8))
check(connect == WLocProxyHTTP.ConnectTarget(host: "gs-loc.apple.com", port: 443),
      "a CONNECT to a WLOC host is parsed")
check(WLocProxyHTTP.parseConnectRequest(
      Data("CONNECT gs-loc.apple.com HTTP/1.1\r\n\r\n".utf8))?.port == 443,
      "a CONNECT without a port defaults to 443")
check(WLocProxyHTTP.parseConnectRequest(Data("GET / HTTP/1.1\r\n\r\n".utf8)) == nil,
      "a non-CONNECT request is refused")
check(WLocProxyHTTP.parseConnectRequest(
      Data("CONNECT gs-loc.apple.com:99999 HTTP/1.1\r\n\r\n".utf8)) == nil,
      "a CONNECT with a bad port is refused")
check(WLocProxyHTTP.parseConnectRequest(
      Data("CONNECT evil.example.com:443 HTTP/1.1\r\n\r\n".utf8))?.host == "evil.example.com",
      "the CONNECT parser returns the host for the allow check")
check(!WLocProtocol.hostMatches("evil.example.com", hosts: WLocProtocol.defaultHosts),
      "a non-WLOC CONNECT host is refused by the proxy allow check")

let requestHead = WLocProxyHTTP.parseRequestHead(
    Data("POST /clls/wloc?x=1 HTTP/1.1\r\nHost: gs-loc.apple.com\r\nContent-Length: 12\r\n\r\n".utf8))
check(requestHead?.method == "POST" && requestHead?.path == "/clls/wloc?x=1",
      "an HTTPS request line is parsed")
check(WLocProxyHTTP.headerValue("content-length", in: requestHead?.headers ?? [:]) == "12",
      "a header is read without caring about case")
check(WLocProxyHTTP.parseRequestHead(
      Data("GET https://gs-loc.apple.com/clls/wloc HTTP/1.1\r\n\r\n".utf8))?.path == "/clls/wloc",
      "an absolute request target becomes a path")
check(WLocProxyHTTP.parseRequestHead(Data("bad request line\r\n\r\n".utf8)) == nil,
      "a malformed HTTPS request is refused")

let proxyResponse = WLocProxyHTTP.response(
    statusCode: 200,
    headers: ["Content-Type": "application/x-www-form-urlencoded",
              "Content-Length": "999", "Connection": "keep-alive"],
    body: Data("abc".utf8))
if let split = splitResponse(proxyResponse) {
    check(split.head.hasPrefix("HTTP/1.1 200 OK"), "a proxy response has a status line")
    check(split.head.contains("Content-Type: application/x-www-form-urlencoded"),
          "a proxy response keeps its content type")
    check(split.head.contains("Content-Length: 3"), "a proxy response writes its real length")
    check(split.head.components(separatedBy: "Content-Length:").count - 1 == 1,
          "a proxy response writes one content length")
    check(split.head.contains("Connection: close"), "a proxy response closes the connection")
    check(split.body == Data("abc".utf8), "a proxy response carries the body")
} else {
    check("a proxy response splits into head and body", false)
}

print(fails == 0 ? "wloc tests: ALL PASS" : "wloc tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
