// Socks5UDPRelay: the header of a datagram that carries a dns query through a
// socks5 server, and the reading of an answer back. Compiled as main.swift by
// run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("FAIL", name) } }

// the header of a datagram to an address of this network
if let header = Socks5UDPRelay.udpHeader(destination: "1.1.1.1", port: 53) {
    let b = [UInt8](header)
    t("the header of an ipv4 address is ten bytes", header.count == 10)
    t("the header is not a fragment", b[0] == 0 && b[1] == 0 && b[2] == 0)
    t("the header says ipv4", b[3] == 0x01)
    t("the header carries the address", b[4] == 1 && b[5] == 1 && b[6] == 1 && b[7] == 1)
    t("the header carries the port", b[8] == 0 && b[9] == 53)
} else {
    t("the header of an ipv4 address is built", false)
}

// the header of a datagram to an address of the next network
if let header = Socks5UDPRelay.udpHeader(destination: "2606:4700:4700::1111", port: 5353) {
    let b = [UInt8](header)
    t("the header of an ipv6 address is 22 bytes", header.count == 22)
    t("the header says ipv6", b[3] == 0x04)
    t("the header carries the port of ipv6", b[20] == 0x14 && b[21] == 0xE9)
} else {
    t("the header of an ipv6 address is built", false)
}

// a name cannot be carried in the header: the servers that are common do not
// accept one
t("a name has no header", Socks5UDPRelay.udpHeader(destination: "one.one.one.one", port: 53) == nil)
t("an empty address has no header", Socks5UDPRelay.udpHeader(destination: "", port: 53) == nil)

// the answer of a relay comes back without its header
var datagram = Data([0x00, 0x00, 0x00, 0x01, 1, 1, 1, 1, 0, 53])
datagram += Data([0x12, 0x34, 0x81, 0x80])
if let payload = Socks5UDPRelay.stripUDPHeader(datagram) {
    t("the answer comes back without the header", payload == Data([0x12, 0x34, 0x81, 0x80]))
} else {
    t("the answer comes back without the header", false)
}

// an answer that came with a name in the header
var named = Data([0x00, 0x00, 0x00, 0x03, 3])
named += Data("dns".utf8)
named += Data([0x00, 53])
named += Data([0x12, 0x34])
if let payload = Socks5UDPRelay.stripUDPHeader(named) {
    t("an answer with a name in the header is read", payload == Data([0x12, 0x34]))
} else {
    t("an answer with a name in the header is read", false)
}

// a datagram that is too short for a header
t("a short datagram has no answer", Socks5UDPRelay.stripUDPHeader(Data([0x00, 0x00])) == nil)
t("a datagram of an unknown kind has no answer", Socks5UDPRelay.stripUDPHeader(Data([0x00, 0x00, 0x00, 0x09, 1, 2, 3])) == nil)

// the address of a server
let endpoint = Socks5RelayEndpoint(host: "127.0.0.1", port: 9991, username: "", password: "")
t("the label of a server names it", endpoint.label == "127.0.0.1:9991")
t("two servers are the same when they are the same",
  endpoint == Socks5RelayEndpoint(host: "127.0.0.1", port: 9991, username: "", password: ""))
t("two servers are not the same when they are not",
  endpoint != Socks5RelayEndpoint(host: "127.0.0.1", port: 9992, username: "", password: ""))

print(fails == 0 ? "socks5 relay tests: ALL PASS" : "socks5 relay tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
