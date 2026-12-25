import Foundation

enum CLIText {
    // WP09: the exit codes of the command line. They are stable and they are
    // written in the help:
    //   0 success (for --check: no error; warnings do not fail)
    //   1 runtime failure (an invalid profile, no controller, kill not found,
    //     a reload that failed, --doctor errors)
    //   2 argument error (unknown option, missing value, a bad combination)
    enum ExitCode: Int32 {
        case success = 0
        case failure = 1
        case usage = 2
    }

    // text that comes from outside (profile names, DNS names, a proxy's error reply, process names)
    // is printed to a terminal. control characters, including the escape that starts terminal
    // escape sequences, are replaced so such text can't rewrite what the user sees
    static func safe(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) { out.append("?") } else { out.append(scalar) }
        }
        return String(out)
    }

    // for messages that are built with line breaks on purpose: each line is made safe,
    // the breaks stay (parts that came from outside are made safe before they are joined)
    static func lines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { safe(String($0)) }.joined(separator: "\n")
    }

    // a paragraph for a terminal: broken into lines that fit, without breaking a word
    // in half. the text is ours, so it is not made safe here
    static func wrap(_ text: String, width: Int = 72) -> [String] {
        var lines: [String] = []
        var current = ""
        for word in text.split(separator: " ") {
            let piece = String(word)
            if current.isEmpty {
                current = piece
            } else if current.count + 1 + piece.count <= width {
                current += " " + piece
            } else {
                lines.append(current)
                current = piece
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }
}
