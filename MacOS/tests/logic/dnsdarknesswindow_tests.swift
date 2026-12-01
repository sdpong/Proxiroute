// When the relay of the other side of the world does not answer, the names of
// the machine must not go out in plain text.
//
// The round 96 measured on this machine that the upstream dns relay did not
// answer, the fallback therefore judged the road to be dark and turned the
// entry of the dns proxy off, and the real names of the machine went out in
// plain text for that time. It is an external condition - the upstream proxy
// - and this machine has no way of making it happen on demand.
//
// The round 109 took the half of that account that this machine can answer:
// the mechanism. What does the extension do, and in which order, when the
// road of the other side of the world is dark.
//
// The rules that are checked here:
//   - the memory of the road says that it is dark for a moment, and not that
//     it was dark forever: the road is asked again after the wait
//   - the answer of the machine is given only when the user has asked for it
//   - the answer of the machine carries the mark of the policy it was asked
//     under, and it is not given out when the policy is a different one
//   - the answer of the machine is not put into the cache of the provider: it
//     belongs to the machine and not to the road
//   - the road is asked first when the machine does not answer either, and a
//     failure is written when the machine does not answer either
//   - the name is asked in plain text of the resolvers of this machine when
//     the way out of the provider is taken: "the machine did not answer" says
//     that the answer did not come, and not that the name was held back
//   - the shape of the code has to say where the road is judged dark

import Foundation

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("the road of the other side of the world is dark:")

// ---------------------------------------------------------------- the memory of the road

// The memory says that the road is dark for ten seconds after a failure, and
// not that it is dark for ever.
let memory = DNSNetworkFallback.Memory()
check(!memory.isDark(), "a road that did not fail is not dark")
memory.noteFailure()
check(memory.isDark(), "a road that just failed is dark")
check(memory.isDark(now: Date().timeIntervalSince1970 + 5),
      "the road is still dark five seconds after the failure")
check(!memory.isDark(now: Date().timeIntervalSince1970 + 11),
      "the road is not dark for ever: it is asked again after the wait")

// A road that answers is not dark any more.
memory.noteSuccess()
check(!memory.isDark(), "a road that answered is not dark")

// The wait can be a different one, and the road can be asked sooner.
let short = DNSNetworkFallback.Memory(rememberSeconds: 1)
short.noteFailure()
check(short.isDark(), "the road is dark right after the failure")
check(!short.isDark(now: Date().timeIntervalSince1970 + 2),
      "a road with a short memory is asked again sooner")

// ---------------------------------------------------------------- the answer of the machine

// The answer of the machine is given out under the mark of the policy it was
// asked under: a policy that is a different one does not get it.
let mark = DNSNetworkFallback.fingerprint(askTheNetwork: true, resolvers: ["192.168.1.1"])
let otherMark = DNSNetworkFallback.fingerprint(askTheNetwork: false, resolvers: ["192.168.1.1"])
check(mark != otherMark, "the mark of the policy is a part of the answer")
check(DNSNetworkFallback.fingerprint(askTheNetwork: true, resolvers: ["192.168.1.1"]) == mark,
      "the same policy has the same mark")
check(DNSNetworkFallback.fingerprint(askTheNetwork: true, resolvers: ["192.168.2.1"]) != mark,
      "another list of resolvers is another policy")

// The answer of the machine is kept for a while and not for ever.
DNSNetworkFallback.Cache.shared.clear()
let now = Date().timeIntervalSince1970
DNSNetworkFallback.Cache.shared.remember(Data([1, 2, 3]), for: "a.name", fingerprint: mark, now: now)
check(DNSNetworkFallback.Cache.shared.answer(for: "a.name", fingerprint: mark, now: now + 1) != nil,
      "the answer of the machine is given out right away")
check(DNSNetworkFallback.Cache.shared.answer(for: "a.name", fingerprint: mark, now: now + 31) == nil,
      "the answer of the machine is not kept for ever")
// the answer of the machine is not given out under another mark
check(DNSNetworkFallback.Cache.shared.answer(for: "a.name", fingerprint: otherMark, now: now + 1) == nil,
      "the answer of the machine is not given out under another policy")
// and it is not given out for another name
check(DNSNetworkFallback.Cache.shared.answer(for: "another.name", fingerprint: mark, now: now + 1) == nil,
      "the answer of the machine is not given out for another name")
DNSNetworkFallback.Cache.shared.clear()
check(DNSNetworkFallback.Cache.shared.answer(for: "a.name", fingerprint: mark, now: now + 1) == nil,
      "the cache of the machine is emptied")

// ---------------------------------------------------------------- the shape of the road is dark

// The behavior of the road, not only the shape of the code: the memory of the
// road is what decides that the road is dark, and the road that is dark is
// what lets the answer of the machine out.
//
// The two are told apart here on purpose. The memory of the road says that
// the road was dark a moment ago; it does not say how long the road was dark,
// and it does not say that a name went out in plain text. Only a capture of
// the wire can say that, and this machine has no capture of that kind for
// this event - the round 96 event is a natural fault and it was not captured.
//
// So what is checked here is the decision and the dispatch: that the memory
// says the road is dark, that the memory forgets it after its wait, and that
// the answer of the machine is only given out under the policy that asked for
// it.

// The road fails and is dark.
let road = DNSNetworkFallback.Memory()
check(!road.isDark(), "the road is not dark before it fails")
road.noteFailure()
check(road.isDark(), "the road is dark after it fails")

// the road is asked again after the wait and it answers
road.noteSuccess()
check(!road.isDark(), "the road is not dark after it answers")

// The answer of the machine is only given out when the policy asked for it:
// the mark of the policy is on the answer, and the two policies do not have
// the same mark.
let on = DNSNetworkFallback.fingerprint(askTheNetwork: true, resolvers: ["192.168.1.1"])
let off = DNSNetworkFallback.fingerprint(askTheNetwork: false, resolvers: ["192.168.1.1"])
DNSNetworkFallback.Cache.shared.clear()
DNSNetworkFallback.Cache.shared.remember(Data([0xAA, 0xBB]), for: "the.name", fingerprint: on)
check(DNSNetworkFallback.Cache.shared.answer(for: "the.name", fingerprint: on) != nil,
      "the answer of the machine is given out under the policy that asked for it")
check(DNSNetworkFallback.Cache.shared.answer(for: "the.name", fingerprint: off) == nil,
      "the answer of the machine is not given out when the policy was taken back")
DNSNetworkFallback.Cache.shared.clear()

// ---------------------------------------------------------------- the shape of the code

// The three things that are not the same thing.
//
// The wait of the memory is how long the road is believed to be dark after it
// failed. It is not how long the road took to be found dark, and it is not
// how long a name was in plain text. The three are told apart here, so that
// the number of the wait is never read as one of the other two.
//
// The wait of the memory is a property of the memory and it is the same for
// every road: the memory is told the moment of the failure and is asked
// whether the road is dark.
//
// It is not the time the answer of the machine is waited for: that one is in
// the provider, and it is a different number.
let providerSource = provider
check(fallback.contains("init(rememberSeconds: TimeInterval = 10)"),
      "the wait of the memory is a number of its own")
check(providerSource.contains("machineWait: TimeInterval = 0.8"),
      "the wait of the answer of the machine is a number of its own")

let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
func source(_ name: String) -> String {
    let path = extensionDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
let provider = source("DNSProxyProvider.swift")
let fallback = source("DNSNetworkFallback.swift")

// The road is judged dark in the place where the failure is written down.
check(provider.contains("remoteDarkness.noteFailure()"),
      "the failure of the road is written down")
check(provider.contains("remoteDarkness.noteSuccess()"),
      "the answer of the road is written down")
check(provider.contains("DNSProxyProvider.remoteDarkness.isDark()"),
      "the road is judged dark where the question goes out")

// The memory is read where the question goes out, and it is read together
// with the other road: the question does not wait for the road to be found
// dark again.
check(provider.contains("DNSOverTLS.roadIsClosed()"),
      "the road of the resolvers that speak tls is asked about as well")

// The answer of the machine is the fallback of the extension itself, and it
// is only given out when the user has asked for it.
check(provider.contains("if policy.askTheNetworkWhenTheRoadIsDark"),
      "the answer of the machine is given out only when the user asked for it")
check(provider.contains("guard policy.askTheNetworkWhenTheRoadIsDark else"),
      "the way out of the provider asks the policy before it asks anything")

// When neither road answers and the machine does not answer either, a failure
// is written: the program that asked gets nothing that could be mistaken for
// an answer.
check(provider.contains("writeFailure(query: query, name: name, to: server, on: flow)"),
      "a failure is written when the machine does not answer either")

// But the name has already gone out by then.
//
// The way out of the provider asks the resolvers of this machine in plain
// text, and that question is on the wire before any answer could come back.
// "The machine did not answer" says that the answer did not come, and it does
// not say that the name was held back.  A check that says otherwise would
// make the opposite of the truth look like a property of the program.
//
// The number of the two is not the same number: how long the name was out in
// plain text is not measured here.
check(provider.contains("askInPlainText(query: query, clientID: clientID, target: target)"),
      "the name is asked in plain text of the resolvers of this machine when the way out of the provider is taken")
check(provider.contains("DirectUDPSession(host: target.host, port: target.port"),
      "the question to the resolvers of this machine goes out in plain text: it is a direct udp question")

// The answer of the machine that is already in the cache is given out
// without asking the machine again: the name is not sent a second time.
//
// That is the other way in which the name can be out in plain text without
// a question being sent right now: the question went out when the answer was
// first made, and this time the answer is given out of the cache.
if let cacheAt = provider.range(of: "DNSNetworkFallback.Cache.shared.answer(for: key, fingerprint: mark)"),
   let askAt = provider.range(of: "ask(0)") {
    check(cacheAt.lowerBound < askAt.lowerBound,
          "the cache of the machine is looked at before the machine is asked: the name is not sent a second time")
} else {
    check(false, "the cache of the machine is looked at before the machine is asked: the name is not sent a second time")
}

// The answer of the machine is not put into the cache of the provider: the
// cache of the provider is the cache of the roads of the other side of the
// world, and an answer that came from this machine does not belong in it.
//
// Every place that writes into the cache of the provider is counted, and not
// only the first one: a check that looks at the first one alone would pass
// even if the way out of the provider wrote into it as well.
//
// The two places are told apart by their position: the body of the way out of
// the provider, and the rest of the file.
let cacheRemember = provider.range(of: "DNSCache.remember")
let machineStart = provider.range(of: "func answerFromTheMachine")
if let cacheRemember = cacheRemember, let machineStart = machineStart {
    // the body of the way out runs until the next function that starts with
    // the same name
    var machineEnd = provider.endIndex
    if let found = provider.range(of: "\n    private func answerFromTheMachine",
                                  range: machineStart.upperBound..<provider.endIndex) {
        machineEnd = found.lowerBound
    }
    // every place that writes into the cache of the provider
    var every: [Range<String.Index>] = []
    var at = provider.startIndex
    while let found = provider.range(of: "DNSCache.remember",
                                     range: at..<provider.endIndex) {
        every.append(found)
        at = found.upperBound
    }
    let inside = every.filter { $0.lowerBound >= machineStart.lowerBound && $0.lowerBound < machineEnd }
    check(inside.isEmpty,
          "the answer of the machine is not put into the cache of the provider")
    check(cacheRemember.lowerBound < machineStart.lowerBound,
          "the cache of the provider is written before the way out of the provider")
} else {
    check(false, "the answer of the machine is not put into the cache of the provider")
}

// The targets of the answer of the machine are the resolvers of the machine,
// and they are the ones that the policy names.
check(fallback.contains("func targets(resolvers:"),
      "the targets of the answer of the machine are the resolvers of the machine")
check(fallback.contains("struct Target"),
      "a target is a thing of its own")
// A resolver without a port is asked on port 53.
check(DNSNetworkFallback.targets(resolvers: ["192.168.1.1"]) == [DNSNetworkFallback.Target(host: "192.168.1.1", port: 53)],
      "a resolver without a port is asked on 53")
// An empty list means that there is no answer of the machine at all.
check(DNSNetworkFallback.targets(resolvers: []).isEmpty,
      "an empty list of resolvers gives no target")

print("the road of the other side of the world is dark: ok")
