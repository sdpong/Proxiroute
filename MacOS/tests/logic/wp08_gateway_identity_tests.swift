import Foundation

// WP08: the client identity of a rule and the clients of the gateway.
//
// These are the parts that need no root and no machine that is a gateway:
// the shape of the client conditions in the preferences and on the wire, the
// matching of an address, a subnet and a MAC, the identity of the table and
// of the list, the store of the limits and of the labels, the counting of
// the connections of one client, and the places in the source that carry the
// client's address into the rules.
//
// Compiled as main.swift by run.sh.

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

setvbuf(stdout, nil, _IONBF, 0)

func proxy(_ id: String) -> ProxyEndpoint {
    return ProxyEndpoint(id: id, name: "", type: "socks5", host: "127.0.0.1", port: 1080,
                          username: nil, password: nil)
}

func jsonData(_ text: String) -> Data { Data(text.utf8) }

let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
let extensionDir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? ""
func source(_ name: String, in directory: String) -> String {
    return (try? String(contentsOfFile: directory + "/" + name, encoding: .utf8)) ?? ""
}

// ---------------------------------------------------------------------------
// The wire shape of the client conditions
// ---------------------------------------------------------------------------

// The frozen contract reads a missing object as an empty match and an empty
// object as no condition at all.
let matchFromJSON = try? JSONDecoder().decode(ProfileSchema.RuleClientMatch.self,
                                              from: jsonData(#"{"addresses":["192.168.1.10"],"subnets":["192.168.1.0/24"],"macs":["AA-BB-CC-DD-EE-FF"]}"#))
check("a client match is read from the contract keys",
      matchFromJSON == ProfileSchema.RuleClientMatch(addresses: ["192.168.1.10"],
                                                     subnets: ["192.168.1.0/24"],
                                                     macs: ["AA-BB-CC-DD-EE-FF"]))
let emptyJSON = try? JSONDecoder().decode(ProfileSchema.RuleClientMatch.self, from: jsonData("{}"))
check("an empty client match object is an empty match", emptyJSON?.isEmpty == true)
let partialJSON = try? JSONDecoder().decode(ProfileSchema.RuleClientMatch.self,
                                            from: jsonData(#"{"macs":["aa:bb:cc:dd:ee:ff"]}"#))
check("a client match may name only one kind of condition",
      partialJSON?.addresses == [] && partialJSON?.subnets == [] && partialJSON?.macs == ["aa:bb:cc:dd:ee:ff"])

// The codec of the preferences and of the message.
check("a missing clientMatch is no condition", RuleClientMatchCodec.match(from: nil) == nil)
check("an empty clientMatch object is no condition",
      RuleClientMatchCodec.match(from: [String: Any]()) == nil)
check("a clientMatch with empty lists is no condition",
      RuleClientMatchCodec.match(from: ["addresses": [String](), "subnets": [String](), "macs": [String]()]) == nil)

let codecMatch = RuleClientMatchCodec.match(from: [
    "addresses": [" 192.168.1.10 ", "", "  "],
    "subnets": ["192.168.1.0/24"],
    "macs": ["aa:bb:cc:dd:ee:ff"]
])
check("the codec keeps the entries of the three lists",
      codecMatch == ProfileSchema.RuleClientMatch(addresses: ["192.168.1.10"],
                                                     subnets: ["192.168.1.0/24"],
                                                     macs: ["aa:bb:cc:dd:ee:ff"]))
check("the codec drops the empty entries",
      codecMatch?.addresses == ["192.168.1.10"])
let codecDict = RuleClientMatchCodec.dictionary(codecMatch)
check("the codec writes the same keys back",
      codecDict?["addresses"] as? [String] == ["192.168.1.10"]
        && codecDict?["subnets"] as? [String] == ["192.168.1.0/24"]
        && codecDict?["macs"] as? [String] == ["aa:bb:cc:dd:ee:ff"])
check("the codec writes nothing for no condition", RuleClientMatchCodec.dictionary(nil) == nil)
check("the codec writes nothing for an empty match",
      RuleClientMatchCodec.dictionary(ProfileSchema.RuleClientMatch()) == nil)

let parsedList = RuleClientMatchCodec.parseList(" 192.168.1.10, 10.0.0.1;\n\n 192.168.1.20 \n")
check("a list typed in the window is split at commas, semicolons and lines", parsedList.count == 3)
check("the entries of the list are trimmed", parsedList.first == "192.168.1.10")
check("an empty list typed in the window has no entries",
      RuleClientMatchCodec.parseList(" , ; \n ").isEmpty)
check("a list is written one entry per line",
      RuleClientMatchCodec.text(["a", "b"]) == "a\nb")

// The extension's ProxyRule reads the client conditions when they are there,
// and defaults to none for an old message.
let extensionSource = source("AppProxyProvider.swift", in: extensionDir)
check("the extension's rule carries the client conditions",
      extensionSource.contains("let clientMatch: ProfileSchema.RuleClientMatch?")
        && extensionSource.contains("case clientMatch"))
check("the extension's rule reads a missing clientMatch as none",
      extensionSource.contains("decodeIfPresent(ProfileSchema.RuleClientMatch.self, forKey: .clientMatch)"))
check("the extension does not match client conditions against the program or the host",
      !extensionSource.contains("matchesClient") && !extensionSource.contains("speaksAbout(clientAddress"))

// ---------------------------------------------------------------------------
// The rules from the preferences
// ---------------------------------------------------------------------------

let withMatchDict: [String: Any] = [
    "processNames": "", "targetHosts": "*", "targetPorts": "*",
    "protocol": "BOTH", "action": "BLOCK", "enabled": true,
    "clientMatch": ["addresses": ["192.168.1.10"], "subnets": [String](), "macs": [String]()]
]
let readWithMatch = EngineRulesFromPreferences.rules(of: [withMatchDict])
check("the rules of the preferences carry the client conditions",
      readWithMatch.first?.clientMatch?.addresses == ["192.168.1.10"])
check("a rule with client conditions does not become a rule about a program",
      readWithMatch.first?.hasProgram == false)

let oldDict: [String: Any] = [
    "processNames": "", "targetHosts": "*", "targetPorts": "*",
    "protocol": "BOTH", "action": "BLOCK", "enabled": true
]
let oldRead = EngineRulesFromPreferences.rules(of: [oldDict])
check("a rule of an old message has no client conditions", oldRead.first?.clientMatch == nil)
check("a rule of an old message reads the same as before",
      oldRead.first == EngineRule(action: "BLOCK", hosts: ["*"], ports: ["*"],
                                  hasProgram: false, enabled: true, protocolMode: "BOTH"))
let emptyMatchDict = oldDict.merging(["clientMatch": [String: Any]()]) { _, new in new }
check("an empty clientMatch in the preferences is no condition",
      EngineRulesFromPreferences.rules(of: [emptyMatchDict]).first?.clientMatch == nil)

// The payload that goes to the extension and the dictionary the window
// writes keep the field.
let appSource = source("RuleManager.swift", in: appDir)
check("the payload to the extension carries the client conditions",
      appSource.contains("payload[\"clientMatch\"] = clientMatch")
        && appSource.contains("RuleClientMatchCodec.dictionary("))
let rulesViewSource = source("ProxyRulesView.swift", in: appDir)
check("the rule of the window reads the client conditions from the preferences",
      rulesViewSource.contains("RuleClientMatchCodec.match(from: dict[\"clientMatch\"])"))
check("the rule of the window writes the client conditions into the preferences",
      rulesViewSource.contains("RuleClientMatchCodec.dictionary(clientMatch)"))
check("the rule of the window exports the client conditions",
      rulesViewSource.contains("try c.encode(clientMatch, forKey: .clientMatch)"))
check("the rule of the window imports the client conditions",
      rulesViewSource.contains("decodeIfPresent(ProfileSchema.RuleClientMatch.self, forKey: .clientMatch)"))
check("the rule editor has the three inputs of the client conditions",
      rulesViewSource.contains("Client IP addresses") && rulesViewSource.contains("Client subnets (CIDR)")
        && rulesViewSource.contains("Client MAC addresses"))
check("the rule editor says that this machine ignores the client conditions",
      rulesViewSource.contains("Client conditions apply only to traffic from clients of the gateway or the proxy server. The traffic of this machine ignores them."))

// ---------------------------------------------------------------------------
// The matching of an address, a subnet and a MAC
// ---------------------------------------------------------------------------

let socks = proxy("p1")
let target = FlowTarget(name: "example.com", port: 80)

func decide(_ rule: EngineRule, clientAddress: String? = nil, clientMAC: String? = nil,
            target: FlowTarget = target) -> RuleDecision {
    return ProxyRuleEngine.decide(rules: [rule], target: target, proxies: [socks], chains: [:],
                                  clientAddress: clientAddress, clientMAC: clientMAC)
}

let byAddress = EngineRule(action: "BLOCK",
                           clientMatch: ProfileSchema.RuleClientMatch(addresses: ["192.168.1.10"]))
check("a rule for an address matches that client",
      decide(byAddress, clientAddress: "192.168.1.10").upstream == .blocked)
check("a rule for an address does not match another client",
      decide(byAddress, clientAddress: "192.168.1.11").upstream == .direct)
check("a rule for an address ignores the traffic of this machine",
      decide(byAddress).upstream == .blocked)
check("a rule for an address ignores an empty client",
      decide(byAddress, clientAddress: "").upstream == .blocked)
check("a rule for an address does not match an address written as a subnet",
      decide(EngineRule(action: "BLOCK", clientMatch: ProfileSchema.RuleClientMatch(addresses: ["192.168.1.0/24"])),
             clientAddress: "192.168.1.10").upstream == .direct)

let bySubnet = EngineRule(action: "BLOCK",
                          clientMatch: ProfileSchema.RuleClientMatch(subnets: ["192.168.1.0/24"]))
check("a rule for a subnet matches a client in it",
      decide(bySubnet, clientAddress: "192.168.1.77").upstream == .blocked)
check("a rule for a subnet does not match a client outside it",
      decide(bySubnet, clientAddress: "192.168.2.77").upstream == .direct)
check("a rule for a subnet ignores the traffic of this machine",
      decide(bySubnet).upstream == .blocked)
check("a rule for a subnet holds an address written with host bits",
      decide(EngineRule(action: "BLOCK", clientMatch: ProfileSchema.RuleClientMatch(subnets: ["192.168.1.9/24"])),
             clientAddress: "192.168.1.10").upstream == .blocked)
check("an invalid subnet matches no client",
      decide(EngineRule(action: "BLOCK", clientMatch: ProfileSchema.RuleClientMatch(subnets: ["not-a-subnet"])),
             clientAddress: "192.168.1.10").upstream == .direct)

let byV6Address = EngineRule(action: "BLOCK",
                             clientMatch: ProfileSchema.RuleClientMatch(addresses: ["2001:db8::1"]))
check("a rule for an IPv6 address matches it",
      decide(byV6Address, clientAddress: "2001:db8::1").upstream == .blocked)
check("a rule for an IPv6 address matches it in its long form",
      decide(byV6Address, clientAddress: "2001:0db8:0000:0000:0000:0000:0000:0001").upstream == .blocked)
check("a rule for an IPv6 address does not match an IPv4 client",
      decide(byV6Address, clientAddress: "192.168.1.10").upstream == .direct)
let byV6Subnet = EngineRule(action: "BLOCK",
                            clientMatch: ProfileSchema.RuleClientMatch(subnets: ["2001:db8::/32"]))
check("a rule for an IPv6 subnet matches a client in it",
      decide(byV6Subnet, clientAddress: "2001:db8:1234::5").upstream == .blocked)
check("a rule for an IPv6 subnet does not match another subnet",
      decide(byV6Subnet, clientAddress: "2001:db9::5").upstream == .direct)

let byMAC = EngineRule(action: "BLOCK",
                       clientMatch: ProfileSchema.RuleClientMatch(macs: ["aa:bb:cc:dd:ee:ff"]))
check("a rule for a MAC matches a client with that MAC",
      decide(byMAC, clientAddress: "192.168.1.10", clientMAC: "aa:bb:cc:dd:ee:ff").upstream == .blocked)
check("a rule for a MAC matches a MAC written in upper case with dashes",
      decide(byMAC, clientAddress: "192.168.1.10", clientMAC: "AA-BB-CC-DD-EE-FF").upstream == .blocked)
check("a MAC that is not six pairs matches no rule",
      decide(EngineRule(action: "BLOCK", clientMatch: ProfileSchema.RuleClientMatch(macs: ["0a:0b:0c:0d:0e:0f"])),
             clientAddress: "192.168.1.10", clientMAC: "A-B-C-D-E-F").upstream == .direct)
check("a rule for a MAC does not match another MAC",
      decide(byMAC, clientAddress: "192.168.1.10", clientMAC: "aa:bb:cc:dd:ee:fe").upstream == .direct)
check("a rule for a MAC does not match a client whose MAC is not known",
      decide(byMAC, clientAddress: "192.168.1.10").upstream == .direct)
check("a rule for a MAC does not match an invalid client MAC",
      decide(byMAC, clientAddress: "192.168.1.10", clientMAC: "not-a-mac").upstream == .direct)
check("an invalid MAC in a rule matches no client",
      decide(EngineRule(action: "BLOCK", clientMatch: ProfileSchema.RuleClientMatch(macs: ["aa:bb"])),
             clientAddress: "192.168.1.10", clientMAC: "aa:bb:cc:dd:ee:ff").upstream == .direct)
check("a rule for a MAC ignores the traffic of this machine",
      decide(byMAC, clientAddress: nil, clientMAC: nil).upstream == .blocked)
check("a MAC is never matched as a host name",
      decide(byMAC, clientAddress: "192.168.1.10", clientMAC: "aa:bb:cc:dd:ee:ff",
             target: FlowTarget(name: "aa:bb:cc:dd:ee:ff", port: 80)).upstream == .blocked)
check("a rule for a MAC is not about a client without a MAC, even when the host is the text",
      decide(byMAC, clientAddress: "192.168.1.10", clientMAC: nil,
             target: FlowTarget(name: "aa:bb:cc:dd:ee:ff", port: 80)).upstream == .direct)

let addressAndMAC = EngineRule(action: "BLOCK",
                               clientMatch: ProfileSchema.RuleClientMatch(addresses: ["192.168.1.10"],
                                                                           subnets: ["192.168.1.0/24"],
                                                                           macs: ["aa:bb:cc:dd:ee:ff"]))
check("the three conditions of a rule all have to hold",
      decide(addressAndMAC, clientAddress: "192.168.1.10", clientMAC: "aa:bb:cc:dd:ee:ff").upstream == .blocked)
check("a client with the address but not the MAC does not match",
      decide(addressAndMAC, clientAddress: "192.168.1.10", clientMAC: "aa:bb:cc:dd:ee:fe").upstream == .direct)
check("a client with the MAC but not the address does not match",
      decide(addressAndMAC, clientAddress: "192.168.1.99", clientMAC: "aa:bb:cc:dd:ee:ff").upstream == .direct)
check("a rule with a subnet and the wrong MAC does not match",
      decide(EngineRule(action: "BLOCK", clientMatch: ProfileSchema.RuleClientMatch(subnets: ["192.168.1.0/24"],
                                                                                     macs: ["aa:bb:cc:dd:ee:ff"])),
             clientAddress: "192.168.1.99", clientMAC: "aa:bb:cc:dd:ee:fe").upstream == .direct)

// A rule that names a program is still about this machine only, even when
// it has client conditions as well.
let programAndClient = EngineRule(action: "BLOCK", hasProgram: true,
                                  clientMatch: ProfileSchema.RuleClientMatch(addresses: ["192.168.1.10"]))
check("a rule about a program is still skipped for a client",
      decide(programAndClient, clientAddress: "192.168.1.10").upstream == .direct)

// A list of rules in order: the first rule that speaks about the client and
// the flow decides.
let ordered = [
    EngineRule(action: "BLOCK", clientMatch: ProfileSchema.RuleClientMatch(addresses: ["192.168.1.10"])),
    EngineRule(action: "p1", hosts: ["example.com"])
]
let firstClient = ProxyRuleEngine.decide(rules: ordered, target: target, proxies: [socks], chains: [:],
                                        clientAddress: "192.168.1.10")
check("the rule of the client wins for that client", firstClient.upstream == .blocked)
let otherClient = ProxyRuleEngine.decide(rules: ordered, target: target, proxies: [socks], chains: [:],
                                        clientAddress: "192.168.1.11")
check("a rule of another client does not hold this client back",
      otherClient.upstream == .proxy(socks))

// The old call without a client keeps its behaviour for a rule that has no
// client conditions, and treats a rule that has them as about every client.
let plain = EngineRule(action: "BLOCK", hosts: ["example.com"])
check("the old call still reads a plain rule the same way",
      ProxyRuleEngine.decide(rules: [plain], target: target, proxies: [socks], chains: [:]).upstream == .blocked)
check("a rule without client conditions matches every client",
      decide(EngineRule(action: "BLOCK"), clientAddress: "192.168.1.10").upstream == .blocked)

// ---------------------------------------------------------------------------
// The identity of the table and of the list
// ---------------------------------------------------------------------------

let tablePlain = EngineRule(action: "108", hosts: ["example.com"], ports: ["443"])
let tableByAddress = EngineRule(action: "108", hosts: ["example.com"], ports: ["443"],
                                clientMatch: ProfileSchema.RuleClientMatch(addresses: ["192.168.1.10"]))
let tableByOtherAddress = EngineRule(action: "108", hosts: ["example.com"], ports: ["443"],
                                     clientMatch: ProfileSchema.RuleClientMatch(addresses: ["192.168.1.11"]))
let tableBySubnet = EngineRule(action: "108", hosts: ["example.com"], ports: ["443"],
                               clientMatch: ProfileSchema.RuleClientMatch(subnets: ["192.168.1.0/24"]))
let tableByMAC = EngineRule(action: "108", hosts: ["example.com"], ports: ["443"],
                            clientMatch: ProfileSchema.RuleClientMatch(macs: ["aa:bb:cc:dd:ee:ff"]))
let tableEmptyMatch = EngineRule(action: "108", hosts: ["example.com"], ports: ["443"],
                                 clientMatch: ProfileSchema.RuleClientMatch())

check("the table identity is stable", GatewayTableIdentity.identity(of: [tableByAddress])
        == GatewayTableIdentity.identity(of: [tableByAddress]))
check("a rule without client conditions writes the same table line as before",
      GatewayTableIdentity.line(of: tablePlain) == GatewayTableIdentity.line(of: tableEmptyMatch))
check("a rule with client conditions is another table",
      GatewayTableIdentity.identity(of: [tablePlain]) != GatewayTableIdentity.identity(of: [tableByAddress]))
check("another client address is another table",
      GatewayTableIdentity.identity(of: [tableByAddress]) != GatewayTableIdentity.identity(of: [tableByOtherAddress]))
check("a client subnet is another table",
      GatewayTableIdentity.identity(of: [tableByAddress]) != GatewayTableIdentity.identity(of: [tableBySubnet]))
check("a client MAC is another table",
      GatewayTableIdentity.identity(of: [tableByAddress]) != GatewayTableIdentity.identity(of: [tableByMAC]))
check("the table line carries the client conditions",
      GatewayTableIdentity.line(of: tableByAddress).contains("192.168.1.10")
        && GatewayTableIdentity.line(of: tableByMAC).contains("aa:bb:cc:dd:ee:ff"))

func clientMatchPayload(addresses: [String] = [], subnets: [String] = [], macs: [String] = []) -> [String: Any] {
    return ["addresses": addresses, "subnets": subnets, "macs": macs]
}

func payloadRule(clientMatch: [String: Any]? = nil) -> [String: Any] {
    var rule: [String: Any] = [
        "processNames": "", "targetHosts": "example.com", "targetPorts": "443",
        "protocol": "BOTH", "action": "BLOCK", "enabled": true
    ]
    if let clientMatch { rule["clientMatch"] = clientMatch }
    return rule
}

let listPlain = [payloadRule()]
let listSame = [payloadRule()]
let listWithMatch = [payloadRule(clientMatch: clientMatchPayload(addresses: ["192.168.1.10"]))]
let listOtherMatch = [payloadRule(clientMatch: clientMatchPayload(addresses: ["192.168.1.11"]))]
let listCidrMatch = [payloadRule(clientMatch: clientMatchPayload(subnets: ["192.168.1.0/24"]))]
let listEmptyMatch = [payloadRule(clientMatch: clientMatchPayload())]
let listWithKeyInAnotherOrder: [String: Any] = [
    "clientMatch": ["macs": [String](), "subnets": [String](), "addresses": ["192.168.1.10"]],
    "enabled": true, "action": "BLOCK", "protocol": "BOTH",
    "targetPorts": "443", "targetHosts": "example.com", "processNames": ""
]
check("the list identity is stable", RuleListIdentity.identity(of: listWithMatch)
        == RuleListIdentity.identity(of: [payloadRule(clientMatch: clientMatchPayload(addresses: ["192.168.1.10"]))]))
check("a list with client conditions is another list",
      RuleListIdentity.identity(of: listPlain) != RuleListIdentity.identity(of: listWithMatch))
check("another client address is another list",
      RuleListIdentity.identity(of: listWithMatch) != RuleListIdentity.identity(of: listOtherMatch))
check("a client subnet is another list",
      RuleListIdentity.identity(of: listWithMatch) != RuleListIdentity.identity(of: listCidrMatch))
check("an empty client match is the same list as no client conditions",
      RuleListIdentity.identity(of: listPlain) == RuleListIdentity.identity(of: listEmptyMatch))
check("a client match written with the keys in another order is the same list",
      RuleListIdentity.identity(of: listWithMatch) == RuleListIdentity.identity(of: [listWithKeyInAnotherOrder]))
check("the identity of the list does not depend on the order of the outer keys",
      RuleListIdentity.identity(of: listSame) == RuleListIdentity.identity(of: listPlain))

// ---------------------------------------------------------------------------
// The store of the limits
// ---------------------------------------------------------------------------

let suite = "com.sdpong.proxiroute.wp08.tests.\(ProcessInfo.processInfo.processIdentifier)"
let defaults = UserDefaults(suiteName: suite)!
defaults.removePersistentDomain(forName: suite)

check("the limits have a key of their own",
      GatewayClientLimitsStore.storageKey == "gatewayClientLimits")
check("the limits are not kept in the access policy",
      GatewayClientLimitsStore.storageKey != GatewayAccessPolicyStore.storageKey)
check("the limits are not kept in the labels",
      GatewayClientLimitsStore.storageKey != GatewayClientNamesStore.storageKey)
let noLimits = GatewayClientLimitsStore.load(from: defaults)
check("a limit that was never written is no limit", noLimits.isEmpty)

let savedLimits = [
    GatewayClientLimit(client: "192.168.1.10/32", maxConnections: 20),
    GatewayClientLimit(client: "192.168.2.0/24", maxConnections: 5)
]
GatewayClientLimitsStore.save(savedLimits, to: defaults)
check("the limits come back the way they went in", GatewayClientLimitsStore.load(from: defaults) == savedLimits)
defaults.set(Data("not json at all".utf8), forKey: GatewayClientLimitsStore.storageKey)
check("limits that cannot be read are no limit", GatewayClientLimitsStore.load(from: defaults).isEmpty)
defaults.removePersistentDomain(forName: suite)

let parsedLimits = GatewayClientLimitsStore.parseLimits(
    "192.168.1.10 20\n192.168.1.9/24 5, not-an-address 4\n192.168.1.30 0\n192.168.1.40 abc\n\n")
check("the limits are read one per line", parsedLimits.count == 2)
check("a single address is kept as a /32", parsedLimits.first?.client == "192.168.1.10/32")
check("a subnet is normalized", parsedLimits.last?.client == "192.168.1.0/24")
check("the number of connections is kept", parsedLimits.first?.maxConnections == 20)
check("the limits are written back the way they were read",
      GatewayClientLimitsStore.formatLimits(parsedLimits) == "192.168.1.10/32 20\n192.168.1.0/24 5")
check("no limit is written as an empty text", GatewayClientLimitsStore.formatLimits([]).isEmpty)

let exactAndSubnet = [
    GatewayClientLimit(client: "192.168.1.0/24", maxConnections: 5),
    GatewayClientLimit(client: "192.168.1.10/32", maxConnections: 20)
]
check("the entry of the address itself wins over the subnet",
      GatewayClientLimit.limit(for: "192.168.1.10", in: exactAndSubnet)?.maxConnections == 20)
check("another address of the subnet uses the subnet",
      GatewayClientLimit.limit(for: "192.168.1.11", in: exactAndSubnet)?.maxConnections == 5)
check("a client outside the limits has no limit",
      GatewayClientLimit.limit(for: "10.0.0.5", in: exactAndSubnet) == nil)
check("an invalid limit matches no client",
      GatewayClientLimit.limit(for: "192.168.1.10", in: [GatewayClientLimit(client: "not-an-address", maxConnections: 1)]) == nil)
check("an IPv6 limit matches an IPv6 client",
      GatewayClientLimit.limit(for: "2001:db8::5", in: [GatewayClientLimit(client: "2001:db8::/32", maxConnections: 3)])?.maxConnections == 3)

let audit = GatewayClientLimit.auditMessage(clientAddress: "192.168.1.10", transport: "TCP", label: "Phone")
check("the audit names the client, its label and the transport",
      audit.contains("192.168.1.10") && audit.contains("Phone") && audit.contains("TCP"))
check("the audit without a label names the client and the transport",
      GatewayClientLimit.auditMessage(clientAddress: "192.168.1.10", transport: "UDP", label: nil)
        == "A client was turned away by the client limit: 192.168.1.10 (UDP)")
check("the audit carries no proxy address", !audit.contains("127.0.0.1:1080") && !audit.contains("1080"))

// ---------------------------------------------------------------------------
// The counting of the connections of one client
// ---------------------------------------------------------------------------

let limiter = GatewayClientLimiter(limits: [
    GatewayClientLimit(client: "192.168.1.10/32", maxConnections: 2),
    GatewayClientLimit(client: "192.168.1.0/24", maxConnections: 1)
])
check("a client under its limit is let in", limiter.tryAcquire(clientAddress: "192.168.1.10"))
check("a client takes a place for every connection", limiter.activeCount(for: "192.168.1.10") == 1)
check("a client may take its last place", limiter.tryAcquire(clientAddress: "192.168.1.10"))
check("a client at its limit is turned away", !limiter.tryAcquire(clientAddress: "192.168.1.10"))
check("a turned away client takes no place", limiter.activeCount(for: "192.168.1.10") == 2)
limiter.release(clientAddress: "192.168.1.10")
check("a place given back lets the client in again", limiter.tryAcquire(clientAddress: "192.168.1.10"))
check("the count of the client is right after a release", limiter.activeCount(for: "192.168.1.10") == 2)
limiter.release(clientAddress: "192.168.1.10")
limiter.release(clientAddress: "192.168.1.10")
check("the count of a client that has no connection is zero", limiter.activeCount(for: "192.168.1.10") == 0)
check("the limit of another client of the subnet holds it",
      limiter.tryAcquire(clientAddress: "192.168.1.20") && !limiter.tryAcquire(clientAddress: "192.168.1.20"))
limiter.release(clientAddress: "192.168.1.20")
check("a client without a limit may open many connections",
      limiter.tryAcquire(clientAddress: "10.0.0.5") && limiter.tryAcquire(clientAddress: "10.0.0.5")
        && limiter.tryAcquire(clientAddress: "10.0.0.5"))
check("the client without a limit has a count of its own", limiter.activeCount(for: "10.0.0.5") == 3)
limiter.release(clientAddress: "10.0.0.5")
limiter.release(clientAddress: "10.0.0.5")
limiter.release(clientAddress: "10.0.0.5")
check("the limit that is about a client is found",
      limiter.limit(for: "192.168.1.10")?.maxConnections == 2)
check("the limit of another client is found", limiter.limit(for: "192.168.1.20")?.maxConnections == 1)
check("a client without a limit has no limit", limiter.limit(for: "10.0.0.5") == nil)

limiter.update(limits: [GatewayClientLimit(client: "192.168.1.10/32", maxConnections: 1)])
limiter.release(clientAddress: "192.168.1.20")
check("a changed limit is in force at once",
      limiter.tryAcquire(clientAddress: "192.168.1.10") && !limiter.tryAcquire(clientAddress: "192.168.1.10"))
check("a client whose limit was taken away is free again",
      limiter.tryAcquire(clientAddress: "192.168.1.20") && limiter.tryAcquire(clientAddress: "192.168.1.20"))
limiter.update(limits: [])
check("with no limits every client is let in",
      limiter.tryAcquire(clientAddress: "192.168.1.10") && limiter.tryAcquire(clientAddress: "192.168.1.10"))

// ---------------------------------------------------------------------------
// The labels of the clients
// ---------------------------------------------------------------------------

let nameSuite = "com.sdpong.proxiroute.wp08.names.\(ProcessInfo.processInfo.processIdentifier)"
let nameDefaults = UserDefaults(suiteName: nameSuite)!
nameDefaults.removePersistentDomain(forName: nameSuite)
check("the labels have a key of their own", GatewayClientNamesStore.storageKey == "gatewayClientNames")
check("the labels are not kept in the access policy",
      GatewayClientNamesStore.storageKey != GatewayAccessPolicyStore.storageKey)
let noNames = GatewayClientNamesStore.load(from: nameDefaults)
check("a label that was never written is no label", noNames.isEmpty)
check("an address without a label is shown as it is",
      GatewayClientNamesStore.displayName(for: "192.168.1.10", in: noNames) == "192.168.1.10")

let parsedNames = GatewayClientNamesStore.parse("192.168.1.10 Phone\n192.168.1.11\tLiving Room\n\nnot-an-address X\n192.168.1.12\n")
check("the labels are read one per line", parsedNames.count == 2)
check("the label of an address is kept",
      GatewayClientNamesStore.label(for: "192.168.1.10", in: parsedNames) == "Phone")
check("a label may hold spaces",
      GatewayClientNamesStore.label(for: "192.168.1.11", in: parsedNames) == "Living Room")
check("the address of a label is normalized", parsedNames["192.168.1.10/32"] == "Phone")
check("a line without an address or a label is left out", parsedNames["192.168.1.12"] == nil)
check("the label is shown next to the address",
      GatewayClientNamesStore.displayName(for: "192.168.1.10", in: parsedNames) == "192.168.1.10 (Phone)")
check("an address without a label is shown alone next to the labelled one",
      GatewayClientNamesStore.displayName(for: "192.168.1.99", in: parsedNames) == "192.168.1.99")
check("an address in its short form finds the label of the normalized address",
      GatewayClientNamesStore.label(for: "2001:db8::1", in: ["2001:db8::1/128": "Laptop"]) == "Laptop")

let cleanNames = GatewayClientNamesStore.parse("192.168.1.10 Phone\n")
GatewayClientNamesStore.save(cleanNames, to: nameDefaults)
check("the labels come back the way they went in", GatewayClientNamesStore.load(from: nameDefaults) == cleanNames)
check("the stored label is found by its address",
      GatewayClientNamesStore.label(for: "192.168.1.10", defaults: nameDefaults) == "Phone")
check("the stored label is shown with its address",
      GatewayClientNamesStore.displayName(for: "192.168.1.10", defaults: nameDefaults) == "192.168.1.10 (Phone)")
check("the labels are written back one per line",
      GatewayClientNamesStore.format(cleanNames) == "192.168.1.10/32 Phone")
nameDefaults.set(Data("not json at all".utf8), forKey: GatewayClientNamesStore.storageKey)
check("labels that cannot be read are no label", GatewayClientNamesStore.load(from: nameDefaults).isEmpty)
nameDefaults.removePersistentDomain(forName: nameSuite)
defaults.removePersistentDomain(forName: suite)

let longLabel = GatewayClientNamesStore.parse("192.168.1.10 " + String(repeating: "a", count: 80))
check("a label is kept to a length that fits a column",
      GatewayClientNamesStore.label(for: "192.168.1.10", in: longLabel)?.count == 32)
let controlLabel = GatewayClientNamesStore.parse("192.168.1.10 Ph\u{07}one")
check("a label keeps no control character",
      GatewayClientNamesStore.label(for: "192.168.1.10", in: controlLabel) == "Phone")

// ---------------------------------------------------------------------------
// The places in the source that carry the client of the gateway
// ---------------------------------------------------------------------------

let planeSource = source("GatewayDataPlane.swift", in: appDir)
check("the source of the data plane is there", !planeSource.isEmpty)
check("the data plane gives the client's address to the rules of a connection",
      planeSource.contains("names: names, clientAddress: peer.address)"))
check("the data plane gives the client's address to the rules of a datagram",
      planeSource.contains("transport: .udp, names: names, clientAddress: clientAddress)"))
check("the data plane counts the connections of a client",
      planeSource.contains("clientLimiter.tryAcquire(clientAddress: peer.address)")
        && planeSource.contains("defer { clientLimiter.release(clientAddress: peer.address) }"))
check("the data plane counts the flows of datagrams of a client",
      planeSource.contains("clientLimiter.limit(for: clientHost)")
        && planeSource.contains("open >= max"))
check("the data plane audits a client turned away by its limit",
      planeSource.contains("GatewayClientLimit.auditMessage("))
check("the data plane checks the limit after the access policy",
      (planeSource.range(of: "GatewayClientAdmission.decision(")?.lowerBound ?? planeSource.endIndex)
        < (planeSource.range(of: "clientLimiter.tryAcquire(")?.lowerBound ?? planeSource.startIndex))

let routingSource = source("GatewayRouting.swift", in: appDir)
check("the routing of the gateway gives the client's address to the engine",
      routingSource.contains("clientAddress: clientAddress, clientMAC: clientMAC"))
let serverSource = source("LocalProxyServer.swift", in: appDir)
check("the proxy server gives the client's address to the rules",
      serverSource.contains("upstreamChoice(for: target, peer: peer)")
        && serverSource.contains("clientAddress: peer)"))
let dryRunSource = source("RuleDryRun.swift", in: appDir)
check("the dry run of the rules gives the client's address and MAC to the engine",
      dryRunSource.contains("clientAddress: clientAddress, clientMAC: clientMAC"))
check("the dry run of the rules asks the engine about the client conditions",
      dryRunSource.contains("engine.speaksAbout(clientAddress: clientAddress, mac: clientMAC)"))

let controllerSource = source("GatewayController.swift", in: appDir)
check("the controller saves the limits in their own store",
      controllerSource.contains("GatewayClientLimitsStore.save(limits)")
        && controllerSource.contains("GatewayClientLimitsStore.load()"))
check("the controller gives the limits to the data plane",
      controllerSource.contains("dataPlane.updateClientLimits("))
check("the controller saves the labels in their own store",
      controllerSource.contains("GatewayClientNamesStore.save(names)"))
let settingsSource = source("RouteSettingsView.swift", in: appDir)
check("the gateway settings have the limits and the labels",
      settingsSource.contains("GatewayClientPolicySection(viewModel: viewModel)")
        && settingsSource.contains("GatewayClientLimitsStore.parseLimits(")
        && settingsSource.contains("GatewayClientNamesStore.parse("))
let contentSource = source("ContentView.swift", in: appDir)
check("the table of the traffic shows the label with the address",
      contentSource.contains("GatewayClientNamesStore.displayName(for: address)"))
let viewModelSource = source("ProxiRouteViewModel.swift", in: appDir)
check("the flows of the gateway show the label with the address",
      viewModelSource.contains("GatewayClientNamesStore.displayName(for: row.client, in: clientNames)"))

if fails == 0 {
    print("wp08 gateway identity tests: ALL PASS")
} else {
    print("wp08 gateway identity tests: \(fails) FAILED")
    exit(1)
}
