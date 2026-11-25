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

    // How long the machine is given to answer, once the provider is there.
    //
    // Four seconds, and not two: the road of the resolvers that speak tls
    // answers in a tenth of a second, but the road of the other side of the
    // world was measured at three thousand milliseconds in the middle on this
    // machine on the twenty fifth of November 2026 (3000 ms in the middle,
    // 3035 ms at the most). A question that is given two seconds would call a
    // road that is working a dark one, and the machine would be sent to the
    // resolver of the network for nothing.
    static let answerWait: TimeInterval = 4

    // What is to be done.
    //
    // providerIsThere: is the provider of this app running? The question that
    // is not a name is asked of the machine, and this dns proxy refuses a
    // thing that is not a name at once - that refusal is the mark of the
    // provider of this app.
    //
    // theMachineAnswered: did the machine get an answer for a name? "No such
    // name" is an answer, and the failure means that the machine has no name
    // for anything.
    //
    // The provider that is not there is a machine with no name as well, so
    // both of them end in the same place: the entry goes off, and the machine
    // is asked through the resolver of the network.
    static func decide(providerIsThere: Bool, theMachineAnswered: Bool) -> Decision {
        if providerIsThere && theMachineAnswered { return .none }
        return .hold
    }
}
