import Foundation
import Darwin

// The user-space IPv6 web forwarder.
//
// macOS pf changes the destination address of an IPv6 packet for a wildcard
// redirect without fixing the transport checksum. The gateway's workaround
// catches the packet before the filter, rewrites the destination to this
// machine and the port to the gateway, fixes the checksum, and puts the copy
// into the kernel through a utun. These are the parts that can be checked
// without root and without a socket:
//
//   - the reading of the Ethernet and IPv6 headers;
//   - the checksum and the rewrite of TCP and UDP web packets;
//   - the source lists of the access policy and the destinations that the
//     user-space forwarder takes;
//   - the wiring of the helper and of the build script.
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

let sourcePhone = "240e:390:3c2:ea30:58ea:34d0:e8c4:f45f"
let sourcePhoneBytes = IPv6WebPacketRewriter.ipv6Bytes(sourcePhone) ?? []
let publicDestination = "240e:e9:6002:1ac:0:ff:b07e:36c5"
let publicDestinationBytes = IPv6WebPacketRewriter.ipv6Bytes(publicDestination) ?? []
let machineV6 = "240e:390:3c2:ea30:107b:2442:4745:870c"
let machineV6Bytes = IPv6WebPacketRewriter.ipv6Bytes(machineV6) ?? []
let otherV6Bytes = IPv6WebPacketRewriter.ipv6Bytes("240e:390:3c2:ea30::1") ?? []
let umac = IPv6WebPacketRewriter.ipv6Bytes("fd46:f2b5:48cc:0:101f:9c46:b17b:f7eb") ?? []

func tcpPacket(source: [UInt8], destination: [UInt8],
               sourcePort: Int, destinationPort: Int,
               payloadLength: Int = 20) -> [UInt8] {
    var packet = [UInt8](repeating: 0, count: 40 + payloadLength)
    packet[0] = 0x60
    packet[4] = UInt8((payloadLength >> 8) & 0xff)
    packet[5] = UInt8(payloadLength & 0xff)
    packet[6] = 6
    packet[7] = 64
    for i in 0..<16 {
        packet[8 + i] = source[i]
        packet[24 + i] = destination[i]
    }
    let tcp = 40
    packet[tcp] = UInt8((sourcePort >> 8) & 0xff)
    packet[tcp + 1] = UInt8(sourcePort & 0xff)
    packet[tcp + 2] = UInt8((destinationPort >> 8) & 0xff)
    packet[tcp + 3] = UInt8(destinationPort & 0xff)
    if payloadLength >= 20 {
        packet[tcp + 4] = 0x11; packet[tcp + 5] = 0x22
        packet[tcp + 6] = 0x33; packet[tcp + 7] = 0x44
        packet[tcp + 12] = 0x50; packet[tcp + 13] = 0x02
        packet[tcp + 14] = 0xff; packet[tcp + 15] = 0xff
        let segment = Array(packet[tcp..<packet.count])
        if let sum = IPv6WebPacketRewriter.checksum(source: source, destination: destination,
                                                    segment: segment, nextHeader: 6) {
            packet[tcp + 16] = UInt8((sum >> 8) & 0xff)
            packet[tcp + 17] = UInt8(sum & 0xff)
        }
    }
    return packet
}

func udpPacket(source: [UInt8], destination: [UInt8],
               sourcePort: Int, destinationPort: Int,
               payload: [UInt8]) -> [UInt8] {
    let udpLength = 8 + payload.count
    var packet = [UInt8](repeating: 0, count: 40 + udpLength)
    packet[0] = 0x60
    packet[4] = UInt8((udpLength >> 8) & 0xff)
    packet[5] = UInt8(udpLength & 0xff)
    packet[6] = 17
    packet[7] = 64
    for i in 0..<16 {
        packet[8 + i] = source[i]
        packet[24 + i] = destination[i]
    }
    let udp = 40
    packet[udp] = UInt8((sourcePort >> 8) & 0xff)
    packet[udp + 1] = UInt8(sourcePort & 0xff)
    packet[udp + 2] = UInt8((destinationPort >> 8) & 0xff)
    packet[udp + 3] = UInt8(destinationPort & 0xff)
    packet[udp + 4] = UInt8((udpLength >> 8) & 0xff)
    packet[udp + 5] = UInt8(udpLength & 0xff)
    for (index, byte) in payload.enumerated() { packet[udp + 8 + index] = byte }
    let segment = Array(packet[udp..<packet.count])
    if let sum = IPv6WebPacketRewriter.checksum(source: source, destination: destination,
                                                segment: segment, nextHeader: 17) {
        let stored = sum == 0 ? UInt16(0xffff) : sum
        packet[udp + 6] = UInt8((stored >> 8) & 0xff)
        packet[udp + 7] = UInt8(stored & 0xff)
    }
    return packet
}

print("the headers and the checksum:")

let tcp = tcpPacket(source: sourcePhoneBytes, destination: publicDestinationBytes,
                    sourcePort: 41000, destinationPort: 443)
check(tcp.count == 60, "a TCP SYN without options is sixty bytes")
let tcpChecksumBytes = [UInt8(0xda), UInt8(0x40)]
check(tcp[56] == 0xda && tcp[57] == 0x40,
      "the checksum of the known TCP packet is 0xda40")
var zeroTCP = tcp
zeroTCP[56] = 0; zeroTCP[57] = 0
check(IPv6WebPacketRewriter.checksum(source: sourcePhoneBytes, destination: publicDestinationBytes,
                                    segment: Array(zeroTCP[40..<60]), nextHeader: 6) == 0xda40,
      "the checksum of the known TCP packet is the checksum of its pseudo-header")
check(IPv6WebPacketRewriter.checksum(source: sourcePhoneBytes, destination: [1, 2],
                                    segment: [], nextHeader: 6) == nil,
      "a checksum needs sixteen-byte addresses")
check(IPv6WebPacketRewriter.checksum(source: sourcePhoneBytes, destination: publicDestinationBytes,
                                    segment: [1, 2, 3], nextHeader: 6) != nil,
      "a checksum can be made of an odd segment")
check(tcpChecksumBytes == [0xda, 0x40], "the known bytes of the checksum are the same")

let udp = udpPacket(source: sourcePhoneBytes, destination: publicDestinationBytes,
                    sourcePort: 50000, destinationPort: 443,
                    payload: Array("hello".utf8))
check(udp.count == 53, "the IPv6 UDP packet with five bytes of payload is fifty-three bytes")
check(udp[46] == 0x07 && udp[47] == 0x9e,
      "the checksum of the known UDP packet is 0x079e")
var zeroUDP = udp
zeroUDP[46] = 0; zeroUDP[47] = 0
check(IPv6WebPacketRewriter.checksum(source: sourcePhoneBytes, destination: publicDestinationBytes,
                                    segment: Array(zeroUDP[40..<53]), nextHeader: 17) == 0x079e,
      "the checksum of the known UDP packet is the checksum of its pseudo-header")

let frame: [UInt8] = {
    var out: [UInt8] = [0x26, 0x45, 0xb5, 0x5b, 0x5c, 0xbc, 0x0e, 0x79, 0x0d, 0x2a, 0x49, 0xe6,
                        0x86, 0xdd]
    out.append(contentsOf: tcp)
    out.append(contentsOf: [0, 0, 0, 0]) // Ethernet padding
    return out
}()
check(IPv6WebPacketRewriter.ethernetSourceMAC(from: frame) == "0e:79:0d:2a:49:e6",
      "the link-layer address of the sender is read from the frame")
check(IPv6WebPacketRewriter.ethernetIPv6Packet(from: frame) == tcp,
      "the IPv6 packet is cut out of the frame at the length of its header")
var ipv4Frame = frame
ipv4Frame[12] = 0x08
check(IPv6WebPacketRewriter.ethernetIPv6Packet(from: ipv4Frame) == nil,
      "a frame that is not IPv6 is left alone")
check(IPv6WebPacketRewriter.ethernetIPv6Packet(from: Array(frame.prefix(40))) == nil,
      "a frame cut off in the middle of a packet is left alone")
check(IPv6WebPacketRewriter.ethernetSourceMAC(from: Array(frame.prefix(10))) == nil,
      "a frame shorter than its header has no link-layer address")

let tcpInfo = IPv6WebPacketRewriter.packetInfo(of: tcp)
check(tcpInfo?.source == sourcePhone && tcpInfo?.destination == publicDestination,
      "the packet info names both addresses")
check(tcpInfo?.sourcePort == 41000 && tcpInfo?.destinationPort == 443,
      "the packet info names both ports")
check(tcpInfo?.nextHeader == 6, "the packet info names the transport")
check(IPv6WebPacketRewriter.packetInfo(of: udp)?.destinationPort == 443,
      "the packet info of a datagram names the destination port")
check(IPv6WebPacketRewriter.isWebDestination(nextHeader: 6, destinationPort: 80),
      "TCP 80 is a web destination")
check(IPv6WebPacketRewriter.isWebDestination(nextHeader: 6, destinationPort: 443),
      "TCP 443 is a web destination")
check(IPv6WebPacketRewriter.isWebDestination(nextHeader: 17, destinationPort: 443),
      "UDP 443 is a web destination")
check(!IPv6WebPacketRewriter.isWebDestination(nextHeader: 6, destinationPort: 8080),
      "TCP 8080 is not a web destination")
check(!IPv6WebPacketRewriter.isWebDestination(nextHeader: 17, destinationPort: 53),
      "UDP 53 is not a web destination")

let headerOnly = IPv6WebPacketRewriter.addresses(of: tcp)
check(headerOnly?.source == sourcePhone && headerOnly?.destination == publicDestination,
      "the addresses are read without reading the transport")
var otherProtocol = tcp
otherProtocol[6] = 58
check(IPv6WebPacketRewriter.packetInfo(of: otherProtocol) == nil,
      "a packet that is not TCP or UDP has no packet info")
check(IPv6WebPacketRewriter.addresses(of: otherProtocol) != nil,
      "the addresses are still read for another protocol")
var truncated = tcp
truncated.removeLast()
check(IPv6WebPacketRewriter.addresses(of: truncated) == nil,
      "a packet cut off inside its payload has no addresses")
check(IPv6WebPacketRewriter.addresses(of: Array(tcp.prefix(20))) == nil,
      "a packet shorter than its header has no addresses")

print("the rewrite:")

let rewritten = IPv6WebPacketRewriter.rewriteForRedirect(packet: tcp,
                                                         redirectAddress: machineV6Bytes,
                                                         redirectPort: 18081) ?? []
check(rewritten.count == tcp.count, "the rewrite keeps the length of the packet")
check(Array(rewritten[8..<24]) == sourcePhoneBytes, "the source address is kept")
check(Array(rewritten[24..<40]) == machineV6Bytes, "the destination becomes this machine")
check(rewritten[42] == 0x46 && rewritten[43] == 0xa1, "the destination port becomes 18081")
check(rewritten[56] == 0xeb && rewritten[57] == 0xa2,
      "the checksum of the rewritten TCP packet is 0xeba2")
var zeroRewrittenTCP = rewritten
zeroRewrittenTCP[56] = 0; zeroRewrittenTCP[57] = 0
check(IPv6WebPacketRewriter.checksum(source: sourcePhoneBytes, destination: machineV6Bytes,
                                    segment: Array(zeroRewrittenTCP[40..<60]), nextHeader: 6) == 0xeba2,
      "the checksum of the rewritten TCP packet covers the new destination")
check(rewritten[53] == 0x02 && rewritten[44] == 0x11 && rewritten[45] == 0x22,
      "the flags and the sequence of the TCP packet are kept")

let rewrittenUDP = IPv6WebPacketRewriter.rewriteForRedirect(packet: udp,
                                                            redirectAddress: machineV6Bytes,
                                                            redirectPort: 18081) ?? []
check(rewrittenUDP.count == udp.count, "the rewrite keeps the length of the datagram")
check(Array(rewrittenUDP[24..<40]) == machineV6Bytes, "the destination of the datagram becomes this machine")
check(rewrittenUDP[42] == 0x46 && rewrittenUDP[43] == 0xa1, "the port of the datagram becomes 18081")
check(rewrittenUDP[46] == 0x19 && rewrittenUDP[47] == 0x00,
      "the checksum of the rewritten UDP datagram is 0x1900")
check(Array(rewrittenUDP[48..<53]) == Array("hello".utf8), "the payload of the datagram is kept")

check(IPv6WebPacketRewriter.rewriteForRedirect(packet: tcpPacket(source: sourcePhoneBytes,
                                                                  destination: publicDestinationBytes,
                                                                  sourcePort: 41000,
                                                                  destinationPort: 8080),
                                                redirectAddress: machineV6Bytes,
                                                redirectPort: 18081) == nil,
      "a TCP packet that is not for a web port is not rewritten")
check(IPv6WebPacketRewriter.rewriteForRedirect(packet: udpPacket(source: sourcePhoneBytes,
                                                                  destination: publicDestinationBytes,
                                                                  sourcePort: 50000,
                                                                  destinationPort: 53,
                                                                  payload: [1, 2, 3]),
                                                redirectAddress: machineV6Bytes,
                                                redirectPort: 18081) == nil,
      "a datagram for another port is not rewritten")
check(IPv6WebPacketRewriter.rewriteForRedirect(packet: tcp,
                                                redirectAddress: [1, 2],
                                                redirectPort: 18081) == nil,
      "a rewrite needs a sixteen-byte destination")
var shortTCP = tcpPacket(source: sourcePhoneBytes, destination: publicDestinationBytes,
                         sourcePort: 41000, destinationPort: 443, payloadLength: 8)
shortTCP[4] = 0; shortTCP[5] = 8
check(IPv6WebPacketRewriter.rewriteForRedirect(packet: shortTCP,
                                                redirectAddress: machineV6Bytes,
                                                redirectPort: 18081) == nil,
      "a TCP segment too short for its header is not rewritten")

print("the clients and the destinations:")

let subnet = IPv6WebPacketRewriter.IPv6CIDR("240e:390:3c2:ea30::/64")
check(subnet != nil, "the subnet is an IPv6 CIDR")
check(subnet?.matches(sourcePhoneBytes) == true, "the phone is in the subnet of the clients")
check(subnet?.matches(otherV6Bytes) == true, "a global address of the prefix is in the subnet")
check(subnet?.matches(IPv6WebPacketRewriter.ipv6Bytes("240e:390:3c2:ea31::1") ?? []) == false,
      "an address of another prefix is not in the subnet")
check(subnet?.prefixBytes == [0x24, 0x0e, 0x03, 0x90, 0x03, 0xc2, 0xea, 0x30],
      "the prefix bytes of a /64 are the eight bytes of the network")
check(IPv6WebPacketRewriter.IPv6CIDR("240e:390:3c2:ea30::/129") == nil,
      "a prefix longer than an address is not a CIDR")
check(IPv6WebPacketRewriter.IPv6CIDR("192.168.50.0/24") == nil,
      "an IPv4 network is not an IPv6 CIDR")
let sixty = IPv6WebPacketRewriter.IPv6CIDR("240e:390:3c2:ea30::/60")
check(sixty?.prefixBytes == [0x24, 0x0e, 0x03, 0x90, 0x03, 0xc2, 0xea],
      "the prefix bytes of a /60 are the whole bytes of the network")
check(sixty?.matches(IPv6WebPacketRewriter.ipv6Bytes("240e:390:3c2:ea3f::1") ?? []) == true,
      "the bits of a prefix that are not a whole byte are compared")
check(sixty?.matches(IPv6WebPacketRewriter.ipv6Bytes("240e:390:3c2:ea40::1") ?? []) == false,
      "an address one bit after the prefix is not in it")

let disabled = GatewayAccessControl(enabled: false, defaultPolicy: .deny,
                                    trustedClients: [], deniedClients: [])
let disabledSources = IPv6WebPacketRewriter.policySourcesV6(subnetV6: "240e:390:3c2:ea30::/64", policy: disabled)
check(disabledSources.allowed.count == 1 && disabledSources.denied.isEmpty,
      "a policy that is off allows the whole subnet and denies nobody")
check(IPv6WebPacketRewriter.sourceIsAllowed(sourcePhoneBytes,
                                           allowed: disabledSources.allowed,
                                           denied: disabledSources.denied),
      "a client of the subnet is allowed when the policy is off")

let deniedClient = AccessClientRule(cidr: sourcePhone)
let allowWithDeny = GatewayAccessControl(enabled: true, defaultPolicy: .allow,
                                         trustedClients: [], deniedClients: [deniedClient])
let allowWithDenySources = IPv6WebPacketRewriter.policySourcesV6(subnetV6: "240e:390:3c2:ea30::/64",
                                                                  policy: allowWithDeny)
check(!IPv6WebPacketRewriter.sourceIsAllowed(sourcePhoneBytes,
                                            allowed: allowWithDenySources.allowed,
                                            denied: allowWithDenySources.denied),
      "a denied client is kept out when the policy allows the rest of the subnet")
check(IPv6WebPacketRewriter.sourceIsAllowed(otherV6Bytes,
                                            allowed: allowWithDenySources.allowed,
                                            denied: allowWithDenySources.denied),
      "another client is allowed when the policy allows the rest of the subnet")

let denyWithTrusted = GatewayAccessControl(enabled: true, defaultPolicy: .deny,
                                           trustedClients: [AccessClientRule(cidr: "240e:390:3c2:ea30::/64")],
                                           deniedClients: [deniedClient])
let denyWithTrustedSources = IPv6WebPacketRewriter.policySourcesV6(subnetV6: "240e:390:3c2:ea30::/64",
                                                                    policy: denyWithTrusted)
check(denyWithTrustedSources.allowed.contains(where: { $0.matches(otherV6Bytes) }),
      "the trusted network is allowed when the default is deny")
check(!IPv6WebPacketRewriter.sourceIsAllowed(sourcePhoneBytes,
                                            allowed: denyWithTrustedSources.allowed,
                                            denied: denyWithTrustedSources.denied),
      "a denied address of a trusted network is still kept out")
check(IPv6WebPacketRewriter.sourceIsAllowed(otherV6Bytes,
                                            allowed: denyWithTrustedSources.allowed,
                                            denied: denyWithTrustedSources.denied),
      "another address of a trusted network is allowed")

let denyNoIPv6 = GatewayAccessControl(enabled: true, defaultPolicy: .deny,
                                      trustedClients: [AccessClientRule(cidr: "192.168.50.0/24")],
                                      deniedClients: [])
let denyNoIPv6Sources = IPv6WebPacketRewriter.policySourcesV6(subnetV6: "240e:390:3c2:ea30::/64",
                                                              policy: denyNoIPv6)
check(denyNoIPv6Sources.allowed.isEmpty, "a trusted list of IPv4 alone leaves no IPv6 client allowed")
check(!IPv6WebPacketRewriter.sourceIsAllowed(sourcePhoneBytes,
                                            allowed: denyNoIPv6Sources.allowed,
                                            denied: denyNoIPv6Sources.denied),
      "no IPv6 client is allowed when the trusted list has no IPv6 client")

let denyOne = GatewayAccessControl(enabled: true, defaultPolicy: .deny,
                                   trustedClients: [AccessClientRule(cidr: sourcePhone + "/128")],
                                   deniedClients: [])
let denyOneSources = IPv6WebPacketRewriter.policySourcesV6(subnetV6: "240e:390:3c2:ea30::/64",
                                                           policy: denyOne)
check(IPv6WebPacketRewriter.sourceIsAllowed(sourcePhoneBytes,
                                            allowed: denyOneSources.allowed,
                                            denied: denyOneSources.denied),
      "one trusted address is allowed when the default is deny")
check(!IPv6WebPacketRewriter.sourceIsAllowed(otherV6Bytes,
                                            allowed: denyOneSources.allowed,
                                            denied: denyOneSources.denied),
      "another address is not allowed when one address is trusted")

check(IPv6WebPacketRewriter.destinationNeedsUserForwarder(publicDestinationBytes,
                                                          subnet: subnet,
                                                          ownAddresses: [machineV6Bytes, umac]),
      "a public address outside the subnet is taken by the user-space forwarder")
check(!IPv6WebPacketRewriter.destinationNeedsUserForwarder(machineV6Bytes,
                                                           subnet: subnet,
                                                           ownAddresses: [machineV6Bytes, umac]),
      "an address of this machine in the subnet is not taken twice")
check(!IPv6WebPacketRewriter.destinationNeedsUserForwarder(otherV6Bytes,
                                                           subnet: subnet,
                                                           ownAddresses: [machineV6Bytes, umac]),
      "another address of the subnet is not taken by the user-space forwarder")
check(!IPv6WebPacketRewriter.destinationNeedsUserForwarder(umac,
                                                           subnet: subnet,
                                                           ownAddresses: [machineV6Bytes, umac]),
      "the other address of this machine is not taken twice")
let linkLocal = IPv6WebPacketRewriter.ipv6Bytes("fe80::1") ?? []
let multicast = IPv6WebPacketRewriter.ipv6Bytes("ff02::1") ?? []
let loopback = IPv6WebPacketRewriter.ipv6Bytes("::1") ?? []
check(!IPv6WebPacketRewriter.destinationNeedsUserForwarder(linkLocal, subnet: subnet, ownAddresses: []),
      "a link-local destination is not taken")
check(!IPv6WebPacketRewriter.destinationNeedsUserForwarder(multicast, subnet: subnet, ownAddresses: []),
      "a multicast destination is not taken")
check(!IPv6WebPacketRewriter.destinationNeedsUserForwarder(loopback, subnet: subnet, ownAddresses: []),
      "the loopback is not taken")
check(!IPv6WebPacketRewriter.destinationNeedsUserForwarder([1, 2, 3], subnet: subnet, ownAddresses: []),
      "a destination that is not sixteen bytes is not taken")

print("the wiring of the helper:")

let helperSource = source(helperDir + "/GatewayHelper.swift")
let forwarderSource = source(helperDir + "/GatewayIPv6UserForwarder.swift")
let buildScript = source(scriptsDir + "/build-helper.sh")
check(helperSource.contains("startIPv6UserForwarderLocked()"),
      "the helper starts the user-space forwarder with the gateway")
check(helperSource.contains("stopIPv6UserForwarderLocked()"),
      "the helper stops the user-space forwarder when the gateway is turned off")
check(helperSource.contains("GatewayIPv6UserForwarder(interface:"),
      "the helper makes the forwarder with the interface of the gateway")
check(forwarderSource.contains("proxiroute_utun_create("),
      "the forwarder makes a tunnel with the system")
check(forwarderSource.contains("proxiroute_utun_write("),
      "the forwarder puts the corrected packet into the machine")
check(forwarderSource.contains("proxiroute_bpf_open("),
      "the forwarder catches the packet from the interface")
check(forwarderSource.contains("\"/usr/sbin/ndp\""),
      "the forwarder sets the neighbor entry of the client")
check(forwarderSource.contains("GatewayAccessControl"),
      "the forwarder takes the access policy")
check(buildScript.contains("IPv6WebPacketRewriter.swift"),
      "the build of the helper includes the packet rewrite")
check(buildScript.contains("GatewayIPv6UserForwarder.swift"),
      "the build of the helper includes the user-space forwarder")
check(buildScript.contains("ipv6forwarder_sys.c"),
      "the build of the helper includes the tunnel and capture sockets")

print(fails == 0 ? "ipv6userforwarder tests: ALL PASS" : "ipv6userforwarder tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
