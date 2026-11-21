// The time a socket waits.
//
// The kernel reads a timeout of zero as "wait for ever", so a time that is
// less than a second must not be rounded down to nothing: the read would wait
// for ever, and the one who asked for a second would wait for ever with it.
//
// It happened twice on this machine, and it was paid for twice.
//
// The extension had it first. A socket of the socks5 relay was opened with a
// timeout of less than a second, the timeout was rounded down to nothing, and
// a question that waited for a read on that socket never came back. Every
// question that failed took a thread of the pool with it, the pool ran out
// after a while, and then no question was asked at all: the names that only
// the proxy can answer stopped answering, and nothing in the log said why.
//
// The app had it after that. The way out of the dns of the app was given a
// second and a bit, the socket waited for ever instead, and the question of
// a terminal waited with it.
//
// There are two families of it, because the kernel has two ways of being
// told how long to wait, and they count in different units:
//   - the timeout of a socket, in microseconds, set with setsockopt
//   - the timeout of a poll, in milliseconds
// Both of them read a timeout of zero as "wait for ever", and both of them
// are ruined by a time that is rounded down to nothing.
//
// One place for the rule, so that it is not done twice and done differently:
// every time a socket or a poll is told how long to wait, the time goes
// through here.
import Foundation

enum SocketTimeout {

    // The smallest wait that is still a wait.
    //
    // A wait of nothing is a wait for ever, and a wait for ever is not what
    // anybody who asked for a moment meant.
    static let smallest = timeval(tv_sec: 0, tv_usec: 1000)

    // The biggest wait that can be given.
    //
    // The number is cut down *before* it is turned into an integer, because
    // a number that is too big to be an integer traps the program:
    // Int(Double.infinity) is a fatal error, and so is Int(1e308).
    //
    // That was not found by reading. The check of the round 66 asked the rule
    // what it does with a wait that nobody writes down on purpose - an
    // infinity, a number too big to be an integer - and the rule answered
    // with a crash. A program that traps on the way out of a dns question is
    // worse than a program that waits a long time.
    //
    // Sixty-eight years is long enough for anything that is really asked for,
    // and it is a number the kernel can take.
    static let biggestSeconds = TimeInterval(Int32.max)

    // The time of a wait, as the kernel reads it.
    //
    // The seconds are kept and the fraction of a second is kept with them:
    // a timeout of eight tenths of a second is eight tenths of a second,
    // and not a wait for ever.
    //
    // Every number goes through here, and every number comes out as a wait
    // that is not a wait for ever and does not trap the program.
    static func timeValue(_ seconds: TimeInterval) -> timeval {
        guard seconds > 0 else { return smallest }
        let capped = min(seconds, biggestSeconds)
        let micro = Int((capped * 1_000_000).rounded(.up))
        guard micro > 0 else { return smallest }
        return timeval(tv_sec: micro / 1_000_000, tv_usec: Int32(micro % 1_000_000))
    }

    // The time of a wait, as a poll reads it.
    //
    // A poll counts in milliseconds, so a wait of half a millisecond is a wait
    // of nothing to it. The smallest wait that is still a wait is a
    // millisecond, and a wait of less than that is rounded up to it.
    //
    // The same as above: the number is cut down before it is turned into an
    // integer, so that a number that is too big cannot trap the program.
    static func milliseconds(_ seconds: TimeInterval) -> Int32 {
        guard seconds > 0 else { return 1 }
        let capped = min(seconds, biggestSeconds)
        let milli = Int((capped * 1000).rounded(.up))
        guard milli > 0 else { return 1 }
        return Int32(min(milli, Int(Int32.max)))
    }

    // Whether a time of a wait is a wait for ever.
    //
    // It is only for reading: the time that the kernel reads as "wait for
    // ever" is a time of zero, and a time that is zero is not a wait.
    static func isForEver(_ value: timeval) -> Bool {
        return value.tv_sec <= 0 && value.tv_usec <= 0
    }
}
