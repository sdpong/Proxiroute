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
        // the entry of the dns proxy has to be turned off: the provider is
        // there, and the machine is in the dark - the entry is on and what it
        // answers is a failure
        //
        // The clock of the chance is not forgotten for this one: the hold is
        // not a new hold, the provider is there.
        case turnItOffWhileTheProviderAnswers
        // the entry of the dns proxy has to be turned on again: the provider
        // is there and the machine has a name
        case turnItOn
    }

    struct Book {

        // How many dark answers in a row while the provider answers.
        //
        // The provider is there and it answers, and what it answers is a
        // failure: the machine has no name for anything. The entry is on, and
        // every client behind the gateway gets an empty answer.
        //
        // One dark answer is not enough - a road can be closed for a moment,
        // and the entry is not turned off on one dark answer. It is the same
        // rule as the hold of the fallback: two darks in a row.
        static let darksToTurnTheEntryOff = 2

        // How many silences in a row mean that the provider is gone.
        //
        // It is the same number as the darks, and it is the same rule: the
        // provider was measured to be busy for ninety two seconds on this
        // machine, so one silence is a provider that is slow, and two
        // silences in a row are a provider that is gone.
        //
        // Before, this branch turned the entry off on the first silence, while
        // the other branch of the same rule needed two. The head of this file
        // said two and this branch did one.
        static let silencesToTurnTheEntryOff = 2

        // How many silences in a row were seen.
        private(set) var silences = 0

        // How many times the provider was heard answering.
        //
        // The number is not a state of the provider: it says how many answers
        // came since this book was made, and it is read to tell a silence
        // that was heard before an answer from a silence that was heard
        // after it.
        //
        // It is what a silence that comes back late needs. The question of
        // the machine goes out on a thread of its own, and the provider can
        // answer while that question is on its way: the silence was heard
        // first, and the answer came after it, and the silence is not a
        // silence in a row with the one that follows it.
        private(set) var answers = 0

        // Is the entry off because the provider was not there?
        private(set) var holding = false

        // The provider answered: the row of the silences starts over.
        //
        // It was not so before, and the row was not a row of silences in a
        // row. The book was asked about the provider only while it was
        // holding the entry off - the answer of the provider comes to the
        // book through the question of the machine, and that question is only
        // asked while the entry is off - and so a provider that answered
        // while the entry was on never came to the book at all. The silence
        // of the provider stayed in the row, and the next silence was the
        // second one of a row that an answer in between had broken.
        //
        // It was measured on this machine on the second of December 2026: the
        // extension was put back in place at 16:12 and the provider was
        // silent for a moment while the machine was in the dark, so the row
        // was at one. The provider was stopped at 16:16:38 and the entry went
        // off on that first silence of the stop - and the rule says two
        // silences in a row.
        //
        // An answer is what breaks the row: a provider that answers is not a
        // provider that is gone, and the silence that came before the answer
        // is not the silence that comes after it.
        mutating func noteTheProviderAnswered() {
            answers += 1
            silences = 0
        }

        // The provider was asked whether it is answering, and the machine was
        // asked whether it has a name.
        //
        // This door is for the entry of the dns proxy being on: the provider
        // is on the road of the machine then, and what it says about itself
        // is information about it. While the entry is off the system does
        // not call the provider at all, and the other door is the one to
        // use - see noteTheEntryIsOff.
        //
        // providerAnswers: did the provider answer the question that is not a
        // name? A provider that answers is there.
        //
        // machineHasAName: can the machine get an answer for a name right
        // now?
        //
        // darksInARow: how many dark answers in a row the machine has given.
        // The row is the row of the book of the darks of the machine, and
        // every road that asks the machine writes in it - so a dark that one
        // road saw is a dark for this book as well. It was not so before:
        // the row of this book was the row of this book only, and the darks
        // of two different roads never added up to two. It was measured on
        // this machine on the thirtieth of November 2026 that the provider
        // was answering and the machine had no name from 21:34:25 to
        // 21:35:05, and the two darks of that time were seen by two roads, so
        // that this book never reached its two and the entry stayed on.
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
        // answersBeforeTheQuestion: how many answers the provider had given
        // when the question of the machine went out. It is what tells a
        // silence that was heard before an answer from a silence that was
        // heard after it - see the row of the silences below.
        mutating func note(providerAnswers: Bool, machineHasAName: Bool, darksInARow: Int,
                           answersBeforeTheQuestion: Int? = nil) -> Decision {
            if providerAnswers {
                silences = 0
                if machineHasAName {
                    // The machine has a name: it is not in the dark, and the
                    // row of the darks ends here.
                    guard holding else { return .none }
                    holding = false
                    return .turnItOn
                }
                // The provider answers and the machine has no name.
                //
                // The entry is on, and what it answers is a failure: every
                // client behind the gateway gets an empty answer. The entry
                // in that shape is a door that opens onto nothing, and the
                // way out of it is the way out of the provider being gone:
                // the entry goes off, and the machine asks the resolver of
                // the network again.
                //
                // It was measured on this machine on the thirtieth of
                // November 2026: the provider was answering and the machine
                // had no name from 21:34:25 to 21:36:39, and the extension
                // counted 2524 questions and 8 answers in that time - the
                // clients behind the gateway got an empty answer.
                //
                // The hold of the provider is not a new hold here: the
                // provider is there. The clock of the chance is not forgotten
                // for this, or the chance would come at once and again.
                //
                // The row of the darks is the row of the machine and not the
                // row of this book: two darks in a row are two darks in a
                // row, whichever road saw them.
                guard darksInARow >= Book.darksToTurnTheEntryOff else { return .none }
                holding = true
                return .turnItOffWhileTheProviderAnswers
            }
            // The provider does not answer. The machine is asked as well, and
            // only a machine without a name says that the provider is gone.
            //
            // The entry is already off because the provider was not there, and
            // the silence is not counted here: while the entry is off the
            // system does not call the provider at all, so the silence of the
            // provider is not a silence of the provider - it is the silence of
            // a provider that was not asked. It is the same thing that
            // noteTheEntryIsOff says about the row of the silences.
            //
            // It was counted before, and it was counted wrong: the row grew
            // while the entry was off, and when the entry came on again the
            // row was already at its end, so the first silence after the way
            // back turned the entry off again. The row of the silences has to
            // be a row of the silences of a provider that was on the road of
            // the machine.
            guard !holding else { return .none }
            // The machine is looked at before the silence is counted.
            //
            // The silence of a provider that is busy is not a silence of a
            // machine that is in the dark: the provider was measured to be
            // busy for ninety two seconds on this machine, so a silence with
            // a machine that has a name is a busy provider and nothing else.
            //
            // It was counted before, and it was counted wrong. The provider
            // was busy a moment before the machine went into the dark, so the
            // row of the silences was already at one when the dark began -
            // and the first silence of the dark was the second one, and the
            // entry went off on it. The row has to be a row of the silences
            // of a machine that was in the dark.
            //
            // So the silence of a provider that is busy is not counted here.
            // This is a change of the rule of the round 109, and it says so
            // in the book of the tests: the test that said that the silence
            // of the provider was counted while the entry was on was
            // changed with it.
            guard !machineHasAName else {
                // The machine has a name: the machine is not in the dark, and
                // the silence of the provider is a provider that is busy.
                return .none
            }
            // A silence that was heard before an answer of the provider is not
            // a silence in a row with the one that follows it.
            //
            // The question of the machine goes out on a thread of its own and
            // the answer comes back on the main thread, and the provider can
            // answer in between: the silence was heard, and then the provider
            // was heard, and the silence that comes back late is not a silence
            // in a row with the next one. The row of the silences is not
            // touched by it, and the silence is not counted.
            //
            // It was not so before: the silence was counted whenever it came
            // back, and it was counted over a row that an answer had already
            // broken. The rule of the book says two silences in a row, and
            // the count has to be a count of a row.
            if let answersBeforeTheQuestion = answersBeforeTheQuestion {
                guard answers == answersBeforeTheQuestion else { return .none }
            }
            silences += 1
            // Two silences in a row are a provider that is gone, and not one.
            //
            // It was not so before. The rule was written down in the head of
            // this file and it said what it says now: "one silence is not
            // enough, the queue of the provider was measured to stand for
            // ninety two seconds, and a provider that is busy answers late:
            // one silence is a provider that is slow, two silences in a row
            // are a provider that is gone".
            //
            // The branch above - the one where the provider answers - was
            // already asking for two, and it asked for them in the row of the
            // darks of the machine. This branch asked for one, and it asked in
            // a row of its own: the row of the silences of the provider.
            //
            // So one rule had two thresholds, and the entry of the dns proxy
            // went off either way. What the branch that turned the entry off
            // on one silence could not say is that the provider was busy: the
            // head of this file says it was measured to be busy for ninety two
            // seconds on this machine.
            //
            // The row of the silences is read the same way the row of the
            // darks is read now: two in a row, and not one. A provider that is
            // busy answers late, and a machine that is busy is a machine that
            // has no name for a moment.
            guard silences >= Book.silencesToTurnTheEntryOff else { return .none }
            silences = 0
            holding = true
            return .turnItOff
        }

        // The entry of the dns proxy is off: the provider was not asked.
        //
        // While the entry is off the system does not call the provider: the
        // questions of the machine go to the resolver of the network, and the
        // refusal of the provider does not come - not because the provider is
        // gone, but because the provider is not called. So there is no
        // silence of the provider to count here, and none to reason with: the
        // silence of the provider while the entry is off is what the provider
        // does by definition, and it says nothing about the provider.
        //
        // The row of the silences is not touched either. It counts the
        // silences of a provider that was on the road of the machine, and
        // this provider was not asked.
        //
        // The machine is asked all the same, because that question is a real
        // one whether the entry is on or off: the machine has a name, or it
        // has none. And the hold still opens when the machine has no name.
        //
        // That leg must not be lost while the entry is off: the hold is what
        // gives the provider another chance, and the chance is the only way
        // out of the dark. It was measured on this machine on the twenty
        // seventh of November 2026: the entry was off because the provider
        // was not there, the app gave the provider another chance, the
        // provider came back, and the hold was let go. A book that took the
        // leg away while the entry is off would leave the machine in the
        // dark for ever, with the provider waiting for a question that is
        // never asked.
        //
        // machineHasAName: can the machine get an answer for a name right
        // now?
        mutating func noteTheEntryIsOff(machineHasAName: Bool) -> Decision {
            // The machine has a name: nothing is to be done. The provider was
            // not asked and the machine is not in the dark, and those two
            // facts are all there is to say.
            guard !machineHasAName else { return .none }
            // The hold is already open: the entry that is off stays off, and
            // the chance of the provider comes on its own time.
            guard !holding else { return .none }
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
