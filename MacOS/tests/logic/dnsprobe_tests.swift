// DNSProxyProbe: asking whether the dns proxy of this app is really
// answering the dns of this machine.
//
// The system decides when the dns proxy is called. After a new version of the
// extension is put in place it has been seen to keep the configuration and
// never call the provider at all: the entry is there, the provider is
// installed, and nobody told it to begin. The queries of the machine then go
// past it, the names of the network are not known, and no window says
// anything about it.
//
// The app asks the proxy itself, because the shared container cannot be used
// to ask: the extension runs as root and keeps its container in the home of
// root, and the app keeps its own in the home of the person.
//
// Compiled as main.swift by run.sh.

import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// A dns answer, built by hand.
struct Answer {
    var id: (UInt8, UInt8) = (0x12, 0x34)
    var flags: (UInt8, UInt8) = (0x81, 0x83)
    var counts: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0)

    func data() -> [UInt8] {
        var bytes: [UInt8] = []
        bytes += [id.0, id.1]
        bytes += [flags.0, flags.1]
        bytes += [0x00, 0x01]                                   // one question
        bytes += [counts.0, counts.1]                           // no answer
        bytes += [counts.2, counts.3]                           // no authority
        bytes += [counts.4, counts.5]                           // nothing else
        bytes += [0x03, 0x61, 0x6C, 0x69, 0x76, 0x65, 0x00]     // the question
        bytes += [0x00, 0x01, 0x00, 0x01]
        return bytes
    }
}

// The answer this dns proxy makes when it refuses a name that is not a name:
// the code says the name does not exist, and there is not one record in it.
t("the answer of the proxy is recognised", DNSProxyProbe.isOurAnswer(Answer().data()))
t("the answer of the proxy is recognised with a question and nothing else",
  DNSProxyProbe.isOurAnswer(Answer(flags: (0x81, 0x83)).data()))

// The resolver of the machine answers with FORMERR: the code is 1.
t("a format error is not the answer of the proxy",
  !DNSProxyProbe.isOurAnswer(Answer(flags: (0x81, 0xA1)).data()))

// The resolver of the machine answers "no such name" and puts the record of
// the zone that says so in the authority part.
t("a refusal with a record in it is not the answer of the proxy",
  !DNSProxyProbe.isOurAnswer(Answer(counts: (0x00, 0x00, 0x00, 0x01, 0x00, 0x00)).data()))
t("a refusal with an answer in it is not the answer of the proxy",
  !DNSProxyProbe.isOurAnswer(Answer(counts: (0x00, 0x01, 0x00, 0x00, 0x00, 0x00)).data()))
t("a refusal with something else in it is not the answer of the proxy",
  !DNSProxyProbe.isOurAnswer(Answer(counts: (0x00, 0x00, 0x00, 0x00, 0x00, 0x01)).data()))

// A query is not an answer.
t("a query is not the answer of the proxy", !DNSProxyProbe.isOurAnswer(Answer(flags: (0x01, 0x00)).data()))

// Too short to tell anything from it.
t("a short answer is not the answer of the proxy", !DNSProxyProbe.isOurAnswer([0x81, 0x83, 0x00]))
t("nothing is not the answer of the proxy", !DNSProxyProbe.isOurAnswer([]))

// The name that is asked about is not a name, so that no resolver goes and
// asks anybody about it.
t("the name of the probe is not a name", DNSProxyProbe.probeName().contains("?"))

// The name of the probe is a new one every time.
//
// The resolver of the machine keeps the answers it has, and a name that is
// asked again is answered from that memory: the road is not asked at all,
// and the answer says nothing about the road. It was measured on this
// machine on the twenty fifth of November 2026 that the name that was asked
// before this round was the same for days - "alive?probe.proxiroute".
t("the name of the probe is a new one every time",
  DNSProxyProbe.probeName() != DNSProxyProbe.probeName())
t("the name of the probe is not the fixed name of the round before",
  DNSProxyProbe.probeName() != "alive?probe.proxiroute")
t("the name of the probe is under the name of this app",
  DNSProxyProbe.probeName().hasSuffix(".probe.proxiroute"))

// The app has to ask.
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let viewModelSource = (try? String(contentsOf: appDir.appendingPathComponent("ProxiRouteViewModel.swift"),
                                    encoding: .utf8)) ?? ""
t("the source of the app is there", !viewModelSource.isEmpty)

// A line that calls it, and not a line that talks about it: the name of the
// function is in the source either way, and a line that is commented out
// still carries it.
func callsIt(_ source: String, _ call: String) -> Bool {
    for line in source.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        if trimmed.contains(call) { return true }
    }
    return false
}
t("the app asks the proxy whether it answers", callsIt(viewModelSource, "DNSProxyProbe.isAnswering()"))
t("the app writes the configuration again when the proxy does not answer",
  callsIt(viewModelSource, "self.addLog(\"INFO\", L10n.t(\"The DNS proxy was not called by the system."))
// The app has to ask again and again.
//
// The question used to be asked only until the first yes: a proxy that had
// answered once was left alone afterwards. That had a hole in it - the system
// can keep the entry and stop calling the provider at any time, and it was
// seen after a new version of the extension was put in place - and then
// nothing says anything about it any more.
//
// The question is asked again and again now, and the entry of the dns proxy
// is not written again on every question: it is written again at most once a
// minute, so that a system that refuses the configuration for a while has
// the chance to accept it.
t("the app asks the proxy again and again",
  !callsIt(viewModelSource, "guard dnsProxyAnswers != true else { return }"))
t("the app does not write the entry of the dns proxy on every question",
  callsIt(viewModelSource, "dnsRewriteInterval"))

if fails == 0 {
    print("dns proxy probe tests: ALL PASS")
} else {
    print("dns proxy probe tests:", fails, "FAILED")
    exit(1)
}
