import Foundation

// The order in which the provider answers a question.
//
// The account of this is the round 76 (report 30.76.11, the fifth item):
// "the provider side could only be checked by really compiling it and really
// measuring a window" - the file of the provider was never in the list of
// the sources of the logic tests.
//
// The order is:
//
//   1. the cache, when it holds a real answer
//   2. the machine itself, when the user asked for it and both roads are dark
//      and they have been dark long enough
//   3. the failure that is in the cache
//   4. the roads
//
// The rules that are checked here:
//   - the cache comes before everything else
//   - the machine comes before the failure in the cache
//   - the failure in the cache comes before the roads
//   - the machine is asked only when the user asked for it
//   - the machine is not asked while the roads are only just dark: the grace
//     of the timing has to be over
//   - the provider really uses this order

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("the order of the provider:")

// --------------------------------------------------------------- the cache comes first

check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: true,
                                      cacheHasAFailure: false,
                                      bothRoadsAreDark: false,
                                      theUserWantsTheMachine: false,
                                      theRoadsHaveBeenDarkLongEnough: false) == .answerFromTheCache,
      "a name that is in the cache is answered from the cache")
check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: true,
                                      cacheHasAFailure: false,
                                      bothRoadsAreDark: true,
                                      theUserWantsTheMachine: true,
                                      theRoadsHaveBeenDarkLongEnough: true) == .answerFromTheCache,
      "the cache comes before the machine, even when both roads are dark")
check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: true,
                                      cacheHasAFailure: true,
                                      bothRoadsAreDark: false,
                                      theUserWantsTheMachine: false,
                                      theRoadsHaveBeenDarkLongEnough: false) == .answerFromTheCache,
      "the cache comes before the failure that is in it")

// ------------------------------------------------------------- the machine comes next

check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: false,
                                      cacheHasAFailure: false,
                                      bothRoadsAreDark: true,
                                      theUserWantsTheMachine: true,
                                      theRoadsHaveBeenDarkLongEnough: true) == .askTheMachineFirst,
      "both roads are dark and the user asked for it: the machine answers first")
check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: false,
                                      cacheHasAFailure: true,
                                      bothRoadsAreDark: true,
                                      theUserWantsTheMachine: true,
                                      theRoadsHaveBeenDarkLongEnough: true) == .askTheMachineFirst,
      "the machine comes before the failure that is in the cache")
check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: false,
                                      cacheHasAFailure: false,
                                      bothRoadsAreDark: true,
                                      theUserWantsTheMachine: false,
                                      theRoadsHaveBeenDarkLongEnough: true) == .askTheRoads,
      "the machine is not asked when the user did not ask for it")
check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: false,
                                      cacheHasAFailure: false,
                                      bothRoadsAreDark: false,
                                      theUserWantsTheMachine: true,
                                      theRoadsHaveBeenDarkLongEnough: true) == .askTheRoads,
      "the machine is not asked when the roads are not dark")
check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: false,
                                      cacheHasAFailure: false,
                                      bothRoadsAreDark: true,
                                      theUserWantsTheMachine: true,
                                      theRoadsHaveBeenDarkLongEnough: false) == .askTheRoads,
      "the machine is not asked while the roads have only just gone dark")
check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: false,
                                      cacheHasAFailure: true,
                                      bothRoadsAreDark: true,
                                      theUserWantsTheMachine: true,
                                      theRoadsHaveBeenDarkLongEnough: false) == .answerTheFailureInTheCache,
      "while the roads are only just dark, the failure of the cache is answered")

// -------------------------------------------------------- the failure comes next

check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: false,
                                      cacheHasAFailure: true,
                                      bothRoadsAreDark: false,
                                      theUserWantsTheMachine: false,
                                      theRoadsHaveBeenDarkLongEnough: false) == .answerTheFailureInTheCache,
      "a failure that is in the cache is answered without asking the roads")
check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: false,
                                      cacheHasAFailure: true,
                                      bothRoadsAreDark: false,
                                      theUserWantsTheMachine: true,
                                      theRoadsHaveBeenDarkLongEnough: true) == .answerTheFailureInTheCache,
      "the failure comes before the roads, even when the user asked for the machine")

// --------------------------------------------------------------- and the roads

check(DNSProviderAnswerPlan.firstStep(cacheHasAnAnswer: false,
                                      cacheHasAFailure: false,
                                      bothRoadsAreDark: false,
                                      theUserWantsTheMachine: false,
                                      theRoadsHaveBeenDarkLongEnough: false) == .askTheRoads,
      "nothing is known: the roads are asked")

// ------------------------------------------------------------- the provider uses it

// The order above is proved on its own, but the provider has to use it.
let extensionDir: URL
if let dir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] {
    extensionDir = URL(fileURLWithPath: dir)
} else {
    extensionDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/extension")
}
func source(_ name: String) -> String {
    let path = extensionDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
let provider = source("DNSProxyProvider.swift")
check(!provider.isEmpty, "the source of the provider is there")
check(provider.contains("DNSProviderAnswerPlan.firstStep("),
      "the provider asks the order what to do")
check(provider.contains("case .answerFromTheCache:"),
      "the provider answers from the cache when the order says so")
check(provider.contains("case .askTheMachineFirst:"),
      "the provider asks the machine when the order says so")
check(provider.contains("case .answerTheFailureInTheCache:"),
      "the provider answers the failure of the cache when the order says so")
check(provider.contains("case .askTheRoads:"),
      "the provider asks the roads when the order says so")
check(provider.contains("fallbackTiming.mayAskTheMachine()"),
      "the provider asks the timing when the machine may be asked")
// The order used to be written out in the provider itself, as four blocks of
// code in a row. It must not be there any more.
check(!provider.contains("if policy.askTheNetworkWhenTheRoadIsDark,\n           DNSOverTLS.roadIsClosed(),"),
      "the order is not written out in the provider any more")

print("the order of the provider: ok")
