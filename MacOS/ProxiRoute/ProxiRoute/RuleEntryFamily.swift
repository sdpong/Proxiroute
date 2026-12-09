import Foundation

// The family of an entry.
//
// A rule often names things that belong together: the programs of one maker,
// the addresses of one network. A long list of names says nothing of that, so
// the entries of one family are given the same color and the eye finds them
// at once.
//
// The family of an entry is its head: the part of the name before the first
// wildcard, and for a name that begins with a wildcard the name under it.
//
//   *.zjtelecom.cn        zjtelecom
//   *.zjtelecom.com.cn    zjtelecom
//   134.96.**             134
//   134.109.**            134
//   10.140.**             10
//   172.19.**             172
//   com.tencent.qq        com.tencent
//   com.tencent.xinWeChat com.tencent
//   App Cleaner 8         App
//   App Cleaner Helper*   App
//
// A host is a family by its first name, a bundle id by the first two names
// (the maker and the name), and a name without dots by its first word.
//
// The family says nothing about whether two names match the same thing. It
// says that they look like they belong together, and the color is only a way
// to see it: it never means that a rule is wrong, and it is not the red or
// the yellow of the marks that say so.
enum RuleEntryFamily {

    // The family of one entry.
    //
    // The empty string when the entry has no head at all: a bare wildcard is
    // every name, and it has no family of its own.
    static func family(of entry: String, isHost: Bool) -> String {
        var text = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // a wildcard in front covers the name under it
        if text.hasPrefix("*.") { text = String(text.dropFirst(2)) }
        // the head is what is before the first wildcard
        if let wild = text.firstIndex(where: { $0 == "*" || $0 == "?" }) {
            text = String(text[text.startIndex..<wild])
        }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return "" }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, !first.isEmpty else { return "" }
        // an address is a family by its network: the first part is a number
        if first.allSatisfy({ $0.isNumber }) { return first }
        if parts.count >= 2 {
            // a bundle id is a family by the maker and the name, a host by its
            // first name alone
            return isHost ? first : first + "." + parts[1]
        }
        // a name without dots is a family by its first word
        return text.split(separator: " ").first.map(String.init) ?? text
    }
}

// The families of a column of the table.
//
// The index is built over every rule of the column, so that a family that is
// split over two rules is one family and has one color in both of them.
//
// A family that has one entry only is not a family: that entry keeps the
// color of the text, because a color of its own would say that it belongs to
// a group that is not there.
struct RuleFamilyIndex {

    // the number of the color of every family that has more than one entry
    private var colorOfFamily: [String: Int] = [:]


    // The families of a column.
    //
    // The entries are the entries of every rule of the column, in the order
    // the rules are in: the colors are given out in that order, so that the
    // color of a family does not change from one rule to the next.
    init(entries: [[String]], isHost: Bool) {
        var countOfFamily: [String: Int] = [:]
        var order: [String] = []
        for ruleEntries in entries {
            for entry in ruleEntries {
                let family = RuleEntryFamily.family(of: entry, isHost: isHost)
                guard !family.isEmpty else { continue }
                if countOfFamily[family] == nil { order.append(family) }
                countOfFamily[family, default: 0] += 1
            }
        }
        var next = 0
        for family in order where countOfFamily[family, default: 0] > 1 {
            colorOfFamily[family] = next
            next += 1
        }
    }

    // The number of the color of the family of this entry.
    //
    // nil when the entry is alone in its family: there is no group to mark.
    func colorIndex(of entry: String, isHost: Bool) -> Int? {
        let family = RuleEntryFamily.family(of: entry, isHost: isHost)
        guard !family.isEmpty else { return nil }
        return colorOfFamily[family]
    }

}
