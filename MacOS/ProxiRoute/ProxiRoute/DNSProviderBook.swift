import Foundation

// The book of the provider that is not there.
//
// The entry of the dns proxy says "on", and the system believes it: the
// questions of the machine go to the provider of this app, and to nobody
// else. If the provider is not there - the system took it away, it crashed,
// or it was never brought back after a new version of the extension was put
// in place - then the questions go nowhere at all.
//
// It was measured on this machine on the twenty fifth of November 2026: the
// provider was taken away at 23:57:27 and the system brought it back at
// 23:57:33. In between, the machine asked for a name and nobody answered
// it: the question did not come back in eight seconds, and not one packet
// left the machine - the entry said "on" the whole time, and the app was
// there the whole time, and nothing was done.
//
// So the app has to say "off" when the provider is gone. The machine asks
// the resolver of the network again and the names come back - in plain
// text, but they come back. A machine that has a name is a machine that
// works.
//
// One silence is not enough. The queue of the provider was measured to
// stand for ninety two seconds on this machine, and a provider that is busy
// answers late: one silence is a provider that is slow, two silences in a
// row are a provider that is gone. It is the same rule as the hold of the
// fallback - two dark answers in a row - and it is the same reason.
//
// The way back is not the way it was: the provider that came back at
// 23:57:33 answered the question that is not a name at once, and it still
// answered a real name with "the server failed" twelve seconds later. So
// the entry is turned on again only when the machine itself can get an
// answer - the provider being there is not enough.
enum DNSProviderBook {

    // What the book says.
    enum Decision: Equatable {
        // nothing is to be done
        case none
        // the entry of the dns proxy has to be turned off: the provider is
        // not there and the machine is in the dark
        case turnItOff
        // the entry of the dns proxy has to be turned on again: the provider
        // is there and the machine has a name
        case turnItOn
    }

    struct Book {

        // How many silences in a row were seen.
        private(set) var silences = 0

        // Is the entry off because the provider was not there?
        private(set) var holding = false

        // The provider was asked whether it is answering, and the machine was
        // asked whether it has a name.
        //
        // providerAnswers: did the provider answer the question that is not a
        // name? A provider that answers is there.
        //
        // machineHasAName: can the machine get an answer for a name right
        // now?
        //
        // The two are asked together, because neither of them alone says that
        // the provider is gone:
        //
        //   - the provider that is busy answers late, and the queue of the
        //     provider was measured to stand for ninety two seconds. A
        //     silence on its own is a provider that is slow.
        //   - a machine without a name is a machine whose questions go
        //     nowhere, and that is the thing that has to be stopped.
        //
        // Both together are the provider being gone: nobody answers the
        // machine, and the provider is not the one that answers.
        //
        // The way back is not the way it was: the provider that came back at
        // 23:57:33 answered the question that is not a name at once, and it
        // still answered a real name with "the server failed" twelve seconds
        // later. So the entry is turned on again only when the machine itself
        // can get an answer - the provider being there is not enough.
        mutating func note(providerAnswers: Bool, machineHasAName: Bool) -> Decision {
            if providerAnswers {
                silences = 0
                guard holding else { return .none }
                guard machineHasAName else { return .none }
                holding = false
                return .turnItOn
            }
            silences += 1
            // The provider does not answer. The machine is asked as well, and
            // only a machine without a name says that the provider is gone.
            guard !machineHasAName else { return .none }
            guard !holding else { return .none }
            silences = 0
            holding = true
            return .turnItOff
        }

        // Is the entry off because the provider was not there?
        func isHolding() -> Bool {
            return holding
        }

        // Everything is forgotten: the provider is given another chance.
        //
        // It is said when the person turns the dns off or on: the choice of
        // the person is the choice of the person, and the program does not
        // hold the dns proxy off behind their back.
        mutating func forget() {
            silences = 0
            holding = false
        }
    }
}
