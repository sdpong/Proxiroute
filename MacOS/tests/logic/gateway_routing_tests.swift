import Foundation

// The routing of the traffic of the network.
//
// The gateway mode has the rules of the app and the switches above them, and
// it reads them the way the extension reads them: the rule that matched
// decides, and the global mode is the answer for the traffic that no rule
// names.
//
// These are the parts that can be checked without a root and without a
// machine that is really the gateway of a network.

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("gateway routing tests:")

// a proxy of the app, as the engine reads it
let proxy = ProxyEndpoint(id: "108", name: "Local socks5", type: "socks5",
                           host: "127.0.0.1", port: 9991,
                           username: nil, password: nil)
let second = ProxyEndpoint(id: "117", name: "Other socks5", type: "socks5",
                            host: "127.0.0.1", port: 7991,
                            username: nil, password: nil)

// the switches above the rules, as the gateway reads them
func options(global: Bool = false,
              proxyId: String = "DIRECT",
              local: Bool = true,
              udp: Bool = true) -> GatewayRouting.Options {
    var out = GatewayRouting.Options()
    out.globalMode = global
    out.globalProxyId = proxyId
    out.localNetworkDirect = local
    out.proxyUDP = udp
    return out
}

// a decision, without going through the data plane
func decide(rules: [EngineRule],
             proxies: [ProxyEndpoint] = [proxy],
             chains: [String: [String]] = [:],
             options: GatewayRouting.Options,
             address: String = "93.184.216.34",
             name: String? = nil,
             port: Int = 443,
             transport: FlowProtocol = .tcp) -> GatewayRouting.Decision {
    let target = FlowTarget(name: name, address: address, port: port, transport: transport)
    return GatewayRouting.decide(rules: rules, proxies: proxies, chains: chains,
                                 options: options, target: target)
}

// ---------------------------------------------------------------- the rules first

print("the rules decide:")

// a rule that names the address sends the traffic through its proxy
let byAddress = EngineRule(action: "108", hosts: ["93.184.216.34"], ports: ["443"])
check(decide(rules: [byAddress], options: options()).upstream == .proxy(proxy),
      "a rule that names the address sends the traffic through its proxy")

// the global mode does not get in the way of a rule that matched
check(decide(rules: [byAddress], options: options(global: true, proxyId: "117")).upstream == .proxy(proxy),
      "a rule that matched decides even when the global mode is on")

// a rule that names a program is not about a client of the network
let withProgram = EngineRule(action: "BLOCK", hosts: [], ports: [], hasProgram: true)
check(decide(rules: [withProgram], options: options()).upstream == .direct,
      "a rule that names a program is skipped")

// a rule that blocks, blocks
let blocking = EngineRule(action: "BLOCK", hosts: ["93.184.216.34"])
check(decide(rules: [blocking], options: options()).upstream == .blocked,
      "a rule that blocks blocks the traffic")

// a rule that points at a chain walks through the chain
let chainRule = EngineRule(action: "chain:126", hosts: [])
check(decide(rules: [chainRule], proxies: [proxy, second],
             chains: ["126": ["117"]], options: options()).upstream == .chain([second]),
      "a rule that points at a chain walks through the chain")

// ---------------------------------------------------------------- the order of the rules

print("the order of the rules is the order of the answers:")

// The order of the rules is the order they are read in, and the first rule
// that is about the traffic decides. Two rules that say the same host are put
// in both orders here, and the way out has to follow the order.
//
// The rules are made the way the preferences make them: the list of the
// preferences is read by the production entry, and the engine reads what it
// read. A rule that says "every program" is a rule about the traffic of the
// network as well, and it has to be read as one.
func rulesFromPreferences(_ dicts: [[String: Any]]) -> [EngineRule] {
    return EngineRulesFromPreferences.rules(of: dicts)
}

let firstRule: [String: Any] = ["action": "108", "targetHosts": "example.com", "targetPorts": "443",
                                "processNames": "*", "enabled": true, "protocol": "TCP"]
let secondRule: [String: Any] = ["action": "DIRECT", "targetHosts": "example.com", "targetPorts": "443",
                                 "processNames": "*", "enabled": true, "protocol": "TCP"]

// The rule names a host, so the flow has to name it too: the gateway matches
// a rule about a host against the name of the place the traffic goes to.
let proxyFirst = rulesFromPreferences([firstRule, secondRule])
check(decide(rules: proxyFirst, options: options(), name: "example.com").upstream == .proxy(proxy),
      "the rule that comes first decides, and a rule that says every program is about the traffic of the network")

let directFirst = rulesFromPreferences([secondRule, firstRule])
check(decide(rules: directFirst, options: options(), name: "example.com").upstream == .direct,
      "the same two rules in the other order send the traffic another way")

// The port is part of the question, and the name is too.
check(decide(rules: proxyFirst, options: options(), name: "example.com", port: 80).upstream == .direct,
      "the same rule does not speak about another port")

check(decide(rules: proxyFirst, options: options(), name: "other.example.org").upstream == .direct,
      "the rule that names the host does not speak about another host")

// A rule that names one program is not about the traffic of the network, and
// the rule that comes after it answers for that traffic.
let programRule: [String: Any] = ["action": "108", "targetHosts": "example.com", "targetPorts": "443",
                                  "processNames": "Safari", "enabled": true, "protocol": "TCP"]
let behindProgram = rulesFromPreferences([programRule, secondRule])
check(decide(rules: behindProgram, options: options(), name: "example.com").upstream == .direct,
      "a rule that names one program is skipped, and the rule behind it answers")

// A name that is a pattern of another name is a different name.
let patternRule: [String: Any] = ["action": "108", "targetHosts": "*.example.com", "targetPorts": "443",
                                  "processNames": "*", "enabled": true, "protocol": "TCP"]
check(decide(rules: rulesFromPreferences([patternRule]), options: options(),
             name: "www.example.com").upstream == .proxy(proxy),
      "a rule that names a tree of hosts speaks about the host in it")

// ---------------------------------------------------------------- the lists that hold nothing

print("a list that holds nothing is a condition that holds nothing:")

// A list of hosts or of ports that was written down and holds nothing but
// separators is a condition that holds nothing: the rule is not about every
// host and not about every port, it is about no host and no port at all.
//
// The engine used to read it the other way round - the empty pieces were
// skipped and the list came out empty, and an empty list means "no
// condition" - so the rule was about every host on the gateway and about no
// host on this machine. A rule that was written to hold nothing held
// everything on the network.
//
// These rules are asked through the production entry and the traffic is
// really routed by them: a rule that holds nothing does not take the
// traffic, and the rule behind it answers.
let hostsNothing: [String: Any] = ["action": "108", "targetHosts": ";", "targetPorts": "",
                                    "processNames": "*", "enabled": true, "protocol": "TCP"]
let portsNothing: [String: Any] = ["action": "108", "targetHosts": "", "targetPorts": ",",
                                   "processNames": "*", "enabled": true, "protocol": "TCP"]
let behindNothing = rulesFromPreferences([hostsNothing, secondRule])

check(decide(rules: behindNothing, options: options(), name: "example.com").upstream == .direct,
      "a rule whose host list holds nothing does not take the traffic, and the rule behind it answers")
check(decide(rules: rulesFromPreferences([portsNothing, secondRule]), options: options(),
             name: "example.com", port: 443).upstream == .direct,
      "a rule whose port list holds nothing does not take the traffic, and the rule behind it answers")

// And on its own, such a rule takes nothing at all: the traffic goes out
// the way the traffic that no rule names goes.
check(decide(rules: rulesFromPreferences([hostsNothing]), options: options(),
             name: "example.com").upstream == .direct,
      "a rule whose host list holds nothing takes no traffic on its own")
check(decide(rules: rulesFromPreferences([portsNothing]), options: options(),
             name: "example.com", port: 443).upstream == .direct,
      "a rule whose port list holds nothing takes no traffic on its own")

// A list of nothing but spaces is a list that was written down and holds
// nothing: it is not the same thing as a list that was not written down at
// all, and the traffic it decides is different.
let hostsSpaces: [String: Any] = ["action": "108", "targetHosts": " ", "targetPorts": "",
                                   "processNames": "*", "enabled": true, "protocol": "TCP"]
let portsSpaces: [String: Any] = ["action": "108", "targetHosts": "", "targetPorts": " ",
                                  "processNames": "*", "enabled": true, "protocol": "TCP"]

check(decide(rules: rulesFromPreferences([hostsSpaces]), options: options(),
             name: "example.com").upstream == .direct,
      "a rule whose host list holds nothing but spaces takes no traffic on its own")
check(decide(rules: rulesFromPreferences([portsSpaces]), options: options(),
             name: "example.com", port: 443).upstream == .direct,
      "a rule whose port list holds nothing but spaces takes no traffic on its own")
check(decide(rules: rulesFromPreferences([hostsSpaces, secondRule]), options: options(),
             name: "example.com").upstream == .direct,
      "a rule whose host list holds nothing but spaces does not take the traffic, and the rule behind it answers")
check(decide(rules: rulesFromPreferences([portsSpaces, secondRule]), options: options(),
             name: "example.com", port: 443).upstream == .direct,
      "a rule whose port list holds nothing but spaces does not take the traffic, and the rule behind it answers")

// The list that was not written down at all is the other thing: it is no
// condition at all, and the rule takes every host and every port.
let hostsNothingAtAll: [String: Any] = ["action": "108", "targetHosts": "", "targetPorts": "",
                                         "processNames": "*", "enabled": true, "protocol": "TCP"]
let portsNothingAtAll: [String: Any] = ["action": "108", "targetHosts": "", "targetPorts": "",
                                        "processNames": "*", "enabled": true, "protocol": "TCP"]

check(decide(rules: rulesFromPreferences([hostsNothingAtAll]), options: options(),
             name: "example.com").upstream == .proxy(proxy),
      "a rule with an empty host list takes every host")
check(decide(rules: rulesFromPreferences([portsNothingAtAll]), options: options(),
             name: "example.com", port: 443).upstream == .proxy(proxy),
      "a rule with an empty port list takes every port")

// A list that holds one real entry is a condition about that entry, and the
// traffic that is not about it is not taken.
let oneHost: [String: Any] = ["action": "108", "targetHosts": "example.com", "targetPorts": "",
                               "processNames": "*", "enabled": true, "protocol": "TCP"]
check(decide(rules: rulesFromPreferences([oneHost]), options: options(),
             name: "example.com").upstream == .proxy(proxy),
      "a rule that names one host takes that host")
check(decide(rules: rulesFromPreferences([oneHost]), options: options(),
             name: "other.example.org").upstream == .direct,
      "a rule that names one host does not take another host")

// ---------------------------------------------------------------- the global mode

print("the global mode answers for the traffic that no rule names:")

// without the global mode the traffic goes straight out
check(decide(rules: [], options: options()).upstream == .direct,
      "a traffic that no rule names goes straight out without the global mode")

// with the global mode it goes through the proxy that was chosen
check(decide(rules: [], options: options(global: true, proxyId: "108")).upstream == .proxy(proxy),
      "the global mode sends the traffic that no rule names through its proxy")

// the global mode may name DIRECT, which is a proxy of its own
check(decide(rules: [], options: options(global: true, proxyId: "DIRECT")).upstream == .direct,
      "the global mode may send everything straight out")

// a global proxy that is not in the list says so instead of failing quietly
let missing = decide(rules: [], options: options(global: true, proxyId: "999"))
check(missing.upstream == .direct, "a global proxy that is not in the list sends the traffic straight out")
check(missing.note != nil, "a global proxy that is not in the list says why")

// a rule that names a program does not stop the global mode from answering
// for the traffic of the network: the client has no program, so the rule was
// never about it
check(decide(rules: [withProgram], options: options(global: true, proxyId: "108")).upstream == .proxy(proxy),
      "the global mode answers for the traffic a program rule never named")

// ---------------------------------------------------------------- the local network

print("the traffic of the local network stays local:")

// the traffic of the local network is not part of the global mode
check(decide(rules: [], options: options(global: true, proxyId: "108"),
             address: "192.168.254.140").upstream == .direct,
      "the traffic of the local network stays out of the global mode")

// it goes through the proxy when the switch is off
check(decide(rules: [], options: options(global: true, proxyId: "108", local: false),
             address: "192.168.254.140").upstream == .proxy(proxy),
      "the traffic of the local network goes through the proxy when the switch is off")

// a rule that named the traffic still decides: the switch is about the
// traffic that no rule names
check(decide(rules: [byAddress], options: options(global: true, proxyId: "108"),
             address: "93.184.216.34").upstream == .proxy(proxy),
      "a rule that matched decides over the local network switch")

// ---------------------------------------------------------------- udp

print("udp:")

// udp goes through the proxy of the global mode like tcp does
check(decide(rules: [], options: options(global: true, proxyId: "108"),
             transport: .udp).upstream == .proxy(proxy),
      "the global mode sends a datagram through its proxy")

// when udp may not use a proxy it goes out directly
check(decide(rules: [], options: options(global: true, proxyId: "108", udp: false),
             transport: .udp).upstream == .direct,
      "a datagram goes straight out when udp may not use a proxy")

// the switch is about the proxy only: a rule that blocks still blocks
check(decide(rules: [blocking], options: options(global: true, proxyId: "108", udp: false),
             transport: .udp).upstream == .blocked,
      "a rule that blocks a datagram still blocks it when udp may not use a proxy")

// a chain cannot carry a datagram, and the engine has already said so
let chainUDP = decide(rules: [chainRule], proxies: [proxy, second],
                       chains: ["126": ["117"]], options: options(global: true, proxyId: "108"),
                       transport: .udp)
check(chainUDP.upstream == .direct, "a datagram cannot walk a chain")
check(chainUDP.note != nil, "a datagram that cannot walk a chain says why")

// ---------------------------------------------------------------- the ports

print("the ports:")

// a rule that names the port sends the traffic through its proxy
let byPort = EngineRule(action: "108", hosts: [], ports: ["443"])
check(decide(rules: [byPort], options: options()).upstream == .proxy(proxy),
      "a rule that names the port sends the traffic through its proxy")

// a rule of another port does not
check(decide(rules: [byPort], options: options(), port: 80).upstream == .direct,
      "a rule of another port does not send the traffic anywhere")

// the global mode answers for a port no rule names
check(decide(rules: [byPort], options: options(global: true, proxyId: "108"), port: 80).upstream == .proxy(proxy),
      "the global mode answers for a port that no rule names")

// ---------------------------------------------------------------- the data plane

print("the data plane reads the same:")

// the plan of the data plane carries the decision of the routing
let plan = GatewayDataPlane.plan(rules: [], proxies: [proxy], chains: [:],
                                 options: options(global: true, proxyId: "108"),
                                 originalAddress: "93.184.216.34", originalPort: 443)
check(plan.upstream == .proxy(proxy),
      "the data plane sends the traffic that no rule names through the proxy of the global mode")

// and the plan of a datagram as well
let datagram = GatewayDataPlane.plan(rules: [], proxies: [proxy], chains: [:],
                                     options: options(global: true, proxyId: "108"),
                                     originalAddress: "93.184.216.34", originalPort: 443,
                                     transport: .udp)
check(datagram.upstream == .proxy(proxy),
      "the data plane sends a datagram that no rule names through the proxy of the global mode")

// without the global mode the traffic still goes straight out
let plain = GatewayDataPlane.plan(rules: [], proxies: [proxy], chains: [:],
                                  originalAddress: "93.184.216.34", originalPort: 443)
check(plain.upstream == .direct, "the data plane sends the traffic straight out without the global mode")

print("gateway routing tests: ALL PASS")
