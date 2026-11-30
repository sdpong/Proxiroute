import Foundation

// The reading of the answer of the machine, and the reason in it.
//
// The machine is asked for a name under .test, and the answer says whether
// somebody answered at all. Until this round the reading of that answer had
// one bit in it: the machine is in the dark, or it is not.
//
// The dark has more than one cause, and the app said the same words for all
// of them:
//
//   - nothing came back at all: a socket that could not be made, a question
//     that could not be sent, or a question that was not answered in time.
//   - what came back was too short to have a code in it.
//   - somebody answered, and the code says the server failed.
//
// The third one was measured on this machine on the twenty eighth of November
// 2026 (30.93.6): the provider of this app answers a name it cannot resolve
// with the failure (the code is 2), and it says why - "the question was not
// asked of anyone", or "the road was closed a moment ago" (its own failure
// cache, which lives five seconds). The app was reading that as "nobody
// answered", which is a different thing: somebody answered.
//
// So the reading carries the reason now, and the app says the reason out
// loud. What it does NOT do is change the verdict: the three dark readings
// are all dark, and the books of the fallback and of the provider need
// nothing more than that.
//
// The rules that are checked here:
//   - the four readings are told apart
//   - the verdict of the old reading is exactly the verdict of the new one
//   - the words of each of them say what happened and do not say more
//   - the name of a case does not blame anybody: the bytes do not say that
//     the provider of this app is the one that answered
//   - the app asks the machine one way only, and it does not ask twice
//   - the app writes the reason down, and only once for a run of the same
//     reason
//   - the app gives the books the verdict, and not the reason: the books
//     are not changed by this round
//
// Compiled as main.swift by run.sh.

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// A dns answer, built by hand: the code is in the last four bits of the
// fourth byte.
func answer(code: UInt8) -> [UInt8] {
    return [0x12, 0x34, 0x81, code, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
}

// MARK: - the four readings are told apart

// Nothing came back at all.
t("nothing came back is its own reading",
  DNSProxyProbe.whatCameBack(nil) == .nothingCameBack)

// What came back is too short to have a code in it: an answer that cannot
// be read is not an answer.
t("too short to tell is its own reading",
  DNSProxyProbe.whatCameBack([0x81, 0x83]) == .tooShortToTell)
t("an empty answer is too short to tell",
  DNSProxyProbe.whatCameBack([]) == .tooShortToTell)

// Somebody answered, and the code says the server failed.
t("the failure is somebody saying that it has no answer",
  DNSProxyProbe.whatCameBack(answer(code: 2)) == .somebodySaidItHasNoAnswer)

// Somebody answered, and it was not a failure.
t("no such name is somebody answering",
  DNSProxyProbe.whatCameBack(answer(code: 3)) == .somebodyAnswered)
t("no error at all is somebody answering",
  DNSProxyProbe.whatCameBack(answer(code: 0)) == .somebodyAnswered)
t("a format error is somebody answering",
  DNSProxyProbe.whatCameBack(answer(code: 1)) == .somebodyAnswered)
t("a refusal with another code is somebody answering",
  DNSProxyProbe.whatCameBack(answer(code: 5)) == .somebodyAnswered)

// The four are four, and not three.
t("the readings are four",
  [DNSProxyProbe.WhatCameBack.nothingCameBack,
   .tooShortToTell,
   .somebodySaidItHasNoAnswer,
   .somebodyAnswered].count == 4
  && Set([DNSProxyProbe.WhatCameBack.nothingCameBack,
          .tooShortToTell,
          .somebodySaidItHasNoAnswer,
          .somebodyAnswered]).count == 4)

// MARK: - the verdict does not change

// This is the rule that matters the most: the books of the fallback and of
// the provider are given the same answer as before. The reason is a fact
// that is written down; it does not decide anything.
t("nothing came back is dark",
  DNSProxyProbe.whatCameBack(nil).isDark)
t("too short to tell is dark",
  DNSProxyProbe.whatCameBack([0x81, 0x83]).isDark)
t("an empty answer is dark",
  DNSProxyProbe.whatCameBack([]).isDark)
t("somebody saying that it has no answer is dark",
  DNSProxyProbe.whatCameBack(answer(code: 2)).isDark)
t("no such name is not dark",
  !DNSProxyProbe.whatCameBack(answer(code: 3)).isDark)
t("no error at all is not dark",
  !DNSProxyProbe.whatCameBack(answer(code: 0)).isDark)
t("a format error is not dark",
  !DNSProxyProbe.whatCameBack(answer(code: 1)).isDark)

// The old reading and the new one agree, answer for answer. This is the
// check that says that nothing changed for the books.
let samples: [[UInt8]?] = [nil, [], [0x81, 0x83], [0x12, 0x34, 0x81, 0x83],
                           answer(code: 0), answer(code: 1), answer(code: 2),
                           answer(code: 3), answer(code: 4), answer(code: 5)]
var allTheSame = true
for sample in samples {
    if DNSProxyProbe.answerIsDark(sample) != DNSProxyProbe.whatCameBack(sample).isDark {
        allTheSame = false
    }
}
t("the old reading and the new one give the same verdict for every answer",
  allTheSame)

// MARK: - the words

// The words say what happened. They do not blame the provider of this app:
// the bytes of the answer do not say who answered it.
t("nothing came back says that nothing came back",
  DNSProxyProbe.WhatCameBack.nothingCameBack.theWords.contains("nothing came back"))
t("too short to tell says that it was too short",
  DNSProxyProbe.WhatCameBack.tooShortToTell.theWords.contains("too short"))
t("the failure says that somebody answered and has no answer",
  DNSProxyProbe.WhatCameBack.somebodySaidItHasNoAnswer.theWords.contains("somebody answered")
  && DNSProxyProbe.WhatCameBack.somebodySaidItHasNoAnswer.theWords.contains("has no answer"))
t("the failure does not say that the provider of this app answered",
  !DNSProxyProbe.WhatCameBack.somebodySaidItHasNoAnswer.theWords.contains("provider"))
t("nothing came back does not say that nobody is there",
  !DNSProxyProbe.WhatCameBack.nothingCameBack.theWords.contains("nobody"))
t("somebody answering says that somebody answered",
  DNSProxyProbe.WhatCameBack.somebodyAnswered.theWords.contains("somebody answered"))

// The words of the two dark ones are not the same words: that is the whole
// point of the round.
t("the two dark readings do not say the same words",
  DNSProxyProbe.WhatCameBack.nothingCameBack.theWords
  != DNSProxyProbe.WhatCameBack.somebodySaidItHasNoAnswer.theWords)

// MARK: - the shapes of the app

// The source of the app is read, so that a check that says "the app does not
// do this" does not pass on a file that is not there.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let viewModelSource = (try? String(contentsOf: appDir.appendingPathComponent("ProxiRouteViewModel.swift"),
                                   encoding: .utf8)) ?? ""
let probeSource = (try? String(contentsOf: appDir.appendingPathComponent("DNSProxyProbe.swift"),
                                encoding: .utf8)) ?? ""

t("the source of the app is there", !viewModelSource.isEmpty)
t("the source of the app is the source of the app",
  viewModelSource.contains("func toggleDNS()")
  && viewModelSource.contains("func applyDNSProxy(attempt: Int = 0,"))
t("the source of the probe is there", !probeSource.isEmpty)
t("the source of the probe is the source of the probe",
  probeSource.contains("enum DNSProxyProbe"))

// A line that calls it, and not a line that talks about it.
func callsIt(_ source: String, _ call: String) -> Bool {
    for line in source.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        if trimmed.contains(call) { return true }
    }
    return false
}

// The app asks the machine one way only: the reading with the reason in it.
t("the app asks the machine with the reading that has the reason in it",
  callsIt(viewModelSource, "DNSProxyProbe.whatCameBackFromTheMachine()"))
// And it does not ask the machine in the old way as well: two questions of
// the machine at once would say nothing about the road that one of them is
// about.
t("the app does not ask the machine in the old way",
  !callsIt(viewModelSource, "DNSProxyProbe.isDark()"))
// The reading is taken once and the verdict comes out of it.
t("the app takes the verdict out of the reading",
  callsIt(viewModelSource, "let dark = cameBack.isDark"))

// The books are given the verdict and not the reason: the books of the
// fallback and of the provider are not changed by this round.
t("the book of the darkness is given the verdict",
  callsIt(viewModelSource, "dnsFallback.note(darksInARow: darks"))
t("the book of the provider is given the verdict",
  callsIt(viewModelSource, "machineHasAName: !dark"))

// The reason is written down, and it is said out loud.
t("the app writes the reason down",
  callsIt(viewModelSource, "noteHowTheMachineCameBack(cameBack, from:"))
t("the app says the reason out loud",
  viewModelSource.contains("the machine is in the dark: \\(cameBack.theWords)"))

// The line is said once for a run of the same reason: a line that is said
// on every question of the machine is not the line of an event any more.
t("the reason is remembered, so that the same reason is not said twice",
  viewModelSource.contains("private var howTheMachineCameBack: DNSProxyProbe.WhatCameBack?")
  && callsIt(viewModelSource, "guard self.howTheMachineCameBack != cameBack else { return }"))
// And it is forgotten when the machine has a name again, so that the next
// dark is said out loud again.
t("the reason is forgotten when the machine has a name",
  callsIt(viewModelSource, "self.howTheMachineCameBack = nil"))

// The reading is one place only: the probe reads an answer in one way, and
// the old reading goes through it.
t("the old reading goes through the new one",
  probeSource.contains("return whatCameBackFromTheMachine(timeout: timeout).isDark"))
t("the probe reads an answer in one place",
  probeSource.contains("static func whatCameBack(_ answer: [UInt8]?) -> WhatCameBack"))

// The probe asks the machine one question at a time, and the new way asks
// it once.
t("the probe asks the machine with the name under .test",
  probeSource.contains("name: String = roadName()"))

if fails > 0 {
    print("  \(fails) check(s) failed")
    exit(1)
}
print("darkness witness tests: all green")
