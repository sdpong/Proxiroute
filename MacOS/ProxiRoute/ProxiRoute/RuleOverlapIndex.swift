import Foundation

// The rules that name the same thing as the entry of another rule.
//
// The list marks an entry with the number of the rule that names it as well.
// The number is the number of the rule in the list: the same number the
// column of the numbers shows.
//
// Two names are of a kind when they are the same name, or when one of them
// covers the other: a wildcard that covers a name covers it in the matcher
// too, so the two rules reach the same traffic.
//
// An entry that is said twice in the same rule is not marked: the editor says
// that one is wrong, and the list has to say where the name is said again.
struct RuleOverlapIndex {

    // The numbers of the rules that name the same thing, for every entry of
    // every rule: the outer number is the rule and the inner one the entry.
    private var numbers: [[[Int]]]

    init(ruleEntries: [[String]]) {
        var built: [[[Int]]] = []
        for (rule, entries) in ruleEntries.enumerated() {
            var ofRule: [[Int]] = []
            for entry in entries {
                var found: [Int] = []
                for (other, otherEntries) in ruleEntries.enumerated() where other != rule {
                    if otherEntries.contains(where: { RuleOverlapIndex.namesTheSame($0, entry) }) {
                        found.append(other + 1)
                    }
                }
                ofRule.append(found)
            }
            built.append(ofRule)
        }
        numbers = built
    }

    // The numbers of the rules that name the same thing as this entry.
    func numbers(ofEntry entry: Int, inRule rule: Int) -> [Int] {
        guard rule < numbers.count, entry < numbers[rule].count else { return [] }
        return numbers[rule][entry]
    }

    // The numbers of the rules that name the same thing, for every entry of
    // this rule.
    func numbers(inRule rule: Int) -> [[Int]] {
        guard rule < numbers.count else { return [] }
        return numbers[rule]
    }

    // Two names are of a kind when they are the same name, or when one of
    // them covers the other.
    static func namesTheSame(_ a: String, _ b: String) -> Bool {
        let first = a.lowercased()
        let second = b.lowercased()
        if first == second { return true }
        return RulePatternValidator.domainCovers(first, second)
            || RulePatternValidator.domainCovers(second, first)
    }
}
