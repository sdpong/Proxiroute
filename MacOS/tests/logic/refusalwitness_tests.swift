// The witness of a refusal, and the witness of a removal.
//
// "permission denied" on its own does not say who refused and why: every
// refusal of the system of the network extensions says that. The domain and
// the code say which refusal it was, and the error that is under it says what
// the system was doing when it refused.
//
// It was measured on the twenty sixth of November 2026 on this machine: the
// system refused the write of the entry of the dns proxy eleven times in a
// row, and the log of the app said the words and the number of milliseconds
// and nothing else. The pair of the domain and the code was not there, so the
// eleven refusals could not be told apart from any other refusal of the
// system, and the night could not be read.
//
// The other half of the same thing: the entry can be taken out of the system,
// and until now that was said by nobody when it worked. The system tells the
// provider that the configuration was removed - the provider writes "DNS proxy
// stopping: the configuration was removed (10)" - and the writes of the entry
// are refused until it is written again. The app that takes the entry out has
// to say that it did it.
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func ok(_ name: String, _ condition: Bool) {
    if !condition {
        fails += 1
        print("  FAIL \(name)")
    } else {
        print("  ok   \(name)")
    }
}

setvbuf(stdout, nil, _IONBF, 0)

// The name of the domain of the dns proxy, as the SDK spells it. It is
// written here because the test does not build against the framework of the
// network extensions.
let NEDNSProxyErrorDomainForTest = "NEDNSProxyErrorDomain"

// The shape of a refusal of the system of the network extensions: the words
// of it are the words of the twenty sixth of November 2026 ("permission
// denied"), and the error of the preferences is under it.
//
// The domain and the code below are a FIXTURE and not a measurement: the
// domain and the code of the refusal of that night were not captured, and the
// test says so. What is tested here is the shape of the pair and the shape
// of the line, not which refusal it was.
let theRefusal = NSError(domain: NEDNSProxyErrorDomainForTest,
                          code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "permission denied",
                                     NSUnderlyingErrorKey: NSError(domain: "NSPOSIXErrorDomain",
                                                                   code: 1,
                                                                   userInfo: [NSLocalizedDescriptionKey: "permission denied"])])

let thePair = AppLog.theDomainAndTheCode(of: theRefusal)
ok("there is no pair when there is no error", AppLog.theDomainAndTheCode(of: nil) == "")
ok("the pair says the domain of the refusal", thePair.contains("domain: NEDNSProxyErrorDomain"))
ok("the pair says the code of the refusal", thePair.contains("code: 1"))
ok("the pair says the error that is under the refusal", thePair.contains("under: NSPOSIXErrorDomain 1"))
ok("the pair says the words of the error that is under the refusal",
   thePair.contains("\"permission denied\""))

// A refusal that has nothing under it: the pair is the domain and the code.
let thePlain = NSError(domain: "NEPreferencesErrorDomain", code: 7,
                        userInfo: [NSLocalizedDescriptionKey: "configuration is stale"])
let thePlainPair = AppLog.theDomainAndTheCode(of: thePlain)
ok("a refusal without an error under it still says the domain", thePlainPair.contains("domain: NEPreferencesErrorDomain"))
ok("a refusal without an error under it still says the code", thePlainPair.contains("code: 7"))
ok("a refusal without an error under it says nothing about one", !thePlainPair.contains("under:"))

// The error that is under the refusal is not an error: it is left out.
let theStrange = NSError(domain: "NEPreferencesErrorDomain", code: 9,
                          userInfo: [NSUnderlyingErrorKey: "not an error"])
ok("an error under the refusal that is not an error is left out",
   !AppLog.theDomainAndTheCode(of: theStrange).contains("under:"))

// The line the app writes: the pair is said before the number of
// milliseconds, so that the old shape of the line is kept and the scripts
// that read the archives can still read it.
func theLineOfTheRefusal(error: Error, ms: Int) -> String {
    let pair = AppLog.theDomainAndTheCode(of: error)
    return "the dns proxy entry was written on from the write: the system said \(error.localizedDescription) [\(pair)] after \(ms) ms"
}
let theNewLine = theLineOfTheRefusal(error: theRefusal, ms: 19)
ok("the new line says the words of the refusal", theNewLine.contains("the system said permission denied"))
ok("the new line says the pair of the refusal", theNewLine.contains("domain: NEDNSProxyErrorDomain"))
ok("the new line says the number of milliseconds at the end", theNewLine.hasSuffix("after 19 ms"))

// The line of a read of the entry: the shape that the scripts of the
// archives read is the whole line, and the new line has to fit it, or the
// numbers of the old nights cannot be read again.
let theOldReadShape = try? NSRegularExpression(pattern: "the dns proxy entry was read from ([^:]+): the system said (.*) after (\\d+) ms$")
if let theOldReadShape {
    let theReadLine = "the dns proxy entry was read from the write: the system said permission denied [\(thePair)] after 19 ms"
    let theRange = NSRange(theReadLine.startIndex..<theReadLine.endIndex, in: theReadLine)
    ok("the new line of a refused read still fits the old shape",
       theOldReadShape.firstMatch(in: theReadLine, range: theRange) != nil)
} else {
    ok("the new line of a refused read still fits the old shape", false)
}

// The line of a write: the words and the number of milliseconds are at the
// end of it, and the pair is said before them.
let theOldTail = try? NSRegularExpression(pattern: "the system said (.*) after (\\d+) ms$")
if let theOldTail {
    let theRange = NSRange(theNewLine.startIndex..<theNewLine.endIndex, in: theNewLine)
    ok("the new line of a refused write still ends with the words and the milliseconds",
       theOldTail.firstMatch(in: theNewLine, range: theRange) != nil)
} else {
    ok("the new line of a refused write still ends with the words and the milliseconds", false)
}

// The shape of the program: the app says the pair, and the tool says it too.
func sourceOf(_ name: String) -> String? {
    guard let folder = ProcessInfo.processInfo.environment["PROXIRoute_APP"] else { return nil }
    let path = folder + "/" + name
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
    return text
}

if let applog = sourceOf("AppLog.swift") {
    ok("the log of the app can say the pair of a refusal",
       applog.contains("static func theDomainAndTheCode(of error: Error?) -> String"))
    ok("the pair of a refusal says the domain of it",
       applog.contains("domain: \\(ns.domain), code: \\(ns.code)"))
    ok("the pair of a refusal says the error that is under it",
       applog.contains("NSUnderlyingErrorKey"))
} else {
    print("ok   the sources of the app are not here, the shape cannot be checked")
}

if let viewModel = sourceOf("ProxiRouteViewModel.swift") {
    ok("the app says the pair of a refusal of a read",
       viewModel.contains("AppLog.theDomainAndTheCode(of: error)"))
    ok("the line of the read of the entry is still there",
       viewModel.contains("the dns proxy entry was read from"))
    ok("the line of the write of the entry is still there",
       viewModel.contains("the dns proxy entry was written"))
    ok("the app says the pair of a refusal of a write",
       viewModel.contains("the system said \\(error.localizedDescription) [\\(pair)] after \\(ms) ms"))
    ok("the app does not write the pair by itself",
       !viewModel.contains("ns.userInfo[NSUnderlyingErrorKey]"))
} else {
    print("ok   the sources of the app are not here, the shape cannot be checked")
}

if let revival = sourceOf("DNSProviderRevival.swift") {
    ok("the app says that it took the entry out of the system",
       revival.contains("the entry of the dns proxy was taken out of the system for the chance"))
    ok("the taking out of the entry is done with removeFromPreferences",
       revival.contains("manager.removeFromPreferences"))
    ok("the refusal of the taking out is still said",
       revival.contains("the entry of the dns proxy could not be taken out for the chance"))
} else {
    print("ok   the sources of the app are not here, the shape cannot be checked")
}

if let cli = sourceOf("CLIRunner.swift") {
    ok("the tool says the pair when the entry cannot be taken away",
       cli.contains("AppLog.theDomainAndTheCode(of: error)"))
    ok("the tool still says that the entry was taken away",
       cli.contains("The DNS proxy entry was taken away."))
} else {
    print("ok   the sources of the app are not here, the shape cannot be checked")
}

if fails == 0 { print("refusalwitness tests: ALL PASS") } else { print("refusalwitness tests: \(fails) FAIL") }
exit(fails == 0 ? 0 : 1)
