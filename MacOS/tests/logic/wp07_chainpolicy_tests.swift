// WP07: the policy of a proxy chain, how its hops are chosen, the probe
// settings, and the way the policy travels between the app, the command line
// and the extension. Compiled as main.swift by run.sh.
import Foundation
import Dispatch

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

func jsonData(_ text: String) -> Data { Data(text.utf8) }

// MARK: - the old profile and the default policy

let oldChains = try? JSONDecoder().decode([ProxyChain].self, from: jsonData(#"[{"id":"c1","name":"old","proxies":["a","b"]}]"#))
t("an old chain decodes with no policy", oldChains?.count == 1 && oldChains?.first?.policy == nil)
let effective = oldChains?.first?.policy ?? ChainPolicy()
t("a chain without a policy is the ordered chain with the defaults",
  effective.strategy == .chain && effective.sticky == .none && effective.skipUnhealthy
    && effective.onAllUnhealthy == .tryAll)

// MARK: - ProxyChain coding

let plain = ProxyChain(id: "c1", name: "plain", proxyIds: ["a", "b"])
let plainData = try? JSONEncoder().encode(plain)
let plainText = plainData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
t("a chain without a policy writes no policy key", !plainText.contains("\"policy\""))
t("a chain without a policy writes its hops under proxies", plainText.contains(#""proxies":["a","b"]"#))
t("a chain without a policy does not write the old hops key", !plainText.contains("proxyIds"))

let failPolicy = ChainPolicy(strategy: .failover, sticky: .process, weights: ["a": 3], skipUnhealthy: false,
                             probeInterval: 30, probeTimeout: 4, onAllUnhealthy: .direct)
let withPolicy = ProxyChain(id: "c2", name: "with policy", proxyIds: ["a", "b"], policy: failPolicy)
let withPolicyData = try? JSONEncoder().encode(withPolicy)
let withPolicyText = withPolicyData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
let withPolicyBack = withPolicyData.flatMap { try? JSONDecoder().decode(ProxyChain.self, from: $0) }
t("a chain with a policy survives the round trip", withPolicyBack == withPolicy)
t("the encoded chain carries the policy", withPolicyText.contains("\"policy\"") && withPolicyText.contains("\"failover\"")
    && withPolicyText.contains("\"strategy\":\"failover\""))

// the old key proxyIds is still read
let legacyKey = try? JSONDecoder().decode(ProxyChain.self, from: jsonData(#"{"id":"c","proxyIds":["z"]}"#))
t("a chain with the old hops key and no policy still reads", legacyKey?.proxyIds == ["z"] && legacyKey?.policy == nil)

// MARK: - ChainPolicy fields, aliases and fallbacks

let full = ChainPolicy(schemaVersion: 1, strategy: .loadbalance, sticky: .destination, weights: ["a": 2, "b": 1],
                       skipUnhealthy: false, probeInterval: 45, probeTimeout: 3, onAllUnhealthy: .fail)
let fullData = try? JSONEncoder().encode(full)
let fullBack = fullData.flatMap { try? JSONDecoder().decode(ChainPolicy.self, from: $0) }
t("every field of the policy round trips", fullBack == full)
let pidSticky = try? JSONDecoder().decode(ChainPolicy.self, from: jsonData(#"{"sticky":"pid"}"#))
t("the sticky alias pid is read as process", pidSticky?.sticky == .process)
let unknownNames = try? JSONDecoder().decode(ChainPolicy.self, from: jsonData(#"{"strategy":"mystery","sticky":"nowhere","onAllUnhealthy":"somewhere"}"#))
t("unknown policy names fall back to the safe defaults",
  unknownNames?.strategy == .chain && unknownNames?.sticky == ChainPolicy.Sticky.none && unknownNames?.onAllUnhealthy == .tryAll)

// weights
t("a missing weight is one", ChainPolicy().weight(forProxyId: "a") == 1)
t("a zero weight and a negative weight are treated as one",
  ChainPolicy(weights: ["a": 0, "b": -2]).weight(forProxyId: "a") == 1
    && ChainPolicy(weights: ["a": 0, "b": -2]).weight(forProxyId: "b") == 1)
t("a positive weight is kept", ChainPolicy(weights: ["a": 4]).weight(forProxyId: "a") == 4)

// MARK: - the wire policy

let wireRead = ProxyChain.policy(fromWire: ["strategy": "failover", "sticky": "pid", "onAllUnhealthy": "direct"])
t("a wire policy is read",
  wireRead.policy?.strategy == .failover && wireRead.policy?.sticky == .process
    && wireRead.policy?.onAllUnhealthy == .direct && wireRead.problem == nil)
let unknownStrategy = ProxyChain.policy(fromWire: ["strategy": "mystery"])
t("an unknown strategy falls back to the ordered chain and says why",
  unknownStrategy.policy == nil && unknownStrategy.problem != nil)
let newerSchema = ProxyChain.policy(fromWire: ["schemaVersion": 99, "strategy": "loadbalance"])
t("a newer policy schema is refused with a reason",
  newerSchema.policy == nil && newerSchema.problem?.contains("99") == true)
let notAnObject = ProxyChain.policy(fromWire: "failover")
t("a policy that is not an object is refused with a reason",
  notAnObject.policy == nil && notAnObject.problem != nil)
let unknownSticky = ProxyChain.policy(fromWire: ["strategy": "loadbalance", "sticky": "somewhere"])
t("an unknown sticky scope falls back to none and says why",
  unknownSticky.policy?.sticky == ChainPolicy.Sticky.none && unknownSticky.problem != nil)
let missingWire = ProxyChain.policy(fromWire: nil)
t("a missing wire policy is the ordered chain and no problem", missingWire.policy == nil && missingWire.problem == nil)

// the extension reads the same wire
let extUnknown = ChainPolicyWire.read(["strategy": "mystery"])
t("the extension reads an unknown strategy as the ordered chain and says why",
  extUnknown.policy.strategy == .chain && extUnknown.problem != nil)
let extNewer = ChainPolicyWire.read(["schemaVersion": 7])
t("the extension refuses a newer schema with a reason",
  extNewer.policy.strategy == .chain && extNewer.problem != nil)
let extBadTypes = ChainPolicyWire.read(["weights": "heavy"])
t("the extension falls back when a policy field has the wrong type",
  extBadTypes.policy == ChainPolicy() && extBadTypes.problem != nil)
let extGood = ChainPolicyWire.read(["strategy": "loadbalance", "weights": ["a": 2], "probeInterval": 30,
                                    "probeTimeout": 5, "onAllUnhealthy": "fail", "skipUnhealthy": false])
t("the extension reads a full policy",
  extGood.policy.strategy == .loadbalance && extGood.policy.weights["a"] == 2
    && extGood.policy.effectiveProbeInterval == 30 && extGood.policy.effectiveProbeTimeout == 5
    && extGood.policy.onAllUnhealthy == .fail && !extGood.policy.skipUnhealthy && extGood.problem == nil)
let extMissing = ChainPolicyWire.read(nil)
t("a chain without a policy in the extension is the ordered chain",
  extMissing.policy == ChainPolicy() && extMissing.problem == nil)

// MARK: - the ordered chain

let hops = ["a", "b", "c"]
let downB: [String: ChainHealth.State] = ["a": .healthy, "b": .unreachable, "c": .healthy]
let allDown: [String: ChainHealth.State] = ["a": .unreachable, "b": .unreachable, "c": .unreachable]

let chainState = ChainPolicyState()
t("the ordered chain walks every hop in order",
  chainState.route(chainId: "c1", hops: hops, policy: ChainPolicy(), health: [:], stickyKey: nil) == .hops(["a", "b", "c"]))
t("an unreachable hop is skipped in the ordered chain",
  chainState.route(chainId: "c1", hops: hops, policy: ChainPolicy(), health: downB, stickyKey: nil) == .hops(["a", "c"]))
t("the ordered chain with every hop down is tried as it is",
  chainState.route(chainId: "c1", hops: hops, policy: ChainPolicy(), health: allDown, stickyKey: nil) == .hops(hops))
t("skipUnhealthy false walks every hop even when all are down",
  chainState.route(chainId: "c1", hops: hops, policy: ChainPolicy(skipUnhealthy: false), health: allDown, stickyKey: nil) == .hops(hops))
t("the ordered chain goes direct when every hop is down and the policy says so",
  chainState.route(chainId: "c1", hops: hops, policy: ChainPolicy(onAllUnhealthy: .direct), health: allDown, stickyKey: nil) == .direct)
t("the ordered chain fails when every hop is down and the policy says so",
  chainState.route(chainId: "c1", hops: hops, policy: ChainPolicy(onAllUnhealthy: .fail), health: allDown, stickyKey: nil) == .fail)

// MARK: - failover

let failover = ChainPolicy(strategy: .failover)
let failoverState = ChainPolicyState()
t("failover picks the first hop when it is healthy",
  failoverState.route(chainId: "f1", hops: hops, policy: failover, health: [:], stickyKey: nil) == .hops(["a"]))
t("failover moves to the next hop when the first is down",
  failoverState.route(chainId: "f1", hops: hops, policy: failover,
                      health: ["a": .unreachable, "b": .healthy, "c": .healthy], stickyKey: nil) == .hops(["b"]))
t("failover skips every down hop to the first healthy one",
  failoverState.route(chainId: "f1", hops: hops, policy: failover,
                      health: ["a": .unreachable, "b": .unreachable], stickyKey: nil) == .hops(["c"]))
t("failover with every hop down tries the first by default",
  failoverState.route(chainId: "f1", hops: hops, policy: failover, health: allDown, stickyKey: nil) == .hops(["a"]))
t("failover with every hop down goes direct when the policy says so",
  failoverState.route(chainId: "f1", hops: hops, policy: ChainPolicy(strategy: .failover, onAllUnhealthy: .direct),
                      health: allDown, stickyKey: nil) == .direct)
t("failover with every hop down fails when the policy says so",
  failoverState.route(chainId: "f1", hops: hops, policy: ChainPolicy(strategy: .failover, onAllUnhealthy: .fail),
                      health: allDown, stickyKey: nil) == .fail)
t("failover with skipUnhealthy false keeps the first hop even when it is down",
  failoverState.route(chainId: "f1", hops: hops, policy: ChainPolicy(strategy: .failover, skipUnhealthy: false),
                      health: allDown, stickyKey: nil) == .hops(["a"]))

// MARK: - load balancing

func pick(_ state: ChainPolicyState, _ chain: String, _ policy: ChainPolicy,
          _ hops: [String] = ["a", "b"], health: [String: ChainHealth.State] = [:], key: String? = nil) -> String {
    if case .hops(let chosen) = state.route(chainId: chain, hops: hops, policy: policy, health: health, stickyKey: key) {
        return chosen.first ?? ""
    }
    return ""
}

let balance = ChainPolicy(strategy: .loadbalance)
let evenState = ChainPolicyState()
var evenPicks: [String] = []
for _ in 0..<6 { evenPicks.append(pick(evenState, "lb1", balance)) }
t("load balancing without weights rotates evenly", evenPicks == ["a", "b", "a", "b", "a", "b"])

let weighted = ChainPolicy(strategy: .loadbalance, weights: ["a": 2, "b": 1])
let weightedState = ChainPolicyState()
var weightedPicks: [String] = []
for _ in 0..<6 { weightedPicks.append(pick(weightedState, "lb2", weighted)) }
t("load balancing follows the weights", weightedPicks == ["a", "a", "b", "a", "a", "b"])

let clampPolicy = ChainPolicy(strategy: .loadbalance, weights: ["a": 0, "b": -3])
let clampState = ChainPolicyState()
var clampPicks: [String] = []
for _ in 0..<4 { clampPicks.append(pick(clampState, "lb3", clampPolicy)) }
t("a non-positive weight takes one turn", clampPicks == ["a", "b", "a", "b"])

// sticky process
let stickyProcess = ChainPolicy(strategy: .loadbalance, sticky: .process)
let processState = ChainPolicyState()
let p1 = pick(processState, "s1", stickyProcess, key: "bundle.one")
let p1again = pick(processState, "s1", stickyProcess, key: "bundle.one")
let p2 = pick(processState, "s1", stickyProcess, key: "bundle.two")
t("a process keeps the proxy it was given", p1 == "a" && p1again == "a")
t("another process takes its turn", p2 == "b")
t("the first process still keeps its proxy", pick(processState, "s1", stickyProcess, key: "bundle.one") == "a")
let p1Down = pick(processState, "s1", stickyProcess, health: ["a": .unreachable], key: "bundle.one")
t("a sticky process moves when its proxy is unreachable", p1Down == "b")
t("the moved process stays on the new proxy",
  pick(processState, "s1", stickyProcess, health: ["a": .unreachable], key: "bundle.one") == "b")
t("the process stays on the new proxy after the old one answers again",
  pick(processState, "s1", stickyProcess, key: "bundle.one") == "b")

// sticky destination
let stickyDestination = ChainPolicy(strategy: .loadbalance, sticky: .destination)
let destinationState = ChainPolicyState()
let d1 = pick(destinationState, "s2", stickyDestination, key: "example.com:443")
let d1again = pick(destinationState, "s2", stickyDestination, key: "example.com:443")
let d2 = pick(destinationState, "s2", stickyDestination, key: "other.com:443")
t("a destination keeps the proxy it was given", d1 == "a" && d1again == "a")
t("another destination takes its turn", d2 == "b")

// sticky none does not hold a key
let unstickyState = ChainPolicyState()
let n1 = pick(unstickyState, "s3", balance, key: "same")
let n2 = pick(unstickyState, "s3", balance, key: "same")
t("sticky none does not hold a key", n1 == "a" && n2 == "b")

// fault skip and recovery
let faultState = ChainPolicyState()
let faultFirst = pick(faultState, "lb4", balance)
let faultSecond = pick(faultState, "lb4", balance)
let skippedA = pick(faultState, "lb4", balance, health: ["b": .unreachable])
let skippedB = pick(faultState, "lb4", balance, health: ["b": .unreachable])
t("load balancing skips a hop that is unreachable",
  faultFirst == "a" && faultSecond == "b" && skippedA == "a" && skippedB == "a")
t("load balancing uses a recovered hop again",
  pick(faultState, "lb4", balance) == "a" && pick(faultState, "lb4", balance) == "b")
t("load balancing with every hop down tries them by weight when the policy says tryAll",
  pick(ChainPolicyState(), "lb5", balance, health: allDown) == "a")
t("load balancing with every hop down goes direct when the policy says so",
  ChainPolicyState().route(chainId: "lb5", hops: ["a", "b"],
                           policy: ChainPolicy(strategy: .loadbalance, onAllUnhealthy: .direct),
                           health: ["a": .unreachable, "b": .unreachable], stickyKey: nil) == .direct)
t("load balancing with every hop down fails when the policy says so",
  ChainPolicyState().route(chainId: "lb5", hops: ["a", "b"],
                           policy: ChainPolicy(strategy: .loadbalance, onAllUnhealthy: .fail),
                           health: ["a": .unreachable, "b": .unreachable], stickyKey: nil) == .fail)

// MARK: - reset, policy change and hops change

let resetState = ChainPolicyState()
let r1 = pick(resetState, "r1", stickyProcess, key: "q")
let r2 = pick(resetState, "r1", stickyProcess, key: "r")
resetState.reset(chainId: "r1")
let r3 = pick(resetState, "r1", stickyProcess, key: "r")
t("a reset forgets the sticky keys and the rotation", r1 == "a" && r2 == "b" && r3 == "a")

let changeState = ChainPolicyState()
let c1 = pick(changeState, "r2", stickyProcess, key: "q")
let c2 = pick(changeState, "r2", stickyProcess, key: "r")
let changedPolicy = ChainPolicy(strategy: .loadbalance, sticky: .process, skipUnhealthy: false)
let c3 = pick(changeState, "r2", changedPolicy, key: "r")
t("a policy change forgets the sticky keys and the rotation", c1 == "a" && c2 == "b" && c3 == "a")

let hopsState = ChainPolicyState()
let h1 = hopsState.route(chainId: "r3", hops: ["a", "b"], policy: stickyProcess, health: [:], stickyKey: "q")
let h2 = hopsState.route(chainId: "r3", hops: ["b", "a"], policy: stickyProcess, health: [:], stickyKey: "q")
t("a change of the hops forgets the sticky key", h1 == .hops(["a"]) && h2 == .hops(["b"]))

// the rotation is safe to use from several threads at once
let concurrentState = ChainPolicyState()
let group = DispatchGroup()
let seenLock = NSLock()
var seenHops = Set<String>()
for i in 0..<8 {
    DispatchQueue.global().async(group: group) {
        for j in 0..<50 {
            let chosen = pick(concurrentState, "threads", stickyProcess, key: "p\(i)-\(j)")
            seenLock.lock()
            seenHops.insert(chosen)
            seenLock.unlock()
        }
    }
}
group.wait()
t("the rotation is thread safe and every pick is a hop of the chain", seenHops == ["a", "b"])

// MARK: - probe settings

t("the default probe interval and timeout are 600 and 8",
  ChainPolicy().effectiveProbeInterval == 600 && ChainPolicy().effectiveProbeTimeout == 8
    && ChainHealth.probeInterval == 600 && ChainHealthProbe.timeout == 8)
let defaultSchedule = ChainHealth.probeSettings(chains: ["c": ["a"]], policies: [:])
t("a chain without a policy probes every 600 s with an 8 s timeout",
  defaultSchedule["a"] == ChainHealth.ProbeSettings(interval: 600, timeout: 8))
let custom = ChainPolicy(strategy: .failover, probeInterval: 30, probeTimeout: 3)
let customSchedule = ChainHealth.probeSettings(chains: ["c": ["a", "b"]], policies: ["c": custom])
t("a policy sets the probe interval and timeout of its hops",
  customSchedule["a"]?.interval == 30 && customSchedule["a"]?.timeout == 3 && customSchedule["b"]?.timeout == 3)
let sharedSchedule = ChainHealth.probeSettings(chains: ["one": ["a"], "two": ["a"]],
                                               policies: ["one": ChainPolicy(probeInterval: 300, probeTimeout: 4),
                                                          "two": ChainPolicy(probeInterval: 60, probeTimeout: 9)])
t("a shared hop is probed at the shortest interval and the longest timeout",
  sharedSchedule["a"] == ChainHealth.ProbeSettings(interval: 60, timeout: 9))
let now = Date(timeIntervalSince1970: 2_000_000)
let probeHop = ChainHealth.Hop(id: "a", host: "10.0.0.1", port: 1080, type: "socks5")
t("a hop is not due before its own interval",
  ChainHealth.due([probeHop], lastProbe: ["a": now], now: now.addingTimeInterval(29), interval: 30).isEmpty)
t("a hop is due after its own interval",
  ChainHealth.due([probeHop], lastProbe: ["a": now], now: now.addingTimeInterval(30), interval: 30).count == 1)

// MARK: - the rules of a chain are still the rules of a chain

let types = ["a": "socks5", "b": "socks5", "h": "http"]
t("a chain of socks5 proxies is still fine",
  ChainPlan.problems(withProxyIds: ["a", "b"], proxyTypes: types).isEmpty
    && ProxyChain(name: "x", proxyIds: ["a", "b"]).problems(proxyTypes: types).isEmpty)
t("an http proxy in the middle is still refused",
  ChainPlan.problems(withProxyIds: ["h", "a"], proxyTypes: types).contains { $0.contains("http") }
    && !ProxyChain(name: "x", proxyIds: ["h", "a"]).problems(proxyTypes: types).isEmpty)
t("an http proxy as the last hop is still fine",
  ChainPlan.problems(withProxyIds: ["a", "h"], proxyTypes: types).isEmpty)
t("the same proxy twice in a row is still refused",
  ChainPlan.problems(withProxyIds: ["a", "a"], proxyTypes: types).contains { $0.contains("twice") })
t("the same proxy apart is still fine",
  ChainPlan.problems(withProxyIds: ["a", "b", "a"], proxyTypes: types).isEmpty)
t("a policy does not change what is wrong with a chain",
  ProxyChain(name: "x", proxyIds: ["h", "a"], policy: ChainPolicy(strategy: .loadbalance)).problems(proxyTypes: types).count
    == ChainPlan.problems(withProxyIds: ["h", "a"], proxyTypes: types).count)
t("an empty chain is still a problem",
  !ChainPlan.problems(withProxyIds: [], proxyTypes: types).isEmpty)

// MARK: - the policy on the wire of the profile and the command line

let withPolicyObject = withPolicy.wireObject()
let wirePolicy = withPolicyObject["policy"] as? [String: Any] ?? [:]
t("the chain wire carries the policy object",
  withPolicyObject["proxies"] as? [String] == ["a", "b"]
    && wirePolicy["strategy"] as? String == "failover" && wirePolicy["sticky"] as? String == "process"
    && (wirePolicy["weights"] as? [String: Any])?["a"] as? Int == 3)
t("a chain without a policy has no policy on the wire", !plain.wireObject().keys.contains("policy"))
let wireBack = ProxyChain.from(wire: withPolicyObject)
t("a chain is read back from the wire with its policy",
  wireBack.chain.policy == failPolicy && wireBack.problem == nil)
let wireUnknown = ProxyChain.from(wire: ["id": "c", "proxies": ["a"], "policy": ["strategy": "mystery"]])
t("an unknown strategy on the wire falls back to the ordered chain with a reason",
  wireUnknown.chain.policy == nil && wireUnknown.problem != nil)
let exportedData = try? JSONEncoder().encode([withPolicy])
let exportedText = exportedData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
t("the exported profile chain keeps the policy",
  exportedText.contains("\"policy\"") && exportedText.contains("\"failover\""))

let profileJSON = """
{"proxyConfigs":[],"proxyRules":[],"proxyChains":[{"id":"c1","name":"n","proxies":["a"],"policy":{"strategy":"loadbalance","sticky":"pid","weights":{"a":2}}},{"id":"c2","name":"bad","proxies":["a"],"policy":{"strategy":"mystery"}}]}
"""
let parsedProfile = try? CLIProfileLoader.parse(json: jsonData(profileJSON))
t("the command line profile keeps the chain policy",
  (parsedProfile?.chains.first?["policy"] as? [String: Any])?["strategy"] as? String == "loadbalance")
let profileWarnings = parsedProfile.map { CLIProfileLoader.warnings(for: $0) } ?? []
t("the command line warns about an unknown chain strategy",
  profileWarnings.contains { $0.contains("chain c2") && $0.contains("mystery") })

// MARK: - the health line carries the time of the probe

let upLatency = ExtensionLogReader.parseChainHealth("Chain health: the proxy 125 answers, 42 ms")
t("a health line with the probe time is read",
  upLatency?.label == "the proxy 125" && upLatency?.alive == true && upLatency?.latencyMs == 42)
let backLatency = ExtensionLogReader.parseChainHealth("Chain health: the proxy 125 answers, it is back in its chain, 17 ms")
t("a hop that is back carries the probe time",
  backLatency?.label == "the proxy 125" && backLatency?.alive == true && backLatency?.latencyMs == 17)
let downLatency = ExtensionLogReader.parseChainHealth("Chain health: the proxy 125 does not answer, it is skipped until it does, 8001 ms")
t("a hop that timed out carries the time it took",
  downLatency?.label == "the proxy 125" && downLatency?.alive == false && downLatency?.latencyMs == 8001)
let oldHealth = ExtensionLogReader.parseChainHealth("Chain health: the proxy 125 answers")
t("an old health line without a time is still read",
  oldHealth?.label == "the proxy 125" && oldHealth?.alive == true && oldHealth?.latencyMs == nil)

// MARK: - the places that carry the policy

let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
let extensionDir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? ""
func source(_ name: String, in folder: String) -> String {
    return (try? String(contentsOfFile: folder + "/" + name, encoding: .utf8)) ?? ""
}
let viewModelSource = source("ProxiRouteViewModel.swift", in: appDir)
// WP11 moved the import/export mapping into the shared ProfileExchange.
let exchangeSource = source("ProfileExchange.swift", in: appDir)
let cliRunnerSource = source("CLIRunner.swift", in: appDir)
let providerSource = source("AppProxyProvider.swift", in: extensionDir)
let chainsViewSource = source("ProxyChainsView.swift", in: appDir)
let testerSource = source("ProxyChainTesterView.swift", in: appDir)
t("the sources were found",
  !viewModelSource.isEmpty && !cliRunnerSource.isEmpty && !providerSource.isEmpty
    && !chainsViewSource.isEmpty && !testerSource.isEmpty)
t("the push of the chains carries the policy",
  viewModelSource.contains("chains.map { $0.wireObject() }"))
t("the export of the profile carries the policy",
  viewModelSource.contains("ProxyChain.list(from: d.data(forKey: profileChainsKey(name)))")
    && viewModelSource.contains(".map { $0.wireObject() }"))
t("the import of the profile reads the policy with a reason for an unknown one",
  exchangeSource.contains("ProxyChain.from(wire: chainDictionary(from: chain))")
    && exchangeSource.contains("if let problem = read.problem { notes.append(problem) }")
    && viewModelSource.contains("notes.append(contentsOf: imported.notes)"))
t("the command line sends the policy of a chain",
  cliRunnerSource.contains("ProxyChain.from(wire: chain).chain.wireObject()"))
t("the extension reads the policy of a chain from the wire",
  providerSource.contains("ChainPolicyWire.read(chainDict[\"policy\"])"))
t("the extension routes a chain through its policy",
  providerSource.contains("chainPolicyState.route(chainId: chainKey"))
t("a changed policy forgets the sticky state and the health",
  providerSource.contains("chainPolicyState.reset(chainId: chainId)")
    && viewModelSource.contains("clearChainHealth(of: Array(Set(previous.proxyIds + chain.proxyIds)))"))
t("the window offers the strategy, the sticky scope, the fallback and the probe settings",
  chainsViewSource.contains("ChainPolicy.Strategy.allCases") && chainsViewSource.contains("ChainPolicy.Sticky.allCases")
    && chainsViewSource.contains("ChainPolicy.UnhealthyFallback.allCases")
    && chainsViewSource.contains("Probe interval (seconds)") && chainsViewSource.contains("Probe timeout (seconds)"))
t("the window shows the strategy and the probe time",
  chainsViewSource.contains("policySummary(chain)") && chainsViewSource.contains("chainHealthLatency")
    && testerSource.contains("policyOfChain.strategyTitle"))

print(fails == 0 ? "WP07 chain policy tests: ALL PASS" : "WP07 chain policy tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
