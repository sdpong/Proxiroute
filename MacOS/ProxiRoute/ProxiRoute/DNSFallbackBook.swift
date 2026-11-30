import Foundation

// The book of the darkness.
//
// The machine needs a way out to the names of the network. The dns proxy of
// this app is that way out: it asks a resolver that speaks tls, and when that
// road is closed it asks a resolver on the other side of the world.
//
// When both roads are closed the extension can only say "the question was not
// answered", and the machine is left in the dark: no name is known, and
// nothing that uses a name can be reached. That is the state this book is
// about.
//
// The book counts what the machine itself says. The app asks the resolver of
// the machine a name that is not there, and the answer says whether the way
// out is open:
//
//   - "no such name" means the road answered: the name is not there, and the
//     question was asked and answered.
//   - the failure means nobody answered: the machine is in the dark.
//
// Two dark answers in a row are needed before the dns proxy is turned off.
// One is not enough: a road can be closed for a moment. It was measured on
// this machine on the 22nd of November 2026 that all six resolvers of the tls
// road did not answer in time at the same moment, and the question right
// after that one was answered again.
//
// The switch of the person is not touched. The program turns the dns proxy off
// for a while and turns it on again by itself, and it says so in the log and
// in the window.
enum DNSFallbackBook {

    // What the book says.
    enum Decision: Equatable {
        // nothing to do
        case none
        // the dns proxy has to be turned off: the machine is in the dark
        case hold
        // the dns proxy has to be turned on again: the machine sees the light
        case release
    }

    struct Book {

        // How many dark answers in a row before the dns proxy is turned off.
        static let darksToHold = 2

        // How many questions the try asks.
        //
        // The try has to outlast the road. It was measured on this machine on
        // the 23rd of November 2026:
        //
        //   - the network of the machine was ready four seconds after the
        //     wi-fi came back: the tcp port of the resolver opened at once,
        //     and the tls handshake with it took fifteen milliseconds.
        //   - the road of the app was still closed a long time after that.
        //     The app's own copy of the road answered at 11:13:36, and the
        //     network had come back at 11:12:52: forty four seconds. The
        //     road of the extension answered at 11:37:47, and the network
        //     had come back at 11:36:24: eighty one seconds - while the tcp
        //     port of the same resolver was open to another program of the
        //     machine three seconds after the network was back, and stayed
        //     open.
        //   - the try of 11:12:51 gave up at 11:13:19, twenty eight seconds
        //     after it began: it asked twice, fifteen seconds apart, and the
        //     road was not back yet.
        //
        // So the try asks more than once and keeps asking: six questions,
        // fifteen seconds apart, about a minute and three quarters. The
        // questions are further apart than the memory of the road - ten
        // seconds - so every question of the try is asked against the road
        // itself and not against a road that is only believed to be closed.
        //
        // Six is a bet, and it is a bet that the next measurement will either
        // confirm or correct: the road of the extension was measured to wake
        // up after eighty one seconds, and six questions reach a hundred and
        // five.
        static let trialQuestions = 6

        // How long the book waits before it tries the way out again.
        //
        // The first try is after a minute: the road may open again in a
        // moment. A try that does not work waits longer, and longer again, so
        // that a way out that is not coming is not tried over and over - each
        // try writes the entry of the dns proxy again, and the machine is
        // without a name while that is tried.
        static let firstTrialWait: TimeInterval = 60
        static let longerTrialWait: TimeInterval = 300
        static let longestTrialWait: TimeInterval = 900

        // Is the dns proxy held off right now?
        private(set) var holding = false

        // When the next try may be made.
        private(set) var nextTryAt = Date.distantPast

        // How long the next try has to wait.
        private var trialWait: TimeInterval = Book.firstTrialWait

        // The machine said what it said about the way out.
        //
        // darksInARow: how many dark answers in a row the machine has given.
        // The row is the row of the book of the darks of the machine, and
        // every road that asks the machine writes in it. It was not so
        // before: the row of this book was the row of this book only, and the
        // darks of two different roads never added up to two. It was measured
        // on this machine on the thirtieth of November 2026 that the provider
        // was answering and the machine had no name from 21:34:25 to
        // 21:35:05, and the two darks of that time were seen by two roads, so
        // that no book reached its two and the entry stayed on.
        //
        // The number two means that two dark answers in a row were seen just
        // now: the row of the darks starts over then.
        //
        // While the dns proxy is held off the machine is asked through the
        // resolver of the network, and that answer says nothing about the way
        // out of this app - so a note in this state is of no use, and the
        // tries are made by noteTrial instead.
        mutating func note(darksInARow: Int, now: Date) -> Decision {
            guard !holding else { return .none }
            guard darksInARow >= Book.darksToHold else { return .none }
            holding = true
            trialWait = Book.firstTrialWait
            nextTryAt = now.addingTimeInterval(trialWait)
            return .hold
        }

        // The machine had no name right after the entry was written.
        //
        // This is the same as two dark answers in a row - the machine is in
        // the dark and the entry goes off - but it is said in one go, because
        // the question and the write belong together: the question was asked
        // because of the write, and its answer is the answer of the write.
        //
        // It was measured on this machine on the twenty fifth of November
        // 2026: the app wrote the entry at 14:43:32 and the tunnel was up at
        // 14:44:11, and the machine had no name for those thirty eight
        // seconds. The old way out of that was the try: six questions, fifteen
        // seconds apart, a minute and three quarters of darkness after every
        // write.
        mutating func noteTheWriteLeftTheMachineInTheDark(now: Date) -> Decision {
            holding = true
            trialWait = Book.firstTrialWait
            nextTryAt = now.addingTimeInterval(trialWait)
            return .hold
        }

        // May the way out be tried again now?
        func mayTry(now: Date) -> Bool {
            return holding && now >= nextTryAt
        }

        // The try was made: the entry of the dns proxy was written again and
        // the machine was asked whether it can get an answer now.
        //
        // A machine that is still in the dark goes back to the hold, and the
        // next try waits longer. A machine that sees the light is let go.
        //
        // The try is judged by the same rule as everything else: one dark
        // answer is not enough. The rule of the two darks is the rule of the
        // hold, and the try is a question about the same road.
        //
        // It was measured on this machine on the 23rd of November 2026: the
        // try of 10:41:29 asked the road once, the wi-fi was coming back at
        // that moment, and the address of the wi-fi takes about three seconds
        // to come. The single question was not answered, and the machine was
        // left in the dark until the next try five minutes later.
        //
        // The try of 11:12:51 asked twice and gave up twenty eight seconds
        // after it began. The road of the app was still closed at that moment
        // and came back forty four seconds after the network came back, so
        // the try has to ask more than twice - see trialQuestions.
        //
        // darkAnswers: how many dark answers the road gave in a row at the
        // end. A road that answered at the end gave none: the row of darks
        // was ended by an answer.
        mutating func noteTrial(darkAnswers: Int, now: Date) -> Decision {
            guard holding else { return .none }
            if darkAnswers >= Book.darksToHold {
                trialWait = min(trialWait * 5, Book.longestTrialWait)
                nextTryAt = now.addingTimeInterval(trialWait)
                return .hold
            }
            holding = false
            trialWait = Book.firstTrialWait
            nextTryAt = Date.distantPast
            return .release
        }

        // Everything is forgotten: the dns proxy is not held off any more.
        //
        // It is said when the person turns the dns off or on: the choice of
        // the person is the choice of the person, and the program does not
        // hold the dns proxy off behind their back.
        mutating func forget() {
            holding = false
            trialWait = Book.firstTrialWait
            nextTryAt = Date.distantPast
        }
    }

    // What has to be done with the entry of the dns proxy in the system.
    //
    // The entry can be gone, and it can be off. Those are two different
    // things, and the difference is the whole point of this decision:
    //
    //   - an entry that is off is the hold of the fallback: it is off on
    //     purpose, and nothing is written while the hold is on.
    //   - an entry that is gone is a fault. The system takes the whole
    //     configuration away when the signature of the extension does not fit
    //     it any more, and the repair of the tunnel takes it out on purpose.
    //
    // An entry that is gone has to be written again even while the hold is
    // on. Without it there is no way back: the hold would keep it away for
    // ever, the machine would walk in plain text for ever, and nothing would
    // ever be able to turn the dns proxy on again. That is what happened on
    // the twenty second of November 2026, and it was the same door from the
    // other side: the first version of the hold could close the door and
    // could not open it.
    enum EntryDecision: Equatable {
        // the entry is there and it is on: nothing is written, and the
        // provider is asked whether it answers
        case checkTheProvider
        // the entry is there and it is off, and the hold wants it off:
        // nothing is written
        case leaveItOff
        // the entry has to be written again, and it has to be on
        case writeItOn
        // the entry has to be written again, and it has to stay off
        case writeItOff
    }

    // What has to be done with the entry of the dns proxy.
    //
    // entryIsThere: is the entry of this app in the system at all?
    // entryIsOn: is that entry turned on?
    // hold: is the fallback holding the dns proxy off right now?
    static func decide(entryIsThere: Bool, entryIsOn: Bool, hold: Bool) -> EntryDecision {
        if !entryIsThere {
            // The entry is gone. It is written again, and it stays off while
            // the hold is on: the machine is asked through the resolver of the
            // network anyway, and what is wanted is that the entry is there
            // when the way out is tried again.
            return hold ? .writeItOff : .writeItOn
        }
        if entryIsOn {
            // The entry is there and it is on. That is not the same as the
            // provider answering, and the difference is asked about.
            return .checkTheProvider
        }
        // The entry is there and it is off.
        return hold ? .leaveItOff : .writeItOn
    }
}
