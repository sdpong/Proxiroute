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

        // How many dark answers in a row were seen.
        private(set) var darks = 0

        // When the next try may be made.
        private(set) var nextTryAt = Date.distantPast

        // How long the next try has to wait.
        private var trialWait: TimeInterval = Book.firstTrialWait

        // What the machine said about the way out.
        //
        // dark: nobody answered the question.
        //
        // While the dns proxy is held off the machine is asked through the
        // resolver of the network, and that answer says nothing about the way
        // out of this app - so a note in this state is of no use, and the
        // tries are made by noteTrial instead.
        mutating func note(dark: Bool, now: Date) -> Decision {
            guard !holding else { return .none }
            guard dark else {
                darks = 0
                return .none
            }
            darks += 1
            guard darks >= Book.darksToHold else { return .none }
            darks = 0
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
        mutating func noteTrial(dark: Bool, now: Date) -> Decision {
            guard holding else { return .none }
            if dark {
                trialWait = min(trialWait * 5, Book.longestTrialWait)
                nextTryAt = now.addingTimeInterval(trialWait)
                return .hold
            }
            holding = false
            darks = 0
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
            darks = 0
            trialWait = Book.firstTrialWait
            nextTryAt = Date.distantPast
        }
    }
}
