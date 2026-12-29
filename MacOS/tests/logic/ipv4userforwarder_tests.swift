import Foundation
import Darwin

// The user-space IPv4 web forwarder and the IPv6 address choice.
//
// The wildcard redirect of the gateway mode changes the destination of a
// real-address web packet to this machine. On macOS the filter leaves the
// transport checksum wrong, so the kernel drops the packet. The user-space
// forwarder catches the IPv4 packet, rewrites the destination and the port,
// fixes both checksums, and injects the copy through utun. These are the
// pure parts that can be checked without root and without a socket.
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
    check(name, ok)
}

setvbuf(stdout, nil, _IONBF, 0)

let helperDir = ProcessInfo.processInfo.environment["PROXIRoute_HELPER_DIR"] ?? ""
let scriptsDir = ProcessInfo.processInfo.environment["PROXIRoute_SCRIPTS"] ?? ""
func source(_ path: String) -> String {
    return (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}

let phone = "192.168.254.162"
let publicDestination = "172.217.115.4"
let machineV4 = "192.168.254.205"
let phoneBytes = IPv4WebPacketRewriter.ipv4Bytes(phone) ?? []
let publicBytes = IPv4WebPacketRewriter.ipv4Bytes(publicDestination) ?? []
let machineBytes = IPv4WebPacketRewriter.ipv4Bytes(machineV4) ?? []
let otherSubnetBytes = IPv4WebPacketRewriter.ipv4Bytes("192.168.254.1") ?? []
let proxyBytes = IPv4WebPacketRewriter.ipv4Bytes("45.38.107.97") ?? []

let tcpChecksumOriginal: UInt16 = 0xea6f
let tcpChecksumRewritten: UInt16 = 0x05f1
let tcpHeaderOriginal: UInt16 = 0x4973
let tcpHeaderRewritten: UInt16 = 0xa9da
let udpChecksumOriginal: UInt16 = 0x73c7
let udpChecksumRewritten: UInt16 = 0x8f48
let udpHeaderOriginal: UInt16 = 0x4970
let udpHeaderRewritten: UInt16 = 0xa9d7
let optionsHeaderOriginal: UInt16 = 0x466e
let optionsHeaderRewritten: UInt16 = 0xa6d5

func tcpSegment(sourcePort: Int, destinationPort: Int, checksum: UInt16) -> [UInt8] {
    var segment = [UInt8](repeating: 0, count: 20)
    segment[0] = UInt8((sourcePort >> 8) & 0xff)
    segment[1] = UInt8(sourcePort & 0xff)
    segment[2] = UInt8((destinationPort >> 8) & 0xff)
    segment[3] = UInt8(destinationPort & 0xff)
    segment[4] = 0x11; segment[5] = 0x22; segment[6] = 0x33; segment[7] = 0x44
    segment[12] = 0x50; segment[13] = 0x02
    segment[14] = 0xff; segment[15] = 0xff
    segment[16] = UInt8((checksum >> 8) & 0xff)
    segment[17] = UInt8(checksum & 0xff)
    return segment
}

func udpSegment(sourcePort: Int, destinationPort: Int, checksum: UInt16) -> [UInt8] {
    var segment = [UInt8](repeating: 0, count: 8)
    segment[0] = UInt8((sourcePort >> 8) & 0xff)
    segment[1] = UInt8(sourcePort & 0xff)
    segment[2] = UInt8((destinationPort >> 8) & 0xff)
    segment[3] = UInt8(destinationPort & 0xff)
    segment[4] = 0x00; segment[5] = 12
    segment[6] = UInt8((checksum >> 8) & 0xff)
    segment[7] = UInt8(checksum & 0xff)
    return segment + Array("test".utf8)
}

func ipv4Packet(source sourceBytes: [UInt8], destination destinationBytes: [UInt8],
                protocolNumber: UInt8, payload: [UInt8],
                options: [UInt8] = [], flagsAndOffset: UInt16 = 0x4000,
                headerChecksum: UInt16) -> [UInt8] {
    let ihl = 5 + options.count / 4
    let total = 20 + options.count + payload.count
    var packet = [UInt8](repeating: 0, count: total)
    packet[0] = UInt8(0x40 | ihl)
    packet[2] = UInt8((total >> 8) & 0xff)
    packet[3] = UInt8(total & 0xff)
    packet[4] = 0x12; packet[5] = 0x34
    packet[6] = UInt8((flagsAndOffset >> 8) & 0xff)
    packet[7] = UInt8(flagsAndOffset & 0xff)
    packet[8] = 64
    packet[9] = protocolNumber
    packet[10] = UInt8((headerChecksum >> 8) & 0xff)
    packet[11] = UInt8(headerChecksum & 0xff)
    for index in 0..<4 {
        packet[12 + index] = sourceBytes[index]
        packet[16 + index] = destinationBytes[index]
    }
    for index in 0..<options.count { packet[20 + index] = options[index] }
    for index in 0..<payload.count { packet[20 + options.count + index] = payload[index] }
    return packet
}

func ethernetFrame(_ packet: [UInt8]) -> [UInt8] {
    var frame: [UInt8] = [0x26, 0x45, 0xb5, 0x5b, 0x5c, 0xbc,
                          0x02, 0x42, 0xd4, 0xdb, 0xbf, 0xd2, 0x08, 0x00]
    frame.append(contentsOf: packet)
    return frame
}

let tcp = ipv4Packet(source: phoneBytes, destination: publicBytes, protocolNumber: 6,
                     payload: tcpSegment(sourcePort: 41000, destinationPort: 443,
                                         checksum: tcpChecksumOriginal),
                     headerChecksum: tcpHeaderOriginal)
let udp = ipv4Packet(source: phoneBytes, destination: publicBytes, protocolNumber: 17,
                     payload: udpSegment(sourcePort: 50000, destinationPort: 443,
                                         checksum: udpChecksumOriginal),
                     headerChecksum: udpHeaderOriginal)
let options: [UInt8] = [1, 1, 1, 0]
let tcpWithOptions = ipv4Packet(source: phoneBytes, destination: publicBytes, protocolNumber: 6,
                                payload: tcpSegment(sourcePort: 41000, destinationPort: 443,
                                                    checksum: tcpChecksumOriginal),
                                options: options, headerChecksum: optionsHeaderOriginal)

print("the IPv4 network and the policy:")
let subnet = IPv4WebPacketRewriter.IPv4CIDR("192.168.254.0/24")
check(subnet?.matches(phoneBytes) == true, "the phone is in the subnet of the clients")
check(subnet?.matches(otherSubnetBytes) == true, "another client is in the subnet")
check(subnet?.matches(publicBytes) == false, "a public address is not in the subnet")
check(subnet?.prefixBytes == [192, 168, 254], "the prefix of the packet filter is three bytes")
check(IPv4WebPacketRewriter.IPv4CIDR("192.168.254.162")?.prefix == 32,
      "a single address is a network of one address")
check(IPv4WebPacketRewriter.IPv4CIDR("192.168.254.0/33") == nil,
      "a prefix longer than the address is refused")
check(IPv4WebPacketRewriter.IPv4CIDR("not an address") == nil,
      "a sentence is not a network")
check(IPv4WebPacketRewriter.IPv4CIDR("192.168.1.0/25")?.matches([192, 168, 1, 127]) == true,
      "the masked address is inside a network of twenty-five bits")
check(IPv4WebPacketRewriter.IPv4CIDR("192.168.1.0/25")?.matches([192, 168, 1, 128]) == false,
      "the next address is outside a network of twenty-five bits")

let openPolicy = GatewayAccessControl(enabled: false)
let openSources = IPv4WebPacketRewriter.policySourcesV4(subnetV4: "192.168.254.0/24", policy: openPolicy)
check(openSources.allowed.count == 1 && openSources.allowed[0].matches(phoneBytes),
      "the whole subnet is allowed when the policy is off")
check(openSources.denied.isEmpty, "nothing is denied when the policy is off")
let denyPolicy = GatewayAccessControl(enabled: true, defaultPolicy: .deny,
                                      trustedClients: [AccessClientRule(cidr: "192.168.254.162/32"),
                                                       AccessClientRule(cidr: "2001:db8::1/128")],
                                      deniedClients: [AccessClientRule(cidr: "192.168.254.1/32")])
let limited = IPv4WebPacketRewriter.policySourcesV4(subnetV4: "192.168.254.0/24", policy: denyPolicy)
check(limited.allowed.count == 1 && limited.allowed[0].matches(phoneBytes),
      "only the trusted IPv4 client is allowed when the policy denies by default")
check(limited.allowed.allSatisfy { $0.prefix == 32 } == true,
      "the IPv6 trusted client is not taken for the IPv4 list")
check(limited.denied.count == 1 && limited.denied[0].matches([192, 168, 254, 1]),
      "the denied client is read")
check(IPv4WebPacketRewriter.sourceIsAllowed(phoneBytes, allowed: limited.allowed, denied: limited.denied),
      "the trusted client is allowed")
check(!IPv4WebPacketRewriter.sourceIsAllowed([192, 168, 254, 1], allowed: limited.allowed, denied: limited.denied),
      "the denied client is refused")
check(!IPv4WebPacketRewriter.sourceIsAllowed([192, 168, 254, 200], allowed: limited.allowed, denied: limited.denied),
      "an unknown client is refused when the policy denies by default")
let deniedPolicy = GatewayAccessControl(enabled: true, defaultPolicy: .allow,
                                        trustedClients: [],
                                        deniedClients: [AccessClientRule(cidr: "192.168.254.162/32")])
let deniedSources = IPv4WebPacketRewriter.policySourcesV4(subnetV4: "192.168.254.0/24", policy: deniedPolicy)
check(!IPv4WebPacketRewriter.sourceIsAllowed(phoneBytes, allowed: deniedSources.allowed,
                                             denied: deniedSources.denied),
      "a denied client is refused even when the policy allows by default")

print("the reading of the packet:")
let frame = ethernetFrame(tcp)
check(IPv4WebPacketRewriter.ethernetIPv4Packet(from: frame) == tcp,
      "the IPv4 packet is taken out of the Ethernet frame")
var longFrame = frame
longFrame.append(contentsOf: [0, 0, 0, 0])
check(IPv4WebPacketRewriter.ethernetIPv4Packet(from: longFrame) == tcp,
      "trailing bytes of the frame do not hurt")
var wrongFrame = frame
wrongFrame[12] = 0x86
check(IPv4WebPacketRewriter.ethernetIPv4Packet(from: wrongFrame) == nil,
      "an IPv6 frame is not taken for IPv4")
let header = IPv4WebPacketRewriter.addresses(of: tcp)
check(header?.source == phone && header?.destination == publicDestination,
      "the source and destination addresses are read")
check(header?.protocolNumber == 6 && header?.headerLength == 20 && header?.totalLength == 40,
      "the protocol, header length and total length are read")
check(IPv4WebPacketRewriter.packetInfo(of: tcp)?.sourcePort == 41000,
      "the source port is read")
check(IPv4WebPacketRewriter.packetInfo(of: tcp)?.destinationPort == 443,
      "the destination port is read")
check(IPv4WebPacketRewriter.packetInfo(of: udp)?.protocolNumber == 17,
      "the UDP protocol is read")
check(IPv4WebPacketRewriter.packetInfo(of: tcpWithOptions)?.sourcePort == 41000,
      "the ports are read after the IPv4 options")
check(IPv4WebPacketRewriter.packetInfo(of: tcpWithOptions)?.headerLength == 24,
      "the header of the options is twenty-four bytes")
check(IPv4WebPacketRewriter.addresses(of: tcp + [0, 0, 0, 0])?.totalLength == 40,
      "the packet is cut at the length of the IPv4 header")
var fragmented = tcp
fragmented[6] = 0x20
check(IPv4WebPacketRewriter.packetInfo(of: fragmented) == nil,
      "a first fragment is not rewritten")
var laterFragment = tcp
laterFragment[7] = 0x01
check(IPv4WebPacketRewriter.packetInfo(of: laterFragment) == nil,
      "a later fragment is not rewritten")
var icmp = tcp
icmp[9] = 1
check(IPv4WebPacketRewriter.packetInfo(of: icmp) == nil,
      "a packet that is not TCP or UDP is not taken")
var shortPacket = tcp
shortPacket.removeLast(8)
check(IPv4WebPacketRewriter.packetInfo(of: shortPacket) == nil,
      "a packet shorter than its TCP header is refused")
check(IPv4WebPacketRewriter.isWebDestination(protocolNumber: 6, destinationPort: 80),
      "HTTP over TCP is a web destination")
check(IPv4WebPacketRewriter.isWebDestination(protocolNumber: 6, destinationPort: 443),
      "HTTPS over TCP is a web destination")
check(IPv4WebPacketRewriter.isWebDestination(protocolNumber: 17, destinationPort: 443),
      "QUIC over UDP 443 is a web destination")
check(!IPv4WebPacketRewriter.isWebDestination(protocolNumber: 17, destinationPort: 80),
      "UDP 80 is not a web destination")
check(!IPv4WebPacketRewriter.isWebDestination(protocolNumber: 6, destinationPort: 8443),
      "another TCP port is not a web destination")

print("the checksums:")
var tcpSegmentBytes = Array(tcp[20..<tcp.count])
tcpSegmentBytes[16] = 0; tcpSegmentBytes[17] = 0
check(IPv4WebPacketRewriter.checksum(source: phoneBytes, destination: publicBytes,
                                     segment: tcpSegmentBytes, protocolNumber: 6) == tcpChecksumOriginal,
      "the TCP checksum is the known value")
var udpSegmentBytes = Array(udp[20..<udp.count])
udpSegmentBytes[6] = 0; udpSegmentBytes[7] = 0
check(IPv4WebPacketRewriter.checksum(source: phoneBytes, destination: publicBytes,
                                     segment: udpSegmentBytes, protocolNumber: 17) == udpChecksumOriginal,
      "the UDP checksum is the known value")
var headerBytes = Array(tcp[0..<20])
headerBytes[10] = 0; headerBytes[11] = 0
check(IPv4WebPacketRewriter.headerChecksum(headerBytes) == tcpHeaderOriginal,
      "the IPv4 header checksum is the known value")
var optionsHeaderBytes = Array(tcpWithOptions[0..<24])
optionsHeaderBytes[10] = 0; optionsHeaderBytes[11] = 0
check(IPv4WebPacketRewriter.headerChecksum(optionsHeaderBytes) == optionsHeaderOriginal,
      "the IPv4 header checksum with options is the known value")
check(IPv4WebPacketRewriter.headerChecksum([0x45, 0, 0]) == nil,
      "a header that is not a whole number of words has no checksum")

print("the rewrite:")
let rewrittenTCP = IPv4WebPacketRewriter.rewriteForRedirect(packet: tcp,
                                                             redirectAddress: machineBytes,
                                                             redirectPort: 18081)
check(rewrittenTCP != nil, "the TCP packet is rewritten")
if let out = rewrittenTCP {
    check(Array(out[12..<16]) == phoneBytes, "the source address is kept")
    check(Array(out[16..<20]) == machineBytes, "the destination is this machine")
    check(IPv4WebPacketRewriter.ipv4Text(Array(out[16..<20])) == machineV4,
        "the destination is written as an address")
    check(Int(out[22]) << 8 | Int(out[23]) == 18081, "the destination port is the gateway port")
    let ipSum = UInt16(out[10]) << 8 | UInt16(out[11])
    check(ipSum == tcpHeaderRewritten, "the IPv4 header checksum is the known rewritten value")
    let sum = UInt16(out[36]) << 8 | UInt16(out[37])
    check(sum == tcpChecksumRewritten, "the TCP checksum is the known rewritten value")
    check(out.count == tcp.count, "the packet keeps its length")
    check(Array(out[20..<22]) == Array(tcp[20..<22]) && Array(out[24..<32]) == Array(tcp[24..<32]),
          "the fields of the TCP header are kept")
}
let rewrittenUDP = IPv4WebPacketRewriter.rewriteForRedirect(packet: udp,
                                                             redirectAddress: machineBytes,
                                                             redirectPort: 18081)
check(rewrittenUDP != nil, "the UDP packet is rewritten")
if let out = rewrittenUDP {
    check(Int(out[22]) << 8 | Int(out[23]) == 18081, "the UDP destination port is the gateway port")
    let ipSum = UInt16(out[10]) << 8 | UInt16(out[11])
    check(ipSum == udpHeaderRewritten, "the UDP IPv4 header checksum is the known rewritten value")
    let sum = UInt16(out[26]) << 8 | UInt16(out[27])
    check(sum == udpChecksumRewritten, "the UDP checksum is the known rewritten value")
    check(Array(out[28..<32]) == Array("test".utf8), "the UDP payload is kept")
}
let rewrittenOptions = IPv4WebPacketRewriter.rewriteForRedirect(packet: tcpWithOptions,
                                                                 redirectAddress: machineBytes,
                                                                 redirectPort: 18081)
check(rewrittenOptions != nil, "the packet with IPv4 options is rewritten")
if let out = rewrittenOptions {
    check(Array(out[20..<24]) == options, "the IPv4 options are kept")
    check(Int(out[26]) << 8 | Int(out[27]) == 18081, "the port after the options is rewritten")
    let ipSum = UInt16(out[10]) << 8 | UInt16(out[11])
    check(ipSum == optionsHeaderRewritten, "the header checksum with options is the known value")
    let sum = UInt16(out[40]) << 8 | UInt16(out[41])
    check(sum == tcpChecksumRewritten, "the TCP checksum with options is the known value")
}
check(IPv4WebPacketRewriter.rewriteForRedirect(packet: fragmented, redirectAddress: machineBytes,
                                               redirectPort: 18081) == nil,
      "a fragment is not rewritten")
var closedPort = tcp
closedPort[22] = 0x20; closedPort[23] = 0xff
check(IPv4WebPacketRewriter.rewriteForRedirect(packet: closedPort, redirectAddress: machineBytes,
                                               redirectPort: 18081) == nil,
      "a TCP packet for another port is not rewritten")

print("the destinations of the forwarder:")
check(IPv4WebPacketRewriter.destinationNeedsUserForwarder(publicBytes, subnet: subnet,
                                                          ownAddresses: [machineBytes],
                                                          proxyAddresses: [proxyBytes]),
      "a public address outside the subnet is taken by the user-space forwarder")
check(!IPv4WebPacketRewriter.destinationNeedsUserForwarder(otherSubnetBytes, subnet: subnet,
                                                           ownAddresses: [machineBytes],
                                                           proxyAddresses: [proxyBytes]),
      "another address of the subnet is not taken")
check(!IPv4WebPacketRewriter.destinationNeedsUserForwarder(machineBytes, subnet: subnet,
                                                           ownAddresses: [machineBytes],
                                                           proxyAddresses: [proxyBytes]),
      "an address of this machine is not taken")
check(!IPv4WebPacketRewriter.destinationNeedsUserForwarder(proxyBytes, subnet: subnet,
                                                           ownAddresses: [machineBytes],
                                                           proxyAddresses: [proxyBytes]),
      "the address of a proxy is not taken")
check(!IPv4WebPacketRewriter.destinationNeedsUserForwarder([127, 0, 0, 1], subnet: subnet,
                                                           ownAddresses: [], proxyAddresses: []),
      "the loopback is not taken")
check(!IPv4WebPacketRewriter.destinationNeedsUserForwarder([169, 254, 1, 1], subnet: subnet,
                                                           ownAddresses: [], proxyAddresses: []),
      "a link-local address is not taken")
check(!IPv4WebPacketRewriter.destinationNeedsUserForwarder([224, 0, 0, 1], subnet: subnet,
                                                           ownAddresses: [], proxyAddresses: []),
      "a multicast address is not taken")
check(!IPv4WebPacketRewriter.destinationNeedsUserForwarder([255, 255, 255, 255], subnet: subnet,
                                                           ownAddresses: [], proxyAddresses: []),
      "the broadcast address is not taken")
check(!IPv4WebPacketRewriter.destinationNeedsUserForwarder([0, 1, 2, 3], subnet: subnet,
                                                           ownAddresses: [], proxyAddresses: []),
      "the wildcard network is not taken")
check(!IPv4WebPacketRewriter.destinationNeedsUserForwarder([1, 2, 3], subnet: subnet,
                                                           ownAddresses: [], proxyAddresses: []),
      "a destination that is not four bytes is not taken")

print("the IPv6 address choice:")
let flagsSecured: UInt32 = 0x0400
let flagsAutoconf: UInt32 = 0x0040
let flagsTemporary: UInt32 = 0x0080
let flagsDeprecated: UInt32 = 0x0010
let flagsTentative: UInt32 = 0x0002
let flagsDuplicated: UInt32 = 0x0004
let flagsDynamic: UInt32 = 0x0100
let oldDeprecated = GatewayNetwork.IPv6Candidate(
    address: "240e:390:3c2:ea30:107b:2442:4745:870c",
    flags: flagsSecured | flagsAutoconf | flagsDeprecated)
let oldTemporary = GatewayNetwork.IPv6Candidate(
    address: "240e:390:3c2:ea30:70be:e63:cf24:3a6c",
    flags: flagsTemporary | flagsAutoconf | flagsDeprecated)
let localULA = GatewayNetwork.IPv6Candidate(
    address: "fd46:f2b5:48cc:0:101f:9c46:b17b:f7eb",
    flags: flagsSecured | flagsAutoconf)
let newSecured = GatewayNetwork.IPv6Candidate(
    address: "240e:390:349:bee0:448:7714:80a4:52ed",
    flags: flagsSecured | flagsAutoconf)
let newTemporary = GatewayNetwork.IPv6Candidate(
    address: "240e:390:349:bee0:99f7:be7f:f800:80f9",
    flags: flagsTemporary | flagsAutoconf)
let newDynamic = GatewayNetwork.IPv6Candidate(
    address: "240e:390:349:bee0::67a",
    flags: flagsDynamic)
func localCandidates(_ candidates: [GatewayNetwork.IPv6Candidate]) -> [LocalAddresses.IPv6Candidate] {
    return candidates.map { LocalAddresses.IPv6Candidate(address: $0.address, flags: $0.flags) }
}
check(GatewayNetwork.preferredIPv6([oldDeprecated, oldTemporary, localULA, newSecured, newTemporary, newDynamic])
      == newSecured.address,
      "the helper prefers the current secured global address over deprecated, ULA and temporary ones")
check(LocalAddresses.preferredIPv6(localCandidates([oldDeprecated, oldTemporary, localULA, newSecured, newTemporary, newDynamic]))
      == newSecured.address,
      "the app prefers the same current secured global address")
check(GatewayNetwork.preferredIPv6([oldDeprecated, oldTemporary]) == nil,
      "the helper chooses no address when every one is deprecated")
check(LocalAddresses.preferredIPv6(localCandidates([oldDeprecated, oldTemporary])) == nil,
      "the app chooses no address when every one is deprecated")
let tentative = GatewayNetwork.IPv6Candidate(address: "240e:390:349:bee0::1",
                                             flags: flagsSecured | flagsTentative)
let duplicated = GatewayNetwork.IPv6Candidate(address: "240e:390:349:bee0::2",
                                               flags: flagsSecured | flagsDuplicated)
check(GatewayNetwork.preferredIPv6([tentative, duplicated, newTemporary]) == newTemporary.address,
      "tentative and duplicated addresses are left out")
check(LocalAddresses.preferredIPv6(localCandidates([tentative, duplicated, newTemporary])) == newTemporary.address,
      "the app leaves tentative and duplicated addresses out too")
let globalWithoutSecured = GatewayNetwork.IPv6Candidate(address: "240e:390:349:bee0::9",
                                                        flags: flagsAutoconf)
check(GatewayNetwork.preferredIPv6([localULA, globalWithoutSecured]) == globalWithoutSecured.address,
      "a global address is preferred over a unique local one")
check(LocalAddresses.preferredIPv6(localCandidates([localULA, globalWithoutSecured])) == globalWithoutSecured.address,
      "the app prefers a global address over a unique local one")

print("the Wi-Fi Calling datagrams:")
check(IPv4WebPacketRewriter.isWifiCallingDestination(protocolNumber: 17, destinationPort: 500),
      "IKE over UDP 500 is a Wi-Fi Calling destination")
check(IPv4WebPacketRewriter.isWifiCallingDestination(protocolNumber: 17, destinationPort: 4500),
      "NAT-T over UDP 4500 is a Wi-Fi Calling destination")
check(!IPv4WebPacketRewriter.isWifiCallingDestination(protocolNumber: 6, destinationPort: 4500),
      "TCP 4500 is not a Wi-Fi Calling destination")
check(!IPv4WebPacketRewriter.isWifiCallingDestination(protocolNumber: 17, destinationPort: 443),
      "QUIC is not a Wi-Fi Calling destination")
let ePDG = ipv4Packet(source: phoneBytes, destination: publicBytes, protocolNumber: 17,
                      payload: udpSegment(sourcePort: 50000, destinationPort: 4500,
                                          checksum: 0),
                      headerChecksum: 0)
check(IPv4WebPacketRewriter.rewriteForRedirect(packet: ePDG, redirectAddress: machineBytes,
                                               redirectPort: 18081) == nil,
      "a Wi-Fi Calling datagram is not taken for a web packet")
let rewrittenEPDG = IPv4WebPacketRewriter.rewriteForRedirect(packet: ePDG,
                                                             redirectAddress: machineBytes,
                                                             redirectPort: 18081,
                                                             wifiCalling: true)
check(rewrittenEPDG != nil, "the Wi-Fi Calling datagram is rewritten")
if let out = rewrittenEPDG {
    check(Array(out[12..<16]) == phoneBytes, "the source of the ePDG datagram is kept")
    check(Array(out[16..<20]) == machineBytes, "the ePDG datagram goes to this machine")
    check(Int(out[22]) << 8 | Int(out[23]) == 18081, "the ePDG datagram goes to the gateway port")
    check(out.count == ePDG.count, "the ePDG datagram keeps its length")
    var segment = Array(out[20..<out.count])
    segment[6] = 0; segment[7] = 0
    let expected = IPv4WebPacketRewriter.checksum(source: phoneBytes, destination: machineBytes,
                                                  segment: segment, protocolNumber: 17)
    let stored = UInt16(out[26]) << 8 | UInt16(out[27])
    check(stored == expected && stored != 0, "the UDP checksum of the ePDG datagram is rewritten")
    var headerBytes = Array(out[0..<20])
    headerBytes[10] = 0; headerBytes[11] = 0
    check(UInt16(out[10]) << 8 | UInt16(out[11])
            == IPv4WebPacketRewriter.headerChecksum(headerBytes),
          "the IPv4 header checksum of the ePDG datagram is rewritten")
}
check(IPv4WebPacketRewriter.rewriteForRedirect(packet: udp, redirectAddress: machineBytes,
                                               redirectPort: 18081, wifiCalling: true) == nil,
      "a QUIC packet is not rewritten as a Wi-Fi Calling datagram")

print("the wiring of the helper:")
let helperSource = source(helperDir + "/GatewayHelper.swift")
let forwarderSource = source(helperDir + "/GatewayIPv6UserForwarder.swift")
let networkSource = source(helperDir + "/GatewayNetwork.swift")
let localSource = source((ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "") + "/LocalAddresses.swift")
let sysSource = source(helperDir + "/ipv6forwarder_sys.c")
let buildScript = source(scriptsDir + "/build-helper.sh")
check(helperSource.contains("GatewayIPv6UserForwarder(interface:"),
      "the helper makes the user-space forwarder")
check(helperSource.contains("redirectAddressV4: address"),
      "the helper gives the forwarder the IPv4 destination")
check(helperSource.contains("proxyAddresses: rules.proxyAddresses"),
      "the helper gives the forwarder the proxy addresses")
check(forwarderSource.contains("proxiroute_utun_create("),
      "the forwarder makes a tunnel with the system")
check(forwarderSource.contains("proxiroute_utun_write("),
      "the forwarder puts the corrected IPv6 packet into the machine")
check(forwarderSource.contains("proxiroute_utun_write_family("),
      "the forwarder puts the corrected IPv4 packet into the machine")
check(forwarderSource.contains("proxiroute_bpf_open("),
      "the forwarder catches the packets from the interface")
check(forwarderSource.contains("utunAddressV4"),
      "the forwarder gives the tunnel an IPv4 address")
check(forwarderSource.contains("IPv4WebPacketRewriter"),
      "the forwarder uses the IPv4 packet rewrite")
check(forwarderSource.contains("\"/usr/sbin/ndp\""),
      "the forwarder sets the IPv6 neighbor entry of the client")
check(forwarderSource.contains("GatewayAccessControl"),
      "the forwarder takes the access policy")
check(forwarderSource.contains("isWifiCallingDestination"),
      "the forwarder carries the Wi-Fi Calling datagrams")
check(forwarderSource.contains("wfcClient"),
      "the forwarder takes the one Wi-Fi Calling client")
check(helperSource.contains("wfcClient: rules.wfcClient"),
      "the helper gives the forwarder the Wi-Fi Calling client")
check(sysSource.contains("proxiroute_utun_write_family(int fd, int family"),
      "the system layer writes a packet of the family that is named")
check(sysSource.contains("0x0800"),
      "the packet filter of the system takes IPv4 as well")
check(networkSource.contains("ipv6AddressFlags(of:"),
      "the helper reads the flags of the IPv6 address")
check(networkSource.contains("preferredIPv6("),
      "the helper chooses the IPv6 address by its flags")
check(localSource.contains("ipv6AddressFlags(of:"),
      "the app reads the flags of the IPv6 address")
check(localSource.contains("preferredIPv6("),
      "the app chooses the IPv6 address by its flags")
check(buildScript.contains("IPv4WebPacketRewriter.swift"),
      "the build of the helper includes the IPv4 packet rewrite")
check(buildScript.contains("IPv6WebPacketRewriter.swift"),
      "the build of the helper includes the IPv6 packet rewrite")
check(buildScript.contains("GatewayIPv6UserForwarder.swift"),
      "the build of the helper includes the user-space forwarder")
check(buildScript.contains("ipv6forwarder_sys.c"),
      "the build of the helper includes the tunnel and capture sockets")

print(fails == 0 ? "ipv4userforwarder tests: ALL PASS" : "ipv4userforwarder tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
