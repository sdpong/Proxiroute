import Foundation
import Darwin

// WP02: the source whitelist and the authentication of the proxy server.
// Compiled as main.swift by run.sh.
setvbuf(stdout, nil, _IONBF, 0)

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

final class FakeStore: CredentialStoring {
    var values: [String: String] = [:]
    var storedCount = 0
    var removedCount = 0
    var failStore = false
    var failRead = false

    func password(for ref: CredentialRef) throws -> String? {
        if failRead { throw CredentialStoreError(operation: "read", status: -3) }
        if ref.provider != CredentialRef.keychainProvider {
            throw CredentialStoreError(operation: "provider", status: -1)
        }
        return values[ref.storageKey]
    }

    func store(password: String, for ref: CredentialRef) throws {
        if failStore { throw CredentialStoreError(operation: "store", status: -2) }
        if password.isEmpty {
            try remove(ref)
            return
        }
        values[ref.storageKey] = password
        storedCount += 1
    }

    func remove(_ ref: CredentialRef) throws {
        values.removeValue(forKey: ref.storageKey)
        removedCount += 1
    }
}

// MARK: - 1. the old preferences without an access policy

let legacy = LocalProxySettings.fromDictionary([
    "enabled": true,
    "port": 18888,
    "upstream": "direct"
])
check("an old dictionary gets the default access policy",
      legacy.accessControl == ServerAccessControl())
check("an old dictionary has the policy off", legacy.accessControl.enabled == false)
check("an old dictionary allows every client",
      legacy.accessControl.defaultPolicy == .allow
        && legacy.accessControl.decision(forIP: "10.0.0.5") == .allow)
check("an old dictionary has no authentication",
      legacy.accessControl.authentication.mode == .none
        && legacy.accessControl.authentication.passwordRef == nil)
check("the old fields are still read", legacy.port == 18888 && legacy.enabled)

// MARK: - 2. the new access policy survives the trip

let fixedRef = CredentialRef.make(kind: .serverPassword, ownerId: "localProxy",
                                  itemId: "fixed", label: "Proxy Server")
let policy = ServerAccessControl(
    enabled: true,
    defaultPolicy: .deny,
    trustedClients: [AccessClientRule(cidr: "192.168.1.0/24", label: "lan")],
    deniedClients: [AccessClientRule(cidr: "192.168.1.66")],
    clientIdentity: .ipAndMAC,
    auditDenied: true,
    auditAllowed: true,
    authentication: ServerAuthenticationPolicy(mode: .usernamePassword,
                                               username: "alice",
                                               passwordRef: fixedRef))
var settings = LocalProxySettings.default
settings.port = 18888
settings.accessControl = policy
let dict = settings.toDictionary()
check("the settings dictionary carries the access policy", dict["accessControl"] != nil)
let back = LocalProxySettings.fromDictionary(dict)
check("the settings survive the round trip with the policy", back == settings)
check("the policy fields survive the round trip", back.accessControl == policy)
check("the authentication mode survives", back.accessControl.authentication.mode == .usernamePassword)
check("the password reference survives the round trip",
      back.accessControl.authentication.passwordRef == fixedRef)
check("the trusted rule survives", back.accessControl.trustedClients.first?.cidr == "192.168.1.0/24")
check("the client identity survives", back.accessControl.clientIdentity == .ipAndMAC)

let policyData = try! JSONEncoder().encode(policy)
let policyText = String(data: policyData, encoding: .utf8)!
let fromText = LocalProxySettings.fromDictionary(["accessControl": policyText])
check("a policy written as JSON text is read", fromText.accessControl == policy)
let policyObject = try! JSONSerialization.jsonObject(with: policyData) as! [String: Any]
let fromObject = LocalProxySettings.fromDictionary(["accessControl": policyObject])
check("a policy written as a dictionary is read", fromObject.accessControl == policy)
let broken = LocalProxySettings.fromDictionary(["accessControl": "not json"])
check("a broken policy falls back to the default",
      broken.accessControl == ServerAccessControl())

// MARK: - 3. the decision: denied first, then trusted, then the default

let trusted = AccessClientRule(cidr: "10.0.0.0/8")
let deniedOne = AccessClientRule(cidr: "10.0.0.5/32")
let mixed = ServerAccessControl(enabled: true, defaultPolicy: .deny,
                                trustedClients: [trusted], deniedClients: [deniedOne])
check("the default deny refuses an address in neither list",
      mixed.decision(forIP: "192.168.1.7") == .deny)
check("a trusted address is allowed", mixed.decision(forIP: "10.1.2.3") == .allow)
check("a denied address wins over the trusted network",
      mixed.decision(forIP: "10.0.0.5") == .deny)
check("the helper gives the same answer",
      LocalProxyAccess.decision(forPeer: "10.0.0.5", policy: mixed) == .deny
        && LocalProxyAccess.decision(forPeer: "10.1.2.3", policy: mixed) == .allow)

let allowByDefault = ServerAccessControl(enabled: true, defaultPolicy: .allow,
                                         trustedClients: [trusted], deniedClients: [deniedOne])
check("an address in neither list gets the allow default",
      allowByDefault.decision(forIP: "172.16.0.9") == .allow)
check("a denied address is refused even when the default is allow",
      allowByDefault.decision(forIP: "10.0.0.5") == .deny)
check("a trusted address is allowed when the default is allow",
      allowByDefault.decision(forIP: "10.9.9.9") == .allow)

let switchedOff = ServerAccessControl(enabled: false, defaultPolicy: .deny,
                                      trustedClients: [], deniedClients: [deniedOne])
check("a policy that is off allows everyone, even a denied address",
      switchedOff.decision(forIP: "10.0.0.5") == .allow)

// ipAndMAC: a rule that names a MAC needs the MAC to match
let macRule = AccessClientRule(cidr: "10.0.0.5/32", mac: "AA-BB-CC-DD-EE-FF")
let macPolicy = ServerAccessControl(enabled: true, defaultPolicy: .deny,
                                    trustedClients: [macRule], clientIdentity: .ipAndMAC)
check("a MAC rule does not match when the client MAC is missing",
      macPolicy.decision(forIP: "10.0.0.5") == .deny)
check("a MAC rule does not match another MAC",
      macPolicy.decision(forIP: "10.0.0.5", mac: "00:11:22:33:44:55") == .deny)
check("a MAC rule matches the same MAC in another spelling",
      macPolicy.decision(forIP: "10.0.0.5", mac: "aa:bb:cc:dd:ee:ff") == .allow)
let ipOnly = ServerAccessControl(enabled: true, defaultPolicy: .deny,
                                 trustedClients: [macRule], clientIdentity: .ip)
check("with identity ip the MAC is not asked for",
      ipOnly.decision(forIP: "10.0.0.5") == .allow)

// invalid rules are ignored and reported
let invalidRule = AccessClientRule(cidr: "not-a-cidr")
let invalidPolicy = ServerAccessControl(enabled: true, defaultPolicy: .allow,
                                        trustedClients: [invalidRule], deniedClients: [invalidRule])
check("invalid rules are reported", invalidPolicy.validationErrors().count == 2)
check("invalid rules are ignored by the decision",
      invalidPolicy.decision(forIP: "10.0.0.5") == .allow)

// MARK: - 4. the CIDR lists of the window

let parsed = LocalProxyAccess.parseRules("10.0.0.0/8, 192.168.1.5\nnot-a-cidr\n10.0.0.0/8")
check("the text is split into rules", parsed.count == 3)
check("the first rule is the first token", parsed.first?.cidr == "10.0.0.0/8")
check("a valid single address is valid", parsed[1].isValid)
check("an invalid token is kept so that it can be reported", !parsed[2].isValid)
check("the rules are written back one per line",
      LocalProxyAccess.rulesText(parsed) == "10.0.0.0/8\n192.168.1.5\nnot-a-cidr")
check("the edited rules are normalized by the decision",
      ServerAccessControl(enabled: true, defaultPolicy: .deny, trustedClients: parsed)
        .decision(forIP: "192.168.1.5") == .allow)

// MARK: - 5. the credentials and the fake store

let store = FakeStore()
var auth = ServerAuthenticationPolicy(mode: .usernamePassword, username: "alice")
check("an empty password leaves no reference",
      LocalProxyAccess.applyPassword("", to: &auth, store: store) && auth.passwordRef == nil)
check("an empty password stores nothing", store.storedCount == 0)
check("a typed password is stored",
      LocalProxyAccess.applyPassword("s3cret", to: &auth, store: store))
let savedRef = auth.passwordRef
check("the reference is for a server password", savedRef?.kind == .serverPassword)
check("the reference says localProxy owns it",
      savedRef?.account.hasPrefix("serverPassword.localProxy.") == true)
check("the reference carries no plaintext password",
      savedRef.map { !$0.account.contains("s3cret") && ($0.label ?? "").range(of: "s3cret") == nil } ?? false)
check("the fake store holds the password",
      savedRef.map { store.values[$0.storageKey] == "s3cret" } ?? false)
check("the right credentials are accepted",
      LocalProxyAccess.verify(username: "alice", password: "s3cret", policy: auth, store: store))
check("a wrong password is refused",
      !LocalProxyAccess.verify(username: "alice", password: "wrong", policy: auth, store: store))
check("a wrong user name is refused",
      !LocalProxyAccess.verify(username: "bob", password: "s3cret", policy: auth, store: store))
check("the user name is compared exactly",
      !LocalProxyAccess.verify(username: "Alice", password: "s3cret", policy: auth, store: store))

let keptRef = auth.passwordRef
check("an empty password keeps the saved reference",
      LocalProxyAccess.applyPassword("", to: &auth, store: store)
        && auth.passwordRef == keptRef && store.storedCount == 1)
check("a new password updates the same reference",
      LocalProxyAccess.applyPassword("n3w-secret", to: &auth, store: store)
        && auth.passwordRef == savedRef)
check("the fake store holds the new password",
      savedRef.map { store.values[$0.storageKey] == "n3w-secret" } ?? false)
check("the new password is accepted and the old one is not",
      LocalProxyAccess.verify(username: "alice", password: "n3w-secret", policy: auth, store: store)
        && !LocalProxyAccess.verify(username: "alice", password: "s3cret", policy: auth, store: store))

var noRef = auth
noRef.passwordRef = nil
check("a policy without a password reference refuses",
      !LocalProxyAccess.verify(username: "alice", password: "n3w-secret", policy: noRef, store: store))
var noUser = auth
noUser.username = nil
check("a policy without a user name refuses",
      !LocalProxyAccess.verify(username: "alice", password: "n3w-secret", policy: noUser, store: store))
check("a password missing from the store refuses",
      !LocalProxyAccess.verify(username: "alice", password: "n3w-secret", policy: auth, store: FakeStore()))
let failingRead = FakeStore()
failingRead.failRead = true
check("a store that throws on read refuses",
      !LocalProxyAccess.verify(username: "alice", password: "n3w-secret", policy: auth, store: failingRead))
let failingWrite = FakeStore()
failingWrite.failStore = true
var unsaved = ServerAuthenticationPolicy(mode: .usernamePassword, username: "alice")
check("a store that throws on write leaves no reference",
      !LocalProxyAccess.applyPassword("x", to: &unsaved, store: failingWrite) && unsaved.passwordRef == nil)
check("authentication off accepts any credentials",
      LocalProxyAccess.verify(username: "anyone", password: "anything",
                              policy: ServerAuthenticationPolicy(), store: FakeStore()))

LocalProxyAccess.removePassword(from: &auth, store: store)
check("forgetting the password clears the reference", auth.passwordRef == nil)
check("forgetting the password deletes the stored item",
      store.values.isEmpty && store.removedCount == 1)

// the policy as it is saved never holds the plaintext password
let liveStore = FakeStore()
var liveAuth = ServerAuthenticationPolicy(mode: .usernamePassword, username: "alice")
_ = LocalProxyAccess.applyPassword("s3cret-http", to: &liveAuth, store: liveStore)
var withSecret = LocalProxySettings.default
withSecret.accessControl = ServerAccessControl(enabled: true, authentication: liveAuth)
let savedPlist = try! PropertyListSerialization.data(fromPropertyList: withSecret.toDictionary(),
                                                      format: .xml, options: 0)
let savedText = String(data: savedPlist, encoding: .utf8) ?? ""
let savedPolicyText = String(data: try! JSONEncoder().encode(withSecret.accessControl), encoding: .utf8) ?? ""
check("the saved settings contain the reference",
      savedText.contains("serverPassword.localProxy.") || savedPolicyText.contains("serverPassword.localProxy."))
check("the saved settings never contain the plaintext password",
      !savedText.contains("s3cret-http") && !savedPolicyText.contains("s3cret-http"))

// MARK: - 6. the protocol answers

let noAuth = ServerAuthenticationPolicy()
check("without authentication the old 0x00 method is kept",
      LocalProxyAccess.socks5Method(forOffered: [0x02], policy: noAuth) == 0x00)
check("with authentication the client has to offer method 0x02",
      LocalProxyAccess.socks5Method(forOffered: [0x00, 0x02], policy: liveAuth) == 0x02)
check("with authentication only 0x00 offered is refused",
      LocalProxyAccess.socks5Method(forOffered: [0x00], policy: liveAuth) == nil)
check("the socks5 success reply is 01 00",
      Array(LocalProxyAccess.socks5AuthResponse(success: true)) == [0x01, 0x00])
check("the socks5 failure reply is 01 01",
      Array(LocalProxyAccess.socks5AuthResponse(success: false)) == [0x01, 0x01])

let goodBasic = "Basic " + Data("alice:s3cret-http".utf8).base64EncodedString()
check("a good Basic header is accepted",
      LocalProxyAccess.httpBasicAuthorized(authorization: goodBasic, policy: liveAuth, store: liveStore))
check("the scheme of Basic is not case sensitive",
      LocalProxyAccess.httpBasicAuthorized(authorization: "basic " + Data("alice:s3cret-http".utf8).base64EncodedString(),
                                           policy: liveAuth, store: liveStore))
check("a wrong password in Basic is refused",
      !LocalProxyAccess.httpBasicAuthorized(authorization: "Basic " + Data("alice:wrong".utf8).base64EncodedString(),
                                            policy: liveAuth, store: liveStore))
check("a wrong user name in Basic is refused",
      !LocalProxyAccess.httpBasicAuthorized(authorization: "Basic " + Data("bob:s3cret-http".utf8).base64EncodedString(),
                                            policy: liveAuth, store: liveStore))
check("a missing Basic header is refused",
      !LocalProxyAccess.httpBasicAuthorized(authorization: nil, policy: liveAuth, store: liveStore))
check("another scheme is refused",
      !LocalProxyAccess.httpBasicAuthorized(authorization: "Bearer abc", policy: liveAuth, store: liveStore))
check("a broken base64 is refused",
      !LocalProxyAccess.httpBasicAuthorized(authorization: "Basic !!!", policy: liveAuth, store: liveStore))
check("a Basic value without a colon is refused",
      !LocalProxyAccess.httpBasicAuthorized(authorization: "Basic " + Data("alice".utf8).base64EncodedString(),
                                            policy: liveAuth, store: liveStore))
check("authentication off lets an HTTP request through",
      LocalProxyAccess.httpBasicAuthorized(authorization: nil, policy: noAuth, store: FakeStore()))
check("the header name is read in any case",
      LocalProxyAccess.headerValue(named: "Proxy-Authorization",
                                   in: ["GET http://example.com/ HTTP/1.1",
                                        "proxy-authorization: Basic abc"]) == "Basic abc")
let challenge = String(decoding: LocalProxyAccess.proxyAuthenticationRequiredResponse(), as: UTF8.self)
check("the challenge is a 407 with a Basic Proxy-Authenticate",
      challenge.hasPrefix("HTTP/1.1 407") && challenge.contains("Proxy-Authenticate: Basic"))

// MARK: - 7. the address of a v4 client on a v6 socket

var mapped = sockaddr_in6()
mapped.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
mapped.sin6_family = sa_family_t(AF_INET6)
withUnsafeMutableBytes(of: &mapped.sin6_addr) { raw in
    for i in 0..<16 { raw[i] = 0 }
    raw[10] = 0xff
    raw[11] = 0xff
    raw[12] = 127
    raw[13] = 0
    raw[14] = 0
    raw[15] = 1
}
check("the mapped ipv4 client is the plain ipv4 address",
      LocalProxyAccess.peerAddress(mapped) == "127.0.0.1")

// MARK: - 8. the source guards

let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
func source(_ name: String) -> String {
    return (try? String(contentsOfFile: appDir + "/" + name, encoding: .utf8)) ?? ""
}
let settingsSource = source("LocalProxySettings.swift")
check("the settings file is read", !settingsSource.isEmpty)
check("the settings persist the access policy", settingsSource.contains("accessControl"))
check("the settings file has no password key", !settingsSource.contains("\"password\""))
let serverSource = source("LocalProxyServer.swift")
check("the server checks the policy before the handshake",
      serverSource.contains("LocalProxyAccess.decision(forPeer: peer, policy: policy)"))
check("the server verifies socks5 through the credential store",
      serverSource.contains("LocalProxyAccess.verify(username: credentials.username"))
check("the server answers HTTP with the 407 challenge",
      serverSource.contains("proxyAuthenticationRequiredResponse()"))
let serverLogLines = serverSource.components(separatedBy: "\n").filter {
    $0.contains("log(") || $0.contains("warnOnce(")
}
check("no log line of the server mentions a password",
      !serverLogLines.contains { $0.lowercased().contains("password") })
let accessSource = source("LocalProxyAccess.swift")
check("the helper file is read", !accessSource.isEmpty)
let auditLines = accessSource.components(separatedBy: "\n").filter { $0.contains("\"The client ") }
check("the audit messages only name the decision and the client",
      !auditLines.isEmpty && !auditLines.contains {
          let lower = $0.lowercased()
          return lower.contains("password") || lower.contains("username") || lower.contains("proxy=")
      })
let relaySource = source("LocalProxyUDPRelay.swift")
check("the udp relay asks the policy about the sender",
      relaySource.contains("server.accessDecision(forPeer: peer)"))
let viewSource = source("LocalProxyServerView.swift")
check("the view stores the password in the Keychain",
      viewSource.contains("KeychainCredentialStore.shared"))
check("the view has a SecureField for the password", viewSource.contains("SecureField("))
check("the view never assigns a plaintext password into the settings",
      !viewSource.contains("authentication.password ="))

// MARK: - 9. the server on the loopback

func freePort() -> Int {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return 0 }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bound = withUnsafePointer(to: &address) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            Darwin.bind(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard bound == 0 else {
        Darwin.close(fd)
        return 0
    }
    var local = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &local) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            getsockname(fd, generic, &length)
        }
    }
    Darwin.close(fd)
    return Int(UInt16(bigEndian: local.sin_port))
}

func connectLocal(port: Int) -> Int32? {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var timeout = SocketTimeout.timeValue(2)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(UInt16(port)).bigEndian
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let connected = withUnsafePointer(to: &address) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            Darwin.connect(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard connected == 0 else {
        Darwin.close(fd)
        return nil
    }
    return fd
}

func sendBytes(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
    return bytes.withUnsafeBytes { raw -> Bool in
        var sent = 0
        while sent < raw.count {
            let n = Darwin.send(fd, raw.baseAddress!.advanced(by: sent), raw.count - sent, 0)
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}

func readBytes(_ fd: Int32, _ limit: Int = 256) -> [UInt8] {
    var out: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: limit)
    while out.count < limit {
        let n = Darwin.recv(fd, &buffer, limit - out.count, 0)
        if n <= 0 { break }
        out.append(contentsOf: buffer[0..<n])
    }
    return out
}

// a denied client is closed before the handshake and audited
let deniedPort = freePort()
var deniedSettings = LocalProxySettings.default
deniedSettings.enabled = true
deniedSettings.protocolMode = .socks5
deniedSettings.listenAddress = "127.0.0.1"
deniedSettings.port = deniedPort
deniedSettings.accessControl = ServerAccessControl(enabled: true, defaultPolicy: .allow,
                                                   trustedClients: [],
                                                   deniedClients: [AccessClientRule(cidr: "127.0.0.1/32")],
                                                   auditDenied: true, auditAllowed: false)
let deniedServer = LocalProxyServer()
let logLock = NSLock()
var deniedLogs: [String] = []
deniedServer.logHandler = { message, _ in
    logLock.lock()
    deniedLogs.append(message)
    logLock.unlock()
}
var deniedResult: LocalProxyServer.StartResult? = nil
deniedServer.start(settings: deniedSettings) { deniedResult = $0 }
var deniedStarted = false
if case .started? = deniedResult { deniedStarted = true }
check("the denying server starts", deniedStarted && deniedPort > 0)
if let client = connectLocal(port: deniedPort) {
    _ = sendBytes(client, [0x05, 0x01, 0x00])
    let answer = readBytes(client, 2)
    check("a denied client is closed without an answer", answer.isEmpty)
    Darwin.close(client)
} else {
    check("the denied client can reach the port", false)
}
deniedServer.stop()
logLock.lock()
let deniedText = deniedLogs.joined(separator: "\n")
logLock.unlock()
check("the denied client is audited", deniedText.contains("denied"))
check("the audit does not write a password", !deniedText.lowercased().contains("password"))

// the authentication of socks5 and http on a real loopback socket
let authPort = freePort()
var authSettings = LocalProxySettings.default
authSettings.enabled = true
authSettings.protocolMode = .both
authSettings.listenAddress = "127.0.0.1"
authSettings.port = authPort
authSettings.udpEnabled = false
authSettings.accessControl = ServerAccessControl(enabled: false, authentication: liveAuth)
let authServer = LocalProxyServer()
authServer.credentialStore = liveStore
var authResult: LocalProxyServer.StartResult? = nil
authServer.start(settings: authSettings) { authResult = $0 }
var authStarted = false
if case .started? = authResult { authStarted = true }
check("the authenticating server starts", authStarted && authPort > 0)

if let client = connectLocal(port: authPort) {
    _ = sendBytes(client, [0x05, 0x01, 0x00])
    let answer = readBytes(client, 2)
    check("socks5 without method 0x02 is refused with 0x05 0xFF", answer == [0x05, 0xFF])
    Darwin.close(client)
} else {
    check("the socks5 client can reach the port", false)
}

if let client = connectLocal(port: authPort) {
    _ = sendBytes(client, [0x05, 0x01, 0x02])
    let greeting = readBytes(client, 2)
    check("socks5 with method 0x02 gets 0x05 0x02", greeting == [0x05, 0x02])
    var login: [UInt8] = [0x01, 5]
    login.append(contentsOf: Array("alice".utf8))
    login.append(5)
    login.append(contentsOf: Array("wrong".utf8))
    _ = sendBytes(client, login)
    let answer = readBytes(client, 2)
    check("a wrong socks5 password gets 01 01", answer == [0x01, 0x01])
    check("a failed socks5 login is closed", readBytes(client, 2).isEmpty)
    Darwin.close(client)
} else {
    check("the socks5 client can reach the port", false)
}

if let client = connectLocal(port: authPort) {
    _ = sendBytes(client, [0x05, 0x01, 0x02])
    _ = readBytes(client, 2)
    var login: [UInt8] = [0x01, 5]
    login.append(contentsOf: Array("alice".utf8))
    login.append(UInt8("s3cret-http".utf8.count))
    login.append(contentsOf: Array("s3cret-http".utf8))
    _ = sendBytes(client, login)
    let answer = readBytes(client, 2)
    check("the right socks5 credentials get 01 00", answer == [0x01, 0x00])
    // udp is off, so the authenticated udp association is answered with 0x07
    _ = sendBytes(client, [0x05, 0x03, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
    let reply = readBytes(client, 10)
    check("the request after the login reaches the server", reply.count == 10 && reply[1] == 0x07)
    Darwin.close(client)
} else {
    check("the socks5 client can reach the port", false)
}

if let client = connectLocal(port: authPort) {
    let request = "CONNECT 127.0.0.1:1 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
    _ = sendBytes(client, Array(request.utf8))
    let answer = String(decoding: readBytes(client, 512), as: UTF8.self)
    check("an http request without credentials gets 407",
          answer.hasPrefix("HTTP/1.1 407") && answer.contains("Proxy-Authenticate: Basic"))
    Darwin.close(client)
} else {
    check("the http client can reach the port", false)
}

if let client = connectLocal(port: authPort) {
    let encoded = Data("alice:s3cret-http".utf8).base64EncodedString()
    let request = "CONNECT 127.0.0.1:1 HTTP/1.1\r\nHost: 127.0.0.1\r\nProxy-Authorization: Basic \(encoded)\r\n\r\n"
    _ = sendBytes(client, Array(request.utf8))
    let answer = String(decoding: readBytes(client, 512), as: UTF8.self)
    check("the basic credentials pass the 407 gate", answer.hasPrefix("HTTP/1.1 502"))
    Darwin.close(client)
} else {
    check("the http client can reach the port", false)
}

if let client = connectLocal(port: authPort) {
    let request = "CONNECT 127.0.0.1:1 HTTP/1.1\r\nHost: 127.0.0.1\r\nProxy-Authorization: Basic \(Data("alice:wrong".utf8).base64EncodedString())\r\n\r\n"
    _ = sendBytes(client, Array(request.utf8))
    let answer = String(decoding: readBytes(client, 512), as: UTF8.self)
    check("a wrong http password gets 407", answer.hasPrefix("HTTP/1.1 407"))
    Darwin.close(client)
} else {
    check("the http client can reach the port", false)
}

authServer.stop()

print(fails == 0 ? "wp02 server acl tests: ALL PASS" : "wp02 server acl tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
