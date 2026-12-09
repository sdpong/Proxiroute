// The answer of the machine itself, for the time when the road of the other
// side of the world is dark.
//
// The provider is asked a question by a program of the machine, and it is the
// provider that answers. When the road to the other side of the world is dark
// there is no answer to give, and the program is left without a name.
//
// The fallback of the provider is the answer of the machine itself: the
// question goes out in plain text to a resolver that the policy names, and
// the answer comes back to the program. It is the fallback of the extension
// itself: the app is not asked, and the extension does not wait for the app
// to ask.
//
// It is off by default, and it stays off until the user turns it on.
//
// Compiled as main.swift by run.sh.

import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")

// MARK: - the resolvers the answer of the machine comes from

// A resolver without a port is asked on port 53.
t("a resolver without a port is asked on 53",
  DNSNetworkFallback.targets(resolvers: ["192.168.1.1"]) == [DNSNetworkFallback.Target(host: "192.168.1.1", port: 53)])
t("a resolver with a port is asked on that port",
  DNSNetworkFallback.targets(resolvers: ["192.168.1.1:5353"]) == [DNSNetworkFallback.Target(host: "192.168.1.1", port: 5353)])
t("the order of the list is kept",
  DNSNetworkFallback.targets(resolvers: ["a.example", "b.example"]) == [
    DNSNetworkFallback.Target(host: "a.example", port: 53),
    DNSNetworkFallback.Target(host: "b.example", port: 53)])

// A list that is empty means that there is no fallback at all.
t("an empty list gives no target", DNSNetworkFallback.targets(resolvers: []).isEmpty)
t("a list of nothing but spaces gives no target", DNSNetworkFallback.targets(resolvers: ["  ", ""]).isEmpty)

// The extension does not ask itself.
//
// While the entry of the dns proxy is on, the provider is the resolver of the
// machine: a question that goes to it comes back to this program and is asked
// again, for ever.
t("the address of the program itself is left out",
  DNSNetworkFallback.targets(resolvers: ["127.0.0.1:53"]).isEmpty)
t("the stub of the system is left out",
  DNSNetworkFallback.targets(resolvers: ["127.0.0.53"]).isEmpty)
t("the name of the program itself is left out",
  DNSNetworkFallback.targets(resolvers: ["localhost"]).isEmpty)
t("the loopback of the machine in another spelling is left out",
  DNSNetworkFallback.targets(resolvers: ["LOCALHOST"]).isEmpty)
t("the loopback of the machine in ipv6 is left out",
  DNSNetworkFallback.targets(resolvers: ["::1"]).isEmpty)
t("the loopback of the machine in ipv6 in full is left out",
  DNSNetworkFallback.targets(resolvers: ["0:0:0:0:0:0:0:1"]).isEmpty)
t("the whole of 127.0.0.0/8 is left out",
  DNSNetworkFallback.targets(resolvers: ["127.0.0.53", "127.1.2.3"]).isEmpty)
t("another program of this machine is not left out",
  DNSNetworkFallback.targets(resolvers: ["127.0.0.1:15353"]) == [DNSNetworkFallback.Target(host: "127.0.0.1", port: 15353)])
t("the address of the program itself is told apart from another port",
  DNSNetworkFallback.isThisProgramItself(host: "127.0.0.1", port: 53)
  && !DNSNetworkFallback.isThisProgramItself(host: "127.0.0.1", port: 15353))
t("the loopback of the machine on another port is not the program itself",
  !DNSNetworkFallback.isThisProgramItself(host: "::1", port: 15353))
t("a resolver that is not a host is left out",
  DNSNetworkFallback.targets(resolvers: ["not a host"]).isEmpty)
t("a resolver with a port that is not a port is left out",
  DNSNetworkFallback.targets(resolvers: ["192.168.1.1:99999"]).isEmpty)
t("a resolver of zero port is left out",
  DNSNetworkFallback.targets(resolvers: ["192.168.1.1:0"]).isEmpty)
t("a resolver in ipv6 is asked on 53",
  DNSNetworkFallback.targets(resolvers: ["fe80::1"]) == [DNSNetworkFallback.Target(host: "fe80::1", port: 53)])
t("a resolver with a space in it is left out",
  DNSNetworkFallback.targets(resolvers: ["192.168.1.1 5353"]).isEmpty)
t("a resolver with spaces around it is trimmed",
  DNSNetworkFallback.targets(resolvers: ["  192.168.1.1  "]) == [DNSNetworkFallback.Target(host: "192.168.1.1", port: 53)])

// MARK: - the number of the question that goes out

// The question that goes out to the resolver of the machine is a question of
// this program's own, and it carries a number of its own.
let clientID: UInt16 = 0x1234
let ourID = DNSNetworkFallback.newID(clientID: clientID)
t("the number that goes out is not the number of the program", ourID != clientID)
t("the number that goes out is the same every time",
  DNSNetworkFallback.newID(clientID: clientID) == ourID)
t("the number that goes out is not zero", ourID != 0)

// MARK: - the answer that comes back

// A question, and the answer to it.
//
// The question is made here, so that the answer of the machine can be tried
// with a question that is really the one that went out, and with one that is
// not.
func qname(_ name: String) -> [UInt8] {
    var out: [UInt8] = []
    for label in name.split(separator: ".") {
        out.append(UInt8(label.utf8.count))
        out += Array(label.utf8)
    }
    out.append(0)
    return out
}

func header(id: UInt16, response: Bool) -> [UInt8] {
    var b: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF)]
    b += response ? [0x81, 0x80] : [0x01, 0x00]
    b += [0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    return b
}

func query(id: UInt16, name: String) -> Data {
    var b = header(id: id, response: false)
    b += qname(name)
    b += [0x00, 0x01, 0x00, 0x01]
    return Data(b)
}

func response(id: UInt16, name: String) -> Data {
    var b = header(id: id, response: true)
    b += qname(name)
    b += [0x00, 0x01, 0x00, 0x01]
    return Data(b)
}

let theQuestion = query(id: ourID, name: "probe.test")
let theAnswer = response(id: ourID, name: "probe.test")

if let accepted = DNSNetworkFallback.accepts(answer: theAnswer, ourID: ourID,
                                             clientID: clientID, question: theQuestion) {
    t("the answer that comes back is taken", true)
    t("the number of the program is back on it", DNSParser.id(of: accepted) == clientID)
} else {
    t("the answer that comes back is taken", false)
}
t("the answer of another question is thrown away",
  DNSNetworkFallback.accepts(answer: response(id: clientID, name: "probe.test"),
                              ourID: ourID, clientID: clientID, question: theQuestion) == nil)
t("the question itself is not an answer",
  DNSNetworkFallback.accepts(answer: query(id: ourID, name: "probe.test"),
                              ourID: ourID, clientID: clientID, question: theQuestion) == nil)

// The number and the bit of the response are not enough: an answer that
// carries the right number but another question is the answer of another
// name, and it is thrown away.
t("the answer of another name with the right number is thrown away",
  DNSNetworkFallback.accepts(answer: response(id: ourID, name: "another.test"),
                              ourID: ourID, clientID: clientID, question: theQuestion) == nil)
t("the answer of the right name with the number of the program is thrown away",
  DNSNetworkFallback.accepts(answer: response(id: ourID, name: "probe.test"),
                              ourID: ourID, clientID: clientID,
                              question: query(id: ourID, name: "another.test")) == nil)
t("a message that is too short is thrown away",
  DNSNetworkFallback.accepts(answer: Data([0x12, 0x34]), ourID: ourID,
                              clientID: clientID, question: theQuestion) == nil)

// MARK: - one answer, and only one

// The answer of a resolver can come after the wait is over. The one who
// waits is told once, and the late answer is thrown away.
let one = DNSNetworkFallback.OneShot()
t("the first one is the one that is used", one.take())
t("the second one is not", !one.take())
t("the third one is not either", !one.take())
t("the one that was taken says so", one.isTaken)

let oneB = DNSNetworkFallback.OneShot()
_ = oneB.take()
t("a new one can be taken again", oneB.take() == false)

// MARK: - the road that is dark

// A road that did not answer a moment ago is dark a moment later as well.
let memory = DNSNetworkFallback.Memory(rememberSeconds: 10)
let start: TimeInterval = 1_700_000_000
t("a road that has not failed is not dark", !memory.isDark(now: start))
memory.noteFailure(now: start)
t("a road that failed a moment ago is dark", memory.isDark(now: start + 1))
t("a road that failed a moment ago is still dark after nine seconds", memory.isDark(now: start + 9))
t("a road that failed a moment ago is not dark after eleven seconds", !memory.isDark(now: start + 11))
memory.noteSuccess()
t("a road that answered is not dark", !memory.isDark(now: start + 1))

// MARK: - the mark of the policy

// The answer of the machine carries the mark of the policy it was asked
// under, and it is only given out while the mark is the same one.
let markOn = DNSNetworkFallback.fingerprint(askTheNetwork: true, resolvers: ["192.168.1.1"])
let markOnOther = DNSNetworkFallback.fingerprint(askTheNetwork: true, resolvers: ["192.168.1.2"])
let markOff = DNSNetworkFallback.fingerprint(askTheNetwork: false, resolvers: ["192.168.1.1"])
t("the mark of the policy that is on is not the mark of the policy that is off",
  markOn != markOff)
t("the mark of one resolver is not the mark of another", markOn != markOnOther)
t("the mark of the same policy is the same", markOn == DNSNetworkFallback.fingerprint(askTheNetwork: true, resolvers: ["192.168.1.1"]))

// The answers of the machine are kept apart from the answers of the roads.
let cache = DNSNetworkFallback.Cache()
cache.remember(theAnswer, for: "probe.test", fingerprint: markOn, now: start)
t("the answer of the machine is given back under the same policy",
  cache.answer(for: "probe.test", fingerprint: markOn, now: start + 1) == theAnswer)
t("the answer of the machine is not given back under another policy",
  cache.answer(for: "probe.test", fingerprint: markOnOther, now: start + 1) == nil)
t("the answer of the machine is not given back under the policy that is off",
  cache.answer(for: "probe.test", fingerprint: markOff, now: start + 1) == nil)
t("the answer of the machine is not given back after it is old",
  cache.answer(for: "probe.test", fingerprint: markOn, now: start + DNSNetworkFallback.Cache.ttl + 1) == nil)
t("the answer of another name is not given back",
  cache.answer(for: "another.test", fingerprint: markOn, now: start + 1) == nil)
cache.clear()
t("the answers of the machine are all forgotten when they are cleared",
  cache.answer(for: "probe.test", fingerprint: markOn, now: start + 1) == nil)

// MARK: - the shape of the change in the sources

let providerSource = (try? String(contentsOf: extensionDir.appendingPathComponent("DNSProxyProvider.swift"),
                                   encoding: .utf8)) ?? ""
let policySource = (try? String(contentsOf: extensionDir.appendingPathComponent("DNSPolicy.swift"),
                                encoding: .utf8)) ?? ""
let appPolicySource = (try? String(contentsOf: appDir.appendingPathComponent("DNSPolicySettings.swift"),
                                    encoding: .utf8)) ?? ""
let viewSource = (try? String(contentsOf: appDir.appendingPathComponent("DNSSettingsView.swift"),
                               encoding: .utf8)) ?? ""
t("the source of the provider is there", !providerSource.isEmpty)
t("the source of the policy of the extension is there", !policySource.isEmpty)
t("the source of the policy of the app is there", !appPolicySource.isEmpty)
t("the source of the window is there", !viewSource.isEmpty)

// The fallback is used where the two roads did not answer.
t("the fallback is used when neither road answered",
  providerSource.contains("answerFromTheMachine"))
t("the failure is still written when the machine did not answer either",
  providerSource.contains("self.writeFailure(query: query, name: name, to: server, on: flow)"))

// The cache of the provider comes before the answer of the machine.
//
// A name that is known is answered without going out at all, and the answer
// of the machine is the last way out, not the first one.
//
// The order moved into a file of its own in the round 112: the account of A3
// is that the provider side could only be checked by really compiling it and
// really measuring a window, and the order is now a thing that the logic
// tests can read. So the order is looked for there now, and the provider has
// to ask it.
let planSource = (try? String(contentsOf: extensionDir.appendingPathComponent("DNSProviderAnswerPlan.swift"),
                               encoding: .utf8)) ?? ""
t("the source of the order of the provider is there", !planSource.isEmpty)
if let cacheAt = planSource.range(of: "if cacheHasAnAnswer { return .answerFromTheCache }"),
   let machineAt = planSource.range(of: "return .askTheMachineFirst") {
    t("the cache of the provider comes before the answer of the machine", cacheAt.lowerBound < machineAt.lowerBound)
} else {
    t("the cache of the provider comes before the answer of the machine", false)
}
t("the provider asks the order of its own",
  providerSource.contains("DNSProviderAnswerPlan.firstStep("))

// The answer of the machine is not put in the cache of the roads.
//
// The cache of the provider is the cache of the roads of the other side of
// the world, and an answer that came from this machine does not belong in
// it: the answer of the machine is kept apart, with the mark of the policy
// on it.
t("the answer of the machine is not put in the cache of the roads",
  !providerSource.contains("DNSCache.remember(answered"))
t("the answer of the machine is kept apart, with the mark of the policy on it",
  providerSource.contains("DNSNetworkFallback.Cache.shared.remember(answer, for: key, fingerprint: mark)"))

// The waiting is not done on the queue of the network.
//
// The question goes out on a queue of its own, and the one who waits for the
// answer is told when the answer comes.
t("the question of the machine goes out on a queue of its own",
  providerSource.contains("DNSProxyProvider.machineQueue"))
t("the waiting of the answer of the machine is not a wait on a queue",
  !providerSource.contains("done.wait(timeout:"))

// The policy is read again before the question goes out: the user may have
// turned the fallback off while the question was on its way.
t("the policy is read again before the question goes out",
  providerSource.contains("guard policy.askTheNetworkWhenTheRoadIsDark else"))

// The policy in force is said when it changes.
//
// The policy is read from the shared file every two seconds, and it can
// change while the provider is running. The line that says what the policy
// is says what it was when the provider started, and a person who reads the
// log after a change would not see it.
t("the policy in force is said when it changes",
  providerSource.contains("noteThePolicyIfItChanged"))
t("the line that says the policy in force is there",
  providerSource.contains("DNS policy in force: "))

// The switch is off by default, and the resolvers are not guessed.
t("the switch of the fallback is off by default",
  policySource.contains("var askTheNetworkWhenTheRoadIsDark: Bool = false"))
t("the list of the resolvers of the machine is empty by default",
  policySource.contains("var machineResolvers: [String] = []"))
t("the switch of the app is off by default",
  appPolicySource.contains("var askTheNetworkWhenTheRoadIsDark: Bool = false"))
t("the list of the resolvers of the machine is empty by default in the app too",
  appPolicySource.contains("var machineResolvers: [String] = []"))

// The two go over the wire, so that the extension really has them.
t("the wire form of the policy of the extension carries the switch",
  policySource.contains("\"askTheNetworkWhenTheRoadIsDark\": askTheNetworkWhenTheRoadIsDark"))
t("the wire form of the policy of the extension carries the resolvers",
  policySource.contains("\"machineResolvers\": machineResolvers"))
t("the wire form of the policy of the app carries the switch",
  appPolicySource.contains("\"askTheNetworkWhenTheRoadIsDark\": askTheNetworkWhenTheRoadIsDark"))
t("the wire form of the policy of the app carries the resolvers",
  appPolicySource.contains("\"machineResolvers\": machineResolvers"))

// The window says it out loud: this is the one setting that lets a name
// leave the machine in plain text.
t("the window has the switch", viewSource.contains("askTheNetworkWhenTheRoadIsDark"))
t("the window has the list of the resolvers", viewSource.contains("machineResolversText"))
t("the window says that the name leaves in plain text",
  viewSource.contains("The name leaves this Mac in plain text"))

if fails == 0 {
    print("  the fallback of the provider is all right")
} else {
    print("  FAILURES: \(fails)")
    exit(1)
}
