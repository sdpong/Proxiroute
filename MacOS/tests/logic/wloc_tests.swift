import Foundation
import Darwin

// The WLOC PAC portal and the Reloc2 relay settings.
// Compiled as main.swift by run.sh.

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
check(WLocProtocol.normalizeHost("bluedot.is.autonavi.com.gds.alibabadns.com")
      == "bluedot.is.autonavi.com.gds.alibabadns.com",
      "the autn navigator host of the relay list is a valid host")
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
check(WLocProtocol.defaultHosts.count == 5
      && WLocProtocol.defaultHosts.contains("gs-loc-cn.apple.com")
      && WLocProtocol.defaultHosts.contains("bluedot.is.autonavi.com")
      && WLocProtocol.defaultHosts.contains("bluedot.is.autonavi.com.gds.alibabadns.com"),
      "the default host list has the five hosts of the relay")

let pac = WLocProtocol.pacScript(proxyHost: "192.168.254.205", proxyPort: 8463,
                                  hosts: ["GS-Loc.Apple.com", "gs-loc-cn.apple.com"])
check(pac != nil, "a PAC script is generated for a valid address and host list")
if let pac {
    check(pac.contains("host === \"gs-loc.apple.com\""),
          "the PAC matches the exact WLOC host")
    check(pac.contains("dnsDomainIs(host, \".gs-loc.apple.com\")"),
          "the PAC matches subdomains after a dot, not a suffix of another name")
    check(pac.contains("dnsDomainIs(host, \".gs-loc-cn.apple.com\")"),
          "the second WLOC host is in the PAC")
    check(pac.contains("return \"PROXY 192.168.254.205:8463; DIRECT\";"),
          "the PAC sends WLOC hosts to the relay port with a DIRECT fallback")
    check(pac.contains("return \"DIRECT\";"),
          "every other request of the phone stays DIRECT")
    check(!pac.contains("gs-loc.apple.com.evil"), "no other name is added to the PAC")
}
check(WLocProtocol.pacScript(proxyHost: "192.168.1.2\"; alert(1); //", proxyPort: 8463,
                              hosts: ["gs-loc.apple.com"]) == nil,
      "a proxy address that would break the PAC string is refused")
check(WLocProtocol.pacScript(proxyHost: "192.168.1.2", proxyPort: 0,
                              hosts: ["gs-loc.apple.com"]) == nil,
      "a port of zero is refused")
check(WLocProtocol.pacScript(proxyHost: "192.168.1.2", proxyPort: 70000,
                              hosts: ["gs-loc.apple.com"]) == nil,
      "a port above 65535 is refused")
check(WLocProtocol.pacScript(proxyHost: "192.168.1.2", proxyPort: 8463,
                              hosts: ["bad host"]) == nil,
      "an empty normalized host list is refused")

check(WLocProtocol.route(forPath: "/") == .status, "the root of the portal is the status page")
check(WLocProtocol.route(forPath: "/wloc.pac") == .pac, "the PAC path is served")
check(WLocProtocol.route(forPath: "/wloc.pac?token=1") == .pac, "the query string is ignored")
check(WLocProtocol.route(forPath: "/wloc-ca.mobileconfig") == .notFound,
      "the old profile path is not served")
check(WLocProtocol.route(forPath: "/wloc-ca.cer") == .notFound,
      "the old root certificate path is not served")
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
    check(loaded.port == 18888, "the default PAC portal port is 18888")
    check(loaded.relocPort == 8463, "the default Reloc2 proxy port is 8463")
    check(loaded.randomRadius == 0, "the default random radius is zero")

    var changed = WLocSettings()
    changed.enabled = true
    changed.relocPort = 8465
    changed.hosts = ["GS-LOC.APPLE.COM", "gs-loc.apple.com", " example.apple.com "]
    let normalized = changed.normalized()
    check(normalized.hosts == ["gs-loc.apple.com", "example.apple.com"],
          "normalizing a settings list lowercases and dedupes the hosts")
    normalized.save(to: defaults)
    let reloaded = WLocSettings.load(from: defaults)
    check(reloaded == normalized, "the settings round trip through the preferences")
    check(reloaded.enabled,
          "the saved enabled flag comes back")
    check(reloaded.relocPort == 8465,
          "the saved Reloc2 port comes back")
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
check(badSettings.relocTarget() == nil, "the location rewrite is off by default")

var locationSettings = WLocSettings()
locationSettings.rewriteLocation = true
locationSettings.latitude = 39.9042
locationSettings.longitude = 116.4074
locationSettings.horizontalAccuracy = 25
locationSettings.randomRadius = 5
check(locationSettings.problem() == nil, "valid location settings have no problem")
check(locationSettings.relocTarget() == WLocRelocTarget(latitude: 39.9042,
                                                         longitude: 116.4074,
                                                         accuracy: 25,
                                                         randomRadius: 5),
      "the relocation target is built from the settings")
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
var badRadius = locationSettings
badRadius.randomRadius = -1
check(badRadius.problem() == .radius, "a negative random radius is refused")
badRadius.randomRadius = Double.nan
check(badRadius.problem() == .radius, "a NaN random radius is refused")
var badPort = locationSettings
badPort.port = 0
check(badPort.problem() == .port, "a zero PAC portal port is refused")
badPort.port = 65536
check(badPort.problem() == .port, "a PAC portal port above 65535 is refused")
badPort = locationSettings
badPort.relocPort = 0
check(badPort.problem() == .port, "a zero Reloc2 proxy port is refused")
badPort.relocPort = 65536
check(badPort.problem() == .port, "a Reloc2 proxy port above 65535 is refused")
badPort = locationSettings
badPort.port = 8463
badPort.relocPort = 8463
check(badPort.problem() == .portConflict,
      "the PAC portal port and the Reloc2 proxy port must be different")

let oldSettingsJSON = Data("{\"enabled\":true,\"portalPort\":18082,\"proxyPort\":18083,\"hosts\":[\"gs-loc.apple.com\"]}".utf8)
if let oldSettings = try? JSONDecoder().decode(WLocSettings.self, from: oldSettingsJSON) {
    check(oldSettings.enabled && oldSettings.hosts == ["gs-loc.apple.com"],
          "a settings blob without the location fields still decodes")
    check(!oldSettings.rewriteLocation && oldSettings.latitude == 39.9042,
          "the missing location fields get safe defaults")
    check(oldSettings.port == 18888,
          "a settings blob without the port field gets the default portal port")
    check(oldSettings.relocPort == 8463,
          "a settings blob without the relay port gets the default relay port")
    check(oldSettings.randomRadius == 0,
          "a settings blob without the random radius gets zero")
    check((try? JSONEncoder().encode(oldSettings)) != nil,
          "the decoded settings encode again")
} else {
    check("an older settings blob decodes", false)
}

let oldDefaultJSON = Data("{\"enabled\":true,\"port\":18888,\"hosts\":[\"gs-loc.apple.com\",\"gs-loc-cn.apple.com\",\"gsp-ssl.ls.apple.com\"]}".utf8)
if let migrated = try? JSONDecoder().decode(WLocSettings.self, from: oldDefaultJSON) {
    check(migrated.hosts == WLocProtocol.defaultHosts,
          "the old three-host default list is migrated to the five relay hosts")
    check(migrated.relocPort == 8463,
          "the old settings get the default Reloc2 relay port")
} else {
    check("the old default host list decodes", false)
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

// ---------------------------------------------------------------- portal content

print("the PAC portal:")

let fakePac = Data("function FindProxyForURL(url, host) { return \"DIRECT\"; }".utf8)
let portal = WLocPortalContent(pac: fakePac,
                               portalPort: 18888,
                               relayAddress: "192.168.254.205:8463")

func splitResponse(_ data: Data) -> (head: String, body: Data)? {
    guard let range = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
    let head = String(decoding: data[data.startIndex..<range.lowerBound], as: UTF8.self)
    return (head, data[range.upperBound..<data.endIndex])
}

func portalResponse(_ request: String) -> (head: String, body: Data)? {
    guard let parsed = WLocPortalHTTP.parseRequest(Data(request.utf8)) else { return nil }
    return splitResponse(portal.response(for: parsed))
}

if let split = portalResponse("GET / HTTP/1.1\r\nHost: 192.168.254.205:18888\r\nConnection: close\r\n\r\n") {
    check(split.head.hasPrefix("HTTP/1.1 200 OK"), "the status page is 200")
    check(split.head.contains("Content-Type: text/html; charset=utf-8"),
          "the status page has the HTML content type")
    let body = String(decoding: split.body, as: UTF8.self)
    check(body.contains("/wloc.pac"), "the status page links the PAC")
    check(body.contains("192.168.254.205:8463"), "the status page shows the relay address")
    check(body.contains("No root CA profile"), "the status page says no root CA is needed")
    check(!body.contains("wloc-ca.mobileconfig"), "the status page has no old profile link")
} else {
    check("the status page answers", false)
}

if let split = portalResponse("GET /wloc.pac HTTP/1.1\r\nHost: 192.168.254.205:18888\r\nConnection: close\r\n\r\n") {
    check(split.head.hasPrefix("HTTP/1.1 200 OK"), "the PAC is 200")
    check(split.head.contains("Content-Type: application/x-ns-proxy-autoconfig"),
          "the PAC has the PAC content type")
    check(split.head.contains("Content-Disposition: inline; filename=\"ProxiRoute-WLoc.pac\""),
          "the PAC is inline")
    check(split.body == fakePac, "the PAC body is what the portal was given")
} else {
    check("the PAC answers", false)
}

if let split = portalResponse("GET /wloc-ca.mobileconfig HTTP/1.1\r\nHost: 192.168.254.205:18888\r\nConnection: close\r\n\r\n") {
    check(split.head.hasPrefix("HTTP/1.1 404 Not Found"), "the old profile path is 404")
} else {
    check("the old profile path answers", false)
}

if let split = portalResponse("GET /wloc-ca.cer HTTP/1.1\r\nHost: 192.168.254.205:18888\r\nConnection: close\r\n\r\n") {
    check(split.head.hasPrefix("HTTP/1.1 404 Not Found"), "the old root CA path is 404")
} else {
    check("the old root CA path answers", false)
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

// ---------------------------------------------------------------- Reloc2 protocol

print("the Reloc2 relay protocol:")

let arguments = WLocRelocProtocol.arguments(lanIP: "192.168.254.205",
                                             proxyPort: 8463,
                                             controlPort: 8464,
                                             statePath: "/tmp/reloc-state.json")
check(arguments == ["-addr", "192.168.254.205:8463",
                    "-ui", "127.0.0.1:8464",
                    "-state", "/tmp/reloc-state.json",
                    "-lan-ip", "192.168.254.205"],
      "the relay arguments bind the proxy to the LAN address and the control API to the loopback")
check(WLocRelocProtocol.healthURL(controlPort: 8464)?.absoluteString == "http://127.0.0.1:8464/healthz",
      "the health URL points at the loopback control port")
check(WLocRelocProtocol.healthURL(controlPort: 0) == nil,
      "a zero control port gives no health URL")

if let clearURL = WLocRelocProtocol.settingsURL(controlPort: 8464, target: nil) {
    check(clearURL.absoluteString == "http://127.0.0.1:8464/reloc-settings/save?action=clear",
          "a nil target asks the relay to clear the coordinates")
} else {
    check("the clear URL is built", false)
}

let target = WLocRelocTarget(latitude: 22.3193, longitude: 114.1694,
                             accuracy: 25, randomRadius: 12)
if let targetURL = WLocRelocProtocol.settingsURL(controlPort: 8464, target: target),
   let components = URLComponents(url: targetURL, resolvingAgainstBaseURL: false),
   let items = components.queryItems {
    let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    check(components.path == "/reloc-settings/save", "the target uses the settings API path")
    check(values["lat"] == "22.3193000" && values["lon"] == "114.1694000",
          "the target URL carries the latitude and longitude")
    check(values["acc"] == "25", "the target URL carries the accuracy")
    check(values["randomRadius"] == "12.000", "the target URL carries the random radius")
} else {
    check("the target URL is built", false)
}

check(WLocRelocProtocol.settingsURL(controlPort: 0, target: target) == nil,
      "a zero control port gives no settings URL")
check(WLocRelocProtocol.isSuccessResponse(Data("{\"success\":true}".utf8)),
      "a successful relay answer is accepted")
check(!WLocRelocProtocol.isSuccessResponse(Data("{\"success\":false}".utf8)),
      "a refused relay answer is not accepted")
check(!WLocRelocProtocol.isSuccessResponse(Data("not json".utf8)),
      "a malformed relay answer is not accepted")

print(fails == 0 ? "wloc tests: ALL PASS" : "wloc tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
