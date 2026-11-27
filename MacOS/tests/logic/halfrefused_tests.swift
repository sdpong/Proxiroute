import Foundation
import NetworkExtension

// The half of a step that the system refused.
//
// The account C19 of the report is about this: the step that turns the
// entry off and on again has two halves, and the system can refuse one of
// them and take the other one. It was measured on the twenty sixth of
// November 2026 on this machine: in five chances in a row the system
// refused the write that turned the entry off ("configuration is stale
// [domain: NEDNSProxyErrorDomain, code: 3]"), took the write that turned
// it on again, and the provider was back two seconds later.
//
// The old code threw the refusal of the first half away and kept only its
// words, so the step was told to the caller as if the system had said
// nothing, and the caller said that the step brought the provider back.
// The answer of a step says now that a half of it was refused, and which
// half it was.
//
// What is checked here:
//   - a step that was written whole is a plain success
//   - a step whose first half was refused is not a plain success, and the
//     answer says which half was refused
//   - the provider being there and the step being the step that was written
//     down are two things
//   - a step whose second half was refused is a refusal of the whole write
//   - the whole write refused is tried once more right now, with the entry
//     read again (30.85.11)
//   - a refused half does not stop the other half
//   - the words of the system are told whatever came of the step
//   - the honest words of the answer are in one place
//
// The last three checks read the command line and the view model of the
// app: they are the two files that the patch of this round changes, and
// they are read here so that the patch cannot be left out and the old
// sentence cannot come back.

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("half refused tests:")

// ---------------------------------------------------------------- the chance with a fake system

// One chance with a fake system, and what came of it.
//
// The fake says what the system did with the writes of the step: whether
// the last write of the step was taken, and what the system said about the
// half that was refused. The number of the try is handed to the fake, so
// that a step that is tried again can be seen.
//
// The two doors of the chance are the same two doors that the app uses:
// readTheEntry and doTheStep.
func aChance(steps: [DNSProviderRevival.Step],
             theProviderAnswers: Bool = true,
             theReads: @escaping () -> Void = { },
             theWrites: @escaping (Int, @escaping (Bool, String?) -> Void) -> Void)
        -> (results: [DNSProviderRevival.Step: DNSProviderRevival.Result], refused: Bool, words: String?) {
    var theResults: [DNSProviderRevival.Step: DNSProviderRevival.Result] = [:]
    var theRefused = false
    var theWords: String?
    var theTries = 0
    DNSProviderRevival.bringItBack(
        extensionIdentifier: "com.sdpong.proxiroute.extension",
        buildTheProtocol: { nil },
        steps: steps,
        waitForTheProvider: { theProviderAnswers },
        readTheEntry: { then in
            theReads()
            then(nil, nil)
        },
        doTheStep: { _, _, then in
            theTries += 1
            theWrites(theTries, then)
        },
        done: { results, refused, words in
            theResults = results
            theRefused = refused
            theWords = words
        })
    return (results: theResults, refused: theRefused, words: theWords)
}

// The words of the system about a half that was refused.
let theStaleWords = "configuration is stale [domain: NEDNSProxyErrorDomain, code: 3]"

// ---------------------------------------------------------------- the step that was written whole

// The two halves of the step were taken: the step is a plain success, and
// it is not a refusal of the system.
let whole = aChance(steps: [.turnItOffAndOn], theWrites: { _, then in
    then(true, nil)
})
check(whole.results[.turnItOffAndOn] == DNSProviderRevival.Result.theProviderIsBack,
      "a step whose two halves were taken is a plain success")
check(whole.refused == false,
      "a step that was written whole is not a refusal of the system")
check(whole.words == nil,
      "a step that was written whole has nothing to say about the system")

// ---------------------------------------------------------------- the half that was refused

// The first half of the step was refused and the second one was taken: the
// answer is not a plain success, and it says which half was refused.
let half = aChance(steps: [.turnItOffAndOn], theWrites: { _, then in
    then(true, DNSProviderRevival.whatWasSaidAboutTheHalves(theStaleWords, nil))
})
check(half.results[.turnItOffAndOn] != DNSProviderRevival.Result.theProviderIsBack,
      "a step whose first half was refused is not a plain success")
check(half.results[.turnItOffAndOn] == DNSProviderRevival.Result.theProviderIsBackAfterAHalfWasRefused(.theFirstHalf),
      "the answer of a step whose first half was refused names the half")
check(half.refused == false,
      "a refused half is not a refusal of the whole write")
check((half.words ?? "").contains(theStaleWords),
      "the words of the refused half are told to the caller")
check((half.words ?? "").hasPrefix("the first half of the step was refused: "),
      "the words say which half of the step was refused")

// The same step, and the provider does not come back: the answer says the
// two things, and it is not a plain "the provider did not come back".
let nobody = aChance(steps: [.turnItOffAndOn], theProviderAnswers: false, theWrites: { _, then in
    then(true, DNSProviderRevival.whatWasSaidAboutTheHalves(theStaleWords, nil))
})
check(nobody.results[.turnItOffAndOn] == DNSProviderRevival.Result.theProviderIsNotBackAfterAHalfWasRefused(.theFirstHalf),
      "a step whose first half was refused says that the provider did not come back as well")

// The honest words of the answer: the provider is there, and the half that
// was refused is said out loud.
let theHonestWords = half.results[.turnItOffAndOn]?.whatItIs ?? ""
check(theHonestWords.contains("but the system refused the first half of the step"),
      "the words of the answer say that a half of the step was refused")
check((whole.results[.turnItOffAndOn]?.whatItIs ?? "") == "brought the provider of the dns proxy back",
      "the words of a step that was written whole are the old ones")

// The step that takes the entry out and puts it back is the same: the first
// half is the one that takes the entry out.
let tookItOut = aChance(steps: [.takeItOutAndPutItBack], theWrites: { _, then in
    then(true, DNSProviderRevival.whatWasSaidAboutTheHalves(theStaleWords, nil))
})
check(tookItOut.results[.takeItOutAndPutItBack] == DNSProviderRevival.Result.theProviderIsBackAfterAHalfWasRefused(.theFirstHalf),
      "the step that takes the entry out says the same when its first half was refused")

// ---------------------------------------------------------------- the refused half does not stop the other half

// The refused half does not stop the other half: the step is tried once,
// and the chance is over when the provider is there.
var theTriesOfTheHalf = 0
let notStopped = aChance(steps: [.turnItOffAndOn, .takeItOutAndPutItBack], theWrites: { tries, then in
    theTriesOfTheHalf = tries
    then(true, DNSProviderRevival.whatWasSaidAboutTheHalves(theStaleWords, nil))
})
check(theTriesOfTheHalf == 1,
      "a refused half does not stop the step and does not make it be tried again")
check(notStopped.results[.takeItOutAndPutItBack] == nil,
      "the chance is over when the provider is there, even when a half of the step was refused")

// ---------------------------------------------------------------- the whole write that was refused

// The second half was refused: the write of the step as a whole did not go
// through, and that is a refusal of the system.
let secondHalf = aChance(steps: [.turnItOffAndOn], theWrites: { _, then in
    then(false, DNSProviderRevival.whatWasSaidAboutTheHalves(nil, theStaleWords))
})
check(secondHalf.results[.turnItOffAndOn] == DNSProviderRevival.Result.theSystemRefused,
      "a step whose second half was refused is a refusal of the whole write")
check(secondHalf.refused == true,
      "a chance whose write was refused is a refusal of the system")

// The whole write refused: the entry is read again and the step is tried
// once more right now (30.85.11). That is not to be taken away.
var theReadsOfTheRetry = 0
var theTriesOfTheRetry = 0
let refusedWhole = aChance(steps: [.turnItOffAndOn],
                            theReads: { theReadsOfTheRetry += 1 },
                            theWrites: { tries, then in
    theTriesOfTheRetry = tries
    then(false, DNSProviderRevival.whatWasSaidAboutTheHalves(theStaleWords, nil))
})
check(theReadsOfTheRetry == 2,
      "the entry is read again when the whole write was refused")
check(theTriesOfTheRetry == 2,
      "the step is tried once more when the whole write was refused")
check(refusedWhole.results[.turnItOffAndOn] == DNSProviderRevival.Result.theSystemRefused,
      "a step that the system refused is a refusal of the system")
check(refusedWhole.refused == true,
      "a chance that the system refused comes again at the next look")

// ---------------------------------------------------------------- the source

// The sources are found through the place the test was run from.
let appDir: URL
if let tests = ProcessInfo.processInfo.environment["PROXIRoute_TESTS"] {
    appDir = URL(fileURLWithPath: tests)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/ProxiRoute")
} else {
    appDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/ProxiRoute")
}
func source(_ name: String) -> String {
    let path = appDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
// The text between two marks, so that a branch of a switch can be looked at
// without the rest of the file.
func between(_ text: String, _ from: String, _ to: String) -> String {
    guard let start = text.range(of: from) else { return "" }
    let rest = text[start.upperBound...]
    guard let end = rest.range(of: to) else { return "" }
    return String(rest[rest.startIndex..<end.lowerBound])
}
let revival = source("DNSProviderRevival.swift")
let cliRunner = source("CLIRunner.swift")
let viewModel = source("ProxiRouteViewModel.swift")

// The new answer of a step is in the source.
check(revival.contains("case theProviderIsBackAfterAHalfWasRefused(Half)"),
      "the answer of a step says that a half of it was refused")
check(revival.contains("case theProviderIsNotBackAfterAHalfWasRefused(Half)"),
      "the answer of a step says that a half of it was refused and that the provider did not come back")

// The honest words of the answer are in the revival and not in the caller:
// the caller says them out loud and cannot say them wrongly.
check(revival.contains("but the system refused"),
      "the honest words of the answer are in one place")

// The old way of telling the caller that the step worked is gone: the two
// halves were joined into one string, and the step was told to be a success
// when the last write of it was taken.
check(!revival.contains("words.isEmpty ? nil : words"),
      "the old way of telling the caller that the step worked is gone")
check(!revival.contains("[offWords, onWords].compactMap"),
      "the words of the two halves are not joined into one string any more")
check(revival.contains("whatWasSaidAboutTheHalves(offWords, onWords)"),
      "the words of the two halves say which half they are about")
check(revival.contains("whatWasSaidAboutTheHalves(outWords, onWords)"),
      "the words of the two halves of the last step say which half they are about")
check(revival.contains("whichHalfWasRefused(words)"),
      "the answer of the step reads the half that was refused out of the words")

// The second half of the step is written after the first one, and it is not
// behind the error of the first one: the system refuses whole writes and
// not half steps, and a refused half does not stop the other half.
let betweenTheTwoWrites = between(revival, "let offWords = error.map", "let onWords = error.map")
check(betweenTheTwoWrites.contains("DispatchQueue.main.asyncAfter"),
      "the second half of the step is written after the first one")
check(!betweenTheTwoWrites.contains("guard error == nil"),
      "the second half of the step is not behind the error of the first one")

// ---------------------------------------------------------------- the command line and the app
//
// These two are the files that the patch of this round changes. They are
// read here so that the patch cannot be left out and the old sentence
// cannot come back.

check(cliRunner.contains("result.whatItIs"),
      "the command line says the words of the answer of the step")
check(!cliRunner.contains("brought the provider of the dns proxy back."),
      "the command line does not say that a step brought the provider back by itself")
check(viewModel.contains("results[step]?.theProviderAnswered == true"),
      "the app asks whether the provider is answering, and not whether the step was written whole")

print("half refused tests: ok")
