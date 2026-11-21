// The numbers that reach a socket or a poll.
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
for (_, value) in ProcessInfo.processInfo.environment
    .filter({ $0.key.hasPrefix("PROXIRoute_") })
    .sorted(by: { $0.key < $1.key }) {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: value, isDirectory: &isDirectory),
          isDirectory.boolValue else { continue }
    for url in files(of: URL(fileURLWithPath: absolutePath(of: value))) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
        sourceFiles.append(SourceFile(name: url.lastPathComponent, text: text, owners: Set(owners(of: text))))
    }
}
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
    let line: Int
    let owner: String?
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
    for (number, line) in lines.enumerated() {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let marker = trimmed.range(of: "func ") else { continue }
        let after = trimmed[marker.upperBound...]
        let name = after.prefix(while: { $0.isLetter || $0.isNumber || $0 == "_" })
        guard !name.isEmpty else { continue }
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
        found.append(Function(file: file.name, name: String(name), offset: offsets[number],
                              line: number + 1, owner: owner,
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
func typeOfObject(named name: String, in file: SourceFile) -> String? {
    let pattern = try? NSRegularExpression(
        pattern: "(?:let|var)\\s+\(name)\\s*(?::\\s*([A-Za-z_][A-Za-z0-9_]*))?\\s*=\\s*([A-Za-z_][A-Za-z0-9_]*)")
    for line in file.text.split(separator: "\n", omittingEmptySubsequences: false) {
        let text = String(line)
        guard let matcher = pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
        if let range = Range(matcher.range(at: 1), in: text), !range.isEmpty {
            return String(text[range])
        }
        if let range = Range(matcher.range(at: 2), in: text) {
            return String(text[range])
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

if fails == 0 {
    print("the values of the waits: ALL PASS")
} else {
    print("the values of the waits:", fails, "FAILED")
    exit(1)
}
