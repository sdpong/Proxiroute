import Foundation

// The order in which the provider tries to answer a question.
//
// The order is a decision of its own, so that it can be proved on its own.
//
// The account of this is the round 76 (report 30.76.11, the fifth item):
// "the provider side could only be checked by really compiling it and really
// measuring a window" - the file of the provider was never in the list of
// the sources of the logic tests, so every change on that side had to be
// installed and measured on the machine to be believed.
//
// The order is:
//
//   1. the cache, when it holds a real answer
//   2. the machine itself, when the user asked for it and both roads are dark
//   3. the failure that is in the cache
//   4. the roads
//
// Why this order:
//
//   - the cache comes first: a name that was answered a moment ago is
//     answered without going out at all, and nothing leaves the machine
//     because of it
//   - the machine comes before the failure in the cache: the answer of the
//     machine is a real answer, and the failure in the cache is the memory
//     of a road that was closed a moment ago
//   - the failure in the cache comes before the roads: a road that was found
//     closed a moment ago is not asked again at once
//
// The machine is asked only when the user asked for it: the answer of the
// machine leaves the machine in plain text, and that is a price that is only
// paid when it was asked for.
enum DNSProviderAnswerPlan {
    // What the provider does with one question.
    enum Step {
        // the cache holds a real answer: it is sent and nothing else is asked
        case answerFromTheCache
        // the machine is asked first, and the roads are asked when it does
        // not answer
        case askTheMachineFirst
        // the cache holds the failure of a road that was closed a moment ago
        case answerTheFailureInTheCache
        // the roads are asked
        case askTheRoads
    }

    // The first step of one question.
    //
    // cacheHasAnAnswer: the cache holds an answer that is not a failure, and
    // it can be sent back with the id of the question.
    //
    // cacheHasAFailure: the cache holds the failure of a road that was closed
    // a moment ago.
    //
    // bothRoadsAreDark: the road of the resolvers that speak tls and the
    // road of the other side of the world are both believed to be closed.
    //
    // theUserWantsTheMachine: the policy says that the answer of the machine
    // may be used when the roads are dark.
    //
    // theRoadsHaveBeenDarkLongEnough: the roads have been dark without a
    // break for the grace of the timing (see DNSFallbackTiming). A road that
    // is only being re-handshaked is dark for a moment, and the answer of the
    // machine leaves the machine in plain text.
    static func firstStep(cacheHasAnAnswer: Bool,
                          cacheHasAFailure: Bool,
                          bothRoadsAreDark: Bool,
                          theUserWantsTheMachine: Bool,
                          theRoadsHaveBeenDarkLongEnough: Bool) -> Step {
        if cacheHasAnAnswer { return .answerFromTheCache }
        if theUserWantsTheMachine && bothRoadsAreDark && theRoadsHaveBeenDarkLongEnough {
            return .askTheMachineFirst
        }
        if cacheHasAFailure { return .answerTheFailureInTheCache }
        return .askTheRoads
    }
}
