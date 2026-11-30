import Foundation

// Running a tool of the system and holding its answer.
//
// The file handle of Foundation does not close its descriptor when it is let
// go of, so a pipe that is left alone keeps its two descriptors for ever.
// The app is a program that stays up for days and asks the system questions
// all the time, and the helper of the gateway mode asks the kernel every few
// seconds. A program that runs out of descriptors cannot open a file: the
// helper would stop being able to write the rules of the gateway, and the
// gateway mode would stop working without saying a word.
//
// Every pipe of a tool is closed here, in one place, so that no call site can
// forget it.
//
// This file is used by the app and by the helper of the gateway mode. The
// helper is a program of root and it runs for days as well, and it is the one
// that runs out of descriptors the fastest.
enum ToolRunner {

    // Which of the two outputs of the tool is kept.
    //
    // The two of them cannot be read one after the other: a tool that fills
    // the pipe of one of them while the other one is full waits for ever. So
    // one of them is asked for at a time.
    enum Capture {
        /// the ordinary output
        case output
        /// the error output
        case error
        /// both of them, in one pipe
        case both
    }

    // What a tool said, and whether it worked.
    //
    // The exit code of pfctl is 0 even when the filter refused what it was
    // given: it says the reason on the error output and returns 0 all the
    // same. So the text is kept as well, and the reason is read from it.
    struct Answer {
        /// the exit code of the tool, or -1 when it could not be started
        let status: Int32
        /// what the tool said, in the part that was kept
        let text: String

        /// whether the tool ran and was happy
        var succeeded: Bool { status == 0 }
    }

    // Closes a file handle, and does not care whether it worked.
    //
    // The close of a file handle of Foundation can fail, and there is
    // nothing to be done about it here: the handle is let go of either way.
    // A handle that is closed twice is a handle that raises, so it is closed
    // once and only once - by the one that owns it.
    static func close(_ handle: FileHandle) {
        try? handle.close()
    }

    // Runs a tool and gives back what it said.
    //
    // The tool is run with its full path, because the helper runs with a
    // small PATH and the paths of the tools are known.
    //
    // Nothing is given back when the tool could not be started at all.
    static func run(_ path: String,
                    _ arguments: [String],
                    capture: Capture = .both) -> Answer? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        // A tool that waits for input would wait for ever, and the input of
        // the helper is the console of nobody.
        process.standardInput = FileHandle.nullDevice

        let pipe = Pipe()
        switch capture {
        case .output:
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
        case .error:
            process.standardOutput = FileHandle.nullDevice
            process.standardError = pipe
        case .both:
            // One pipe for the two of them: the tool cannot block on a pipe
            // that nobody reads.
            process.standardOutput = pipe
            process.standardError = pipe
        }

        do {
            try process.run()
        } catch {
            close(pipe.fileHandleForReading)
            close(pipe.fileHandleForWriting)
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // The two ends of the pipe are closed here.
        //
        // The file handle of Foundation does not close its descriptor when it
        // is let go of, so a pipe that is left alone keeps its two
        // descriptors for ever. The app asks the helper what the machine
        // looks like every few seconds, and every question runs two tools -
        // so the helper would run out of descriptors within the hour, and a
        // helper that cannot open a file cannot write the rules of the
        // gateway. The gateway mode would stop working, and the window would
        // say that the file of the rules could not be saved.
        close(pipe.fileHandleForReading)
        close(pipe.fileHandleForWriting)

        // The text of the tool is decoded without throwing the whole of it
        // away.
        //
        // It was measured on this machine on the thirtieth of November 2026:
        // the answer of "ps" has one line with a byte that is not UTF-8 in it
        // (a terminal of a person has an escape sequence in its title), and
        // the whole answer was thrown away for that one line - the helper
        // looked for the programs of the machine by their name and found
        // none of them, and the test that says so was red.
        //
        // The bytes that are not UTF-8 become the mark of the replacement: the
        // name that is looked for is the name of another program, and it is
        // still there.
        return Answer(status: process.terminationStatus,
                      text: String(decoding: data, as: UTF8.self))
    }
}

// Whether the tool said that the filter refused something.
//
// The exit code of pfctl is 0 even when the filter refused what it was
// given: it says the reason on the error output and returns 0 all the
// same. So the text is looked at, and the reason is kept.
//
// The tool is run by the runner that the app uses as well, and that runner
// closes the pipes of the tool. The helper runs for days and it runs tools
// every few seconds, so a helper that keeps its pipes would run out of
// descriptors within the hour - and a helper that cannot open a file cannot
// write the rules of the gateway.
extension ToolRunner.Answer {
    // Whether the tool refused to do what it was asked.
    //
    // The exit code is the first thing that is looked at: pfctl returns 1
    // when it refuses a file of rules, and says the reason on the error
    // output. Before, only the words were looked at, and a reason that was
    // not one of the four words below was **not a refusal** -
    // the helper then said that the gateway was on while the filter had
    // refused the rules and the traffic of the network was going straight to
    // the router of the network.
    //
    // The words are looked at as well, because pfctl returns 0 when it cannot
    // read the filter at all: "pfctl: /dev/pf: Permission denied" is said and
    // the code is 0 all the same.
    //
    // The words are looked for in the case the tool says them in: the reason
    // of a rule that cannot be read is said in small letters
    // ("syntax error"), and a helper that only looked for "Syntax error"
    // would not see it.
    var wasRefused: Bool {
        if !succeeded { return true }
        return text.contains("pf rules not loaded")
            || text.contains("syntax error")
            || text.contains("Syntax error")
            || text.contains("Permission denied")
            || text.contains("Operation not permitted")
    }
}
