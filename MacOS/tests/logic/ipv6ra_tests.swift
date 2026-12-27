import Foundation
import Darwin

// The ipv6 Router Advertisement service of the gateway mode.
//
// The clients of the gateway learn this machine as their IPv6 default
// router from a Router Advertisement that is sent to them alone (unicast
// to their link-local address). These are the parts that can be checked
// without root and without a raw socket:
//
//   - the client list: MAC, IPv4 and IPv6 link-local names, normalized;
//   - the Router Advertisement packet: flags, preference, lifetime, source
//     link-layer option and the ICMPv6 checksum over the pseudo-header;
//   - the neighbour tables of arp and ndp, and the link-local address of a
//     client (the table first, EUI-64 as the fallback);
//   - the protocol between the app and the helper, and the store of the
//     settings of the machine.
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

func check(_ ok: Bool, _ name: String) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("the clients of the Router Advertisement:")

check(IPv6RouterAdvertisement.normalizeMAC("0E:79:0D:2A:49:E6") == "0e:79:0d:2a:49:e6",
      "a MAC address is written in lower-case pairs")
check(IPv6RouterAdvertisement.normalizeMAC("e:79:d:2a:49:e6") == "0e:79:0d:2a:49:e6",
      "one-digit parts of a MAC address are accepted and padded")
check(IPv6RouterAdvertisement.normalizeMAC("0e-79-0d-2a-49-e6") == "0e:79:0d:2a:49:e6",
      "a MAC address with dashes is accepted")
check(IPv6RouterAdvertisement.normalizeMAC("0e:79:0d:2a:49") == nil,
      "a MAC address with five parts is not a MAC address")
check(IPv6RouterAdvertisement.normalizeMAC("zz:79:0d:2a:49:e6") == nil,
      "a MAC address with a part that is not hex is not a MAC address")

check(IPv6RouterAdvertisement.normalizeIPv4(" 192.168.50.10 ") == "192.168.50.10",
      "an IPv4 address is trimmed and normalized")
check(IPv6RouterAdvertisement.normalizeIPv4("192.168.50.0/24") == nil,
      "a CIDR is not one client")

check(IPv6RouterAdvertisement.parseClient("0e:79:0d:2a:49:e6") == .mac("0e:79:0d:2a:49:e6"),
      "a MAC address names a client")
check(IPv6RouterAdvertisement.parseClient("192.168.50.10") == .ipv4("192.168.50.10"),
      "an IPv4 address names a client")
check(IPv6RouterAdvertisement.parseClient(" fe80::C79:DFF:FE2A:49E6%en0 ") == .linkLocal("fe80::c79:dff:fe2a:49e6"),
      "an IPv6 link-local address is normalized and its zone is left out")
check(IPv6RouterAdvertisement.parseClient("240e:390:3c2:ea30::1") == nil,
      "an IPv6 global address is not a link-local client")
check(IPv6RouterAdvertisement.parseClient("ff02::1") == nil,
      "the all-nodes multicast address is never a client")
check(IPv6RouterAdvertisement.parseClient("not a client") == nil,
      "a sentence is not a client")

check(IPv6RouterAdvertisement.isLinkLocal(IPv6RouterAdvertisement.linkLocalBytes("fe80::1") ?? []),
      "fe80::1 is a link-local address")
check(IPv6RouterAdvertisement.linkLocalBytes("fe80::1%en0") != nil,
      "a link-local address with a zone is accepted")
check(IPv6RouterAdvertisement.linkLocalBytes("2001:db8::1") == nil,
      "a global address is not a link-local address")
check(IPv6RouterAdvertisement.ipv6Text(IPv6RouterAdvertisement.linkLocalBytes("fe80::c79:dff:fe2a:49e6") ?? [])
      == "fe80::c79:dff:fe2a:49e6", "a link-local address comes back the way it went in")

let clientText = "192.168.50.10\n0e:79:0d:2a:49:e6, fe80::1%en0\n192.168.50.10\nbogus"
let clients = IPv6RouterAdvertisement.parseClients(clientText)
check(clients == [.ipv4("192.168.50.10"), .mac("0e:79:0d:2a:49:e6"), .linkLocal("fe80::1")],
      "the clients are parsed in order and without duplicates")
check(IPv6RouterAdvertisement.clientTexts(from: clientText) == ["192.168.50.10", "0e:79:0d:2a:49:e6", "fe80::1"],
      "the client settings keep the normalized text of the valid clients")
check(IPv6RouterAdvertisement.invalidClientTexts(clientText) == ["bogus"],
      "the invalid pieces of the client text are named")
check(IPv6RouterAdvertisement.formatClients(clients) == "192.168.50.10\n0e:79:0d:2a:49:e6\nfe80::1",
      "the clients are written one per line")

print("the Router Advertisement packet:")

let source = IPv6RouterAdvertisement.linkLocalBytes("fe80::1858:cc9b:4ef2:2610") ?? []
let destination = IPv6RouterAdvertisement.linkLocalBytes("fe80::c79:dff:fe2a:49e6") ?? []
let linkLayer: [UInt8] = [0x26, 0x45, 0xb5, 0x5b, 0x5c, 0xbc]
check(source.count == 16 && destination.count == 16, "the test addresses are sixteen bytes")

let packet = IPv6RouterAdvertisement.message(source: source,
                                             destination: destination,
                                             linkLayerAddress: linkLayer,
                                             routerLifetime: 60) ?? []
check(packet.count == 24, "a Router Advertisement with the link-layer option is 24 bytes")
check(packet.first == 134, "the type is Router Advertisement (134)")
check(packet.count > 1 && packet[1] == 0, "the code is zero")
check(packet.count > 4 && packet[4] == 64, "the current hop limit is 64")
check(packet.count > 5 && packet[5] == 0x08,
      "the preference is high and the M, O and H flags are clear (0x08)")
check(packet.count > 7 && packet[6] == 0 && packet[7] == 60,
      "the router lifetime is 60 seconds in network order")
check(packet.count >= 16 && packet[8..<16].allSatisfy({ $0 == 0 }),
      "reachable time and retrans timer are zero")
check(packet.count >= 24 && packet[16] == 1 && packet[17] == 1,
      "the option is the Source Link-Layer Address option of 8 octets")
check(packet.count >= 24 && Array(packet[18..<24]) == linkLayer,
      "the option carries the link-layer address of this machine")
check(packet.count >= 4 && packet[2] == 0x46 && packet[3] == 0x89,
      "the checksum of the known packet is 0x4689")
var zeroedChecksum = packet
if zeroedChecksum.count >= 4 {
    zeroedChecksum[2] = 0
    zeroedChecksum[3] = 0
}
check(IPv6RouterAdvertisement.checksum(source: source, destination: destination, message: zeroedChecksum) == 0x4689,
      "the checksum is the one's complement sum over the pseudo-header")

check(IPv6RouterAdvertisement.Preference.medium.flags == 0x00, "medium preference is 0x00 in the flags")
check(IPv6RouterAdvertisement.Preference.high.flags == 0x08, "high preference is 0x08 in the flags")
check(IPv6RouterAdvertisement.Preference.low.flags == 0x18, "low preference is 0x18 in the flags")

let medium = IPv6RouterAdvertisement.message(source: source, destination: destination,
                                             linkLayerAddress: linkLayer, preference: .medium) ?? []
check(medium.count == 24 && medium[5] == 0x00, "a medium advertisement carries the medium preference")

let goodbye = IPv6RouterAdvertisement.message(source: source, destination: destination,
                                              linkLayerAddress: linkLayer, routerLifetime: 0) ?? []
check(goodbye.count == 24 && goodbye[6] == 0 && goodbye[7] == 0,
      "a goodbye advertisement has a router lifetime of zero")
check(goodbye.count == 24 && (goodbye[2] != packet[2] || goodbye[3] != packet[3]),
      "the goodbye advertisement has its own checksum")

let global = IPv6RouterAdvertisement.linkLocalBytes("240e:390:3c2:ea30::1") ?? []
check(IPv6RouterAdvertisement.message(source: global, destination: destination,
                                      linkLayerAddress: linkLayer) == nil,
      "a Router Advertisement is never built from a global source")
check(IPv6RouterAdvertisement.message(source: source, destination: global,
                                      linkLayerAddress: linkLayer) == nil,
      "a Router Advertisement is never built for a global destination")
check(IPv6RouterAdvertisement.message(source: source, destination: destination,
                                      linkLayerAddress: [0x26, 0x45]) == nil,
      "a Router Advertisement needs a six-byte link-layer address")
check(IPv6RouterAdvertisement.checksum(source: source, destination: [1, 2], message: packet) == nil,
      "a checksum needs sixteen-byte addresses")
check(IPv6RouterAdvertisement.message(source: source, destination: destination,
                                      linkLayerAddress: linkLayer, routerLifetime: 0)?.count == 24,
      "a router lifetime of zero is a valid advertisement")

print("the neighbour tables and the link-local addresses:")

let arpText = """
? (192.168.50.10) at e:79:d:2a:49:e6 on en0 ifscope [ethernet]
? (192.168.50.11) at (incomplete) on en0 ifscope [ethernet]
? (192.168.50.12) at 00:11:22:33:44:55 on en1 ifscope [ethernet]
? (192.168.50.13) at 02:00:00:00:00:01 on en0 ifscope permanent [ethernet]
"""
let arp = GatewayNeighborTable.parseARP(arpText, interface: "en0")
check(arp["192.168.50.10"] == "0e:79:0d:2a:49:e6", "the ARP table gives the MAC of an IPv4 address")
check(arp["192.168.50.13"] == "02:00:00:00:00:01", "a permanent ARP entry is read as well")
check(arp["192.168.50.11"] == nil, "an incomplete ARP entry is left out")
check(arp["192.168.50.12"] == nil, "an ARP entry of another interface is left out")

let ndpText = """
Neighbor                                Linklayer Address  Netif Expire    St Flgs Prbs
fe80::c79:dff:fe2a:49e6%en0             e:79:d:2a:49:e6      en0 23h27m12s S
240e:390:3c2:ea30::fbb                  6e:6e:50:2c:8e:b4    en0 22h31m36s S
fe80::1234:5678:9abc:def0               02:00:00:00:00:01    en0 1h S
fe80::1111:2222:3333:4444               (incomplete)         en0 expired N
fe80::aaaa:bbbb:cccc:dddd               00:11:22:33:44:55    en1 1h S
"""
let ndp = GatewayNeighborTable.parseNDP(ndpText, interface: "en0")
check(ndp.count == 2, "only the link-local neighbors of the interface are read")
check(ndp.contains(GatewayNeighborTable.LinkLocalNeighbor(linkLocal: "fe80::c79:dff:fe2a:49e6",
                                                          mac: "0e:79:0d:2a:49:e6")),
      "the NDP table gives the link-local address of the MAC of the client")
check(ndp.contains(GatewayNeighborTable.LinkLocalNeighbor(linkLocal: "fe80::1234:5678:9abc:def0",
                                                          mac: "02:00:00:00:00:01")),
      "a link-local neighbor without a zone is read by the interface column")
check(!ndp.contains(where: { $0.linkLocal == "fe80::aaaa:bbbb:cccc:dddd" }),
      "an NDP entry of another interface is left out")

check(GatewayNeighborTable.eui64LinkLocal(mac: "0e:79:0d:2a:49:e6") == "fe80::c79:dff:fe2a:49e6",
      "the EUI-64 fallback of the phone MAC is the observed link-local address")
check(GatewayNeighborTable.eui64LinkLocal(mac: "00:11:22:33:44:55") == "fe80::211:22ff:fe33:4455",
      "the EUI-64 fallback flips the universal/local bit")
check(GatewayNeighborTable.eui64LinkLocal(mac: "not a mac") == nil,
      "an invalid MAC has no EUI-64 address")

var snapshot = GatewayNeighborTable.Snapshot()
snapshot.ipv4ToMAC["192.168.50.10"] = "0e:79:0d:2a:49:e6"
snapshot.macToLinkLocal["0e:79:0d:2a:49:e6"] = "fe80::c79:dff:fe2a:49e6"
snapshot.ipv4ToMAC["192.168.50.13"] = "00:11:22:33:44:55"

let resolved = GatewayNeighborTable.resolve([
    .ipv4("192.168.50.10"),
    .mac("0e:79:0d:2a:49:e6"),
    .ipv4("192.168.50.13"),
    .linkLocal("fe80::1"),
    .ipv4("192.168.50.99"),
    .linkLocal("fe80::1")
], snapshot: snapshot)
check(resolved == ["fe80::c79:dff:fe2a:49e6", "fe80::211:22ff:fe33:4455", "fe80::1"],
      "the clients resolve to link-local addresses in order and without duplicates")
check(GatewayNeighborTable.resolve([.ipv4("192.168.50.99")], snapshot: snapshot).isEmpty,
      "an IPv4 client that the ARP table does not know is left out")

print("the protocol and the settings of the machine:")

let settings = GatewayProtocol.RouterAdvertisement(enabled: true, clients: ["0e:79:0d:2a:49:e6"])
let enableRequest = GatewayProtocol.Request.enable(interface: "en0", redirectPort: 18081,
                                                   routerAdvertisement: settings)
let encodedEnable = GatewayProtocol.encode(enableRequest) ?? Data()
let decodedEnable = GatewayProtocol.decodeRequest(encodedEnable)
check(decodedEnable?.command == .enable, "a request to enable the gateway round-trips")
check(decodedEnable?.routerAdvertisement == settings,
      "the Router Advertisement settings travel with the request to enable the gateway")

let oldEnable = Data("{\"command\":\"enable\",\"interface\":\"en0\",\"redirectPort\":18081}\n".utf8)
let decodedOld = GatewayProtocol.decodeRequest(oldEnable)
check(decodedOld?.command == .enable && decodedOld?.routerAdvertisement == nil,
      "a request of an older app has no Router Advertisement settings and still decodes")

let raRequest = GatewayProtocol.Request.routerAdvertisement(settings)
let decodedRA = GatewayProtocol.decodeRequest(GatewayProtocol.encode(raRequest) ?? Data())
check(decodedRA?.command == .routerAdvertisement,
      "the Router Advertisement settings have a question of their own")
check(decodedRA?.routerAdvertisement == settings,
      "the Router Advertisement question carries the settings")

var response = GatewayProtocol.Response.success(version: "2")
response.supportsRouterAdvertisement = true
response.routerAdvertisementActive = true
let decodedResponse = GatewayProtocol.decodeResponse(GatewayProtocol.encode(response) ?? Data())
check(decodedResponse?.supportsRouterAdvertisement == true,
      "the helper says whether it speaks Router Advertisement")
check(decodedResponse?.routerAdvertisementActive == true,
      "the helper says whether the service is active")

let suite = "com.sdpong.ProxiRoute.tests.ipv6ra.\(ProcessInfo.processInfo.processIdentifier)"
if let defaults = UserDefaults(suiteName: suite) {
    defaults.removePersistentDomain(forName: suite)
    let empty = GatewayRouterAdvertisementStore.load(from: defaults)
    check(!empty.enabled && empty.clients.isEmpty,
          "the settings start with no Router Advertisement and no client")

    let stored = GatewayProtocol.RouterAdvertisement(enabled: true, clients: ["0e:79:0d:2a:49:e6"])
    GatewayRouterAdvertisementStore.save(stored, to: defaults)
    check(GatewayRouterAdvertisementStore.load(from: defaults) == stored,
          "the settings are saved and read back")

    let raw = Data("{\"enabled\":true,\"clients\":[\"192.168.50.10\",\"bogus\",\"fe80::1%en0\",\"192.168.50.10\"]}".utf8)
    defaults.set(raw, forKey: GatewayRouterAdvertisementStore.storageKey)
    let normalized = GatewayRouterAdvertisementStore.load(from: defaults)
    check(normalized == GatewayProtocol.RouterAdvertisement(enabled: true, clients: ["192.168.50.10", "fe80::1"]),
          "the settings are normalized when they are read")

    check(GatewayRouterAdvertisementStore.parseClients("192.168.50.10, e:79:d:2a:49:e6\nfe80::1")
          == ["192.168.50.10", "0e:79:0d:2a:49:e6", "fe80::1"],
          "the text of the window is parsed into normalized clients")
    check(GatewayRouterAdvertisementStore.formatClients(["192.168.50.10", "0e:79:0d:2a:49:e6"])
          == "192.168.50.10\n0e:79:0d:2a:49:e6",
          "the clients are formatted one per line for the window")
    check(GatewayRouterAdvertisementStore.invalidClients("192.168.50.10\nbogus\nff02::1") == ["bogus", "ff02::1"],
          "the lines that are not clients are named for the window")
    defaults.removePersistentDomain(forName: suite)
} else {
    check(false, "the defaults suite of the test could not be made")
}

// The helper has to compile the service and start and stop it with the
// gateway: the source is checked here so that a later change cannot drop it
// without a word.
let helperSource = (try? String(contentsOfFile: (ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? "") + "/GatewayHelper.swift", encoding: .utf8)) ?? ""
check(helperSource.contains("startRouterAdvertisementLocked(request.routerAdvertisement)"),
      "the helper starts the Router Advertisement service when the gateway is enabled")
check(helperSource.contains("stopRouterAdvertisementLocked()"),
      "the helper stops the Router Advertisement service when the gateway is disabled")

print(fails == 0 ? "ipv6ra tests: ALL PASS" : "ipv6ra tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
