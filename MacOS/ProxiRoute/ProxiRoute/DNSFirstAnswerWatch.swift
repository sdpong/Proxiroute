import Foundation

// The watch of the first answer.
//
// The entry of the dns proxy is written and turned on, and from that moment
// the names of the machine go to the provider of this app. The provider
// cannot answer before it is there, and while it is not there the machine has
// no name for anything.
//
// It was measured on this machine on the twenty fifth of November 2026: the
// app wrote the entry at 14:43:32 and the tunnel was up at 14:44:11 - thirty
// eight seconds - and the machine had no name for all of it. The provider was
// not slow: the tunnel was down, and both of the roads of the provider go
// through it.
//
// The old way out of that was slow as well. The try asked six questions,
// fifteen seconds apart, and the machine was in the dark for a minute and
// three quarters after every write (the twenty fifth of November 2026, from
// 01:48:55 to 01:51:24).
//
// So the write is followed by a short question: is the provider there, and can
// the machine get a name? When the answer is no, the entry goes off and the
// machine is asked through the resolver of the network again - the names are
// in plain text, but they are there, and that is the difference between a
// machine that is slow and a machine that has no name.
//
// The whole thing is a value with no door to the machine in it, so that it can
// be looked at and tried without a system and without a root.
enum DNSFirstAnswerWatch {

    // What the watch says.
    enum Decision: Equatable {
        // The machine has its name: the entry is left on.
        case none
        // The machine has no name: the entry goes off, and the machine is
        // asked through the resolver of the network until the way out works.
        case hold
    }

    // How long the provider is given to come back after the entry was
    // written.
    //
    // The provider starts because the entry was written, and the system needs
    // a moment to bring it back. It was measured to take twenty two seconds
    // on this machine on the twenty second of November 2026, and the wait is
    // given up after thirty. A provider that is not there after that is not
    // coming, and the machine is sent to the resolver of the network.
    static let providerWait: TimeInterval = 30

    // How long one question of the watch is given.
    //
    // The question is a name that is not a name, and the provider of this app
    // refuses such a thing at once: it was measured at no time at all on this
    // machine on the twenty fifth of November 2026. The four seconds are not
    // a wait - they are the ceiling of a question that nobody answers.
    static let answerWait: TimeInterval = 4

    // What is to be done.
    //
    // theProviderAnswered: did the provider of this app answer the machine?
    //
    // The question is a name that is not a name, and it is a new one every
    // time, and the answer that counts is the answer that says "no such
    // name" and has nothing in it. That is the refusal this dns proxy makes
    // of a thing that is not a name, and it is made at once: it does not go
    // through the queue of the provider and it does not go out to the
    // resolvers of the other side of the world.
    //
    // The question that was asked here before this round was a name under
    // .test, and that question went out to the resolvers of the other side of
    // the world. It cost four hundred and twenty milliseconds in the middle
    // and six thousand three hundred and fifty three at the most on this
    // machine on the twenty fifth of November 2026, and four questions of
    // thirty were not answered at all. The queue of the provider was the
    // reason, and it said so itself: a hundred thousand questions
    // had gone out, they had waited nine hundred and sixty seven
    // milliseconds in the middle and three thousand seven hundred and eighty
    // three at the most, and twenty three thousand six hundred and fifty one
    // of them had been too late already.
    //
    // So that question was not about the machine. It was about the queue of
    // the provider and the mood of the resolvers - and the entry of the dns
    // proxy was turned off because of it while the provider was answering
    // the names of the machine.
    //
    // The provider that is not there is the one case in which the entry has
    // to go off: the machine has no way to the names at all then, and the
    // resolver of the network is the only way out it has. The road of the
    // resolvers of the other side of the world is another matter, and the
    // watch of the machine (the timer of the book) is the one that looks at
    // it.
    static func decide(theProviderAnswered: Bool) -> Decision {
        if theProviderAnswered { return .none }
        return .hold
    }
}
