// The road of the resolvers that speak tls, and the waking of the machine.
//
// A machine that was asleep was woken up on the twenty second of November
// 2026, and the names of the machine were not answered for eleven minutes.
// The machine had no network, and the only way out was to switch the dns of
// the app off by hand.
//
// The road of the resolvers that speak tls was found closed at the moment of
// the waking, when the network of the machine was not there yet. Every
// question that came after that pushed the moment of the end of that window
// further, because the window was set again by every failure - and a waking
// machine asks for names all the time. So the road was never asked again.
//
// The app did not have the fault, and it uses the same code: the app only
// asks when a client asks, and there is no stream of questions to keep the
// window open. That is what told the two apart.
//
// This file says:
//   - the window of a road that is closed is not pushed further by the
//     failures that come while it is closed
//   - a road is asked again when the window is over, even while the
//     questions keep coming
//   - the road is asked again at once when the network of the machine changes
//   - the waking of the machine throws the state of the old network away
//   - the app asks the dns proxy whether it answers again and again
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// ------------------------------------------------- the window of the road

var book = DNSRoadBook()
t("the road is open before anything happened", !book.isClosed(now: 100))
book.noteClosed(now: 100)
t("the road is closed after a failure", book.isClosed(now: 100))
t("the road is closed right up to the end of the window", book.isClosed(now: 100 + DNSRoadBook.closedMemory - 0.01))
t("the road is open when the window is over", !book.isClosed(now: 100 + DNSRoadBook.closedMemory))

// a failure that comes while the road is already closed
book.noteClosed(now: 100 + 1)
t("a failure while the road is closed does not push the window further",
  !book.isClosed(now: 100 + DNSRoadBook.closedMemory))

// the questions keep coming
//
// The order is the order of the program: the question asks the road when it
// is not believed to be closed, and the failure of the road is written down
// every time - whether the road was asked or not. That second half is the
// fault: a question that did not ask the road wrote the window further, and
// a machine that keeps asking kept the road closed for ever.
var busy = DNSRoadBook()
busy.noteClosed(now: 1000)
var asked = 0
for second in 1...60 {
    let now = 1000 + Double(second)
    if !busy.isClosed(now: now) { asked += 1 }
    busy.noteClosed(now: now)
}
t("the road is asked again while the questions keep coming", asked > 0)
t("the road is asked again once in every \(Int(DNSRoadBook.closedMemory)) seconds of questions",
  asked >= 60 / Int(DNSRoadBook.closedMemory) - 1)

// the road answers
var answered = DNSRoadBook()
answered.noteClosed(now: 2000)
t("the road was closed", answered.isClosed(now: 2000))
answered.noteOpen(now: 2001)
t("the road is open after an answer", !answered.isClosed(now: 2001))
t("the time of the road being closed is counted", answered.secondsClosed(now: 2001) > 0)
t("the time of the road being closed is the time it was closed",
  abs(answered.secondsClosed(now: 2001) - 1) < 0.001)

// the network changes
var changed = DNSRoadBook()
changed.noteClosed(now: 3000)
t("the road was closed before the network changed", changed.isClosed(now: 3000))
changed.forget()
t("the road is asked again at once when the network changed", !changed.isClosed(now: 3000))

// ------------------------------------------------- the old rule, written out

// The rule of the program before the twenty second of November 2026, written
// out here, so that the test can prove that it would have caught it: the
// window was set again by every failure, and a machine that keeps asking
// kept the road closed for ever.
struct OldRoad {
    private(set) var closedUntil: TimeInterval = 0
    mutating func noteClosed(now: TimeInterval) { closedUntil = now + DNSRoadBook.closedMemory }
    func isClosed(now: TimeInterval) -> Bool { closedUntil > now }
}

var old = OldRoad()
old.noteClosed(now: 100)
old.noteClosed(now: 101)
t("the old rule would have kept the road closed past the end of the window", old.isClosed(now: 100 + DNSRoadBook.closedMemory))
var oldAsked = 0
var oldLoop = OldRoad()
oldLoop.noteClosed(now: 1000)
for second in 1...60 {
    let now = 1000 + Double(second)
    if !oldLoop.isClosed(now: now) { oldAsked += 1 }
    oldLoop.noteClosed(now: now)
}
t("the old rule would never have asked the road again", oldAsked == 0)

// ------------------------------------------------- the program itself

// The road of the program is the one that is used, and not only the book.
DNSOverTLS.noteRoadClosed(now: 5000)
t("the road of the program is closed after a failure", DNSOverTLS.roadIsClosed(now: 5000))
DNSOverTLS.noteRoadClosed(now: 5001)
t("the road of the program is asked again when the window is over",
  !DNSOverTLS.roadIsClosed(now: 5000 + DNSRoadBook.closedMemory))
DNSOverTLS.noteRoadOpen(now: 5002)
t("the road of the program is open after an answer", !DNSOverTLS.roadIsClosed(now: 5002))

DNSOverTLS.noteRoadClosed(now: 6000)
t("the road of the program was closed before the network changed", DNSOverTLS.roadIsClosed(now: 6000))
DNSOverTLS.forgetTheRoad()
t("the road of the program is asked again at once when the network changed",
  !DNSOverTLS.roadIsClosed(now: 6000))

// ------------------------------------------------- the shape of the program

let extensionDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_EXTENSION"] ?? "")
let appDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? "")
let sharedDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROXIRoute_SHARED"] ?? "")

func source(_ dir: URL, _ name: String) -> String {
    (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
}

// the body of a function, so that a body that is empty can be told apart
// from a body that says something
func body(after marker: String, in text: String) -> String {
    guard let range = text.range(of: marker) else { return "" }
    let rest = text[range.upperBound...]
    guard let open = rest.firstIndex(of: "{") else { return "" }
    var depth = 0
    var index = open
    while index < rest.endIndex {
        if rest[index] == "{" { depth += 1 }
        if rest[index] == "}" {
            depth -= 1
            if depth == 0 { return String(rest[open...index]) }
        }
        index = rest.index(after: index)
    }
    return ""
}

let dnsOverTLSSource = source(sharedDir, "DNSOverTLS.swift")
let roadBookSource = source(sharedDir, "DNSRoadBook.swift")
let oldNetworkSource = source(extensionDir, "OldNetwork.swift")
let appProxySource = source(extensionDir, "AppProxyProvider.swift")
let dnsProviderSource = source(extensionDir, "DNSProxyProvider.swift")
let watcherSource = source(extensionDir, "InterfaceWatcher.swift")
let viewModelSource = source(appDir, "ProxiRouteViewModel.swift")

t("the memory of the road is a value of its own", !roadBookSource.isEmpty)
t("the program asks the book of the road", dnsOverTLSSource.contains("road.noteClosed(now: now)"))
t("the program does not set the end of the window itself",
  !dnsOverTLSSource.contains("closedUntil = now +"))
t("the book of the road does not push the window further",
  roadBookSource.contains("guard closedUntil <= now else"))

t("the waking of the machine is not empty", !body(after: "override func wake()", in: appProxySource).isEmpty)
t("the waking of the machine throws the old network away",
  body(after: "override func wake()", in: appProxySource).contains("OldNetwork.forget()"))

t("the state of the old network is thrown away in a file of its own", !oldNetworkSource.isEmpty)
t("the old network takes the connections of the resolvers with it",
  oldNetworkSource.contains("DNSOverTLS.forgetTheRoad()"))
t("the old network takes the relays of the proxy servers with it",
  oldNetworkSource.contains("RemoteDNS.reset()"))
t("the old network takes the answers of the names with it",
  oldNetworkSource.contains("DNSCache.clear()"))

t("the dns proxy watches the network of the machine",
  dnsProviderSource.contains("InterfaceWatcher.shared.onChange"))
t("the watcher tells its listener that the network changed",
  watcherSource.contains("if changed { block?() }"))
t("the watcher is told who wants to know", watcherSource.contains("func onChange("))

t("the app asks the dns proxy again and again",
  !viewModelSource.contains("guard dnsProxyAnswers != true else { return }"))
t("the app does not write the entry of the dns proxy on every question",
  viewModelSource.contains("dnsRewriteInterval"))
t("the app throws the old network away when the network changes",
  viewModelSource.contains("DNSOverTLS.forgetTheRoad()"))

// The reading of the sources has to prove that it read the file it means.
//
// A check that says "this text is not in there" passes when the file was
// never read at all, and a test that passes for the wrong reason is worse
// than a test that fails. So each file that is read is proved to be the one
// that is read, by a line of it that only that file has.
t("the source that is read is the road of the program",
  dnsOverTLSSource.contains("enum DNSOverTLS"))
t("the source that is read is the book of the road",
  roadBookSource.contains("struct DNSRoadBook"))
t("the source that is read is the provider of the machine",
  appProxySource.contains("class AppProxyProvider"))
t("the source that is read is the dns proxy",
  dnsProviderSource.contains("class DNSProxyProvider"))
t("the source that is read is the watcher of the interfaces",
  watcherSource.contains("final class InterfaceWatcher"))
t("the source that is read is the old network",
  oldNetworkSource.contains("enum OldNetwork"))
t("the source that is read is the view model of the app",
  viewModelSource.contains("class ProxiRouteViewModel"))

// ------------------------------------------------- the generation of the road

// A provider that is started again begins a new generation of the road: the
// connections of the run that is over are thrown away, and the belief that
// the road is there is forgotten with them.
//
// What is checked here:
//
//   - a new generation is a number after the one before, and the road of the
//     program is dark after it
//   - the work of a generation that is over does not open the road of the
//     generation that is going on, and it does not close it either
//   - the hook of the road is quiet for the work of a generation that is
//     over
//   - the pool of the road holds no connection of a generation that is over,
//     and a connection that is given back late does not go into it
//
// What the pool does with a connection of an old generation when it is taken
// out is checked here with a connection that was never opened: a connection
// of the network cannot be made in a test, and that is said by the log on the
// machine (the criteria R3 and R4 of the report 30.99.37.37).

let first = DNSOverTLS.currentGeneration()
t("the generation of the road does not change when it is read",
  first == DNSOverTLS.currentGeneration())

DNSOverTLS.noteRoadOpen(now: 7000)
t("the road of the program is open after an answer", DNSOverTLS.theRoadIsOpen())

let second = DNSOverTLS.beginAGeneration()
t("a new generation is a number after the one before", second > first)
t("the road of the program is dark after a new generation", !DNSOverTLS.theRoadIsOpen())

// The work of a generation that is over does not open the road of the
// generation that is going on.
DNSOverTLS.noteRoadOpen(now: 7100, generation: first)
t("the answer of a generation that is over does not open the road",
  !DNSOverTLS.theRoadIsOpen())

// The answer of the generation that is going on does open it.
DNSOverTLS.noteRoadOpen(now: 7200, generation: second)
t("the answer of the generation that is going on opens the road",
  DNSOverTLS.theRoadIsOpen())

// The failure of a generation that is over does not close the road of the
// generation that is going on.
DNSOverTLS.noteRoadClosed(now: 7300, generation: first)
t("the failure of a generation that is over does not close the road",
  DNSOverTLS.theRoadIsOpen())

// The hook of the road is quiet for the work of a generation that is over.
var theHookSaid = 0
DNSOverTLS.setRoadStateHook { _ in theHookSaid += 1 }
DNSOverTLS.noteRoadOpen(now: 7400, generation: first)
t("the hook of the road is quiet for a generation that is over", theHookSaid == 0)
DNSOverTLS.noteRoadClosed(now: 7500, generation: first)
t("the hook of the road is quiet for a generation that is over, the second time",
  theHookSaid == 0)
DNSOverTLS.setRoadStateHook(nil)

// The pool of the road holds no connection of a generation that is over.
DNSOverTLS.putAConnectionIntoThePoolForTheTest(id: 41, generation: second)
t("a connection of the generation that is going on is in the pool",
  DNSOverTLS.thePoolForTheTest().contains { $0.id == 41 })

let third = DNSOverTLS.beginAGeneration()
t("a new generation is a number after the one before, the second time", third > second)
t("a new generation throws the connections of the old one away",
  DNSOverTLS.thePoolForTheTest().isEmpty)
// The connections that are thrown away are of no use any more: they are not
// somewhere else, they are dead.
t("a connection of the old one is of no use any more when a new generation begins",
  DNSOverTLS.isTheConnectionOfTheTestDeadForTheTest())

// A connection that is given back late does not go into the pool, and it is
// of no use any more: it is bound to a run of the provider that is over.
let lateIsDead = DNSOverTLS.giveBackAConnectionForTheTest(id: 42, generation: second)
t("a connection of a generation that is over does not go back into the pool",
  DNSOverTLS.thePoolForTheTest().isEmpty)
t("a connection of a generation that is over is of no use any more when it is given back",
  lateIsDead)

// A connection of a generation that is over is not taken out of the pool.
//
// The connection is put into the pool by the test, as if a task of the
// generation that is over had left it there: the gate of the taking has to
// turn it away.
DNSOverTLS.putAConnectionIntoThePoolForTheTest(id: 43, generation: second)
let takenOld = DNSOverTLS.takeAConnectionFromThePoolForTheTest(generation: third)
t("a connection of a generation that is over is not taken out of the pool",
  takenOld == nil)
t("the pool is empty after a connection of a generation that is over was turned away",
  DNSOverTLS.thePoolForTheTest().isEmpty)

// A connection of the generation that is going on is taken out of the pool.
DNSOverTLS.putAConnectionIntoThePoolForTheTest(id: 44, generation: third)
let takenNew = DNSOverTLS.takeAConnectionFromThePoolForTheTest(generation: third)
t("a connection of the generation that is going on is taken out of the pool",
  takenNew?.id == 44)

// The gates are in the program itself.
t("the pool does not take a connection of a generation that is over",
  dnsOverTLSSource.contains("candidate.generation != generation"))
t("the pool does not take back a connection of a generation that is over",
  dnsOverTLSSource.contains("kept.generation != generation"))

// The provider gives its generation to the probe that it starts, and the
// probe keeps it: the question of the probe is a question of the generation
// of the question that started it.
//
// These are the shapes of the program, and they are here because the
// behavior itself cannot be driven in a test: a connection of the network
// cannot be made in a test, and that is said by the log on the machine (the
// criteria R3 and R4 of the report 30.99.37.37).
//
// The source on one line, so that a shape can be looked for without caring
// how far the line is in.
func oneLine(_ text: String) -> String {
    text.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .joined(separator: " ")
}

// The text between two markers, so that the shape of one function can be
// looked for without the shape of the one next to it.
//
// The helper that is already there cannot be used for this: the check of the
// road takes the way of looking at the road as the value of one of its
// arguments, and that value has braces in it, so the helper takes it for the
// body of the function.
func between(_ text: String, _ from: String, and to: String) -> String {
    guard let a = text.range(of: from) else { return "" }
    guard let b = text.range(of: to, range: a.upperBound..<text.endIndex) else { return "" }
    return String(text[a.upperBound..<b.lowerBound])
}

// The lines of a source that are code, and not a comment.
//
// A shape that is looked for in the text of a file is found in the comments
// just the same, and a check that says "the program does this" must not be
// able to pass on a comment that says it. So the lines that are comments
// are put aside first, and the shapes are looked for in what is left.
//
// The boundary of this: the provider has no comment that stands between
// stars, and no string of its own with a comment mark in it, so a line that
// is not a comment is a line of code. That is true of the file that is
// read today; if that changes, this helper has to change with it.
func codeLines(_ text: String) -> [String] {
  text.components(separatedBy: .newlines)
    .map { $0.trimmingCharacters(in: .whitespaces) }
    .filter { !$0.isEmpty && !$0.hasPrefix("//") }
}

// The level of the log of the call that writes this line.
//
// The line is found by its message, and the level is taken from that one
// call: the call ends at the parenthesis that closes it, and the level
// that is looked for is the one that is written before that parenthesis.
//
// The bound matters. A search that goes on until it finds a level would
// find the level of another call of the same file when the level of this
// one is gone, and the check would say that the level is there when it is
// not there any more.
//
// The end of the message is the quote that closes the words of it, and the
// end of the call is the parenthesis after that quote. The two messages
// this is used for have no quote of their own inside them.
func levelOfTheCall(_ text: String, _ message: String) -> String {
  guard let a = text.range(of: message) else { return "" }
  let rest = text[a.upperBound...]
  guard let quote = rest.firstIndex(of: "\"") else { return "" }
  let after = rest[quote...]
  guard let close = after.firstIndex(of: ")") else { return "" }
  let call = after[after.startIndex..<close]
  guard let b = call.range(of: "level: ") else { return "" }
  var level = ""
  for ch in call[b.upperBound...] {
    if ch == " " || ch == "," || ch == ")" || ch == "\n" { break }
    level.append(ch)
  }
  return level
}

let theProvider = oneLine(dnsProviderSource)

// The same source, but as the lines of the code: the comments are put
// aside, and the empty lines are dropped, so that the order of the code is
// the order of what is left.
let theProviderCode = codeLines(dnsProviderSource)
let theQuestion = oneLine(between(dnsOverTLSSource,
                                  "static func ask(query: Data, endpoint: Endpoint, timeout: TimeInterval,",
                                  and: "private static func askOnNew("))
let theProbe = oneLine(between(dnsOverTLSSource,
                                "static func startRoadProbe(query: Data, endpoints: [Endpoint], session: UInt64? = nil,",
                                and: "static func startRoadProbe(query: Data,"))
let theChain = oneLine(between(dnsOverTLSSource,
                               "static func startRoadProbe(askingTheRoad: @escaping () -> Bool,",
                               and: "static func runTheProbeChain("))
let theSecondProbe = oneLine(between(dnsOverTLSSource,
                                     "asking: @escaping (Endpoint, TimeInterval) -> Data?,",
                                     and: "static func startRoadProbe(askingTheRoad: @escaping () -> Bool,"))
// The first form of the question: the one the app asks with, and the one the
// extension asks with. It is a slice of its own, because it takes the
// generation for itself, and that is a place of its own.
let theFirstQuestion = oneLine(between(dnsOverTLSSource,
                                       "untilAllGiveUp: Bool = false,",
                                       and: "askOne: @escaping (Endpoint, TimeInterval) -> Data?)"))

t("the question takes the generation it is given, or the one that is going on",
  theQuestion.contains("let theGeneration = generation ?? currentGeneration()"))
t("the question takes a connection of its own generation",
  theQuestion.contains("takeKept(endpoint, generation: theGeneration)"))
t("the probe takes the generation it is given, or the one that is going on",
  theProbe.contains("let theGeneration = generation ?? currentGeneration()"))
t("the question of the probe is a question of the generation of the probe",
  theProbe.contains("isProbe: true, generation: theGeneration"))
t("the probe gives its generation to the chain of the probe",
  theProbe.contains("session: session, generation: theGeneration)"))
t("the second form of the probe gives its generation to the chain of the probe",
  theSecondProbe.contains("session: session, generation: generation)"))
t("the chain of the probe says the generation of the probe",
  theChain.contains("noteRoadOpen(session: session, generation: theGeneration)")
  && theChain.contains("noteRoadClosed(session: session, generation: theGeneration)"))
t("the provider gives its generation to the probe it starts",
  theProvider.contains("DNSOverTLS.startRoadProbe(query: query, endpoints: endpoints, session: session, generation: generation)"))

// The chain of the probe takes the generation for itself. Without this one,
// the chain could take the generation that is going on and say the road of
// the new generation for a probe of the old one.
t("the chain of the probe takes the generation it is given, or the one that is going on",
  theChain.contains("let theGeneration = generation ?? currentGeneration()"))

// The first form of the question takes the generation for itself as well.
t("the first form of the question takes the generation it is given, or the one that is going on",
  theFirstQuestion.contains("let theGeneration = generation ?? currentGeneration()"))

// The provider begins a new generation when it starts. That is the whole of
// A9: the connections of the run that is over are thrown away, and the belief
// that the road is there is forgotten with them.
//
// The shape is looked for in the code and not in the text of the file: a
// comment that says the same thing does not do it. The line is compared
// as a whole, so a mark at the end of a line of code is not the line
// either: a changed writing of that line makes this red even when the
// program does the same thing.
t("the provider begins a new generation when it starts",
  theProviderCode.contains("let generation = DNSOverTLS.beginAGeneration()"))

// The provider says to the road which generation it is talking about, when
// it says that the road did not answer and when it says that it did.
t("the provider says the road is closed in its own generation",
  theProvider.contains("DNSOverTLS.noteRoadClosed(session: session, generation: generation)"))
t("the provider says the road is open in its own generation",
  theProvider.contains("DNSOverTLS.noteRoadOpen(session: session, generation: generation)"))

// The provider does two things when it starts: it begins a new generation,
// and it begins a new session. The order of the two is a part of what A9 is.
// The code is the only thing the tests can look at here, and what that order
// means for the work of the old generation is not settled by this: that
// window is not walked through yet.
//
// The two are looked for in the lines of the code and not in the text of the
// file: the order of the code is compared, and a comment that says one of
// them is not one of them. The lines are compared as wholes, so a mark at
// the end of a line of code does not stand in for the line.
let providerBeginsGeneration = theProviderCode.firstIndex(of: "let generation = DNSOverTLS.beginAGeneration()")
let providerBeginsSession = theProviderCode.firstIndex(of: "DNSRoadClock.shared.beginSession()")
t("the provider begins a new generation before it begins the session",
  providerBeginsGeneration != nil && providerBeginsSession != nil
  && providerBeginsGeneration! < providerBeginsSession!)

// The two lines the provider says when a connection comes into being and
// when an answer is verified. They are the material the criteria R3 and R4
// are read from: without them the next round of the reading has nothing to
// read.
t("the provider says which connection was made, and which answer was verified",
  dnsProviderSource.contains("DNS connection: made conn=\\(id) gen=\\(generation) endpoint=\\(endpoint)")
  && dnsProviderSource.contains("DNS answer: verified over tls gen=\\(arrival.generation) conn=\\(arrival.connection) probe=\\(arrival.probe ? 1 : 0)"))

// The two lines the provider says are written at the debug level.
//
// The level decides whether the line is written at all: a level that is
// higher fills the log of the machine with them, and a level that is lower
// keeps them out of it. The level that is looked for is the one of that
// call and not the level of another call of the same file.
//
// The line is found by its message, so a change of the words of the message
// makes these two red even when the level did not change: they are about
// the call that writes that line, and a line that says something else is
// not that line any more.
//
// The level that is looked for is the one of that one call: a level of
// another call of the same file does not stand in for it, and a call whose
// level is gone has no level.
t("the provider writes the line of the connection at the debug level",
  levelOfTheCall(dnsProviderSource, "DNS connection: made conn=") == ".debug")
t("the provider writes the line of the answer at the debug level",
  levelOfTheCall(dnsProviderSource, "DNS answer: verified over tls") == ".debug")

// The answer is said only when the answer was verified.
//
// An answer that was not checked against its question is not the answer of
// that question, and a line that says it was verified when it was not
// would make the material of the reading wrong. So the line that writes the
// answer has to be right inside the condition that says the answer was
// verified.
t("the provider says the answer only when the answer was verified",
  theProviderCode.joined(separator: " ").contains("if arrival.verified { ProviderDiagnostics.note(\"DNS answer: verified over tls"))

print(fails == 0 ? "  all the checks of the road passed" : "  \(fails) check(s) failed")
if fails > 0 { exit(1) }
