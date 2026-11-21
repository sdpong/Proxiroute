// IPv6Support: whether this machine can use IPv6, and what that means for a
// question about the IPv6 address of a name.
//
// A question about the IPv6 address of a name is the largest kind of question
// that goes out to the resolvers of the world: measured over a hundred
// seconds on this machine, the resolver of this Mac sent 64 AAAA queries and
// 56 A queries. Most of them are for names that have no IPv6 address at all,
// and the world agrees on that.
//
// When this machine cannot use IPv6, the answer is worth nothing even when
// the world has one. So the question is left alone.
//
// Compiled as main.swift by run.sh.

import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// A dns answer, built by hand.
struct Answer {
    var questionType: UInt16 = 28
    var rcode: Int = 0
    var answers: UInt16 = 0

    func data() -> Data {
        var bytes: [UInt8] = []
        bytes += [0x12, 0x34]
        bytes += [0x81, UInt8(0x80 | UInt8(rcode & 0x0F))]
        bytes += [0x00, 0x01]                                   // one question
        bytes += [UInt8(answers >> 8), UInt8(answers & 0xFF)]   // the answers
        bytes += [0x00, 0x00]                                   // no authority
        bytes += [0x00, 0x00]                                   // nothing else
        bytes += [0x05, 0x61, 0x6C, 0x69, 0x76, 0x65, 0x00]     // the question "alive"
        bytes += [UInt8(questionType >> 8), UInt8(questionType & 0xFF)]
        bytes += [0x00, 0x01]
        return Data(bytes)
    }
}

let aaaa = Answer(questionType: 28)
let a = Answer(questionType: 1)
let cname = Answer(questionType: 5)
let txt = Answer(questionType: 16)

// The three ways of finding out.
//
// The automatic one follows the network, and the other two say what the
// network says is not to be believed.
t("the automatic way follows the network", IPv6Support.effective(.automatic) == IPv6Support.networkHasIPv6)
t("the automatic way follows the network when it has ipv6", {
    let was = IPv6Support.networkHasIPv6
    defer { IPv6Support.setNetworkHasIPv6(was) }
    IPv6Support.setNetworkHasIPv6(true)
    return IPv6Support.effective(.automatic) == true
}())
t("the automatic way follows the network when it has none", {
    let was = IPv6Support.networkHasIPv6
    defer { IPv6Support.setNetworkHasIPv6(was) }
    IPv6Support.setNetworkHasIPv6(false)
    return IPv6Support.effective(.automatic) == false
}())
t("the yes way says yes whatever the network says", {
    let was = IPv6Support.networkHasIPv6
    defer { IPv6Support.setNetworkHasIPv6(was) }
    IPv6Support.setNetworkHasIPv6(false)
    return IPv6Support.effective(.enabled) == true
}())
t("the no way says no whatever the network says", {
    let was = IPv6Support.networkHasIPv6
    defer { IPv6Support.setNetworkHasIPv6(was) }
    IPv6Support.setNetworkHasIPv6(true)
    return IPv6Support.effective(.disabled) == false
}())

// A question about the ipv6 address of a name that has none.
//
// It is left alone when this machine cannot use ipv6: the world agrees the
// name has no ipv6 address, and asking there is a round trip for nothing.
t("a question about an ipv6 address is left alone when this machine has no ipv6",
  IPv6Support.leavesAAAAAlone(aaaa.data(), hasIPv6: false))
t("a question about an ipv6 address is asked again when this machine has ipv6",
  !IPv6Support.leavesAAAAAlone(aaaa.data(), hasIPv6: true))

// A question about an ipv4 address is never left alone.
//
// The resolver of this Mac is told a wrong address more often than it is
// told none, and an address it holds back is one that the world may know.
t("a question about an ipv4 address is asked again even without ipv6",
  !IPv6Support.leavesAAAAAlone(a.data(), hasIPv6: false))
t("a question about an ipv4 address is asked again with ipv6",
  !IPv6Support.leavesAAAAAlone(a.data(), hasIPv6: true))

// A question about something else is never left alone.
t("a question about a cname is asked again even without ipv6",
  !IPv6Support.leavesAAAAAlone(cname.data(), hasIPv6: false))
t("a question about a text record is asked again even without ipv6",
  !IPv6Support.leavesAAAAAlone(txt.data(), hasIPv6: false))

// A question that is not a question is nothing.
t("nothing is not left alone", !IPv6Support.leavesAAAAAlone(Data([0x00, 0x01]), hasIPv6: false))

// The three ways have to travel from the app to the extension.
let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let policySource = (try? String(contentsOf: extensionDir.appendingPathComponent("DNSPolicy.swift"),
                                 encoding: .utf8)) ?? ""
let providerSource = (try? String(contentsOf: extensionDir.appendingPathComponent("AppProxyProvider.swift"),
                                   encoding: .utf8)) ?? ""
let settingsSource = (try? String(contentsOf: appDir.appendingPathComponent("DNSPolicySettings.swift"),
                                   encoding: .utf8)) ?? ""
let viewSource = (try? String(contentsOf: appDir.appendingPathComponent("DNSSettingsView.swift"),
                               encoding: .utf8)) ?? ""
let dnsProxySource = (try? String(contentsOf: extensionDir.appendingPathComponent("DNSProxyProvider.swift"),
                                  encoding: .utf8)) ?? ""
let remoteSource = (try? String(contentsOf: extensionDir.appendingPathComponent("RemoteDNS.swift"),
                                encoding: .utf8)) ?? ""
t("the source of the extension is there", !policySource.isEmpty && !providerSource.isEmpty)
t("the source of the app is there", !settingsSource.isEmpty && !viewSource.isEmpty)

// A line that calls it, and not a line that talks about it.
func callsIt(_ source: String, _ call: String) -> Bool {
    for line in source.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        if trimmed.contains(call) { return true }
    }
    return false
}
t("the policy of the extension carries the three ways",
  callsIt(policySource, "var ipv6: IPv6Support.Choice = .automatic"))
t("the policy travels over the wire", callsIt(policySource, "\"ipv6\": ipv6.rawValue"))
t("the policy is read back", callsIt(policySource, "dict[\"ipv6\"] as? String"))
t("the settings of the app carry the three ways",
  callsIt(settingsSource, "var ipv6: IPv6Support.Choice = .automatic"))
t("the settings travel over the wire", callsIt(settingsSource, "\"ipv6\": ipv6.rawValue"))
t("the extension asks about the ipv6 address of a name",
  callsIt(providerSource, "IPv6Support.leavesAAAAAlone(response"))
t("the extension asks whether this machine has ipv6",
  callsIt(providerSource, "IPv6Support.effective(choice)"))
t("the window shows the three ways", callsIt(viewSource, "IPv6Support.Choice.allCases"))
t("the window writes the three ways", callsIt(viewSource, "policy.ipv6 = ipv6"))

// The log has to say what kind of question was asked.
//
// "asking foo.example" and "asking foo.example" are two different questions,
// and a log that cannot tell them apart cannot say how much was saved.
t("the log says what kind of question it is",
  callsIt(dnsProxySource, "DNSParser.questionTypeName(query)"))
t("the log of the ask says what kind of question it is",
  callsIt(remoteSource, "DNSParser.questionTypeName(query)"))

if fails == 0 {
    print("ipv6 support tests: ALL PASS")
} else {
    print("ipv6 support tests:", fails, "FAILED")
    exit(1)
}
