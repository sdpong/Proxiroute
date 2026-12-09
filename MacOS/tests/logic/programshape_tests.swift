// The numbers that reach a socket or a poll.
//
// the shapes of waiting that this test looks at: await, .lock()
//
// The line above is a promise that another test reads: the test of the rule
// of the time of a wait writes down which shapes of waiting are not looked
// at, and this line says that this test looks at these two of them.
//
// The rule of the time of a wait is in one place, and everything that waits
// goes through it: that is the shape of the thing, and the test of the rule
// (sockettimeout_tests.swift) keeps that shape.
//
// The shape does not say *which* number goes through it. The number comes
// from the caller, and a caller may write any number at all: the timeout of
// a socket is a TimeInterval, and a TimeInterval is a Double.
//
// Two things are checked here.
//
// The first is the rule itself: it has to survive every number, and not only
// the ones a person would write down on purpose. A wait of infinity is what
// a person writes when they mean "as long as it takes", and the rule turned
// it into a crash - Int(Double.infinity) is a fatal error. A program that
// traps on the way out of a dns question is worse than a program that waits a
// long time.
//
// The second is the numbers that really reach the program. They are read out
// of the source, one call at a time, and every one of them that can be read
// has to be a number that is finite and more than nothing. A number that
// cannot be read is neither a zero nor a pass: it is counted and written
// down, because "it could not be read" is not the same as "it is zero".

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

print("the numbers of the waits:")

// ---------------------------------------------------------------- the rule survives every number

// The numbers a person does not write down on purpose, and a few that they do.
//
// A rule that only survives the numbers of the ordinary day is a rule that is
// waiting for the day that is not ordinary.
let hardNumbers: [(String, TimeInterval)] = [
    ("nothing", 0),
    ("a negative wait", -1),
    ("a negative fraction of a second", -0.5),
    ("the smallest number there is", Double.leastNormalMagnitude),
    ("a number too small to be a time", 1e-300),
    ("a thousandth of a second", 0.001),
    ("half a second", 0.5),
    ("a second", 1),
    ("fifteen seconds", 15),
    ("a number too big to be a time", 1e300),
    ("the biggest number there is", Double.greatestFiniteMagnitude),
    ("a wait for ever", Double.infinity),
    ("a wait for ever the other way", -Double.infinity),
    ("a number that is not a number", Double.nan),
]
for (name, number) in hardNumbers {
    let value = SocketTimeout.timeValue(number)
    ok("a wait of \(name) is a wait and not a wait for ever", !SocketTimeout.isForEver(value))
    ok("a wait of \(name) is not longer than the biggest wait there is",
       value.tv_sec <= Int(SocketTimeout.biggestSeconds))
    let milli = SocketTimeout.milliseconds(number)
    ok("the poll of a wait of \(name) waits and does not wait for ever", milli >= 1)
    ok("the poll of a wait of \(name) is not longer than the biggest poll there is",
       milli <= Int32.max)
}

// ---------------------------------------------------------------- the numbers that reach the program

// The path of a file or a folder, absolute.
//
// The runner names the folders of source with paths that may be relative, and
// a relative path is not a place where the program can be looked at.
func absolutePath(of path: String) -> String {
    if path.hasPrefix("/") { return (path as NSString).standardizingPath }
    let here = FileManager.default.currentDirectoryPath
    return (((here as NSString).appendingPathComponent(path)) as NSString).standardizingPath
}

// The files of swift of a folder, and the folders of the folder too.
func files(of folder: URL) -> [URL] {
    var found: [URL] = []
    guard let items = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return found }
    for item in items {
        let path = folder.appendingPathComponent(item)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isDirectory) else { continue }
        if isDirectory.boolValue {
            found.append(contentsOf: files(of: path))
        } else if path.pathExtension == "swift" {
            found.append(path)
        }
    }
    return found
}

// A file of the program.
struct SourceFile {
    let name: String
    let text: String
    let owners: Set<String>       // the types that are written in it
}

// The files of swift of every folder of source that the runner names.
//
// There is no list of the places here to keep up to date: a place is a place
// the moment the program has it, and one that is written but not looked at
// cannot happen.
var sourceFiles: [SourceFile] = []
for (key, value) in ProcessInfo.processInfo.environment
    .filter({ $0.key.hasPrefix("PROXIRoute_") && $0.key != "PROXIRoute_TESTS" })
    .sorted(by: { $0.key < $1.key }) {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: value, isDirectory: &isDirectory),
          isDirectory.boolValue else { continue }
    for url in files(of: URL(fileURLWithPath: absolutePath(of: value))) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
        sourceFiles.append(SourceFile(name: url.lastPathComponent, text: text, owners: Set(owners(of: text))))
    }
}
// The files of the tests: the tests call some of the functions of the
// program, and a function that only the tests call is not dead code.
var testFiles: [SourceFile] = []
if let tests = ProcessInfo.processInfo.environment["PROXIRoute_TESTS"] {
    for url in files(of: URL(fileURLWithPath: absolutePath(of: tests))) {
        guard url.pathExtension == "swift", let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
        testFiles.append(SourceFile(name: url.lastPathComponent, text: text, owners: Set(owners(of: text))))
    }
}
ok("the files of the tests are there", !testFiles.isEmpty)

// The file of every type of the program, and every type there is.
var fileOfType: [String: String] = [:]
var allOwners: Set<String> = []
for file in sourceFiles {
    for owner in owners(of: file.text) {
        allOwners.insert(owner)
        if fileOfType[owner] == nil { fileOfType[owner] = file.name }
    }
}
ok("the sources of the program are there", sourceFiles.count > 20)

// ---------------------------------------------------------------- reading swift out of swift

// The text between the first parenthesis that is opened and the one that closes it.
//
// The parens that are opened inside are counted, so a default value that has
// a call in it does not end the list of the parameters.
func insideParens(of text: some StringProtocol) -> String? {
    var depth = 0
    var start: String.Index?
    for index in text.indices {
        let character = text[index]
        if character == "(" {
            depth += 1
            if depth == 1 { start = text.index(after: index) }
        } else if character == ")" {
            depth -= 1
            if depth == 0, let begin = start { return String(text[begin..<index]) }
        }
    }
    return nil
}

// The parts of a text, cut at the commas that are not inside a bracket.
func splitTopLevel(_ text: some StringProtocol) -> [String] {
    var parts: [String] = []
    var current = ""
    var depth = 0
    var inString = false
    var escaped = false
    for character in text {
        if escaped { current.append(character); escaped = false; continue }
        if character == "\\" && inString { current.append(character); escaped = true; continue }
        if character == "\"" { inString.toggle() }
        if !inString {
            if character == "(" || character == "[" { depth += 1 }
            if character == ")" || character == "]" { depth -= 1 }
        }
        if character == "," && depth == 0 && !inString {
            parts.append(current)
            current = ""
            continue
        }
        current.append(character)
    }
    if !current.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(current) }
    return parts
}

// The first colon that is not inside a bracket.
func firstColon(of text: some StringProtocol) -> String.Index? {
    var depth = 0
    var inString = false
    var escaped = false
    var index = text.startIndex
    while index < text.endIndex {
        let character = text[index]
        if escaped { escaped = false; index = text.index(after: index); continue }
        if character == "\\" && inString { escaped = true; index = text.index(after: index); continue }
        if character == "\"" { inString.toggle() }
        if !inString {
            if character == "(" || character == "[" { depth += 1 }
            if character == ")" || character == "]" { depth -= 1 }
            if character == ":" && depth == 0 { return index }
        }
        index = text.index(after: index)
    }
    return nil
}

// A parameter of a function.
struct Parameter {
    let label: String      // what the caller writes, or "_"
    let name: String       // the name inside the function
    let defaultValue: String?
    let position: Int
}

// A function.
struct Function {
    let file: String
    let name: String
    let offset: Int
    let end: Int
    let line: Int
    let owner: String?
    let isOverride: Bool
    let isObjc: Bool
    let parameters: [Parameter]
}

// The parameters of a function.
func parameters(of inside: String) -> [Parameter] {
    var found: [Parameter] = []
    for part in splitTopLevel(inside) {
        let text = part.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let colon = firstColon(of: text) else { continue }
        let before = String(text[text.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
        let after = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        let words = before.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }).map(String.init)
        guard let name = words.last else { continue }
        let label = words.count > 1 ? words[0] : name
        var defaultValue: String? = nil
        if let equals = after.firstIndex(of: "=") {
            defaultValue = String(after[after.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
        }
        found.append(Parameter(label: label, name: name, defaultValue: defaultValue, position: found.count))
    }
    return found
}

// The functions of a file.
//
// The signature of a function may be spread over several lines, so the lines
// are joined until the parenthesis of the signature is closed.
func functions(of file: SourceFile) -> [Function] {
    let lines = file.text.split(separator: "\n", omittingEmptySubsequences: false)
    var offsets: [Int] = []
    var at = 0
    for line in lines {
        offsets.append(at)
        at += line.count + 1
    }
    var found: [Function] = []
    // The definition of a function is a line that begins with the words of
    // the access and the kind of it, and then "func". A line that has the
    // word "func" in a comment is not a definition.
    let definition = try! NSRegularExpression(
        pattern: "^\\s*(?:@[A-Za-z_][A-Za-z0-9_]*\\s+)*(?:(?:public|private|fileprivate|internal|open|final|static|class|override|mutating|convenience|required|nonisolated|distributed)\\s+)*func\\s+([A-Za-z_][A-Za-z0-9_]*)")
    for (number, line) in lines.enumerated() {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let match = definition.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let nameRange = Range(match.range(at: 1), in: trimmed) else { continue }
        let name = String(trimmed[nameRange])
        let after = String(trimmed[nameRange.upperBound...])
        var joined = String(after)
        var index = number
        while insideParens(of: joined) == nil {
            index += 1
            guard index < lines.count else { break }
            joined += " " + lines[index].trimmingCharacters(in: .whitespaces)
        }
        guard let inside = insideParens(of: joined) else { continue }
        var owner: String? = nil
        for type in typeDeclarations(of: file.text) where type.line <= number + 1 {
            owner = type.name
        }
        // where the body of the function ends: the braces are counted
        var end = offsets[number]
        var depth = 0
        var started = false
        for index in number ..< lines.count {
            let piece = lines[index]
            depth += piece.filter { $0 == "{" }.count
            depth -= piece.filter { $0 == "}" }.count
            if piece.contains("{") { started = true }
            end = offsets[index] + piece.count
            if started && depth <= 0 { break }
        }
        found.append(Function(file: file.name, name: name, offset: offsets[number], end: end,
                              line: number + 1, owner: owner,
                              isOverride: trimmed.contains("override "),
                              isObjc: trimmed.contains("@objc"),
                              parameters: parameters(of: inside)))
    }
    return found
}

// The types that are written in a file.
//
// The name of a type is the name of the file it is written in: a constant
// that is written as "GatewayDataPlane.idleTimeout" is read out of the file
// of GatewayDataPlane.
func typeDeclarations(of text: String) -> [(name: String, line: Int)] {
    var found: [(name: String, line: Int)] = []
    // The words in front of the name of a type are not fixed: "final class X"
    // and "public enum X" are both written in this program.
    let pattern = try? NSRegularExpression(
        pattern: "^(?:(?:public|private|fileprivate|internal|open|final|indirect)\\s+)*(?:enum|class|struct|actor|extension)\\s+([A-Za-z_][A-Za-z0-9_]*)")
    var number = 0
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        number += 1
        let text = String(line)
        guard let matcher = pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let nameRange = Range(matcher.range(at: 1), in: text) else { continue }
        let name = String(text[nameRange])
        if !found.contains(where: { $0.name == name }) { found.append((name, number)) }
    }
    return found
}

func owners(of text: String) -> [String] {
    return typeDeclarations(of: text).map { $0.name }
}

// The constants of a file: the name and what it is set to.
//
// Only the ones that are written at the top of the file are taken. A constant
// that is written inside a function is a different thing with the same name,
// and reading the wrong one of the two would be a lie.
func constants(of file: SourceFile) -> [String: String] {
    var found = [String: String]()
    // A constant that is written at the top of the file, and a constant that
    // is written as a static one. A constant that is written inside a
    // function is a different thing with the same name, and reading the
    // wrong one of the two would be a lie.
    let atTop = try? NSRegularExpression(
        pattern: "^(?:(?:private|fileprivate|public|internal|final|class|override)\\s+)*(let|var)\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*(?::[^=]+)?=\\s*(.+)$")
    let isStatic = try? NSRegularExpression(
        pattern: "^\\s*(?:(?:private|fileprivate|public|internal|final|class|override)\\s+)*static\\s+(let|var)\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*(?::[^=]+)?=\\s*(.+)$")
    for line in file.text.split(separator: "\n", omittingEmptySubsequences: false) {
        let text = String(line)
        let atTheTop = !line.hasPrefix(" ") && !line.hasPrefix("\t")
        let pattern = atTheTop ? atTop : isStatic
        guard let matcher = pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
        guard let nameRange = Range(matcher.range(at: 2), in: text),
              let valueRange = Range(matcher.range(at: 3), in: text) else { continue }
        found[String(text[nameRange])] = String(text[valueRange]).trimmingCharacters(in: .whitespaces)
    }
    return found
}

// The type of an object that is written in a file.
//
// A call on an object ("client.ask(...)") is a call of the function of the
// type of the object, and the type is written where the object is made.
func typeOfObject(named name: String, in file: SourceFile?) -> String? {
    guard let file = file else { return nil }
    // The ways in which an object is written down:
    //   let client = Socks5DNSOverTCP(...)     the type is the name after the =
    //   let client: Socks5DNSOverTCP = ...     the type is written down
    //   var client: Socks5DNSOverTCP           a property of a type
    //   func ask(client: Socks5DNSOverTCP)     a parameter of a function
    //   static let shared = Socks5DNSOverTCP() a static of a type
    let patterns = [
        try? NSRegularExpression(
            pattern: "(?:let|var)\\s+(?:self\\.)?\(name)\\s*(?::\\s*([A-Za-z_][A-Za-z0-9_]*))?\\s*=\\s*([A-Za-z_][A-Za-z0-9_]*)"),
        try? NSRegularExpression(
            pattern: "(?:let|var)\\s+(?:self\\.)?\(name)\\s*:\\s*([A-Za-z_][A-Za-z0-9_]*)"),
        try? NSRegularExpression(
            pattern: "\\(name)\\s*:\\s*([A-Za-z_][A-Za-z0-9_]*)"),
    ]
    for line in file.text.split(separator: "\n", omittingEmptySubsequences: false) {
        let text = String(line)
        for pattern in patterns {
            guard let matcher = pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            if let range = Range(matcher.range(at: 1), in: text), !range.isEmpty {
                return String(text[range])
            }
            if pattern === patterns[0],
               let range = Range(matcher.range(at: 2), in: text) {
                return String(text[range])
            }
        }
    }
    return nil
}

// An argument of a call.
struct Argument {
    let label: String?
    let text: String
}

// A call of a function.
struct Call {
    let file: String
    let line: Int
    let offset: Int
    let name: String
    let arguments: [Argument]
    let blind: Bool       // the type of the object could not be read
}

// The arguments of a call.
func arguments(of inside: String) -> [Argument] {
    var found: [Argument] = []
    for part in splitTopLevel(inside) {
        let text = part.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { continue }
        var label: String? = nil
        var expression = text
        if let colon = firstColon(of: text) {
            let before = String(text[text.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
            let words = before.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }).map(String.init)
            if words.count == 1 { label = words[0] }
            expression = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        found.append(Argument(label: label, text: expression))
    }
    return found
}

// Every call of a function in the files of the program.
//
// The text of a call may go over several lines, so the whole text of the file
// is looked at and not the line.
//
// A call belongs to the function when it is written with the name of the type
// that holds it, or when it is written without a name and is in the file the
// function is in. A call of another function of another type that happens to
// have the same name is not a call of this one.
func calls(of function: Function) -> [Call] {
    let key = "\(function.file):\(function.offset)"
    if let cached = callsCache[key] { return cached }
    var found: [Call] = []
    for file in sourceFiles {
        let text = file.text
        var index = text.startIndex
        while let range = text.range(of: function.name, range: index..<text.endIndex) {
            index = range.upperBound
            let after = range.upperBound
            guard after < text.endIndex, text[after] == "(" else { continue }
            // the word before must not be a part of a longer word
            if range.lowerBound > text.startIndex {
                let previous = text[text.index(before: range.lowerBound)]
                if previous.isLetter || previous.isNumber || previous == "_" { continue }
            }
            // a definition is not a call
            let before = String(text[text.startIndex..<range.lowerBound].suffix(24))
            if before.contains("func ") { continue }
            // the name of the type in front of it
            var owner: String? = nil
            if range.lowerBound > text.startIndex, text[text.index(before: range.lowerBound)] == "." {
                let head = String(text[text.startIndex..<text.index(before: range.lowerBound)])
                let word = head.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }).last.map(String.init)
                owner = word
            }
            var blind = false
            if let owner {
                // a call of another type that has the same name is not a call
                // of this one
                let type = allOwners.contains(owner) ? owner : typeOfObject(named: owner, in: file)
                if let type {
                    guard type == function.owner else { continue }
                } else {
                    // the type of the object could not be read: the call is
                    // taken, and it is said that it was taken blind
                    blind = true
                }
            } else {
                guard file.name == function.file else { continue }
            }
            guard let inside = insideParens(of: text[after...]) else { continue }
            let offset = text.distance(from: text.startIndex, to: range.lowerBound)
            found.append(Call(file: file.name, line: line(of: offset, in: file.name), offset: offset,
                              name: function.name,
                              arguments: arguments(of: inside), blind: blind))
        }
    }
    callsCache[key] = found
    return found
}

// The calls of a function are looked at once and kept: the same function is
// looked at again and again while the numbers are read.
var callsCache: [String: [Call]] = [:]

// The line a place of a text is on.
//
// The places where the lines are are counted once for every file, and the
// line of a place is found among them.
var newLinesByFile: [String: [Int]] = [:]
func line(of offset: Int, in file: String) -> Int {
    guard let places = newLinesByFile[file] else { return 1 }
    var low = 0
    var high = places.count
    while low < high {
        let middle = (low + high) / 2
        if places[middle] <= offset { low = middle + 1 } else { high = middle }
    }
    return low + 1
}

// The function a place of a file is in.
func functionAround(offset: Int, in file: String) -> Function? {
    var found: Function? = nil
    for function in functionsByFile[file] ?? [] {
        if function.offset <= offset { found = function } else { break }
    }
    return found
}

// The functions of every file.
var functionsByFile: [String: [Function]] = [:]
var constantsByFile: [String: [String: String]] = [:]
for file in sourceFiles {
    functionsByFile[file.name] = functions(of: file)
    constantsByFile[file.name] = constants(of: file)
    var places: [Int] = []
    var at = 0
    for character in file.text {
        if character == "\n" { places.append(at) }
        at += 1
    }
    newLinesByFile[file.name] = places
}

// ---------------------------------------------------------------- the numbers

// A number that is written down.
func literal(_ text: String) -> Double? {
    if text == ".infinity" || text == "Double.infinity" { return Double.infinity }
    if text == "-.infinity" || text == "-Double.infinity" { return -Double.infinity }
    if text == ".nan" || text == "Double.nan" { return Double.nan }
    if text.isEmpty { return nil }
    return Double(text)
}

// Whether a text is the name of something.
func isName(_ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    for character in text {
        if !character.isLetter && !character.isNumber && character != "_" { return false }
    }
    return text.first?.isLetter == true || text.first == "_"
}

// The last name of an expression.
//
// The name of a parameter is what is wanted: the rule is given
// "TimeInterval(timeout)", and the name of the parameter is "timeout".
func lastName(of expression: String) -> String? {
    let words = expression.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }).map(String.init)
    guard let last = words.last, isName(last) else { return nil }
    return last
}

// The numbers that an expression can be, read out of the source.
//
// A number that is written down is read. A name is read from the constant it
// is, and from the parameter it is when that parameter has a default of its
// own. A name that cannot be read is not a zero and not a pass: it is
// counted and written down.
//
// The depth is there so that a name that is a name of a name of a name does
// not walk in circles.
func numbers(of expression: String, file: String, inside function: Function?, depth: Int) -> ([Double], [String]) {
    // the depth is the end of the walk: a name of a name of a name of a name
    // is a number that cannot be read, and not a walk that never ends
    guard depth > 0 else { return ([], ["the number of '\(expression)' is too deep to be read"]) }
    let text = expression.trimmingCharacters(in: .whitespaces)
    if text.isEmpty { return ([], []) }
    if let value = literal(text) { return ([value], []) }
    // the biggest of two numbers is at least each of them, so the smallest
    // one that was read is the number that is guaranteed
    if text.hasPrefix("max("), let inside = insideParens(of: text) {
        var values: [Double] = []
        var notes: [String] = []
        for part in splitTopLevel(inside) {
            let (found, missing) = numbers(of: part, file: file, inside: function, depth: depth - 1)
            values += found
            notes += missing
        }
        guard let bound = values.min() else { return ([], notes) }
        return ([bound], notes)
    }
    // a constant of a type: "GatewayDataPlane.idleTimeout"
    let parts = text.split(separator: ".").map(String.init)
    if parts.count == 2, let file = fileOfType[parts[0]], let value = constantsByFile[file]?[parts[1]] {
        return numbers(of: value, file: file, inside: nil, depth: depth - 1)
    }
    guard isName(text) else { return ([], ["the number of '\(text)' could not be read"]) }
    // a constant of the file
    if let constant = constantsByFile[file]?[text] {
        return numbers(of: constant, file: file, inside: function, depth: depth - 1)
    }
    // a parameter of the function around it
    if let function, let parameter = function.parameters.first(where: { $0.name == text }) {
        return numbers(of: parameter, in: function, depth: depth - 1)
    }
    return ([], ["the number of '\(text)' could not be read"])
}

// The numbers that reach a parameter of a function.
//
// The default of the parameter is one of them, and every call that gives a
// value of its own is another one.
func numbers(of parameter: Parameter, in function: Function, depth: Int) -> ([Double], [String]) {
    guard depth > 0 else { return ([], ["the number of '\(parameter.name)' is too deep to be read"]) }
    var values: [Double] = []
    var notes: [String] = []
    if let defaultValue = parameter.defaultValue {
        let (found, missing) = numbers(of: defaultValue, file: function.file, inside: function, depth: depth - 1)
        values += found
        notes += missing
    }
    let callers = calls(of: function)
    if parameter.defaultValue == nil && callers.isEmpty {
        // a function that nobody calls is a function that is not there
        notes.append("nothing calls \(function.name)")
    }
    for call in callers {
        guard let argument = argument(for: parameter, in: call) else {
            if parameter.defaultValue == nil {
                notes.append("\(call.file):\(call.line) calls \(function.name) without a value for \(parameter.name)")
            }
            continue
        }
        let (found, missing) = numbers(of: argument.text, file: call.file,
                                        inside: functionAround(offset: call.offset, in: call.file),
                                        depth: depth - 1)
        values += found
        notes += missing
        if call.blind && !found.isEmpty {
            notes.append("the call at \(call.file):\(call.line) is on an object whose type could not be read")
        }
    }
    return (values, notes)
}

// The argument of a call that goes to a parameter.
func argument(for parameter: Parameter, in call: Call) -> Argument? {
    for argument in call.arguments where argument.label == parameter.label { return argument }
    // a parameter whose name is "_" is given by its place
    if parameter.label == "_", call.arguments.count > parameter.position {
        return call.arguments[parameter.position]
    }
    return nil
}

// ---------------------------------------------------------------- the places where the rule is used

// A place where the rule is used.
struct Place {
    let file: String
    let function: Function
    let expression: String
    let parameter: String?
}

var places: [Place] = []
for file in sourceFiles {
    let text = file.text
    var index = text.startIndex
    while let range = text.range(of: "SocketTimeout.", range: index..<text.endIndex) {
        index = range.upperBound
        let after = range.upperBound
        guard after < text.endIndex else { continue }
        // the name of the rule: timeValue or milliseconds
        var name = ""
        for candidate in ["timeValue(", "milliseconds("] {
            if text[after..<text.endIndex].hasPrefix(candidate) { name = String(candidate.dropLast(1)) }
        }
        guard !name.isEmpty else { continue }
        guard let inside = insideParens(of: String(text[after...])) else { continue }
        let offset = text.distance(from: text.startIndex, to: range.lowerBound)
        guard let function = functionAround(offset: offset, in: file.name) else { continue }
        places.append(Place(file: file.name, function: function, expression: inside,
                            parameter: lastName(of: inside)))
    }
}

ok("there are places where the rule is used", !places.isEmpty)

// The numbers of every place, and the ones that could not be read.
var badNumbers: [String] = []
var unreadable: [String] = []
var numbersFound: [String] = []
for place in places {
    let where_ = "\(place.file):\(place.function.name)"
    var values: [Double] = []
    var notes: [String] = []
    var theName = ""
    if let parameter = place.parameter,
       let found = place.function.parameters.first(where: { $0.name == parameter }) {
        theName = "."
        let (read, missing) = numbers(of: found, in: place.function, depth: 8)
        values = read
        notes = missing
    } else {
        // the rule is given a number, or a name that is not a parameter
        let (read, missing) = numbers(of: place.expression, file: place.file,
                                       inside: place.function, depth: 8)
        values = read
        notes = missing
    }
    if values.isEmpty {
        unreadable.append("\(where_)\(theName) — " + (notes.first ?? "no number could be read"))
        continue
    }
    for value in values {
        if !value.isFinite || value <= 0 {
            badNumbers.append("\(where_)\(theName) = \(value)")
        }
    }
    let distinct = Array(Set(values)).sorted()
    numbersFound.append("\(where_)\(theName) = " + distinct.map { "\($0)" }.joined(separator: ", "))
    for note in notes {
        print("  the chain of \(where_)\(theName): \(note)")
    }
}

for line in numbersFound.sorted() {
    print("  the number of \(line)")
}
for line in unreadable.sorted() {
    print("  the number of \(line)")
}

ok("every number that reaches a socket or a poll is a number that waits and does not wait for ever"
   + (badNumbers.isEmpty ? "" : ": " + badNumbers.joined(separator: " | ")),
   badNumbers.isEmpty)
print("  the places where the rule is used: \(places.count)")
print("  the numbers that were read: \(numbersFound.count)")
print("  the numbers that could not be read: \(unreadable.count)")


// ---------------------------------------------------------------- the waits of swift concurrency

// The wait of an await is inside the function that is waited for: the shape
// of the await itself does not say how long that wait is.
//
// So the shape that is looked at is not the await: it is **the limit of the
// function that is waited for**. That limit has to be written down, either
// in the signature of the function or in its body, and it has to be found
// there and not made up.
//
// The waits of the system (MainActor.run, withCheckedThrowingContinuation,
// Task.sleep) are not ours to write down: they are counted and left alone.

let runtimeWaits = ["MainActor.run", "withCheckedThrowingContinuation", "withCheckedContinuation",
                    "Task.sleep", "MainActor.assumeIsolated", "Task.yield",
                    "URLSession.shared.data", "data", "dataTask", "download"]

// The text of a file without its comments.
//
// A name that is only in a comment is not a call of it, and a word in a
// comment is not a word of the program.
// The code of a file: the comments are taken away.
//
// The words that are written inside a string are left where they are, and
// they are not uses of anything: a use is a name that is used like a call,
// and a name in a sentence is not used like a call.
func code(of text: String) -> String {
    var out = ""
    var inString = false
    var inLineComment = false
    var inBlockComment = false
    let characters = Array(text)
    var index = 0
    while index < characters.count {
        let character = characters[index]
        let next = index + 1 < characters.count ? characters[index + 1] : " "
        if inLineComment {
            if character == "\n" { inLineComment = false; out.append(character) }
        } else if inBlockComment {
            if character == "*" && next == "/" { inBlockComment = false; index += 1 }
            else if character == "\n" { out.append(character) }
        } else if inString {
            out.append(character)
            if character == "\\" { out.append(next); index += 1 }
            else if character == "\"" { inString = false }
        } else {
            if character == "/" && next == "/" { inLineComment = true; index += 1 }
            else if character == "/" && next == "*" { inBlockComment = true; index += 1 }
            else { out.append(character); if character == "\"" { inString = true } }
        }
        index += 1
    }
    return out
}

// The text of the file of a function.
func text(of file: String) -> String {
    for source in sourceFiles where source.name == file { return source.text }
    return ""
}

// The body of a function.
func body(of function: Function) -> String {
    let whole = text(of: function.file)
    let start = function.offset
    let end = min(function.end, whole.count)
    guard start < end else { return "" }
    return String(whole[whole.index(whole.startIndex, offsetBy: start)..<whole.index(whole.startIndex, offsetBy: end)])
}

// The limit of a function: does it have one of its own, and where is it?
//
// The limit is looked for in three places, in this order:
//   1. a parameter of the function whose name is a timeout
//   2. a timeout that is written down in the body of the function
//   3. a function that it calls, which has one of its own
func limit(of function: Function, depth: Int) -> String? {
    for parameter in function.parameters {
        let label = parameter.label.lowercased()
        let name = parameter.name.lowercased()
        if label.contains("timeout") || name.contains("timeout") {
            return "\(function.name) has the parameter \(parameter.name)"
        }
    }
    let body = body(of: function)
    if body.contains("timeoutInterval") { return "\(function.name) writes a timeoutInterval" }
    if body.contains("SocketTimeout") { return "\(function.name) goes through the rule of the time of a wait" }
    guard depth > 0 else { return nil }
    // the functions that it calls
    for callee in callsIn(body, of: function) {
        guard let callee = callee else { continue }
        if callee.offset == function.offset && callee.end == function.end { continue }
        if let found = limit(of: callee, depth: depth - 1) { return found }
    }
    return nil
}

// The calls that are written in the body of a function.
//
// Every call is put to the function that it calls: the one with that name
// and that type. A call on an object whose type cannot be read is put to
// the function of that name in the same file, and to nothing else.
func callsIn(_ body: String, of function: Function) -> [Function?] {
    let pattern = try! NSRegularExpression(pattern: "([A-Za-z_][A-Za-z0-9_]*(?:\\s*\\.\\s*[A-Za-z_][A-Za-z0-9_]*)?)\\s*\\(")
    let words = ["if", "for", "while", "switch", "guard", "case", "else", "do", "catch",
                 "return", "func", "let", "var", "in", "try", "await", "async", "throw",
                 "defer", "repeat", "where", "as", "is", "nil", "true", "false", "self",
                 "super", "init", "enum", "struct", "class", "protocol", "extension", "import"]
    var found: [Function?] = []
    for match in pattern.matches(in: body, range: NSRange(location: 0, length: (body as NSString).length)) {
        guard let range = Range(match.range(at: 1), in: body) else { continue }
        // The declaration of a function is not a call of it.
        //
        // "func work()" says the name of a function, it does not call it. A
        // chain that follows that name lands on a function of the same name
        // that is not the one that is called - and then the limit of the
        // wrong function is the limit of the one that is waited for.
        //
        // It was found the hard way: two functions of the same name, one with
        // a limit and one without, and the one without was said to have a
        // limit because the declaration of it was read as a call.
        var before = body[body.startIndex..<range.lowerBound]
        while let last = before.last, last == " " || last == "\t" || last == "\n" {
            before = before.dropLast()
        }
        if before.hasSuffix("func") {
            let head = before.dropLast(4)
            if head.isEmpty {
                continue
            }
            if let last = head.last, last == " " || last == "\t" || last == "\n" {
                continue
            }
        }
        let expression = String(body[range])
        let parts = expression.split(separator: ".").map(String.init)
        guard let name = parts.last, !words.contains(name) else { continue }
        let qualifier = parts.count > 1 ? parts[parts.count - 2] : ""
        var callee: Function? = nil
        if qualifier.isEmpty {
            // the call is in the same file: the function is in it too
            callee = (functionsByFile[function.file] ?? []).first { $0.name == name }
            if callee == nil {
                for file in sourceFiles {
                    if let one = (functionsByFile[file.name] ?? []).first(where: { $0.name == name }) {
                        callee = one
                        break
                    }
                }
            }
        } else {
            var type: String? = allOwners.contains(qualifier) ? qualifier : nil
            if type == nil, let file = sourceFiles.first(where: { $0.name == function.file }) {
                type = typeOfObject(named: qualifier, in: file)
            }
            if let type = type {
                for file in sourceFiles {
                    if let one = (functionsByFile[file.name] ?? []).first(where: { $0.name == name && $0.owner == type }) {
                        callee = one
                        break
                    }
                }
            }
        }
        found.append(callee)
    }
    return found
}

// The names that are called in a piece of code.
//
// A name and a parenthesis after it, or a name and a brace after it (a call
// with a trailing closure). The words of the language are not calls.
func callNames(in code: String) -> [String] {
    let pattern = try! NSRegularExpression(pattern: "([A-Za-z_][A-Za-z0-9_]*)\\s*(?:\\(|\\s\\{)")
    let words = ["if", "for", "while", "switch", "guard", "case", "else", "do", "catch",
                 "return", "func", "let", "var", "in", "try", "await", "async", "throw",
                 "defer", "repeat", "where", "as", "is", "nil", "true", "false", "self",
                 "super", "init", "enum", "struct", "class", "protocol", "extension", "import"]
    var names: [String] = []
    for match in pattern.matches(in: code, range: NSRange(location: 0, length: (code as NSString).length)) {
        guard let range = Range(match.range(at: 1), in: code) else { continue }
        let name = String(code[range])
        if words.contains(name) { continue }
        if !names.contains(name) { names.append(name) }
    }
    return names
}

// The awaits of the program, and the function that each of them waits for.
var awaitsOfTheProgram: [(file: String, line: Int, name: String, qualifier: String)] = []
let awaitPattern = try! NSRegularExpression(
    pattern: "\\bawait\\s+([A-Za-z_][A-Za-z0-9_]*(?:\\s*\\(\\s*\\))?(?:\\s*\\.\\s*[A-Za-z_][A-Za-z0-9_]*)*)")
for source in sourceFiles {
    let whole = source.text
    let range = NSRange(location: 0, length: (whole as NSString).length)
    for match in awaitPattern.matches(in: whole, range: range) {
        guard let expressionRange = Range(match.range(at: 1), in: whole) else { continue }
        var expression = String(whole[expressionRange])
        // a type that is made and then used: UpdateService().checkForUpdates()
        expression = expression.replacingOccurrences(of: "()", with: "")
        let parts = expression.split(separator: ".").map(String.init)
        guard let name = parts.last else { continue }
        let qualifier = parts.count > 1 ? parts[parts.count - 2] : ""
        let offset = whole.distance(from: whole.startIndex, to: expressionRange.lowerBound)
        awaitsOfTheProgram.append((file: source.name, line: line(of: offset, in: source.name),
                                   name: name, qualifier: qualifier))
    }
}

// The awaits of the system are not ours.
var awaitsOfTheSystem: [String] = []
var awaitsOfTheProgramOnly: [(file: String, line: Int, name: String, qualifier: String)] = []
for place in awaitsOfTheProgram {
    let whole = "\(place.qualifier).\(place.name)"
    if runtimeWaits.contains(where: { $0 == whole || $0 == place.name }) {
        awaitsOfTheSystem.append(whole)
        continue
    }
    awaitsOfTheProgramOnly.append(place)
}

// Every await of the program has to wait for a function that has a limit.
var awaitsWithoutALimit: [String] = []
var awaitsWithALimit: [String] = []
for place in awaitsOfTheProgramOnly {
    let candidates = functionsByFile[place.file] ?? []
    // the function that is waited for: the one of the same name in the file
    // of the await, or the one of the type of the object
    var found: Function? = nil
    // the type of the thing that is waited for: it says which function it is
    var type: String? = nil
    if !place.qualifier.isEmpty {
        if allOwners.contains(place.qualifier) {
            type = place.qualifier
        } else if let file = sourceFiles.first(where: { $0.name == place.file }) {
            type = typeOfObject(named: place.qualifier, in: file)
        }
    }
    if let type = type {
        for file in sourceFiles {
            if let one = (functionsByFile[file.name] ?? []).first(where: { $0.name == place.name && $0.owner == type }) {
                found = one
                break
            }
        }
    }
    if found == nil {
        found = candidates.first { $0.name == place.name }
    }
    if found == nil {
        // or the name is enough
        for file in sourceFiles {
            if let one = (functionsByFile[file.name] ?? []).first(where: { $0.name == place.name }) {
                found = one
                break
            }
        }
    }
    guard let function = found else {
        awaitsWithoutALimit.append("\(place.file):\(place.line) waits for \(place.name), and that function is not in the program")
        continue
    }
    if let limit = limit(of: function, depth: 3) {
        awaitsWithALimit.append("\(place.file):\(place.line) waits for \(place.name): \(limit)")
    } else {
        awaitsWithoutALimit.append("\(place.file):\(place.line) waits for \(place.name), and that function has no limit of its own")
    }
}

for line in awaitsWithALimit.sorted() {
    print("  the wait of \(line)")
}
for line in awaitsWithoutALimit.sorted() {
    print("  the wait of \(line)")
}
ok("every wait of swift concurrency waits for a function that has a limit of its own"
   + (awaitsWithoutALimit.isEmpty ? "" : ": " + awaitsWithoutALimit.joined(separator: " | ")),
   awaitsWithoutALimit.isEmpty)
print("  the waits of swift concurrency: \(awaitsOfTheProgram.count)")
print("  the waits of the system that are not ours: \(awaitsOfTheSystem.count)")

// ---------------------------------------------------------------- the locks of the program

// The locks are not looked at as waits: a lock is a mutex and not a wait of
// a length of time. That reason is written down in the test of the rule.
//
// But two things about a lock are worth a check of their own, because both
// of them end the program:
//   - a lock that is let go and was not taken stops the program
//   - a lock that is taken and is not let go is a dead end
//
// The check does not know the paths of the program: it knows that a lock of
// a name has to be let go at least as many times as it is taken, and that
// every lock that is let go was taken before it in the same function.

let lockPattern = try! NSRegularExpression(pattern: "([A-Za-z_][A-Za-z0-9_.]*)\\.lock\\(\\s*\\)")
let unlockPattern = try! NSRegularExpression(pattern: "([A-Za-z_][A-Za-z0-9_.]*)\\.unlock\\(\\s*\\)")

// The locks of one piece of code: how many are taken, how many are let go,
// and the ones that do not make a pair.
func locks(of body: String) -> (taken: Int, letGo: Int, withoutALock: [String], withoutAnUnlock: [String]) {
    var taken = 0
    var letGo = 0
    var withoutALock: [String] = []
    var withoutAnUnlock: [String] = []
    var takenInIt: [String: Int] = [:]
    var letGoInIt: [String: Int] = [:]
    var takenBefore = Set<String>()
    for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
        // the words in a comment are not code
        let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        for match in lockPattern.matches(in: code, range: NSRange(location: 0, length: (code as NSString).length)) {
            guard let range = Range(match.range(at: 1), in: code) else { continue }
            let name = String(code[range])
            takenInIt[name, default: 0] += 1
            takenBefore.insert(name)
            taken += 1
        }
        for match in unlockPattern.matches(in: code, range: NSRange(location: 0, length: (code as NSString).length)) {
            guard let range = Range(match.range(at: 1), in: code) else { continue }
            let name = String(code[range])
            letGoInIt[name, default: 0] += 1
            letGo += 1
            if !takenBefore.contains(name) {
                withoutALock.append("lets \(name) go before it took it")
            }
        }
    }
    for name in takenInIt.keys.sorted() where (letGoInIt[name] ?? 0) < (takenInIt[name] ?? 0) {
        withoutAnUnlock.append("takes \(name) \(takenInIt[name] ?? 0) times and lets it go \(letGoInIt[name] ?? 0) times")
    }
    return (taken, letGo, withoutALock, withoutAnUnlock)
}

// A computed property: a property with a body of its own.
//
// The body of a property is not the body of a function, and the locks in it
// were not looked at.
//
// It was found the hard way: the program has 301 locks and the check
// counted 274. The ones that were missing were in the getters and in the
// setters of the properties - 28 of them, and every one of them was paired.
struct Property {
    let name: String
    let file: String
    let line: Int
    let body: String
}

func properties(of file: SourceFile) -> [Property] {
    let lines = file.text.split(separator: "\n", omittingEmptySubsequences: false)
    var offsets: [Int] = []
    var at = 0
    for line in lines { offsets.append(at); at += line.count + 1 }
    let pattern = try! NSRegularExpression(
        pattern: "^\\s*(?:(?:public|private|fileprivate|internal|open|final|static|class|override|mutating|convenience|required|nonisolated|distributed)\\s+)*(var|let)\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*(?::[^={]*)?\\{")
    var found: [Property] = []
    for (number, piece) in lines.enumerated() {
        let line = String(piece)
        guard let matcher = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let nameRange = Range(matcher.range(at: 2), in: line) else { continue }
        // where the body ends: the braces are counted
        var end = offsets[number]
        var depth = 0
        var started = false
        for index in number ..< lines.count {
            let piece = lines[index]
            depth += piece.filter { $0 == "{" }.count
            depth -= piece.filter { $0 == "}" }.count
            if piece.contains("{") { started = true }
            end = offsets[index] + piece.count
            if started && depth <= 0 { break }
        }
        let start = file.text.index(file.text.startIndex, offsetBy: offsets[number])
        let stop = file.text.index(file.text.startIndex, offsetBy: end)
        found.append(Property(name: String(line[nameRange]), file: file.name, line: number + 1,
                              body: String(file.text[start..<stop])))
    }
    return found
}

var locksTaken = 0
var locksLetGo = 0
var unlocksWithoutALock: [String] = []
var locksWithoutAnUnlock: [String] = []
for file in sourceFiles {
    // The number of the locks of the file: every one of them is counted
    // once, here. The scopes below count them again - a lock in a function
    // that is written inside another function is in two of them - and that
    // is why the two numbers are not added up.
    for line in file.text.split(separator: "\n", omittingEmptySubsequences: false) {
        let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        locksTaken += lockPattern.numberOfMatches(in: code, range: NSRange(location: 0, length: (code as NSString).length))
        locksLetGo += unlockPattern.numberOfMatches(in: code, range: NSRange(location: 0, length: (code as NSString).length))
    }
    for function in functionsByFile[file.name] ?? [] {
        let found = locks(of: body(of: function))
        for line in found.withoutALock {
            unlocksWithoutALock.append("\(file.name):\(function.name) \(line)")
        }
        for line in found.withoutAnUnlock {
            locksWithoutAnUnlock.append("\(file.name):\(function.name) \(line)")
        }
    }
    // the locks of the properties are the locks of the program too
    for property in properties(of: file) {
        let found = locks(of: property.body)
        for line in found.withoutALock {
            unlocksWithoutALock.append("\(file.name):\(property.name) (a property) \(line)")
        }
        for line in found.withoutAnUnlock {
            locksWithoutAnUnlock.append("\(file.name):\(property.name) (a property) \(line)")
        }
    }
}
ok("every lock that is let go was taken before it"
   + (unlocksWithoutALock.isEmpty ? "" : ": " + unlocksWithoutALock.joined(separator: " | ")),
   unlocksWithoutALock.isEmpty)
ok("every lock that is taken is let go at least as many times"
   + (locksWithoutAnUnlock.isEmpty ? "" : ": " + locksWithoutAnUnlock.joined(separator: " | ")),
   locksWithoutAnUnlock.isEmpty)
print("  the locks that are taken: \(locksTaken)")
print("  the locks that are let go: \(locksLetGo)")

// ---------------------------------------------------------------- the functions that nobody calls

// The functions that nobody calls are dead code: everybody looks at them
// and nobody calls them.
//
// The callbacks of the system are not ours: the system calls them, and it
// does it without saying the name. They are written down here, the same way
// the places that clear a timeout on purpose are written down.

let callbacksOfTheSystem = [
    // the delegate of the app and of its windows
    "applicationWillFinishLaunching", "applicationDidFinishLaunching",
    "applicationShouldTerminateAfterLastWindowClosed", "applicationShouldHandleReopen",
    "applicationWillTerminate", "applicationShouldTerminate",
    "windowWillClose", "windowShouldClose", "menuNeedsUpdate",
    // the manager of the network extension
    "request", "requestNeedsUserApproval",
    // swiftui
    "makeNSView", "updateNSView", "makeCoordinator", "textDidChange", "fileWrapper",
    // the delegate of a drop in swiftui: the protocol asks for them, so they
    // cannot be left out, and swiftui calls them when something is dragged
    // over a row and when it is let go
    "dropEntered", "dropUpdated", "dropExited", "performDrop",
    // the delegate of the session of the update
    "urlSession",
    // the delegate of the parser of a profile
    "parser", "foundCharacters", "foundCDATA", "didStartElement", "didEndElement",
]

// The callbacks that belong to a type of ours and are called by the system
// under the name of that type.
//
// The list above is written down by name, and the name of a callback of this
// kind belongs to every type of every program: so the exemption is written
// down with the type in front of it, and only a type of ours is let go.
let callbacksOfTheType: [String] = []

// Every declaration of a name, with the type it is written in.
//
// The count of the words is not enough to say that a function is called:
// a name that is also the name of something else (a property of another
// type) is counted as a use of the function, and the function that nobody
// calls hides behind it.
//
// It happened here: "kinds" is a function of the extension and a property of
// the app. The property is used nowhere, and the count of the words said
// that the function is used too - so the function that nobody called was
// not found.
//
// So the uses are counted by the type they belong to: a use of a name that
// is attached to another type is not a use of this one.
struct Declaration {
    let name: String
    let owner: String?        // the type it is written in, nil at the top
    let isAFunction: Bool
    let line: Int
    // it is a member of the type and not a local variable of a function
    let isMember: Bool
}

func declarations(of file: SourceFile) -> [Declaration] {
    let pattern = try? NSRegularExpression(
        pattern: "^\\s*(?:@[A-Za-z_][A-Za-z0-9_]*\\s+)*(?:(?:public|private|fileprivate|internal|open|final|static|class|override|mutating|convenience|required|nonisolated|distributed|weak|lazy)\\s+)*(func|var|let|class|struct|enum|actor|case)\\s+([A-Za-z_][A-Za-z0-9_]*)")
    var found: [Declaration] = []
    let types = typeDeclarations(of: file.text)
    let owners = ownersByLine(of: file)
    let lines = file.text.split(separator: "\n", omittingEmptySubsequences: false)
    for (number, piece) in lines.enumerated() {
        let text = String(piece)
        guard let matcher = pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let keywordRange = Range(matcher.range(at: 1), in: text),
              let nameRange = Range(matcher.range(at: 2), in: text) else { continue }
        var owner: String? = nil
        for type in types where type.line <= number + 1 { owner = type.name }
        // A member of a type is written at the level of the type: four
        // spaces, or a tab. A local variable of a function is written
        // deeper, and it belongs to the function and not to the type.
        //
        // The count of the spaces is exact: a local variable of a function
        // of a function is written with eight of them, and it is not a
        // member of the type.
        //
        // It matters here: a local variable called "fileName" is not the
        // declaration of the property "fileName", and the check of the
        // properties counted the local variable as a use of nothing at all.
        var isMember = false
        if owners[number + 1] != nil {
            if text.hasPrefix("\t") {
                isMember = true
            } else {
                var spaces = 0
                while spaces < text.count, text[text.index(text.startIndex, offsetBy: spaces)] == " " {
                    spaces += 1
                }
                isMember = spaces == 4
            }
        }
        found.append(Declaration(name: String(text[nameRange]), owner: owner,
                                  isAFunction: String(text[keywordRange]) == "func",
                                  line: number + 1, isMember: isMember))
    }
    return found
}

// The uses of a name, and the type they belong to.
//
// A use is a place where the name is written in the code, and it is not:
//   - the declaration of the function itself
//   - the declaration of something else with the same name
//   - a place where the name is attached to another type
//
// A name in a comment is not a use: the comments are taken away first. A
// method that is given to a button as a value is a use: it has no
// parentheses around it, and the program would not work without it.
//
// The places are gathered once for the whole program, and the uses of a
// name are looked up in them: a program of a hundred thousand words is not
// walked again for every function of it.
struct Occurrence {
    let file: String
    let line: Int
    let qualifier: String?           // the type it is attached to, nil when it is not
    let declaration: Declaration?    // the declaration of that name on that line
    let isTheDeclaredName: Bool      // the name of the declaration itself
    let isUsedLikeACall: Bool        // it is written like a call of it
    let owner: String?               // the type that is open at this line
    let isWritten: Bool              // it is written: a value is given to it
}

// A name is used like a call of it when it is written like one:
//
//   name(...)          a call
//   name { ... }       a call with a trailing closure
//   Type.name          a member of a type
//   label: name        a method that is given to something as a value
//   = name             a function that is put in a place
//
// A name in the middle of a sentence is not a use of anything: "two kinds
// of traffic" is not a call of "kinds".
//
// It happened here: the name of a function that nobody calls was written in
// three sentences of the tests ("two kinds of traffic"), and the count of
// the words said that the function is used.
func isUsedLikeACall(name: String, at range: Range<String.Index>, in line: String) -> Bool {
    let after = line[range.upperBound...]
    var index = after.startIndex
    while index < after.endIndex, after[index] == " " { index = after.index(after: index) }
    if index < after.endIndex, after[index] == "(" || after[index] == "{" { return true }
    var head = String(line[line.startIndex..<range.lowerBound])
    while let last = head.last, last == " " || last == "\t" { head = String(head.dropLast()) }
    guard let last = head.last else { return false }
    return last == "." || last == ":" || last == "=" || last == ","
}

// The type that is open at each line of a file.
//
// The lines of the file are read one by one, and the type that is open at
// the line is the type that is written there. A type ends when the braces
// of it are closed, and what is written after that belongs to the type that
// comes next.
//
// The types are the ones that are written out: struct, class, enum and
// actor. A protocol is not one of them: a protocol says what a type has to
// have, and the type that follows it has it. They are the words of the
// program, not the program.
func ownersByLine(of file: SourceFile) -> [Int: String?] {
    var found: [Int: String?] = [:]
    var stack: [(name: String, depth: Int)] = []
    var depth = 0
    let typePattern = try! NSRegularExpression(
        pattern: "^\\s*(?:(?:public|private|fileprivate|internal|open|final|indirect)\\s+)*(?:enum|class|struct|actor)\\s+([A-Za-z_][A-Za-z0-9_]*)")
    let lines = file.text.split(separator: "\n", omittingEmptySubsequences: false)
    for (number, piece) in lines.enumerated() {
        let line = String(piece)
        if let matcher = typePattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let nameRange = Range(matcher.range(at: 1), in: line) {
            stack.append((String(line[nameRange]), depth))
        }
        found[number + 1] = stack.last?.name
        for character in line {
            if character == "{" { depth += 1 }
            if character == "}" {
                depth -= 1
                while let last = stack.last, last.depth >= depth {
                    stack.removeLast()
                }
            }
        }
    }
    return found
}

// The places where every name of the program is written down.
func gatherOccurrences() -> [String: [Occurrence]] {
    var found: [String: [Occurrence]] = [:]
    let wordPattern = try! NSRegularExpression(pattern: "([A-Za-z_][A-Za-z0-9_]*)")
    for file in sourceFiles + testFiles {
        let stripped = code(of: file.text)
        let lines = stripped.split(separator: "\n", omittingEmptySubsequences: false)
        let declarationsOfTheFile = declarations(of: file)
        let ownersOfTheFile = ownersByLine(of: file)
        for (number, piece) in lines.enumerated() {
            let line = String(piece)
            let onThisLine = declarationsOfTheFile.filter { $0.line == number + 1 }
            var seenOnThisLine = 0
            for match in wordPattern.matches(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
                guard let range = Range(match.range(at: 1), in: line) else { continue }
                let name = String(line[range])
                // the name of a type it is attached to: "Type.name"
                var head = String(line[line.startIndex..<range.lowerBound])
                while let last = head.last, last == " " || last == "\t" { head = String(head.dropLast()) }
                var qualifier: String? = nil
                if head.hasSuffix(".") {
                    head = String(head.dropLast())
                    var name = ""
                    for character in head.reversed() {
                        if character.isLetter || character.isNumber || character == "_" {
                            name.insert(character, at: name.startIndex)
                        } else {
                            break
                        }
                    }
                    qualifier = String(name)
                }
                let declaration = onThisLine.first { $0.name == name }
                let isTheDeclaredName = declaration != nil && seenOnThisLine == 0
                if declaration != nil { seenOnThisLine += 1 }
                // is the name written? a value is given to it: it is in front
                // of a colon, or it is behind an equals sign.
                //
                //   name: value          a parameter of a call
                //   thing.name = value   a writing of it
                var isWritten = false
                let after = line[range.upperBound...]
                var index = after.startIndex
                while index < after.endIndex, after[index] == " " { index = after.index(after: index) }
                if index < after.endIndex, after[index] == ":" || after[index] == "=" {
                    // a "::" is not a writing, and a name that is behind a
                    // dot is not a writing of itself but of the member
                    let before = line[line.startIndex..<range.lowerBound]
                    if !(before.hasSuffix(".") || before.hasSuffix(":")) {
                        isWritten = true
                    }
                }
                found[name, default: []].append(
                    Occurrence(file: file.name, line: number + 1, qualifier: qualifier,
                              declaration: declaration, isTheDeclaredName: isTheDeclaredName,
                              isUsedLikeACall: isUsedLikeACall(name: name, at: range, in: line),
                              owner: ownersOfTheFile[number + 1] ?? nil,
                              isWritten: isWritten))
            }
        }
    }
    return found
}

var occurrences = gatherOccurrences()

// The number of the uses of a name, the uses that belong to another type
// left out.
func uses(of name: String, of owner: String?) -> Int {
    var count = 0
    for occurrence in occurrences[name] ?? [] {
        // a declaration of that name is not a use of it
        if occurrence.declaration != nil, occurrence.isTheDeclaredName { continue }
        // a name in the middle of a sentence is not a use of anything
        if !occurrence.isUsedLikeACall { continue }
        // a use that is attached to another type is not a use of this one
        if let qualifier = occurrence.qualifier,
           allOwners.contains(qualifier), qualifier != owner { continue }
        count += 1
    }
    return count
}

var nobodyCalls: [String] = []
var functionsOfTheProgram = 0
var namesInMoreThanOnePlace: [String] = []
var namesSeen: [String: Int] = [:]
for file in sourceFiles {
    for function in functions(of: file) {
        functionsOfTheProgram += 1
        if function.isOverride { continue }
        // the objective c runtime calls an @objc function by its name
        if function.isObjc { continue }
        if callbacksOfTheSystem.contains(function.name) { continue }
        // a callback of the system that belongs to one of our own types
        if let owner = function.owner,
           callbacksOfTheType.contains("\(owner).\(function.name)") { continue }
        namesSeen[function.name, default: 0] += 1
        let usesOfIt = uses(of: function.name, of: function.owner)
        if usesOfIt == 0 {
            nobodyCalls.append("\(file.name):\(function.line) \(function.name)")
        }
    }
}
for (name, count) in namesSeen.sorted(by: { $0.key < $1.key }) where count > 1 {
    namesInMoreThanOnePlace.append("\(name) (\(count) places)")
}
ok("every function of the program is called by somebody"
   + (nobodyCalls.isEmpty ? "" : ": " + nobodyCalls.joined(separator: " | ")),
   nobodyCalls.isEmpty)
print("  the functions of the program: \(functionsOfTheProgram)")
print("  the functions that nobody calls: \(nobodyCalls.count)")
print("  the names that are written in more than one place: \(namesInMoreThanOnePlace.count)")
for line in namesInMoreThanOnePlace {
    print("  the name \(line)")
}
for line in nobodyCalls.sorted() {
    print("  nobody calls \(line)")
}

// ---------------------------------------------------------------- the properties that nobody reads

// The properties of the program that nobody reads are dead code too.
//
// The check of the functions did not look at them, and one of them was found
// by hand: the property "kinds" of InterfaceList was written and read
// nowhere. It was removed with the other six things that nobody called, and
// the check that would have found it did not exist.
//
// So the properties are looked at now, with the same rules as the functions:
// a name is counted by the type it belongs to, and a name in the middle of
// a sentence is not a use of anything.
//
// A property is a member of a type: it is written inside the body of one,
// and it is not a local variable of a function. A local variable is not
// dead code when it is not read: it may be there for the compiler, and it
// lives and dies inside one function. Only the members of the types are
// looked at.
struct MemberProperty {
    let name: String
    let owner: String?      // the type it belongs to, nil when it is at the top
    let file: String
    let line: Int
    // the framework reads it and the code does not: it is not dead code
    let isReadByTheFramework: Bool
}

// The properties that the framework reads and the code does not.
//
// Two of them are read by the compiler and not by the program:
//
//   - the property wrappers: @ObservedObject, @State, @Environment,
//     @Binding, @Published and the rest. The view is given the property and
//     the framework reads it when the view is drawn. The name of it is not
//     written anywhere else, and it is not dead code.
//   - the members of a type that is Codable: the code that reads them is
//     made by the compiler, and the name of the member is not written
//     anywhere else.
//
// It happened here: the check said that thirty properties were read by
// nobody, and every one of them was a property wrapper of a view.
let propertyWrappersOfTheFramework: Set<String> = [
    "ObservedObject", "Environment", "State", "Binding", "Published",
    "StateObject", "FocusState", "AppStorage", "SceneStorage", "Namespace",
    "NSApplicationDelegateAdaptor",
]

// The types that the compiler makes the code for.
func codableTypes(in file: SourceFile) -> Set<String> {
    var found: Set<String> = []
    let pattern = try! NSRegularExpression(
        pattern: "(?:struct|enum|class)\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*:[^{]*\\bCodable\\b")
    for line in file.text.split(separator: "\n", omittingEmptySubsequences: false) {
        let text = String(line)
        guard let matcher = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let nameRange = Range(matcher.range(at: 1), in: text) else { continue }
        found.insert(String(text[nameRange]))
    }
    return found
}

// The members that a protocol asks the types that follow it to have.
//
// A protocol says what a type has to have, and the framework reads those
// members: the name of them is not written anywhere else in the program,
// and they are not dead code.
//
// It happened here: "readableContentTypes" is a member of the type
// RulesDocument, and it is written in no other place of the program. The
// check said that it was read by nobody. The compiler was asked, and it
// said that without that member the type does not follow the protocol
// FileDocument any more - so the framework reads it.
//
// The table is proved with the compiler in the self proof of the round, and
// every name in it is checked there.
let membersOfTheProtocols: [String: Set<String>] = [
    "FileDocument": ["readableContentTypes", "writableContentTypes"],
    "View": ["body"],
    "ObservableObject": [],
    "Identifiable": ["id"],
]

// The types that follow a protocol, and the members that the protocol asks
// them to have.
func protocolsOfTheFile(_ file: SourceFile) -> [String: Set<String>] {
    var found: [String: Set<String>] = [:]
    let pattern = try! NSRegularExpression(
        pattern: "(?:struct|enum|class|extension)\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*:[^{]*\\b([A-Za-z_][A-Za-z0-9_]*)\\b")
    for line in file.text.split(separator: "\n", omittingEmptySubsequences: false) {
        let text = String(line)
        for matcher in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let typeRange = Range(matcher.range(at: 1), in: text),
                  let protocolRange = Range(matcher.range(at: 2), in: text) else { continue }
            let protocolName = String(text[protocolRange])
            guard let members = membersOfTheProtocols[protocolName] else { continue }
            let typeName = String(text[typeRange])
            found[typeName, default: []].formUnion(members)
        }
    }
    return found
}

// The members of the types of a file.
//
// The lines of the file are read one by one, and the type that is open at
// the line is the type the member belongs to. A type ends when the braces
// of it are closed, and the members of the next type belong to it.
//
// The members of a protocol are not looked at: a protocol says what a type
// has to have, and the type that follows it has it. They are the words of
// the program, not the program.
func memberProperties(of file: SourceFile) -> [MemberProperty] {
    var found: [MemberProperty] = []
    let lines = code(of: file.text).split(separator: "\n", omittingEmptySubsequences: false)
    let owners = ownersByLine(of: file)
    let codable = codableTypes(in: file)
    let protocols = protocolsOfTheFile(file)
    let memberPattern = try! NSRegularExpression(
        pattern: "^\\s{4}(?:(?:@[A-Za-z_][A-Za-z0-9_]*\\s*)*|(?:(?:public|private|fileprivate|internal|open|final|static|class|override|mutating|convenience|required|nonisolated|distributed|weak|lazy|unowned)\\s+))*(var|let)\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*(?::|=|\\{)")
    // the property wrappers that the framework reads
    let wrapperPattern = try! NSRegularExpression(
        pattern: "@([A-Za-z_][A-Za-z0-9_]*)")
    for (number, piece) in lines.enumerated() {
        let line = String(piece)
        // the members of the type that is open
        if let matcher = memberPattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let nameRange = Range(matcher.range(at: 2), in: line) {
            let owner = owners[number + 1] ?? nil
            let name = String(line[nameRange])
            // is it a property wrapper? the framework reads it
            var isWrapper = false
            for wrapper in wrapperPattern.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard let wrapperRange = Range(wrapper.range(at: 1), in: line) else { continue }
                if propertyWrappersOfTheFramework.contains(String(line[wrapperRange])) {
                    isWrapper = true
                }
            }
            // is the type of it one that the compiler makes the code for?
            let isCodable = owner.map { codable.contains($0) } ?? false
            // does a protocol ask the type of it to have that member? the
            // framework reads it
            let isOfTheProtocol = owner.map { protocols[$0]?.contains(name) ?? false } ?? false
            found.append(MemberProperty(name: name, owner: owner,
                                        file: file.name, line: number + 1,
                                        isReadByTheFramework: isWrapper || isCodable || isOfTheProtocol))
        }
    }
    return found
}

// The uses of a property, the ones that belong to another type left out.
//
// The uses of a property are counted apart from the uses of the functions of
// the same name: a property and a function can have the same name, and one
// of them being used does not mean that the other one is.
//
// It happened here: "kinds" was a function of the extension and a property
// of the app. The property was used nowhere, and the count of the words
// said that the function was used too - so the function that nobody called
// was not found.
//
// A use of a property is a place where the name is written in the code and
// is not the place where it is declared. The shape of the place is not
// looked at: a property is read as a word, and a function is called as a
// word and a parenthesis, but a property is also read as "Type.name" and
// as "name," and a function is also given to something as a value. The
// shape cannot tell the two apart, and the owner can: a name that is
// attached to another type is not a use of this one.
//
// A name that is written without a type belongs to the type that is written
// around it. A property of one type is not read by the code of another
// type that happens to have a property of the same name: the two are read
// as one name, and the code of one of them is not a use of the other.
//
// It happened here: every view of the program has a member called "body",
// and the view does not read its own body: the framework does. The count of
// the words said that the body of every view was read by the view next to
// it, and the property that nobody reads was not found.
func usesOfProperty(_ property: MemberProperty) -> Int {
    var count = 0
    for occurrence in occurrences[property.name] ?? [] {
        // the declaration of it is not a use of it
        if let declaration = occurrence.declaration, declaration.isMember,
           occurrence.isTheDeclaredName { continue }
        // a use that is attached to another type is not a use of this one
        if let qualifier = occurrence.qualifier {
            if allOwners.contains(qualifier) {
                // it is attached to a type that is not this one
                if qualifier != property.owner { continue }
            }
            // it is attached to something that is not a type: it is an
            // object, and the type of the object is not written in that
            // place. The use may be of this property or of another one with
            // the same name, and there is no way to tell. It is counted for
            // every one of them: the check would rather leave a dead
            // property alone than say that a property that is read is dead.
            //
            // It happened here: "parent.isInvalid" is the reading of a
            // property of a view, and the type of "parent" is not written
            // in that place. The check said that the property was read by
            // nobody, and it was read.
        } else if let ownerHere = occurrence.owner, let owner = property.owner {
            // a name without a type belongs to the type around it
            if ownerHere != owner { continue }
        }
        // the declaration of a member of another type with the same name is
        // not a use of this one: it is the name of that other thing
        if let declaration = occurrence.declaration, declaration.isMember,
           !occurrence.isTheDeclaredName { continue }
        count += 1
    }
    return count
}

var nobodyReads: [String] = []
var writtenButNotRead: [String] = []
var propertiesOfTheProgram = 0
var propertiesReadByTheFramework = 0
var propertyNamesInMoreThanOnePlace: [String] = []
var propertyNamesSeen: [String: Int] = [:]
for file in sourceFiles {
    for property in memberProperties(of: file) {
        // the framework reads it: it is not dead code, and it is not ours to
        // judge
        if property.isReadByTheFramework {
            propertiesReadByTheFramework += 1
            continue
        }
        propertiesOfTheProgram += 1
        propertyNamesSeen[property.name, default: 0] += 1
        let usesOfIt = usesOfProperty(property)
        if usesOfIt == 0 {
            // nobody reads it. is somebody writing it?
            //
            // A property that nobody writes and nobody reads is dead code:
            // it can be removed and nothing changes.
            //
            // A property that somebody writes and nobody reads is something
            // else: the writing of it says that somebody wanted it to be
            // read, and it is not read. That is a thing that was started and
            // not finished, and it is not for the check to remove.
            //
            // It happened here: the view of the patterns takes a flag that
            // says "there is something wrong in here" and draws a red frame
            // around the box. The flag is written by the caller and read by
            // nobody: the red frame was never drawn. The check found it, and
            // the check did not remove it: what it is for is to be finished,
            // and that is a change of the program and not of the book of
            // the tests.
            let isWritten = (occurrences[property.name] ?? []).contains { occurrence in
                if occurrence.declaration != nil, occurrence.isTheDeclaredName { return false }
                return occurrence.isWritten
            }
            if isWritten {
                writtenButNotRead.append("\(file.name):\(property.line) \(property.owner ?? "-").\(property.name)")
            } else {
                nobodyReads.append("\(file.name):\(property.line) \(property.owner ?? "-").\(property.name)")
            }
        }
    }
}
for (name, count) in propertyNamesSeen.sorted(by: { $0.key < $1.key }) where count > 1 {
    propertyNamesInMoreThanOnePlace.append("\(name) (\(count) places)")
}
ok("every property of the program is read by somebody"
   + (nobodyReads.isEmpty ? "" : ": " + nobodyReads.joined(separator: " | ")),
   nobodyReads.isEmpty)
print("  the properties of the program: \(propertiesOfTheProgram)")
print("  the properties that the framework reads: \(propertiesReadByTheFramework)")
print("  the properties that nobody reads: \(nobodyReads.count)")
print("  the properties that are written and never read: \(writtenButNotRead.count)")
print("  the names of the properties that are written in more than one place: \(propertyNamesInMoreThanOnePlace.count)")
for line in nobodyReads.sorted() {
    print("  nobody reads \(line)")
}
for line in writtenButNotRead.sorted() {
    print("  nobody reads \(line) but somebody writes it")
}

if fails == 0 {
    print("the values of the waits: ALL PASS")
} else {
    print("the values of the waits:", fails, "FAILED")
    exit(1)
}
