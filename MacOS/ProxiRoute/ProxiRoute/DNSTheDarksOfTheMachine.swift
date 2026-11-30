import Foundation

// The book of the darks of the machine.
//
// The machine is asked by four roads: the check of the provider, the chance
// of the provider, and the two doors of the provider for the time that the
// entry of the dns proxy is off. Each of them used to have a row of darks of
// its own - the book of the fallback had one and the book of the provider had
// another - and a dark that one road saw the other road did not.
//
// It was measured on this machine on the thirtieth of November 2026: the
// provider was answering and the machine had no name from 21:34:25 to
// 21:35:05, and the two darks of that time were seen by two different roads,
// so that no book reached its two and the entry stayed on. The clients behind
// the gateway got an empty answer for the whole of that time: the extension
// counted 2524 questions and 8 answers between 21:34:25 and 21:36:39.
//
// So the row is one row, it is here, and every road that asks the machine
// writes in it.
//
// The rule is the rule that was there before: two dark answers in a row, and
// not one. A road can be closed for a moment, and one dark answer is not
// enough to turn the entry of the dns proxy off.
//
// The row starts over when it reaches two: the next two darks are a new row.
// Both books used to do that with the counter of their own.
enum DNSTheDarksOfTheMachine {

    struct Book {

        // How many dark answers in a row mean that the machine has no name.
        //
        // One is not enough: a road can be closed for a moment. It is the
        // same rule as the hold of the fallback and the same rule as the turn
        // off of the provider.
        static let darksToCallItDark = 2

        // How many dark answers in a row were seen.
        private(set) var darks = 0

        // When the last dark answer was.
        private(set) var lastDarkAt: Date?

        // The machine was asked, and this is what it said.
        //
        // dark: the machine has no name.
        //
        // now: the moment of the answer.
        //
        // What comes back is the number of the row. The number two means that
        // two dark answers in a row were seen just now, and the row starts
        // over then. A light answer ends the row as well.
        mutating func note(dark: Bool, now: Date) -> Int {
            guard dark else {
                darks = 0
                lastDarkAt = nil
                return 0
            }
            darks += 1
            lastDarkAt = now
            guard darks >= Book.darksToCallItDark else { return darks }
            darks = 0
            return Book.darksToCallItDark
        }

        // Everything is forgotten: the row starts over.
        //
        // It is said when the person turns the dns off or on, and when the
        // machine sees the light again after the way out worked.
        mutating func forget() {
            darks = 0
            lastDarkAt = nil
        }
    }
}
