import Foundation

// The answer of the machine, and what it is worth.
//
// Why this is a thing of its own: the question of the machine goes out on a
// thread of its own and the answer comes back on the main thread, and the
// entry of the dns proxy can be written in between. An answer that comes back
// after a write of the entry landed says what the entry was before that
// write, and it must not decide what the entry is now.
//
// The worst shape of it: the chance of the provider writes the entry of the
// dns proxy on again, and a question that was asked before that write comes
// back and says that the machine has no name - and the entry is turned off
// again by an answer about an entry that is not there any more.
//
// The number of the writes of the entry of the dns proxy is the clock that
// the question and the answer share: the question carries the number it saw,
// and the answer is compared with the number that the book holds now. The
// number only goes up, so an answer can only be behind the book and never
// ahead of it.
//
// It was measured on this machine on the thirtieth of November 2026 that the
// chance of the provider wrote the entry of the dns proxy on again at
// 21:34:21 and that the app believed that the entry was off, so it never
// asked the provider whether it answered: the difference was the whole of a
// window of five minutes. The write of the entry and the belief of the app
// about it can be apart, and an answer of the machine that comes back late
// must not be used to decide what the entry is.
//
// The number of the writes is in one place only - the book of the entry of the
// dns proxy - and it is the same number that the book uses to say that a
// state of the entry is old.
enum DNSTheAnswerOfTheMachine {

    // The question that went out to the machine.
    //
    // It carries the number of the writes of the entry of the dns proxy that
    // had landed when it went out: that number is the generation of the entry
    // it was asked in.
    struct Question: Equatable {

        // How many writes of the entry of the dns proxy had landed when the
        // question went out.
        let theNumberOfTheWrites: Int
    }

    // What the answer of the machine is worth.
    enum TheWorth: Equatable {

        // The answer describes the entry of the dns proxy as it is now: it
        // is used, and it goes on to say what the entry is.
        case itIsUsed

        // The answer is stale: a write of the entry landed while the question
        // was on its way, so the answer describes the entry as it was before
        // that write.
        //
        // It is not used: it does not go into the row of the darks of the
        // machine, it does not go into the book of the provider, and it does
        // not decide what the entry of the dns proxy is. It is thrown away
        // whole, and the log says that it was thrown away.
        case itIsNotUsed
    }

    // The question that goes out now.
    //
    // The number is taken from the book of the entry at the moment the
    // question goes out - not before it and not after it: the number has to
    // say what the entry was when the question went out.
    static func theQuestionNow(book: DNSEntryBook) -> Question {
        Question(theNumberOfTheWrites: book.theNumberOfTheWrites)
    }

    // What the answer of a question is worth now.
    //
    // It is good when the number of the writes has not moved since the
    // question went out: the entry of the dns proxy is the one the question
    // was about.
    //
    // It is stale when the number has moved: a write of the entry landed
    // while the question was on its way, and the answer says what the entry
    // was before that write. The number only goes up, so the answer is either
    // of the generation of the book or behind it.
    static func theWorthOfTheAnswer(of question: Question, book: DNSEntryBook) -> TheWorth {
        guard question.theNumberOfTheWrites == book.theNumberOfTheWrites else { return .itIsNotUsed }
        return .itIsUsed
    }

    // What the log says when an answer is thrown away.
    //
    // The road is said, because a dark that one road saw and another road did
    // not is the whole trouble the row of the darks was made for.
    //
    // The two numbers are said, because they are the whole of the rule: they
    // say how far the entry of the dns proxy moved while the question was on
    // its way.
    static func theWordsOfTheStaleAnswer(_ question: Question,
                                          book: DNSEntryBook,
                                          road: String) -> String {
        return "the answer of the machine is stale and it is thrown away: the entry of the dns proxy was written while the question was on its way (the road: \(road), the question was of the generation \(question.theNumberOfTheWrites), \(book.theNumberOfTheWrites) have landed now)"
    }
}
