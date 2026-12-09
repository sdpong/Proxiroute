// The editor of the rules was not usable.
//
// The list of the names of a rule was read again for every pair of the list,
// and the editor asks for the list many times: once for the marks of the box,
// once for the list of what is wrong under it, once for the frame around the
// box, and once more for every time the app says something - the traffic of
// the machine is read once a second.
//
// These tests are about two things: that the check of a long list is quick,
// and that it says the same things as the slow way said. The slow way is
// written out again in this file, so that the two are not the same thing
// twice.
import Foundation

var fails = 0
func t(_ name: String, _ got: Bool, _ expected: Bool) { if got != expected { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }
func eq<T: Equatable>(_ name: String, _ got: T, _ expected: T) { if got != expected { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// MARK: - the slow way, written out again here

// the rule of the star, written again so that the test does not ask the code
// it is testing
func referenceGlob(_ pattern: String, _ text: String) -> Bool {
    let p = Array(pattern)
    let t = Array(text)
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

// does the cover cover the name?
func referenceCovers(_ cover: String, _ other: String) -> Bool {
    guard cover.contains("*"), cover != "*", !other.contains("*") else { return false }
    if referenceGlob(cover, other) { return true }
    if cover.hasPrefix("*."), other == String(cover.dropFirst(2)) { return true }
    return false
}

// the names of the list that another name of the list already covers, the
// slow way: every name is compared with every other name
func referenceCovered(_ text: String) -> [String] {
    let entries = RulePatternValidator.entries(text,
                                               separators: RulePatternValidator.hostSeparators,
                                               keepRangesTogether: true)
    var covered: [String] = []
    for i in entries.indices {
        let a = entries[i].text.lowercased()
        guard RulePatternValidator.isDomain(a) else { continue }
        for j in entries.indices where j != i {
            let b = entries[j].text.lowercased()
            guard a != b, RulePatternValidator.isDomain(b) else { continue }
            if referenceCovers(b, a) {
                covered.append(entries[i].text)
                break
            }
        }
    }
    return covered
}

// the names that the check of the list marks as covered
func markedCovered(_ text: String) -> [String] {
    return RulePatternValidator.checkHosts(text)
        .filter { $0.problems.contains(.redundant) }
        .map { $0.text }
}

// MARK: - the check says the same things as the slow way

let tricky = """
*.github.com
github.com
*google*
google.com
*.google.com
GITHUB.COM
gitlab.com
192.168.1.*
192.168.1.7
10.0.0.1-10.0.0.9
10.0.0.5
*
my-site.com
*.my-site.com
"""

eq("the slow way finds the names that are covered",
   referenceCovered(tricky).sorted(),
   markedCovered(tricky).sorted())

eq("the slow way and the check find the same names",
   referenceCovered(tricky).count,
   markedCovered(tricky).count)

t("the check marks the apex of a wildcard", markedCovered(tricky).contains("github.com"), true)
t("the check marks the name inside a wildcard", markedCovered(tricky).contains("google.com"), true)
t("the check does not mark the wildcard itself", markedCovered(tricky).contains("*.github.com"), false)
t("the check does not mark a name that is not covered", markedCovered(tricky).contains("gitlab.com"), false)
t("the check does not mark an address", markedCovered(tricky).contains("192.168.1.7"), false)

// a list that is long enough to have many names in it
let longList = (0..<120).map { i -> String in
    "*.site\(i).example.com\nsite\(i).example.com"
}.joined(separator: "\n")

eq("the long list says the same things as the slow way",
   referenceCovered(longList).sorted(),
   markedCovered(longList).sorted())

eq("half of the long list is covered", markedCovered(longList).count, 120)

// a list where the names are in another order: the first cover in the list
// is the one that is said
let inOrder = "site1.example.com\n*.site1.example.com\n*.other.com"
eq("the first cover in the list is the one that is said",
   RulePatternValidator.checkHosts(inOrder)[0].notes.first,
   "covered by \"*.site1.example.com\"")

// MARK: - the quick look before the match

// the quick look says no when the name cannot be covered at all. It must
// never say no when the name can be covered.
let covers = ["*.example.com", "*google*", "site.*.com", "a*b*c", "*.a.b.c", "exact.com"]
let names = ["example.com", "x.example.com", "google.com", "site.foo.com", "abc", "a.b.c",
             "exact.com", "nothing.org", "axbxc", "site..com"]
for cover in covers {
    for name in names {
        let quick = RulePatternValidator.couldCover(cover, name)
        let real = referenceCovers(cover, name)
        if real {
            t("the quick look does not lose a cover of \(cover) over \(name)", quick, true)
        }
    }
}

t("the quick look says no for a name that ends elsewhere",
   RulePatternValidator.couldCover("*.example.com", "nothing.org"), false)
t("the quick look says no for a name that begins elsewhere",
   RulePatternValidator.couldCover("site.*.com", "other.org"), false)
t("the quick look says yes for the apex of a wildcard",
   RulePatternValidator.couldCover("*.example.com", "example.com"), true)
t("the quick look says yes for a name in the middle of a wildcard",
   RulePatternValidator.couldCover("*google*", "google.com"), true)

// the cover says the same thing as the slow way
for cover in covers {
    for name in names {
        t("the cover of \(cover) over \(name) is the same as the slow way",
          RulePatternValidator.domainCovers(cover, name),
          referenceCovers(cover, name))
    }
}

// MARK: - the lookup of the other rules

// the lookup of the pattern that names a host, the way it is asked now that
// the order of the patterns is made once, says the same thing as the way
// that asks for the order every time
let index = RuleNameIndexBuilder.build([
    RuleNameSource(id: "a", name: "one", entries: "*.example.com; github.com; *.google.com", enabled: true),
    RuleNameSource(id: "b", name: "two", entries: "gitlab.com; *bing*", enabled: true)
], separators: RulePatternValidator.hostSeparators, keepRangesTogether: true)

let ordered = RulePatternMatch.sortedPatterns(index.enabledEntries)
for host in ["example.com", "github.com", "gitlab.com", "google.com", "bing.com", "nothing.org"] {
    eq("the lookup of \(host) is the same in both ways",
       RulePatternMatch.hostPattern(host: host, patterns: ordered),
       RulePatternMatch.hostPattern(host: host, entries: index.enabledEntries))
}

// MARK: - the check of a long list is quick
//
// The list of the names of a rule was read again for every pair of the list.
// The list of a thousand names took eight seconds, and the list of three
// thousand took a minute and a half. The editor of the rules asks for the
// list many times, and it was not usable.
//
// The numbers are not tight on purpose: the machine that runs the tests may
// be busy. The old way was five times over the first number and two times
// over the second one.

// a list of the shape a real rule has: many names with a star in them and
// few without
func listOf(stars: Int, plain: Int) -> String {
    var parts: [String] = []
    for i in 0..<stars { parts.append("*.star\(i).example.com") }
    for i in 0..<plain { parts.append("plain\(i).example.com") }
    return parts.joined(separator: "\n")
}

// a call before the measurement, so that the first call does not pay for the
// reading of the strings the first time
_ = RulePatternValidator.checkHosts("warm.up.example.com")

let start = Date()
_ = RulePatternValidator.checkHosts(listOf(stars: 1000, plain: 20))
let elapsed = Date().timeIntervalSince(start) * 1000
t("the check of a thousand names is quick", elapsed < 1500, true)

// the shape where half of the names have a star in them: the old way read
// every name again for every other name, and this is where it was worst
let halfWithStars = (0..<300).map { i -> String in
    "*.site\(i).example.com\nsite\(i).example.com"
}.joined(separator: "\n")

let startHalf = Date()
_ = RulePatternValidator.checkHosts(halfWithStars)
let elapsedHalf = Date().timeIntervalSince(startHalf) * 1000
t("the check of six hundred names with a star in them is quick", elapsedHalf < 1200, true)

if fails > 0 {
    print("\(fails) test(s) failed")
    exit(1)
}
print("rule pattern speed tests passed")
