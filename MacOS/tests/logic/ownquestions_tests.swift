// OwnQuestions: the names the app asks the proxy about itself.
//
// The app measures its own dns proxy with names of its own, and the proxy
// must not write those names in its log. The shape of them is written down
// in one place, and this test holds both sides of it: the names the app
// makes are the names the proxy recognises, and every line of the extension
// that writes about a name has to give the name to the gate.
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// MARK: - the names themselves

// The name of a question about the road, and the name of a question about
// the proxy itself.
let road = OwnQuestions.roadName(epoch: 1767225600, serial: 34)
let probe = OwnQuestions.probeName(epoch: 1767225600, serial: 37)

t("the name of the road is the name of the road", road == "p1767225600-34.proxiroute.test")
t("the name of the probe is the name of the probe", probe == "alive?1767225600-37.probe.proxiroute")
t("the name of the road is ours", OwnQuestions.isOurs(road))
t("the name of the probe is ours", OwnQuestions.isOurs(probe))

// The name of the probe is a thing that is not a name: the "?" is what makes
// it one, and the proxy refuses a thing that is not a name at once.
t("the name of the probe is not a name", probe.contains("?"))
t("the name of the road is a name", !road.contains("?"))

// MARK: - the letters of the name

// The proxy reads the name of a question out of a packet, and a packet
// carries it in small letters. A name that is ours in big letters is ours.
t("the name of the road is ours in big letters", OwnQuestions.isOurs(road.uppercased()))
t("the name of the probe is ours in big letters", OwnQuestions.isOurs(probe.uppercased()))

// MARK: - the names that only look like ours

// A name that only looks like ours is not ours: the label in front of the
// domain has to be the label of ours, digit for digit.
t("a label with something after the number is not ours",
  !OwnQuestions.isOurs("p1767225600-34x.proxiroute.test"))
t("a label with another letter in front is not ours",
  !OwnQuestions.isOurs("q1767225600-34.proxiroute.test"))
t("a label without a number is not ours",
  !OwnQuestions.isOurs("p-34.proxiroute.test"))
t("a label with three numbers is not ours",
  !OwnQuestions.isOurs("p1767225600-34-1.proxiroute.test"))
t("a label with no dash is not ours",
  !OwnQuestions.isOurs("p176722560034.proxiroute.test"))
t("a name with ours at its end is not ours",
  !OwnQuestions.isOurs("x.p1767225600-34.proxiroute.test"))
t("a name under the domain of the probe with another label is not ours",
  !OwnQuestions.isOurs("hello.probe.proxiroute"))
t("a name under the domain of the road with another label is not ours",
  !OwnQuestions.isOurs("hello.proxiroute.test"))
t("the domain of the road alone is not ours", !OwnQuestions.isOurs("proxiroute.test"))
t("the domain of the probe alone is not ours", !OwnQuestions.isOurs("probe.proxiroute"))

// The names of the world and of the machine are not ours.
t("a name of the world is not ours", !OwnQuestions.isOurs("example.com"))
t("a name of the machine is not ours", !OwnQuestions.isOurs("api.dia.es"))
t("a name that is not a name is not ours", !OwnQuestions.isOurs("https://im.dingtalk.com"))
t("no name at all is not ours", !OwnQuestions.isOurs(nil))
t("the empty name is not ours", !OwnQuestions.isOurs(""))

// MARK: - the answer of a question of ours

// The name that is in the answer and the name that was asked are both looked
// at: the name that was asked is ours whatever the answer says.
t("the answer of a question of ours is ours",
  OwnQuestions.isOurs(answered: road, asked: nil))
t("the question of ours is ours whatever the answer says",
  OwnQuestions.isOurs(answered: "example.com", asked: probe))
t("the answer of a question of somebody else is not ours",
  !OwnQuestions.isOurs(answered: "example.com", asked: "example.org"))
t("no name at all on either side is not ours",
  !OwnQuestions.isOurs(answered: nil, asked: nil))

// MARK: - the gate in the extension

let extensionDir = ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? ""
let appDir = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
func source(_ name: String, in folder: String) -> String {
    guard let text = try? String(contentsOfFile: folder + "/" + name, encoding: .utf8) else { return "" }
    return text
}
let diagnosticsSource = source("ProviderDiagnostics.swift", in: extensionDir)
let providerSource = source("DNSProxyProvider.swift", in: extensionDir)
let remoteSource = source("RemoteDNS.swift", in: extensionDir)

t("the sources of the extension were found",
  !diagnosticsSource.isEmpty && !providerSource.isEmpty && !remoteSource.isEmpty)

// The gate is in the logger of the extension, and it is in front of the line
// that is written: a name of the app's own does not even take a place in the
// table of the keys of the lines that were said.
t("the logger of the extension knows the names of the app",
  diagnosticsSource.contains("OwnQuestions.isOurs(name)"))
t("the gate is in front of the writing of the line",
  diagnosticsSource.contains("guard !OwnQuestions.isOurs(name) else { return }"))

// MARK: - every line that writes about a name gives the name to the gate

// The calls of the logger, one by one.
//
// The call ends on the first line that ends with a closing bracket: the
// lines of a call that are not the last one end with a comma.
func calls(in source: String) -> [String] {
    var out: [String] = []
    var rest = Substring(source)
    while let start = rest.range(of: "ProviderDiagnostics.note(") {
        var call = ""
        for line in rest[start.lowerBound...].split(separator: "\n", omittingEmptySubsequences: false) {
            call += line + "\n"
            if line.hasSuffix(")") { break }
        }
        out.append(call)
        rest = rest[start.upperBound...]
    }
    return out
}

// A call that writes about a name has to say which name it is about.
func writesAboutAName(_ call: String) -> Bool {
    return call.contains("\\(name") || call.contains("\\(domain") || call.contains("\\(parsed.domain")
}

let providerCalls = calls(in: providerSource)
let remoteCalls = calls(in: remoteSource)
t("the calls of the logger were found", providerCalls.count > 10 && remoteCalls.count > 3)

let providerCallsAboutAName = providerCalls.filter(writesAboutAName)
let remoteCallsAboutAName = remoteCalls.filter(writesAboutAName)
// The road says two more lines about a name than it did: the queue of the
// relay has a width now, and it has two places where a question goes in, and
// a question that does not fit in is not asked at all - the line that says so
// is about the name of the question.
//
// And two more since then: the road says how long a pair was in the air, and
// how long the name waited for its answer. Both of them are about the name of
// the question, and both of them give the name to the gate.
//
// And two more again: the road over tcp says the same two things about the
// pairs it asks, and about the name that one of them answered.
t("the calls that write about a name were found",
  providerCallsAboutAName.count >= 15 && remoteCallsAboutAName.count == 11)

let providerCallsWithoutTheGate = providerCallsAboutAName.filter { !$0.contains("about:") }
let remoteCallsWithoutTheGate = remoteCallsAboutAName.filter { !$0.contains("about:") }
t("every line of the provider that writes about a name gives the name to the gate",
  providerCallsWithoutTheGate.isEmpty)
t("every line of the road that writes about a name gives the name to the gate",
  remoteCallsWithoutTheGate.isEmpty)

// MARK: - the book of the names and the log

// The line of the answer is written before the name is counted, and the two
// are behind the same question: a name of ours is not counted, and a name
// that is counted is a name the program really got.
let theAnswerLine = providerSource.range(of: "DNS answer from the proxy: \\(domain)")
let theCounting = providerSource.range(of: "DNSTCPBook.shared.noteName")
t("the line of the answer is written before the name is counted",
  theAnswerLine != nil && theCounting != nil && theAnswerLine!.lowerBound < theCounting!.lowerBound)
t("the counting of the names is behind the question of the names",
  providerSource.contains("!OwnQuestions.isOurs(answered: domain, asked: name)"))

// The line of the answer is about the name that is in the answer, and the
// count is about the question: a question of ours that comes back with the
// name of somebody else gives a line about that name, and it is not counted
// as a name the program got. The two look at different names on purpose.
t("the line of the answer is about the name that is in the answer",
  providerSource.contains("about: domain"))
t("the answer of a question of ours is not a name the program got",
  OwnQuestions.isOurs(answered: "example.com", asked: road))
t("the name in the answer of a question of ours is a name of the world",
  !OwnQuestions.isOurs("example.com"))

// The names of the app are not counted in the book of the names either, and
// they do not become the last name of the status.
func section(_ source: String, from start: String, to end: String) -> String {
    guard let a = source.range(of: start), let b = source.range(of: end, range: a.upperBound..<source.endIndex)
    else { return "" }
    return String(source[a.lowerBound..<b.lowerBound])
}
let countAnswer = section(providerSource, from: "func countAnswer", to: "func snapshot")
t("the names of the app are not counted in the book of the names",
  countAnswer.contains("OwnQuestions.isOurs(name)"))
t("the answers of the app are still counted",
  countAnswer.contains("answers += 1"))

// The status of the provider shows the last name that the log knows, and the
// name of the app is not in the log.
t("the status shows the last name of the book",
  providerSource.contains("lastName: snapshot.lastName"))

// The app and the proxy must not disagree about the shape of the names.
let probeSource = source("DNSProxyProbe.swift", in: appDir)
t("the app makes its names with the same shape",
  probeSource.contains("OwnQuestions.probeName(epoch:") && probeSource.contains("OwnQuestions.roadName(epoch:"))

print(fails == 0 ? "own questions tests: ALL PASS" : "own questions tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
