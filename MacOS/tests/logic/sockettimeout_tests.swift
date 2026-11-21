// The time a socket waits.
//
// The kernel reads a timeout of zero as "wait for ever". A time that is less
// than a second must therefore not be rounded down to nothing: the read
// waits for ever, and the one who asked for a second waits for ever with it.
//
// It was paid for twice on this machine: once in the extension, where a
// question that waited for a read never came back and the pool of the threads
// ran out, and once in the app, where the way out of the dns of the app was
// given a second and a bit and the socket waited for ever instead.
//
// These are the tests of that rule:
//   - the time of a wait is the time that was asked for
//   - a socket that was told to wait half a second really gives up
//   - and no place of the program builds a time of a wait on its own

import Foundation
import Darwin

var fails = 0
// Every check that was made is said out loud, in the same shape as the other
// tests of the list.
//
// The other tests print a line for each thing they checked, and this one
// printed nothing when it passed. The book of the tests counts those lines,
// so this test was counted as zero checks: a day when it would check nothing
// at all, the book would still say zero and nothing would be said. The hole
// was in the way this test told the truth, not in the book.
func t(_ name: String, _ got: Bool, _ expected: Bool) {
    if got != expected {
        fails += 1
        print("  FAIL \(name)")
    } else {
        print("  ok   \(name)")
    }
}
func ok(_ name: String, _ condition: Bool) {
    if !condition {
        fails += 1
        print("  FAIL \(name)")
    } else {
        print("  ok   \(name)")
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("socket timeout tests:")

// ---------------------------------------------------------------- the rule

// A wait of eight tenths of a second is eight tenths of a second.
let half = SocketTimeout.timeValue(0.5)
t("a wait of half a second keeps its fraction", half.tv_sec == 0 && half.tv_usec == 500_000, true)

// A wait of nothing is still a wait, and the smallest one that is.
let none = SocketTimeout.timeValue(0)
ok("a wait of nothing is a wait and not a wait for ever",
   none.tv_sec == 0 && none.tv_usec == 1000)
ok("a wait of nothing is not a wait for ever", !SocketTimeout.isForEver(none))

// A wait that is more than a second keeps both of its parts.
let twoAndHalf = SocketTimeout.timeValue(2.5)
t("a wait of two and a half seconds keeps its parts",
  twoAndHalf.tv_sec == 2 && twoAndHalf.tv_usec == 500_000, true)

// A wait of whole seconds is whole seconds.
let thirty = SocketTimeout.timeValue(30)
t("a wait of thirty seconds is thirty seconds",
  thirty.tv_sec == 30 && thirty.tv_usec == 0, true)

// A wait of a thousandth of a second is not rounded down to nothing.
let thousandth = SocketTimeout.timeValue(0.001)
ok("a wait of a thousandth of a second is a wait",
   thousandth.tv_sec == 0 && thousandth.tv_usec == 1000)

// A wait that is negative is a wait of nothing, and not a wait for ever.
let negative = SocketTimeout.timeValue(-5)
ok("a negative wait is the smallest wait there is",
   negative.tv_sec == 0 && negative.tv_usec == 1000)
ok("a negative wait is not a wait for ever", !SocketTimeout.isForEver(negative))

// Not one of the times is a wait for ever.
for value in [half, none, twoAndHalf, thirty, thousandth, negative] {
    ok("no time of a wait is a wait for ever", !SocketTimeout.isForEver(value))
}

// ---------------------------------------------------------------- the polls

// A poll counts in milliseconds, and it reads a timeout of zero as a wait for
// ever as well. So the same trap is there, in a different unit.
t("a wait of half a second is five hundred milliseconds",
  SocketTimeout.milliseconds(0.5) == 500, true)
t("a wait of two and a half seconds keeps its milliseconds",
  SocketTimeout.milliseconds(2.5) == 2500, true)
t("a wait of fifteen seconds is fifteen thousand milliseconds",
  SocketTimeout.milliseconds(15) == 15000, true)
t("a wait of nothing is a millisecond and not a wait for ever",
  SocketTimeout.milliseconds(0) == 1, true)
t("a wait of less than a millisecond is a millisecond",
  SocketTimeout.milliseconds(0.0005) == 1, true)
t("a negative wait is a millisecond",
  SocketTimeout.milliseconds(-5) == 1, true)
ok("no wait of a poll is a wait for ever",
   [0.5, 2.5, 15, 0, 0.0005, -5].allSatisfy { SocketTimeout.milliseconds($0) > 0 })

// ---------------------------------------------------------------- the socket

// A socket that was told to wait half a second says so when it is asked.
func timeoutOf(_ fd: Int32, option: Int32) -> timeval {
    var value = timeval()
    var length = socklen_t(MemoryLayout<timeval>.size)
    _ = getsockopt(fd, SOL_SOCKET, option, &value, &length)
    return value
}

// A socket that waits for a datagram that never comes.
func udpSocketWaiting(_ seconds: TimeInterval) -> (fd: Int32, value: timeval)? {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    guard fd >= 0 else { return nil }
    var local = sockaddr_in()
    local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    local.sin_family = sa_family_t(AF_INET)
    local.sin_port = 0
    local.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bound = withUnsafePointer(to: &local) { pointer -> Bool in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            bind(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
        }
    }
    guard bound else { Darwin.close(fd); return nil }

    var value = SocketTimeout.timeValue(seconds)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    return (fd, value)
}

if let (fd, _) = udpSocketWaiting(0.5) {
    let read = timeoutOf(fd, option: SO_RCVTIMEO)
    ok("the socket was told to wait half a second, and not for ever",
       read.tv_sec == 0 && read.tv_usec == 500_000)
    Darwin.close(fd)
} else {
    ok("the socket could be made", false)
}

// And the socket really gives up: the read of a datagram that never comes
// comes back, and it comes back in about half a second.
//
// The read is on a thread of its own, because a socket that waits for ever
// would take the whole test with it. The wait of the test is the limit: a
// read that is still going after three seconds is a read that waits for ever.
final class ReadResult {
    private let lock = NSLock()
    private var done = false
    private var number: Int = 0
    private var failure: Int32 = 0
    private var elapsed: TimeInterval = 0

    func finish(number: Int, failure: Int32, elapsed: TimeInterval) {
        lock.lock()
        self.number = number
        self.failure = failure
        self.elapsed = elapsed
        done = true
        lock.unlock()
    }

    var isDone: Bool {
        lock.lock()
        defer { lock.unlock() }
        return done
    }

    var read: (number: Int, failure: Int32, elapsed: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        return (number, failure, elapsed)
    }
}

if let (fd, _) = udpSocketWaiting(0.5) {
    let result = ReadResult()
    let worker = Thread {
        var byte: UInt8 = 0
        let start = Date()
        let n = Darwin.read(fd, &byte, 1)
        let failure = Int32(errno)
        result.finish(number: n, failure: failure, elapsed: Date().timeIntervalSince(start))
    }
    worker.start()

    let limit = Date().addingTimeInterval(3)
    while !result.isDone && Date() < limit {
        Thread.sleep(forTimeInterval: 0.02)
    }
    if result.isDone {
        let read = result.read
        ok("the read of a datagram that never comes gives up",
           read.number < 0 && (read.failure == EAGAIN || read.failure == EWOULDBLOCK))
        ok("the read gives up in about half a second and not for ever (it waited \(read.elapsed) s)",
           read.elapsed < 2.0)
    } else {
        ok("the read of a datagram that never comes comes back at all", false)
    }
    Darwin.close(fd)
} else {
    ok("the socket could be made", false)
}

// And a poll waits the time it was told to wait.
//
// A wait that is thrown away comes back at once, and a wait that is negative
// never comes back at all: a poll of minus one millisecond was still waiting
// after five seconds on this machine. Both are checked here.
if let (fd, _) = udpSocketWaiting(0.5) {
    func pollOnce(_ timeout: Int32) -> ReadResult {
        let result = ReadResult()
        let worker = Thread {
            var list = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let start = Date()
            let ready = poll(&list, 1, timeout)
            let failure = Int32(errno)
            result.finish(number: Int(ready), failure: failure, elapsed: Date().timeIntervalSince(start))
        }
        worker.start()
        let limit = Date().addingTimeInterval(3)
        while !result.isDone && Date() < limit {
            Thread.sleep(forTimeInterval: 0.02)
        }
        return result
    }

    let waited = pollOnce(SocketTimeout.milliseconds(0.1))
    if waited.isDone {
        let read = waited.read
        ok("the poll gives up and does not wait for ever (it waited \(read.elapsed) s)",
           read.number == 0 && read.elapsed < 2.0)
        ok("the poll waits the time it was told to wait (it waited \(read.elapsed) s)",
           read.elapsed >= 0.05)
    } else {
        ok("the poll of a socket that never says anything comes back at all", false)
    }

    // A wait that is negative would wait for ever. The rule does not let one
    // through, and the poll of it comes back.
    let negative = pollOnce(SocketTimeout.milliseconds(-1.5))
    if negative.isDone {
        let read = negative.read
        ok("the poll of a negative wait comes back and does not wait for ever (it waited \(read.elapsed) s)",
           read.number == 0 && read.elapsed < 2.0)
    } else {
        ok("the poll of a negative wait comes back at all", false)
    }
    Darwin.close(fd)
} else {
    ok("the socket could be made", false)
}

// No place of the program builds a time of a wait on its own.
//
// The time of a wait goes through SocketTimeout, or it is a whole number of
// seconds that is written down as it is. A time that is built out of a
// variable is a time that can be rounded down to nothing, and a time of
// nothing is a wait for ever.
//
// The places that are looked at are the ones the runner names.
//
// The runner names them with variables that begin with PROXIRoute_, and every
// one of them that is a folder of source is looked at. There is no list here
// to keep up to date: a folder of source is looked at the moment the runner
// names it, and one that is named and not looked at cannot happen.
//
// What is written down here is not a list of the places but the things that
// have to be there: the rule, the extension, the app and the helper. Those
// have to be looked at, and if one of them is ever left out of the runner,
// this says so.
//
// The c of the helper is looked at too. It was not before, and a place that
// is not looked at is a place that nobody looks at.
let knownKinds = ["swift", "c", "h"]
// The kinds of file that are code and that the scan does not know yet.
let kindsThatAreCode = ["m", "mm", "cpp", "cc", "cxx"]

var dirs: [URL] = []
var sources: [URL] = []
var kindsNotKnown: [String] = []
for (key, value) in ProcessInfo.processInfo.environment
    .filter({ $0.key.hasPrefix("PROXIRoute_") })
    .sorted(by: { $0.key < $1.key }) {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: value, isDirectory: &isDirectory),
          isDirectory.boolValue else { continue }
    guard let items = try? FileManager.default.contentsOfDirectory(atPath: value) else { continue }
    let code = items.filter { knownKinds.contains(($0 as NSString).pathExtension) }
    // a folder that holds no source is not a folder of source
    guard !code.isEmpty else { continue }
    for item in items {
        guard kindsThatAreCode.contains((item as NSString).pathExtension) else { continue }
        kindsNotKnown.append("\(key)/\(item)")
    }
    let url = URL(fileURLWithPath: value)
    dirs.append(url)
    sources.append(contentsOf: code.map { url.appendingPathComponent($0) })
}

ok("the sources of the program are there", sources.count > 100)
ok("the folders of source that the runner names are the folders that are looked at",
   !dirs.isEmpty)
ok("no folder of source holds a kind of file that the scan does not know"
   + (kindsNotKnown.isEmpty ? "" : ": " + kindsNotKnown.joined(separator: " | ")),
   kindsNotKnown.isEmpty)
ok("the rule is in the places that are looked at",
   sources.contains { $0.lastPathComponent == "SocketTimeout.swift" })
ok("the extension is in the places that are looked at",
   sources.contains { $0.lastPathComponent == "AppProxyProvider.swift" })
ok("the app is in the places that are looked at",
   sources.contains { $0.lastPathComponent == "LocalProxySocket.swift" })
ok("the helper is in the places that are looked at",
   sources.contains { $0.lastPathComponent == "GatewayHelper.swift" })
ok("the c of the helper is in the places that are looked at",
   sources.contains { $0.lastPathComponent == "pfnatlook.c" })

// The places where the timeout of a socket is cleared on purpose.
//
// The place is the file and the function, and the number of the zero inside
// that function. A line number would drift with every change of the file,
// and a file on its own is not a place: a file may hold more than one
// function, and more than one zero. The number is there for the same reason:
// a function may hold more than one zero, and then the number tells which
// one is which.
let clearedOnPurpose = [
    "GatewayDataPlane.swift:readDNSMessage#1",   // the defer that puts the timeout back
    "GatewayDataPlane.swift:peek#1",              // the defer that puts the timeout back
    "LocalProxySocket.swift:clearTimeout#1",
]
let marker = "cleared on purpose"

// The number of the zeros that were found in a place.
var zerosInPlace: [String: Int] = [:]

// The text of a place: the file, the function, and the number of the zero.
func place(_ file: URL, _ function: String, _ number: Int) -> String {
    return "\(file.lastPathComponent):\(function)#\(number)"
}

// The function that a line is in.
func swiftFunction(ofLine number: Int, in lines: [Substring]) -> String {
    var index = number - 1
    while index >= 0 {
        let line = lines[index].trimmingCharacters(in: .whitespaces)
        if let open = line.range(of: "func ") {
            let name = line[open.upperBound...].prefix(while: { $0.isLetter || $0.isNumber || $0 == "_" })
            if !name.isEmpty { return String(name) }
        }
        index -= 1
    }
    return "?"
}

// The function that a line is in, in c.
func cFunction(ofLine number: Int, in lines: [Substring]) -> String {
    var index = number - 1
    while index >= 0 {
        let line = lines[index].trimmingCharacters(in: .whitespaces)
        if line.hasSuffix("{"), line.contains("("),
           !line.hasPrefix("if"), !line.hasPrefix("for"), !line.hasPrefix("while"),
           !line.hasPrefix("switch"), !line.hasPrefix("}") {
            if let open = line.range(of: "(") {
                let words = line[line.startIndex..<open.lowerBound]
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
                if let name = words.last { return String(name) }
            }
        }
        index -= 1
    }
    return "?"
}

var made: [String] = []
var cleared: [String] = []
for file in sources
    where file.pathExtension == "swift" && file.lastPathComponent != "SocketTimeout.swift" {
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    for (number, line) in lines.enumerated() {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("timeval(") else { continue }
        guard let open = trimmed.range(of: "timeval("),
              let close = trimmed.range(of: ")", range: open.upperBound..<trimmed.endIndex) else { continue }
        let inside = String(trimmed[open.upperBound..<close.lowerBound])
        guard let secondsRange = inside.range(of: "tv_sec:") else { continue }
        let after = String(inside[secondsRange.upperBound...])
        let seconds = after.split(separator: ",").first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        // the rule itself
        if trimmed.contains("SocketTimeout.timeValue") { continue }
        // a whole number of seconds that is written down
        guard seconds.allSatisfy({ $0.isNumber }) else {
            made.append("\(file.lastPathComponent):\(number + 1): \(trimmed)")
            continue
        }
        // a zero is a timeout that is cleared on purpose, and it has to say so
        if Int(seconds) == 0 {
            var around = trimmed
            for index in stride(from: number - 1, through: max(0, number - 4), by: -1) {
                around += "\n" + lines[index]
            }
            if around.contains(marker) {
                let function = swiftFunction(ofLine: number, in: lines)
                let key = "\(file.lastPathComponent):\(function)"
                let nth = (zerosInPlace[key] ?? 0) + 1
                zerosInPlace[key] = nth
                cleared.append(place(file, function, nth))
            } else {
                made.append("\(file.lastPathComponent):\(number + 1): \(trimmed)"
                            + " (and it does not say that it is cleared on purpose)")
            }
        }
    }
}

// And the same in c.
//
// In c the time of a socket is not built in one piece: it is a struct whose
// two parts are written down one after the other. So the scan looks at the
// place where the seconds of the time are written down.
for file in sources where file.pathExtension == "c" || file.pathExtension == "h" {
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    for (number, line) in lines.enumerated() {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // a comment is not code
        guard !trimmed.hasPrefix("//"), !trimmed.hasPrefix("*"), !trimmed.hasPrefix("/*") else { continue }
        guard trimmed.contains(".tv_sec"), trimmed.contains("=") else { continue }
        guard let equals = trimmed.range(of: "=") else { continue }
        // a comparison is not an assignment
        if equals.lowerBound > trimmed.startIndex {
            let before = trimmed[trimmed.startIndex..<equals.lowerBound]
            if let last = before.last, last == "=" || last == "!" || last == "<" || last == ">" {
                continue
            }
        }
        var value = String(trimmed[equals.upperBound...])
            .split(separator: "/", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        value = value.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: ";"))
        guard !value.isEmpty else { continue }
        // a zero is a timeout that is cleared on purpose, and it has to say so
        if Int(value) == 0 {
            var around = trimmed
            for index in stride(from: number - 1, through: max(0, number - 4), by: -1) {
                around += "\n" + lines[index]
            }
            if around.contains(marker) {
                let function = cFunction(ofLine: number, in: lines)
                let key = "\(file.lastPathComponent):\(function)"
                let nth = (zerosInPlace[key] ?? 0) + 1
                zerosInPlace[key] = nth
                cleared.append(place(file, function, nth))
            } else {
                made.append("\(file.lastPathComponent):\(number + 1): \(trimmed)"
                            + " (and it does not say that it is cleared on purpose)")
            }
            continue
        }
        // a whole number of seconds that is written down
        guard value.allSatisfy({ $0.isNumber }) else {
            made.append("\(file.lastPathComponent):\(number + 1): \(trimmed)")
            continue
        }
    }
}
ok("no place of the program builds a time of a wait on its own\(made.isEmpty ? "" : ": " + made.joined(separator: " | "))", made.isEmpty)
ok("the times of a wait that are cleared on purpose are the ones on the list"
   + (cleared.sorted() == clearedOnPurpose.sorted()
      ? "" : ": the program has \(cleared.sorted()) and the list says \(clearedOnPurpose.sorted())"),
   cleared.sorted() == clearedOnPurpose.sorted())

// And no place of the program builds the time of a poll on its own.
//
// A poll counts in milliseconds and reads a timeout of zero as a wait for
// ever, so the same trap is there. The time of a poll is either made by the
// rule, or it is a whole number of milliseconds that is written down as it
// is, or it is a variable whose every value comes from one of those two.
func pollTimeouts(of text: String) -> [String] {
    var found: [String] = []
    var from = text.startIndex
    while let call = text.range(of: "poll(", range: from ..< text.endIndex) {
        var depth = 1
        var index = call.upperBound
        var lastComma: String.Index? = nil
        var end = text.endIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
                if depth == 0 { end = index; break }
            } else if character == "," && depth == 1 {
                lastComma = index
            }
            index = text.index(after: index)
        }
        from = index < text.endIndex ? text.index(after: index) : text.endIndex
        guard let comma = lastComma else { continue }
        found.append(String(text[text.index(after: comma)..<end])
            .trimmingCharacters(in: .whitespaces))
    }
    return found
}

// Every value that a name is given in a file.
func values(of name: String, in text: String) -> [String] {
    var found: [String] = []
    for line in text.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let equals = trimmed.range(of: "=") else { continue }
        // a comparison is not an assignment
        if equals.lowerBound > trimmed.startIndex {
            let before = trimmed[trimmed.startIndex..<equals.lowerBound]
            if let last = before.last, last == "=" || last == "!" || last == "<" || last == ">" {
                continue
            }
        }
        let left = String(trimmed[trimmed.startIndex..<equals.lowerBound])
        let words = left.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
        guard words.contains(Substring(name)) else { continue }
        found.append(String(trimmed[equals.upperBound...]).trimmingCharacters(in: .whitespaces))
    }
    return found
}

var madePolls: [String] = []
for file in sources where file.lastPathComponent != "SocketTimeout.swift" {
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    for timeout in pollTimeouts(of: text) {
        // the rule itself
        if timeout.contains("SocketTimeout.milliseconds") { continue }
        // a whole number of milliseconds that is written down, and not a zero
        let trimmed = timeout.trimmingCharacters(in: .whitespaces)
        if trimmed.allSatisfy({ $0.isNumber }) {
            if Int(trimmed) ?? 0 > 0 { continue }
            madePolls.append("\(file.lastPathComponent): a poll that waits \(trimmed) milliseconds")
            continue
        }
        // a variable: every value it is given comes from the rule or from a
        // whole number of milliseconds
        guard timeout.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
            madePolls.append("\(file.lastPathComponent): a poll that waits \(trimmed)")
            continue
        }
        let given = values(of: timeout, in: text)
        let bad = given.filter { value in
            if value.contains("SocketTimeout.milliseconds") { return false }
            return !value.allSatisfy({ $0.isNumber }) || Int(value) ?? 0 <= 0
        }
        if !given.isEmpty && bad.isEmpty { continue }
        madePolls.append("\(file.lastPathComponent): a poll that waits \(trimmed)"
                         + (given.isEmpty ? " and it is never given a value"
                                          : " and it is given " + bad.joined(separator: " | ")))
    }
}
ok("no place of the program builds the time of a poll on its own\(madePolls.isEmpty ? "" : ": " + madePolls.joined(separator: " | "))", madePolls.isEmpty)

// And the old way of making a time of milliseconds is not used any more.
//
// The old way was to take the seconds on their own and to throw the fraction
// of a second away, and the fraction of a second is what kept the wait from
// being a wait of nothing.
//
// A cast is what tells it apart from a measurement: a measurement of how long
// something took is allowed to be multiplied by a thousand, a time that is
// waited is not.
let casts = ["Int(", "Int32(", "Int64(", "(int)", "(int32_t)", "(int64_t)", "(uint32_t)"]
var oldWays: [String] = []
for file in sources where file.lastPathComponent != "SocketTimeout.swift" {
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    for (number, line) in text.split(separator: "\n").enumerated() {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("* 1000") || trimmed.contains("* 1_000") else { continue }
        guard casts.contains(where: { trimmed.contains($0) }) else { continue }
        oldWays.append("\(file.lastPathComponent):\(number + 1): \(trimmed)")
    }
}
ok("no place of the program makes a time of milliseconds by itself\(oldWays.isEmpty ? "" : ": " + oldWays.joined(separator: " | "))", oldWays.isEmpty)

// The other ways of waiting.
//
// There are three shapes of a wait:
//
//   - a wait that is given a number: usleep, sleep, Thread.sleep and
//     Task.sleep. The number has to be more than zero: a wait of nothing is
//     a spin, and a number that is made out of a variable can be rounded
//     down to nothing.
//   - a wait that is given a timespec: nanosleep and
//     pthread_cond_timedwait. The two parts of the timespec must not both
//     be zero.
//   - a wait that is given nothing at all: pthread_cond_wait, sem_wait and
//     a semaphore that is waited for without a limit. Those wait for ever,
//     and a wait for ever has to say so on purpose.
//
// A definition is not a call: `override func sleep(completionHandler:)` is a
// method of the program, and it waits for nothing.
let forEverMarker = "for ever on purpose"
var otherWaits: [String] = []
// How many waits of the shape "given a number" were seen.
var allNumberWaits = 0

// Whether the note that says that a wait is for ever is above the place.
//
// The note has to be close: it is looked for in the two hundred characters
// above the wait. A note that is far away is a note about something else.
func hasForEverMarker(before position: Int, in text: String) -> Bool {
    let before = (text as NSString).substring(with: NSRange(location: max(0, position - 200),
                                                              length: min(200, position)))
    return before.contains(forEverMarker)
}

// Whether a place in the text is a call and not a definition.
//
// A definition of a method has the word "func" in front of the name, and a
// call does not.
//
// The rule used to be "a letter in front of it means it is the name of
// something", and that rule was wrong. `try await Task.sleep(nanoseconds: …)`
// has the letter "t" in front of it, the last letter of the word "await", and
// it is a call: the two waits of the tasks of swift were not looked at at
// all because of it, and that was found in the round 65 by a check that
// broke one of them on purpose.
func isCall(_ text: String, at location: Int) -> Bool {
    let characters = Array(text)
    var index = location - 1
    // the spaces in front of it
    while index >= 0 {
        let character = characters[index]
        if character == " " || character == "\t" || character == "\n" { index -= 1; continue }
        break
    }
    // the word in front of the place
    var word = ""
    while index >= 0 {
        let character = characters[index]
        if character.isLetter || character.isNumber || character == "_" {
            word = String(character) + word
            index -= 1
            continue
        }
        break
    }
    // a definition says "func" in front of the name
    return word != "func"
}

// Whether the line a place is in is a comment.
//
// A wait that is only written down is not a wait. The scan of the times of
// the sockets already skips the lines that are comments, and this one has to
// do the same, or a line that says `// nanosleep(&ts, NULL)` would be taken
// for a wait that never ends.
func isCommentLine(_ text: String, at location: Int) -> Bool {
    let ns = text as NSString
    let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
    let line = ns.substring(with: lineRange).trimmingCharacters(in: .whitespaces)
    return line.hasPrefix("//") || line.hasPrefix("*") || line.hasPrefix("/*")
}

// Whether a text is a number, and whether it is more than zero.
func isNumber(_ text: String) -> Bool {
    let value = text.trimmingCharacters(in: .whitespaces)
        .replacingOccurrences(of: "_", with: "")
    return Double(value) != nil
}

func isMoreThanZero(_ text: String) -> Bool {
    let value = text.trimmingCharacters(in: .whitespaces)
        .replacingOccurrences(of: "_", with: "")
    guard let number = Double(value) else { return false }
    return number > 0
}

// The number of a wait, out of the text of its argument.
func numberOfWait(_ argument: String) -> String {
    var value = argument.trimmingCharacters(in: .whitespaces)
    if let colon = value.lastIndex(of: ":") {
        value = String(value[value.index(after: colon)...])
    }
    return value.trimmingCharacters(in: .whitespaces)
}

// usleep(2000), sleep(2), Thread.sleep(forTimeInterval: 0.5),
// Task.sleep(nanoseconds: 1000000000), Task.sleep(for: .seconds(0.5))
let numberWaits = [
    try! NSRegularExpression(pattern: "(?<![A-Za-z0-9_.])usleep\\s*\\(\\s*([^),]+)"),
    try! NSRegularExpression(pattern: "(?<![A-Za-z0-9_.])sleep\\s*\\(\\s*([^),]+)"),
    try! NSRegularExpression(pattern: "Thread\\.sleep\\s*\\(\\s*([^),]+)"),
    // Task.sleep(nanoseconds: 1000000000)
    try! NSRegularExpression(pattern: "Task\\.sleep\\s*\\(\\s*(?!for:)([^),]+)"),
    // Task.sleep(for: .seconds(0.5))
    try! NSRegularExpression(pattern: "Task\\.sleep\\s*\\(\\s*for:\\s*\\.\\w+\\s*\\(\\s*([0-9_]+)\\s*\\)"),
]
// nanosleep(&tv, 0) and pthread_cond_timedwait(cond, mutex, &tv)
let timespecWaits = [
    try! NSRegularExpression(pattern: "nanosleep\\s*\\(\\s*&([A-Za-z_][A-Za-z0-9_]*)"),
    try! NSRegularExpression(pattern: "pthread_cond_timedwait\\s*\\([^,]+,[^,]+,\\s*&([A-Za-z_][A-Za-z0-9_]*)"),
]
// pthread_cond_wait(cond, mutex), sem_wait(sem), a semaphore without a limit,
// and the run loop of the command line
let forEverWaits = [
    try! NSRegularExpression(pattern: "(?<![A-Za-z0-9_.])(pthread_cond_wait|sem_wait)\\s*\\("),
    try! NSRegularExpression(pattern: "\\.wait\\s*\\(\\s*\\)"),
    try! NSRegularExpression(pattern: "\\.wait\\s*\\(\\s*timeout:\\s*\\.distantFuture"),
    try! NSRegularExpression(pattern: "RunLoop\\.main\\.run\\s*\\(\\s*\\)"),
]

for file in sources {
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    let range = NSRange(location: 0, length: (text as NSString).length)

    // a wait that is given a number
    for pattern in numberWaits {
        for match in pattern.matches(in: text, range: range) {
            guard isCall(text, at: match.range.location) else { continue }
            guard !isCommentLine(text, at: match.range.location) else { continue }
            allNumberWaits += 1
            let call = (text as NSString).substring(with: match.range(at: 0))
                .trimmingCharacters(in: .whitespaces)
            let argument = numberOfWait((text as NSString).substring(with: match.range(at: 1)))
            // a number that is more than zero
            if isNumber(argument) {
                if isMoreThanZero(argument) { continue }
                otherWaits.append("\(file.lastPathComponent): \(call) waits \(argument)")
                continue
            }
            // a variable: every value it is given has to be more than zero
            guard argument.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
                otherWaits.append("\(file.lastPathComponent): \(call) waits \(argument)")
                continue
            }
            let given = values(of: argument, in: text)
            let bad = given.filter { value in !isMoreThanZero(value) }
            if !given.isEmpty && bad.isEmpty { continue }
            otherWaits.append("\(file.lastPathComponent): \(call) waits \(argument)"
                             + (given.isEmpty ? " and it is never given a value"
                                              : " and it is given " + bad.joined(separator: " | ")))
        }
    }

    // a wait that is given a timespec
    for pattern in timespecWaits {
        for match in pattern.matches(in: text, range: range) {
            guard isCall(text, at: match.range.location) else { continue }
            guard !isCommentLine(text, at: match.range.location) else { continue }
            let name = (text as NSString).substring(with: match.range(at: 1))
            let seconds = try! NSRegularExpression(pattern: "\\b\(name)\\.tv_sec\\s*=\\s*([^;\\n]+)")
            let nanoseconds = try! NSRegularExpression(pattern: "\\b\(name)\\.tv_nsec\\s*=\\s*([^;\\n]+)")
            var secondsValue = seconds.firstMatch(in: text, range: range)
                .map { (text as NSString).substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespaces) } ?? ""
            var nanosecondsValue = nanoseconds.firstMatch(in: text, range: range)
                .map { (text as NSString).substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespaces) } ?? ""
            if secondsValue.isEmpty && nanosecondsValue.isEmpty {
                // The struct is made in one piece: struct timespec ts = {0, 0};
                //
                // The scan of the times of the sockets does not see this one:
                // it looks for the places where the seconds are written down,
                // and here they are not written down at all. So the wait of
                // nothing at all is hidden in this form, and it has to be
                // found here.
                let literal = try! NSRegularExpression(pattern: "struct\\s+timespec\\s+\(name)\\s*=\\s*\\{([^}]*)\\}")
                if let found = literal.firstMatch(in: text, range: range) {
                    let inside = (text as NSString).substring(with: found.range(at: 1))
                    let parts = inside.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    secondsValue = parts.count > 0 ? parts[0] : ""
                    nanosecondsValue = parts.count > 1 ? parts[1] : ""
                }
            }
            // the two parts must not both be zero
            if Int(secondsValue) == 0 && Int(nanosecondsValue) == 0 {
                otherWaits.append("\(file.lastPathComponent): a wait of \(name) that is nothing at all")
                continue
            }
            if isNumber(secondsValue) && isNumber(nanosecondsValue) { continue }
            otherWaits.append("\(file.lastPathComponent): a wait of \(name) that is made out of a variable")
        }
    }

    // a wait that is given nothing at all: it waits for ever
    for pattern in forEverWaits {
        for match in pattern.matches(in: text, range: range) {
            guard isCall(text, at: match.range.location) else { continue }
            guard !isCommentLine(text, at: match.range.location) else { continue }
            let call = (text as NSString).substring(with: match.range(at: 0))
                .trimmingCharacters(in: .whitespaces)
            if hasForEverMarker(before: match.range.location, in: text) { continue }
            otherWaits.append("\(file.lastPathComponent): \(call) waits for ever and it does not say that it does so on purpose")
        }
    }
}
ok("no place of the program waits in a way that was not thought of\(otherWaits.isEmpty ? "" : ": " + otherWaits.joined(separator: " | "))", otherWaits.isEmpty)
print("  the waits of swift that are given a number: \(allNumberWaits)")

// The waits of swift that are given a moment in time.
//
// A wait of swift comes in shapes, and they do not have the same zero:
//
//   - a wait that is given a number: Thread.sleep(forTimeInterval: 0.2),
//     Task.sleep(nanoseconds: ...) and a semaphore that is waited for with a
//     limit. The number has to be more than zero: a wait of nothing is a
//     spin, and a number that is made out of a variable can be rounded down
//     to nothing. That shape is already looked at above.
//   - a wait that is given a moment: .now() + something. A wait of .now()
//     does not wait at all, and people write that on purpose, so it is let
//     through and counted. A wait of .now() + zero does not wait either,
//     but it says that it meant to wait, and that is worth a look.
//   - a wait that is given nothing: .distantFuture. Those wait for ever,
//     and they have to say so.
//
// A number that is worked out at the time of the wait cannot be read: a
// timeout that is taken from the clock is a timeout that is left when the
// clock says so. Those are let through and counted, so that the ones that
// are left out are known and not forgotten.

// The text of an argument, from the place after the colon to the place
// where the bracket that was opened before it is closed.
func argument(of text: String, after position: Int) -> String {
    var depth = 0
    var result = ""
    var index = position
    while index < text.count {
        let character = text[text.index(text.startIndex, offsetBy: index)]
        if character == "(" || character == "[" { depth += 1 }
        if character == ")" || character == "]" {
            if depth == 0 { break }
            depth -= 1
        }
        if character == "," && depth == 0 { break }
        result.append(character)
        index += 1
    }
    return result.trimmingCharacters(in: .whitespaces)
}

// The numbers that a name is given in a file.
//
// nil is the answer when the name has no number that can be read: the number
// is worked out at the time, or it is the name of something else.
func readableNumbers(of name: String, in text: String) -> [Double]? {
    var found: [Double] = []
    var unknown = false
    for line in text.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // for delay in [0.3, 1.0, 2.0, 4.0]
        if trimmed.hasPrefix("for \(name) in [") {
            let inside = trimmed.dropFirst("for \(name) in [".count)
            for piece in inside.prefix(while: { $0 != "]" }).split(separator: ",") {
                let value = piece.trimmingCharacters(in: .whitespaces)
                if let number = Double(value.replacingOccurrences(of: "_", with: "")) {
                    found.append(number)
                } else {
                    unknown = true
                }
            }
            continue
        }
        guard let equals = trimmed.range(of: "=") else { continue }
        // a comparison is not an assignment
        if equals.lowerBound > trimmed.startIndex {
            let before = trimmed[trimmed.startIndex..<equals.lowerBound]
            if let last = before.last, last == "=" || last == "!" || last == "<" || last == ">" {
                continue
            }
        }
        let left = String(trimmed[trimmed.startIndex..<equals.lowerBound])
        let words = left.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
        guard words.contains(Substring(name)) else { continue }
        var value = String(trimmed[equals.upperBound...]).trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("max(") {
            // max(a, b) is at least a
            let inside = value.dropFirst(4)
            var depth = 1
            var first = ""
            for character in inside {
                if character == "(" { depth += 1 }
                if character == ")" { depth -= 1; if depth == 0 { break } }
                if depth == 1 && character == "," { break }
                first.append(character)
            }
            let number = first.trimmingCharacters(in: .whitespaces)
            if let value = Double(number.replacingOccurrences(of: "_", with: "")) {
                found.append(value)
            } else {
                unknown = true
            }
            continue
        }
        // the value ends at the first bracket that closes it
        if let cut = value.firstIndex(where: { $0 == ")" || $0 == "{" || $0 == "," }) {
            value = String(value[value.startIndex..<cut]).trimmingCharacters(in: .whitespaces)
        }
        if let number = Double(value.replacingOccurrences(of: "_", with: "")) {
            found.append(number)
        } else {
            unknown = true
        }
    }
    if found.isEmpty { return nil }
    if unknown { return nil }
    return found
}

// The parts of a moment: .now() + a + b - c
func parts(of expression: String) -> [(text: String, isAdded: Bool)] {
    var result: [(String, Bool)] = []
    var current = ""
    var isAdded = true
    for character in expression {
        if character == "+" || character == "-" {
            result.append((current, isAdded))
            current = ""
            isAdded = (character == "+")
            continue
        }
        current.append(character)
    }
    result.append((current, isAdded))
    return result
}

// The lowest and the highest number a moment can be.
//
// nil is the answer when the number cannot be read: it is worked out at the
// time of the wait.
func bounds(of expression: String, in text: String) -> (low: Double, high: Double)? {
    var low = 0.0
    var high = 0.0
    for part in parts(of: expression) {
        let piece = part.text.trimmingCharacters(in: .whitespaces)
        if piece.isEmpty { continue }
        // the present itself
        if piece == ".now()" { continue }
        // a number that is written down
        if let number = Double(piece.replacingOccurrences(of: "_", with: "")) {
            if part.isAdded { low += number; high += number }
            else { low -= number; high -= number }
            continue
        }
        // a name whose numbers can be read
        let name = piece.split(separator: ".").last.map(String.init) ?? piece
        guard let numbers = readableNumbers(of: name, in: text), !numbers.isEmpty else { return nil }
        let smallest = numbers.min() ?? 0
        let largest = numbers.max() ?? 0
        if part.isAdded { low += smallest; high += largest }
        else { low -= largest; high -= smallest }
    }
    return (low, high)
}

// The waits that are given a moment, and the name of each shape.
let momentWaits: [(pattern: NSRegularExpression, label: String)] = [
    // asyncAfter(deadline: .now() + 0.5)
    (try! NSRegularExpression(pattern: "asyncAfter\\s*\\(\\s*deadline\\s*:"), "asyncAfter"),
    // group.wait(timeout: .now() + 1.0)
    (try! NSRegularExpression(pattern: "\\.wait\\s*\\(\\s*timeout\\s*:"), ".wait(timeout:)"),
    // UpstreamReadiness.wait(for: endpoints, timeout: upstreamWaitTimeout)
    (try! NSRegularExpression(pattern: "\\.wait\\s*\\(\\s*for:[^,)]*,\\s*timeout\\s*:"), ".wait(for:timeout:)"),
]

var badMoments: [String] = []
var immediateMoments: [String] = []
var unknownMoments: [String] = []
var allMoments = 0
for file in sources {
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    let range = NSRange(location: 0, length: (text as NSString).length)
    for shape in momentWaits {
        for match in shape.pattern.matches(in: text, range: range) {
            guard !isCommentLine(text, at: match.range.location) else { continue }
            // a definition is not a call
            if shape.label == "asyncAfter" {
                guard isCall(text, at: match.range.location) else { continue }
            }
            allMoments += 1
            let value = argument(of: text, after: match.range.upperBound)
            let place = "\(file.lastPathComponent): \(shape.label)"
            // a wait for ever
            if value.contains(".distantFuture") {
                if !hasForEverMarker(before: match.range.location, in: text) {
                    badMoments.append("\(place) waits for ever and it does not say that it does so on purpose")
                }
                continue
            }
            // a wait that does not wait at all
            if value == ".now()" {
                immediateMoments.append("\(place) does not wait at all")
                continue
            }
            // a number that cannot be read
            guard let limits = bounds(of: value, in: text) else {
                unknownMoments.append("\(place) waits \(value)")
                continue
            }
            if limits.high <= 0 {
                badMoments.append("\(place) waits \(value) and that is nothing at all")
            } else if limits.low <= 0 {
                badMoments.append("\(place) waits \(value) and that can be nothing at all")
            }
        }
    }
}
ok("no wait of swift waits for nothing\(badMoments.isEmpty ? "" : ": " + badMoments.joined(separator: " | "))", badMoments.isEmpty)
print("  the waits of swift that are given a moment: \(allMoments)")
print("  the waits of swift that do not wait at all: \(immediateMoments.count)")
print("  the waits of swift whose number is worked out at the time: \(unknownMoments.count)")

// And the rule is in one place.
ok("the rule of the time of a wait is in one place",
   sources.filter { $0.lastPathComponent == "SocketTimeout.swift" }.count == 1)

if fails == 0 {
    print("socket timeout tests: ALL PASS")
} else {
    print("socket timeout tests:", fails, "FAILED")
    exit(1)
}
