import Foundation

// How a rule that names a program is read.
//
// The name of a program is the name of the file that is run, and a program
// that is built on chromium or electron has helpers of its own: the pages are
// drawn by "Chrome Helper (Renderer)" and not by "Chrome". The name of the app
// is the beginning of the name of the helper, and that is how the rules of
// the other programs are written: "chrome" is meant to catch every chrome,
// and Proxifier reads it that way too - which is what makes a profile of
// Proxifier usable here without being rewritten by hand.
//
// So a name is read in one of two ways, and both of them work:
//
//   - a name without a star is the beginning of the name of the program:
//     "Tabbit Browser" catches "Tabbit Browser Helper (Renderer)";
//   - a name with a star is a glob: "Tabbit*Helper*" catches it as well, and
//     "com.tab-browser.Tabbit*" catches the bundle id of the app and of every
//     helper of it.
//
// The rule behind a door is one rule: the extension that carries the traffic
// and the app that says which rule names which program have to answer the
// same way, so the reading lives here and not twice.
enum ProgramPattern {

    // Whether the program with that name is the one the pattern names.
    static func matches(pattern: String, name: String) -> Bool {
        return matches(pattern: Array(pattern.lowercased()), name: Array(name.lowercased()))
    }

    static func matches(pattern: [Character], name: [Character]) -> Bool {
        if pattern.contains("*") { return globMatch(pattern, name) }
        return beginsWithName(pattern, name)
    }

    // The name begins with the pattern, and what follows is a word of its own.
    //
    // "Tabbit Browser" is the beginning of "Tabbit Browser Helper (Renderer)",
    // and "com.tab-browser.Tabbit" is the beginning of
    // "com.tab-browser.Tabbit.helper.renderer": the space and the dot are what
    // tell them apart from a name that only begins with the same letters.
    //
    // That is what keeps a rule that names "X" away from "Xcode Helper": the
    // name of a program and the names of its helpers begin with the name of
    // the program and a separator, and not with the name of the program and
    // any letter at all.
    static func beginsWithName(_ pattern: [Character], _ name: [Character]) -> Bool {
        guard pattern.count <= name.count else { return false }
        for index in 0..<pattern.count where pattern[index] != name[index] { return false }
        guard pattern.count < name.count else { return true }
        let next = name[pattern.count]
        return next == " " || next == "\t" || next == "\n"
            || next == "." || next == "(" || next == "/" || next == "\\"
    }

    // Wildcard match, the way the matcher of the extension does it: the stars
    // stand for any number of characters, the rest has to be there, and the
    // pattern is anchored at both ends.
    static func globMatch(_ pattern: String, _ text: String) -> Bool {
        return globMatch(Array(pattern.lowercased()), Array(text.lowercased()))
    }

    static func globMatch(_ p: [Character], _ t: [Character]) -> Bool {
        var pi = 0
        var ti = 0
        var star = -1
        var mark = 0
        while ti < t.count {
            if pi < p.count, p[pi] == t[ti] {
                pi += 1
                ti += 1
            } else if pi < p.count, p[pi] == "*" {
                star = pi
                mark = ti
                pi += 1
            } else if star != -1 {
                pi = star + 1
                mark += 1
                ti = mark
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}
