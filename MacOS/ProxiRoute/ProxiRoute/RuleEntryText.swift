import SwiftUI
import AppKit

// The names of a rule as they are shown in the list.
//
// The text is made in one place and used twice: for the line of the cell and
// for the row that shows everything the rule names.
//
// The width of the text is measured as well, because that is what says
// whether the line is cut off with three dots, and a name that is cut off is
// shown in a row of its own.
enum RuleEntryText {

    // The size of the letters of the names.
    //
    // The text is measured with these letters, and it is written with them
    // too: a text measured with other letters is not the text that is shown.
    static let fontSize: CGFloat = 13

    // The room the three dots take at the end of the line.
    static let buttonSpace: CGFloat = 18

    // The text of the names of a rule.
    static func make(entries: [String], families: RuleFamilyIndex,
                     overlaps: [[Int]], isHost: Bool) -> AttributedString {
        var out = AttributedString()
        for (index, entry) in entries.enumerated() {
            if index > 0 {
                var gap = AttributedString("; ")
                gap.font = .system(size: fontSize)
                gap.foregroundColor = .secondary
                out += gap
            }
            var piece = AttributedString(entry)
            piece.font = .system(size: fontSize)
            piece.foregroundColor = RuleFamilyColor.color(of: entry, families: families, isHost: isHost)
            out += piece
            // the numbers of the rules that name the same thing, so that a
            // name that is said again in another rule is found at once
            if let mark = mark(for: index, overlaps: overlaps) {
                out += mark
            }
        }
        return out
    }

    // The numbers of the rules that name the same thing, as a small mark
    // after the name.
    static func mark(for index: Int, overlaps: [[Int]]) -> AttributedString? {
        guard index < overlaps.count, !overlaps[index].isEmpty else { return nil }
        var mark = AttributedString(overlaps[index].map(String.init).joined(separator: ","))
        mark.font = .system(size: fontSize - 4)
        mark.baselineOffset = 3
        mark.foregroundColor = .secondary
        return mark
    }

    // The width of the text of the names, in points.
    //
    // The width is measured piece by piece, with the letters the text is
    // written in: the semicolons and the numbers of the rules are smaller
    // than the names, and a text that is measured as one piece is wider than
    // it is.
    static func width(of entries: [String], overlaps: [[Int]]) -> CGFloat {
        let letters = NSFont.systemFont(ofSize: fontSize)
        let smallLetters = NSFont.systemFont(ofSize: fontSize - 4)
        var total: CGFloat = 0
        for (index, entry) in entries.enumerated() {
            if index > 0 {
                total += ("; " as NSString).size(withAttributes: [.font: letters]).width
            }
            total += (entry as NSString).size(withAttributes: [.font: letters]).width
            if index < overlaps.count, !overlaps[index].isEmpty {
                let numbers = overlaps[index].map(String.init).joined(separator: ",")
                total += (numbers as NSString).size(withAttributes: [.font: smallLetters]).width
            }
        }
        return total
    }
}

// The colors of the families.
//
// Every family has a color of its own: a family that has the color of another
// family cannot be told from it, and the color is the only thing that says
// "these are of a kind". So the hues are not taken from a list that runs out:
// they are spread over the wheel by the number of the family, and no two
// families ever share one.
//
// The red and the yellow are left out: they are the colors of the marks that
// say "this cannot work", and a family is not a problem.
enum RuleFamilyColor {

    static func color(for index: Int) -> Color {
        return Color(hue: hue(of: index), saturation: 0.5, brightness: 0.72)
    }

    // The hue of the family with this number.
    //
    // The bits of the number are turned around before it is read as a
    // fraction, so that the first families are far apart from each other: with
    // eight families the gaps between the hues are all the same, and a ninth
    // family does not move the colors of the eight.
    static func hue(of index: Int) -> Double {
        var bits = 16
        var value = UInt16(truncatingIfNeeded: index)
        var turnedAround: UInt16 = 0
        while bits > 0 {
            turnedAround = (turnedAround << 1) | (value & 1)
            value >>= 1
            bits -= 1
        }
        let part = Double(turnedAround) / Double(UInt16.max)
        // from the green to the pink: the red and the yellow are not in here
        return 0.25 + 0.65 * part
    }

    // The color of a name: the color of its family, and the color of the text
    // when the name is alone in its family.
    static func color(of entry: String, families: RuleFamilyIndex, isHost: Bool) -> Color {
        guard let index = families.colorIndex(of: entry, isHost: isHost) else { return .primary }
        return color(for: index)
    }
}
