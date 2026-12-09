import Foundation

// What the app has seen of the provider channel since it started, and what
// it does about the rule sync messages because of it.
//
// The system checks the provider channel against the signature of the app, so
// a build that is not signed by a developer never gets a message through it
// to its own extension. Every rule sync message of such a build is handed
// over and never answered: one line of error for the message, and one line
// of warning for it when the answer is late. The list is sent again on every
// start of the tunnel, so the log says the same thing again and again, and
// none of it is news.
//
// Seen on the fourth of December 2026 on a build that is signed ad hoc: the
// two rule sync messages of a start of the tunnel were handed over and never
// answered. How many messages of the day went that way was not counted.
//
// The signature is not what decides it. The app does not read its own
// signature to stop sending: a build that is signed and whose extension is
// slow to answer for a moment would be treated like one that can never
// answer, and a rule that is changed in that moment would not go out over a
// channel that works. What decides it is what the channel did. The handshake
// asks the extension who it is when the tunnel comes up, and it asks again
// before it gives up; a handshake that gives up is one tunnel that never
// answered.
//
// One such tunnel is not enough. The extension may be slow to come up, and
// the next tunnel may answer. Two tunnel starts in a row that ended without
// an answer, with no answered handshake in between, are taken for a channel
// that does not carry the messages of this build. That is all they are: what
// was seen, and not a promise that the next tunnel is the same. The moment
// something answers, the count begins again and the messages go out.
//
// Every tunnel has a number of its own, and only the tunnel of now may
// change the count and the state of the channel. The session of the provider
// is the same object for every tunnel, so the answer of the tunnel of before
// can come late - after the tunnel of now is up. Such an answer says
// something about the tunnel of before, and it is not allowed to take the
// count away from the tunnels of now, and it is not allowed to write the
// state of the channel either: that state is what the rules window decides
// on, and a late answer must not decide for the tunnel of now.
//
// The notice of the system that says the tunnel is connected comes again for
// a tunnel that is up: the tunnel goes to reasserting and comes back to
// connected. That is the same tunnel, and it does not begin a second round
// and a second handshake: a tunnel that answered nothing would be counted
// twice. A tunnel that comes up after a session said that the tunnel was down
// is a tunnel of its own. What ends the round of the tunnel that is up is a
// session saying that the tunnel is down, and not the token of a start: the
// notice is about the session, and whatever observer of it is alive sees the
// same session. The object of the session does not tell the tunnels apart -
// the managers are loaded again for every start, and the same tunnel can be
// looked at through another object - so what tells them apart is a session
// saying that the tunnel is down.
//
// Then the rule sync messages are held back, and the list is left to the way
// that does not use the channel: the start of the tunnel carries the list as
// it was when the start was asked for.
//
// That is only true of a tunnel that the app started itself, and only of the
// list that went in with that start. The list of the preferences is read
// again when the tunnel comes up, and the two are told apart by their
// identity. A list that was saved between the ask for the start and the
// tunnel being up is not the list that went in with the start, and it goes
// over the channel like any other list. A tunnel that the system brought up
// on its own carries no list of the app at all, and the list is sent to it.
//
// Whether the extension runs the list is said by the line of the extension
// and read back elsewhere; the held-back messages never said it, because
// nobody answered them.
//
// Every start of the tunnel has a token of its own. The token says which
// start a callback belongs to, so that a callback of a start that is over
// writes nothing: it does not take the identity of the start of now away,
// and it does not add to the count of the silent tunnels. The token is
// handed out the moment the start is asked for, and not when the main queue
// gets to it, because the answer of the system comes late and the start
// that comes after it may already be on its way.
//
// The token is not a proof of where a tunnel came from. The session of the
// provider is the same object for every tunnel, so the notice that says the
// tunnel is up is about the session and not about one start of it. The list
// of the start keeps that apart on its own: the tunnel of now is the tunnel
// of the start of now only when the start went through and the tunnel came
// up after it. A tunnel that cannot be traced back to a start of the app
// carries no list of the app at all, and the list of the preferences goes
// to it over the channel like it goes to any other tunnel.
//
// The decision is a plain function of the count, and the count is a plain
// state, on purpose: both can be asked about without a tunnel.

/// The box that lets the gate of a stop read the silence of the channel
/// without the ViewModel.
///
/// The silence itself is a value. The gate of a stop is handed down through
/// the clearing of the extension as an escaping argument, and a gate that
/// captured the value would freeze the round of it: a new token would still
/// take the stop of before out, but the case of the token that stays the
/// same while the tunnel goes down and comes up again - the round moving
/// under the same token - would slip past the gate of it. The box is a
/// reference, so the gate reads the round of now under the lock, the way it
/// always has, while it holds nothing of the ViewModel - the ViewModel may
/// be deiniting while the gate is still in flight, and a strong capture of
/// it in the gate would be a capture of memory that is already going.
final class ChannelSilenceBox {
    var theSilence = ProviderChannelSilence()
}

extension TunnelStartTokens {
    /// The gate of a stop, built the way the app builds it.
    ///
    /// The gate captures the snapshot of the stop, the by-hand mark, the
    /// tokens and the box of the silence - the reference, and not the value.
    /// The box is read under the lock when the gate runs, so a start that
    /// was asked for after the stop refuses the gate of it, exactly as it
    /// did when the gate read the silence of the ViewModel directly. What
    /// the gate must not capture is the ViewModel itself: the gate is
    /// handed down through the clearing of the extension as an escaping
    /// argument, the stop can be asked for from deinit, and a strong
    /// reference built while the object deinits does not keep it alive -
    /// the gate would be holding memory that is already going.
    func theGateOfTheStop(theStop: TheStopThatWasAskedFor,
                          theStopIsByHand: Bool,
                          theSilenceBox: ChannelSilenceBox) -> (() -> Void) -> Bool {
        return { [theStop, theStopIsByHand, self, theSilenceBox] work in
            self.runIfTheStopMayGoOn(theStop,
                                     theStopIsByHand: theStopIsByHand,
                                     theNumberOfTheTunnelThatIsUp: { theSilenceBox.theSilence.theNumberOfTheTunnelThatIsUp },
                                     work)
        }
    }
}

struct ProviderChannelSilence {

    /// How many tunnel starts in a row may end without an answer before the
    /// rule sync messages are held back.
    ///
    /// One is what the rules window already acts on: the channel of that
    /// tunnel is closed, and the list is not sent. Two is the row: the tunnel
    /// before it did not answer either, and nothing in between said that the
    /// channel works.
    static let holdBackAfter = 2

    /// Whether the rule sync messages are held back.
    ///
    /// The count is the number of tunnel starts in a row whose handshake gave
    /// up. It is asked while the handshake of the tunnel that is up now has
    /// not said anything yet, so the tunnel of now is not in it.
    static func holdsTheRuleSync(handshakesWithoutAnswer: Int) -> Bool {
        return handshakesWithoutAnswer >= holdBackAfter
    }

    /// How many tunnel starts in a row ended without an answer.
    ///
    /// The row is over the tunnels of every round: a tunnel that gave up
    /// adds one to it, and a tunnel that answered takes it away.
    private(set) var handshakesWithoutAnswer = 0

    /// The number of the round of tunnels that is going on now.
    ///
    /// It is a number and not a count: it only says whether a callback
    /// belongs to the tunnel of now or to a tunnel that is over.
    private(set) var currentRound = 0

    /// Whether a tunnel of the app is up now.
    ///
    /// The system says again that the tunnel is connected for a tunnel that
    /// is up: the tunnel goes to reasserting and comes back to connected, and
    /// that is the same tunnel. One tunnel has one handshake, and a second
    /// handshake for the same tunnel would count a tunnel that answered
    /// nothing a second time.
    ///
    /// A start that is asked for does not change it. The start of the app is
    /// not the tunnel that is up: the tunnel that is up goes on until its
    /// session says that it is down. So the token of the start and the tunnel
    /// that is up are two things, and the round belongs to the tunnel.
    ///
    /// It is not told apart by the object of the session. The managers are
    /// loaded again for every start, and the connection of a manager that was
    /// loaded again is not the object of the connection before: the same
    /// tunnel can be looked at through another object. So a notice that says
    /// the tunnel is connected is about the tunnel that is up while no
    /// session said that the tunnel is down.
    private(set) var aTunnelIsUp = false

    /// How many tunnels of the app have come up.
    ///
    /// It is a number and not a count: it says which tunnel of the app is the
    /// one that is up. An answer of a stop that was asked for before is not
    /// allowed to stop a tunnel that came up after the stop was asked for,
    /// and this is what tells the two tunnels apart - the token and the
    /// object of the session may be the same for both.
    private(set) var theNumberOfTheTunnelThatIsUp = 0


    /// The session that said that the tunnel is up.
    ///
    /// Only the session that said it can say that it is down. A notice of a
    /// session that carries no tunnel of the app says nothing about the
    /// tunnel that is up: it must not end the round of the tunnel that is up,
    /// and it must not let a tunnel of another session begin a round of its
    /// own while the tunnel that is up is up.
    private(set) var theSessionThatSaidItIsUp: ObjectIdentifier?

    /// A new round of tunnels begins.
    ///
    /// The handshake of the tunnel of now is the one that counts, and the
    /// number it gets is the one that every callback of it carries.
    ///
    /// The app does not call this itself: it goes through `theTunnelCameUp`,
    /// so that a tunnel that is up never gets a second round.
    mutating func aNewRoundBegans() -> Int {
        currentRound += 1
        return currentRound
    }

    /// The tunnel came up, and it begins a round of its own.
    ///
    /// It gives nothing back while a tunnel of the app is up: the notice is
    /// about the tunnel that is up, and that tunnel has its round and its
    /// handshake. A tunnel that comes up after a session said that the tunnel
    /// was down is a tunnel of its own.
    ///
    /// It gives nothing back for a notice of a start that is not the one of
    /// now: the caller hands in the attempt of now with the notice, and a
    /// notice of the attempt before must not take the round from the tunnel
    /// of the start of now.
    mutating func theTunnelCameUp(ofTheSession session: ObjectIdentifier, attempt: Int, theAttemptOfNow: Int) -> Int? {
        guard !aTunnelIsUp, attempt == theAttemptOfNow else { return nil }
        aTunnelIsUp = true
        theSessionThatSaidItIsUp = session
        theAttemptOfTheTunnelThatIsUp = attempt
        theNumberOfTheTunnelThatIsUp += 1
        return aNewRoundBegans()
    }

    /// The attempt whose tunnel is the one that is up.
    ///
    /// It is written when a round is begun, and it is what the tunnel hands
    /// back when it goes down: the list of that attempt and no other one is
    /// the list that was running in it.
    private(set) var theAttemptOfTheTunnelThatIsUp: Int?


    /// The tunnel is down, and that session is the one that said it was up.
    ///
    /// The round of the tunnel that was up is over at once, and the callbacks
    /// of its handshake that come late write nothing. A tunnel that comes up
    /// after that begins a round of its own.
    ///
    /// It gives back the attempt whose tunnel went down, so that the caller
    /// takes away the list of that attempt and of no other one - the keeper
    /// and the wait for the tunnel to be down do not know which attempt the
    /// tunnel that is up belonged to, and the attempt of now may be another
    /// one by now.
    ///
    /// A session that did not say that the tunnel is up says nothing: the
    /// tunnel that is up goes on, and its round is not ended by the notice of
    /// a session that carries no tunnel of the app.
    mutating func theTunnelIsDown(ofTheSession session: ObjectIdentifier) -> Int? {
        guard aTunnelIsUp, theSessionThatSaidItIsUp == session else { return nil }
        aTunnelIsUp = false
        theSessionThatSaidItIsUp = nil
        let theAttemptThatWentDown = theAttemptOfTheTunnelThatIsUp
        theAttemptOfTheTunnelThatIsUp = nil
        theRoundIsOver()
        return theAttemptThatWentDown
    }

    /// The round is over, unless a tunnel of the app is up.
    ///
    /// A start that was given up on ends the round of the handshake that is
    /// in flight: nothing of that start may write anything any more. A tunnel
    /// that is up is another matter: the start that was given up on says
    /// nothing about the tunnel that is up, and the callbacks of the
    /// handshake of the tunnel that is up still count.
    mutating func theRoundIsOverUnlessATunnelIsUp() {
        guard !aTunnelIsUp else { return }
        theRoundIsOver()
    }

    /// The round of the tunnel is over.
    ///
    /// The number moves on, so that everything that comes from the tunnel
    /// that is over is a callback of a tunnel that is not the one of now.
    ///
    /// It does not say that the tunnel that is up is down. A tunnel that was
    /// asked to stop and a start that was given up on end the round of the
    /// handshake this way: the tunnel that is up may be up still, and a
    /// notice that says it is connected again must not begin a second round
    /// for it.
    mutating func theRoundIsOver() {
        currentRound += 1
    }

    /// Whether a callback belongs to the round of the tunnel of now.
    func isFromTheRoundNow(_ round: Int) -> Bool {
        return round == currentRound
    }

    /// The handshake gave up: nothing answered this tunnel.
    ///
    /// A message that could not even be handed over is counted the same way.
    /// The handshake ends the same way in both cases, and the channel is
    /// closed for the tunnel in both cases: what is counted is the tunnel
    /// that ended without an answer, and not the reason it did.
    ///
    /// A callback of a tunnel that is not the one of now counts nothing: it
    /// says something about the tunnel of before, and the row is about the
    /// tunnels of now.
    mutating func theHandshakeEndedWithoutAnswer(round: Int) {
        guard isFromTheRoundNow(round) else { return }
        handshakesWithoutAnswer += 1
    }

    /// Something answered the handshake: this build, or another one.
    ///
    /// Either way the channel carries messages, and the count begins again
    /// at nothing. What the other build does with the rules is another
    /// question, and the window asks it on its own.
    ///
    /// A callback of a tunnel that is not the one of now takes nothing away:
    /// the answer came late, and it is about the tunnel of before.
    mutating func theHandshakeWasAnswered(round: Int) {
        guard isFromTheRoundNow(round) else { return }
        handshakesWithoutAnswer = 0
    }

    /// Whether the rule sync messages are held back.
    var holdsTheRuleSync: Bool {
        return ProviderChannelSilence.holdsTheRuleSync(handshakesWithoutAnswer: handshakesWithoutAnswer)
    }

    /// The one line that says why the list is not sent and where the rules
    /// went instead, when the tunnel has just come up.
    ///
    /// The list went with the start of the tunnel, and that is all this line
    /// says. Whether the extension is running that list is said by the line
    /// of the extension itself, and not here.
    func theLineOfTheStart() -> String {
        return "rule sync: the extension answered nothing on the last \(handshakesWithoutAnswer) tunnel start(s), "
            + "so the list is not sent over the provider channel; the list is given to the tunnel with this start, "
            + "and whether the extension runs it is said by the line of the extension itself"
    }

    /// The one line that says why the list is not sent and where the rules
    /// go instead, when the rules were changed in the window.
    ///
    /// The tunnel is restarted, and the list goes in with the start of the
    /// tunnel that comes up. That is all this line says: whether the
    /// extension is running that list is said by the line of the extension
    /// itself, and not here.
    func theLineOfTheWindow() -> String {
        return "rule sync: the extension answered nothing on the last \(handshakesWithoutAnswer) tunnel start(s), "
            + "so the list is not sent over the provider channel; the tunnel is restarted and the list is given to it with the start"
    }
}

// The tokens of the starts of the tunnel.
//
// The start of the tunnel is asked for on a thread of the system, and the
// answer of it comes on another one, so the token is handed out under a
// lock: two starts never get the same token, and the token of the start of
// now is known the moment the start is asked for.
//
// The token says which start a callback belongs to. It does not say which
// tunnel came up: that is another question, and the list of the start is
// what answers it.
final class TunnelStartTokens {

    /// How many tokens have been handed out.
    private var handedOut = 0

    /// The lock: the starts are asked for on more than one thread, and two
    /// of them must never get the same token. The same lock keeps a stop of
    /// the tunnel and a start of the tunnel from passing each other: the
    /// question whether a stop is still the stop of the tunnel of now and
    /// the stopping itself are done under it, and a token handed out in
    /// between waits for it.
    private let lock = NSLock()

    /// The token of a start of the tunnel that is being asked for now.
    func handOutAToken() -> Int {
        return theStartIsAskedFor(ofTheSession: nil)
    }

    /// The token of a start of the tunnel that is being asked for now, and
    /// the session that was given to it.
    ///
    /// Both are written under the lock and at once: the attempt of now is
    /// this token from this moment on, and not from the moment the main queue
    /// gets to it, and the session of the attempt of now is the session of
    /// this start from the same moment. A notice that says the tunnel is up
    /// comes on the main queue, and it reads the two together: it never sees
    /// the session of the attempt before with the token of the attempt of now.
    func theStartIsAskedFor(ofTheSession session: NSObject?) -> Int {
        lock.lock()
        defer { lock.unlock() }
        handedOut += 1
        theAttemptThatIsWritten = handedOut
        theSessionOfTheAttempt = session
        return handedOut
    }

    /// Asks a question under the lock, and gives its answer.
    ///
    /// The lock is held while the question is asked, so that the answer is
    /// about one moment: a start that is asked for in between waits for the
    /// question, and its token is handed out after.
    func askUnderTheLock<T>(_ question: (_ theLastTokenHandedOut: Int, _ theAttemptOfNow: Int) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return question(handedOut, theAttemptThatIsWritten)
    }

    /// The attempt of the start that is the one of now, and the session
    /// that was given to it.
    private var theAttemptThatIsWritten = 0
    private var theSessionOfTheAttempt: NSObject?

    /// The attempt of the start that is the one of now.
    var theAttemptOfNow: Int {
        lock.lock()
        defer { lock.unlock() }
        return theAttemptThatIsWritten
    }

    /// The attempt of the start that is the one of now, and the session of
    /// it.
    ///
    /// Both are read together and under the lock. The session is nil only
    /// when a start was asked for without one, which the app never does.
    func theAttemptOfNowAndItsSession() -> (attempt: Int, session: NSObject)? {
        lock.lock()
        defer { lock.unlock() }
        return theAttemptOfNowAndItsSessionUnderTheLock
    }

    private var theAttemptOfNowAndItsSessionUnderTheLock: (attempt: Int, session: NSObject)? {
        guard let theSessionOfTheAttempt else { return nil }
        return (attempt: theAttemptThatIsWritten, session: theSessionOfTheAttempt)
    }

    /// Does the work under the lock only when the notice is the notice of
    /// the attempt of now.
    ///
    /// The attempt of now and its session are read under the lock, together,
    /// and the work is done under the same lock with them: a start that is
    /// asked for in between waits for the work. The work gives back whether
    /// the round was begun, and that is what comes out.
    func runIfTheNoticeIsOfTheAttemptOfNow(_ notice: (attempt: Int, session: NSObject),
                                           _ work: (_ theAttemptOfNow: Int, _ theSessionOfTheAttemptOfNow: NSObject) -> Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let it = theAttemptOfNowAndItsSessionUnderTheLock else { return false }
        guard it.attempt == notice.attempt, it.session === notice.session else { return false }
        return work(it.attempt, it.session)
    }

    /// Runs the work under the lock.
    ///
    /// A start that is asked for while the work is going on waits for it, and
    /// its token is handed out after the work was done. The work asks its
    /// question through `askUnderTheLock` is not needed: it holds the lock
    /// already, and it reads what it needs through the values that are meant
    /// for the holder of the lock.
    func runUnderTheLock(_ work: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        work()
    }

    /// Does the work of a stop under the lock, when the stop may still go on.
    ///
    /// The question and the work are done under the lock, so a start that is
    /// asked for in between waits for the work, and its token is handed out
    /// after the work was done. Whether the stop may go on is asked of
    /// `TheStopThatWasAskedFor`, and a stop by hand is never overtaken.
    func runIfTheStopMayGoOn(_ theStop: TheStopThatWasAskedFor,
                             theStopIsByHand: Bool,
                             theNumberOfTheTunnelThatIsUp: () -> Int,
                             _ work: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard TheStopThatWasAskedFor.theStopMayGoOn(
            theStop, theStopIsByHand: theStopIsByHand,
            theLastTokenHandedOut: handedOut,
            theNumberOfTheTunnelThatIsUp: theNumberOfTheTunnelThatIsUp()) else { return false }
        work()
        return true
    }

    /// The last token that was handed out, for a caller that holds the lock.
    var theLastTokenHandedOutByTheHolder: Int { return handedOut }
}

// The list of rules that went in with a start of the tunnel.
//
// The start of the tunnel is the way the rules go in without the provider
// channel, and the rule sync message of the tunnel of now may be left out
// when the list that went in with the start is the list of the preferences
// of now.
//
// The identity belongs to one start and to nothing else. A start that was
// not made, a start that threw, a tunnel that was asked to stop, a tunnel
// that went down and a start that was given up on all take it away again, and
// a tunnel that the system brought up on its own carries no identity at all.
// An identity that is left over would be a list that the app believes went
// in with a tunnel that never carried it, and the rules of the person would
// not be in the extension.
//
// The token of the start says which start a callback belongs to. A callback
// of a start that is over writes nothing: the identity of the start of now
// stays what it is, and the count of the silent tunnels is not touched.
//
// The token is not a proof of where the tunnel came from. The session of
// the provider is the same object for every tunnel, so a notice that says
// the tunnel is up is about the session and not about one start of it, and
// the tunnel that comes up may be a tunnel that the system brought up on
// its own. So the list of the start says that on its own: the tunnel of now
// is the tunnel of the start of now only when the start went through and
// the tunnel came up after it.
//
// The identity is the identity of the list of rules and not the list itself:
// two lists that are the same have the same identity, and the app only has
// to know whether the list of now is the list that went in.
enum TheFirstTunnelOfTheStart {
    case didNotComeUp
    case isUp
    case wentDown
}

struct TheListThatGoesInWithTheStart {

    /// The token of the attempt of the start of the tunnel of now.
    ///
    /// It is a number and not a count: it only says which attempt of the
    /// start the identity belongs to.
    private(set) var attempt = 0

    /// The identity of the list of rules that went in with the start of the
    /// tunnel, if there is one.
    private(set) var identity: String?

    /// The attempt of the start that the identity belongs to.
    private(set) var theAttemptTheIdentityIsOf = 0

    /// Whether the start of now went through: the system took the start, and
    /// the tunnel of it is on its way.
    private(set) var theStartOfNowWentThrough = false

    /// Where the first tunnel of the start of now is.
    ///
    /// A tunnel that came up after the start of now is the tunnel of the
    /// start of now only the first time: a tunnel goes down and comes up
    /// again, and the second tunnel is a tunnel of its own and carries no
    /// list of the app. So the list of the start is bound to the first tunnel
    /// of the start and to no other one, and it is not bound again for a
    /// tunnel that came up again under the same token.
    private var theFirstTunnelOfTheStart = TheFirstTunnelOfTheStart.didNotComeUp

    /// Whether the start of now was given up on.
    ///
    /// A start that was given up on is over for its list. The callback of its
    /// success may still come - the system took the start and the watch of
    /// the app gave up on it before the tunnel came up - and it must not hand
    /// the list back to a tunnel that comes up under the same token. Only a
    /// new start begins again.
    private var theStartOfNowWasGivenUpOn = false

    /// The attempt of the register that is over, and that is not written here
    /// yet.
    ///
    /// The start is asked for on a thread of the system, and the attempt of
    /// the register becomes the attempt of this list on the main queue. A stop
    /// that comes in between is about the attempt of the register, and this
    /// list does not know it yet: what is written here is the attempt before.
    /// The attempt is remembered here, so that writing it later does not
    /// bring it back.
    private var theAttemptThatIsOverBeforeItWasWritten: Int?

    /// Whether the tunnel of now came up after the start of now.
    var theTunnelOfNowCameUpAfterTheStart: Bool {
        return theFirstTunnelOfTheStart == .isUp
    }

    /// Whether the tunnel of now is the tunnel of the start of now.
    ///
    /// It is the proof that the list which went in with the start is
    /// running in the tunnel of now. Without it the list of the preferences
    /// goes over the channel like it goes to any other tunnel.
    var theTunnelOfNowIsTheTunnelOfTheStartOfNow: Bool {
        return theStartOfNowWentThrough && theTunnelOfNowCameUpAfterTheStart
    }

    /// A new start of the tunnel is going to be made.
    ///
    /// The identity of the attempt before is of no use to this one: the
    /// tunnel of this attempt may be a different tunnel.
    ///
    /// The token is the token of the attempt: it is the number that every
    /// callback of this attempt carries. Without one, the attempt of now is
    /// the one after the attempt before.
    mutating func aStartIsBeingMade(withTheToken token: Int? = nil) {
        attempt = token ?? (attempt + 1)
        identity = nil
        theAttemptTheIdentityIsOf = 0
        theStartOfNowWentThrough = false
        theFirstTunnelOfTheStart = .didNotComeUp
        theStartOfNowWasGivenUpOn = false
        // An attempt that was asked to stop before it was written here is
        // over: it does not begin again at "did not come up", so a success of
        // it that comes late and a tunnel that comes up under the same token
        // carry no list of the app.
        if theAttemptThatIsOverBeforeItWasWritten == attempt {
            theFirstTunnelOfTheStart = .wentDown
            theStartOfNowWasGivenUpOn = true
        }
    }

    /// The attempt of the register is over: it was asked to stop.
    ///
    /// It is the attempt of the register and not the one that is written
    /// here: the start is asked for on a thread of the system, and a stop
    /// that comes before the main queue wrote the attempt is about the
    /// attempt of the register.
    ///
    /// When the attempt was written here already, it is over now and not when
    /// something writes it again: the list that went in with it is not
    /// running any more, and a success of it that comes late and a tunnel
    /// that comes up under the same token do not bring it back.
    mutating func theAttemptOfTheRegisterIsOver(_ token: Int) {
        theAttemptThatIsOverBeforeItWasWritten = token
        guard token == attempt else { return }
        identity = nil
        theAttemptTheIdentityIsOf = 0
        theStartOfNowWentThrough = false
        theStartOfNowWasGivenUpOn = true
        if theFirstTunnelOfTheStart == .didNotComeUp {
            theFirstTunnelOfTheStart = .wentDown
        }
    }

    /// Whether a callback belongs to the start of the tunnel of now.
    ///
    /// A callback of a start that is over belongs to a start that is not the
    /// one of now, and it writes nothing.
    func isTheStartOfNow(_ token: Int) -> Bool {
        return token == attempt
    }

    /// The start of the tunnel went through, and it carried this list.
    ///
    /// The identity is the one of the attempt of now: it belongs to that
    /// start and to no other one.
    ///
    /// The caller asks `isTheStartOfNow` first: a callback of a start that is
    /// over writes nothing, and the identity of the start of now stays what
    /// it is.
    ///
    /// A start that was given up on is over for its list: the callback of its
    /// success comes late, and it writes nothing either.
    mutating func theStartWentThrough(withTheIdentityOf identity: String?) {
        guard !theStartOfNowWasGivenUpOn else { return }
        self.identity = identity
        theAttemptTheIdentityIsOf = attempt
        theStartOfNowWentThrough = true
    }

    /// The start of the tunnel did not go through: nothing went in with it.
    ///
    /// The caller asks `isTheStartOfNow` first: a callback of a start that is
    /// over writes nothing, and the identity of the start of now stays what
    /// it is.
    ///
    /// The start is over for its list, and it stays over: the callback of the
    /// success of this attempt may still come, and a tunnel that comes up
    /// under the same token after it carries no list of the app. Where the
    /// first tunnel of the start is does not move either - a tunnel that went
    /// down, or that was asked to stop, stays over. Only a new start begins
    /// again.
    mutating func theStartDidNotGoThrough() {
        identity = nil
        theAttemptTheIdentityIsOf = 0
        theStartOfNowWentThrough = false
        theStartOfNowWasGivenUpOn = true
    }

    /// The tunnel of now came up.
    ///
    /// It is the tunnel of the start of now only when the start went through
    /// before it came up: a tunnel that the system brought up on its own is
    /// the tunnel of no start of the app, and it carries no list of the app
    /// at all.
    mutating func theTunnelCameUp(withTheToken token: Int) {
        guard token == attempt, !theStartOfNowWasGivenUpOn,
              theFirstTunnelOfTheStart == .didNotComeUp else { return }
        theFirstTunnelOfTheStart = .isUp
    }

    /// The tunnel of the start of now went down. The list that went in with
    /// the start is not running any more, and a tunnel that comes up again
    /// under the same token does not make it the list that is running: that
    /// tunnel is a tunnel of its own.
    mutating func theTunnelOfTheStartWentDown() {
        guard theFirstTunnelOfTheStart == .isUp else { return }
        theFirstTunnelOfTheStart = .wentDown
    }

    /// The tunnel is gone: what went in with it is not running any more.
    ///
    /// The first tunnel of the start is over, whether it came up or not: a
    /// start whose tunnel was asked to stop is over for its list, and a tunnel
    /// that comes up later under the same token - after a success of the start
    /// that comes late - does not make the list the list that is running. Only
    /// a new start begins at "did not come up" again.
    mutating func theTunnelIsGone() {
        identity = nil
        theAttemptTheIdentityIsOf = 0
        theStartOfNowWentThrough = false
        theFirstTunnelOfTheStart = .wentDown
    }

    /// Whether the list of the preferences of now is the list that went in
    /// with the start of the tunnel of the attempt of now.
    ///
    /// It is false when there is no identity at all: nothing went in with a
    /// start that the app knows of, and the list is sent over the channel
    /// like it is sent to any other tunnel.
    ///
    /// It is false when the tunnel of now is not the tunnel of the start of
    /// now: the list of a start that is over is not running in the tunnel
    /// that is up, and a tunnel that the system brought up on its own
    /// carries no list of the app at all. A list that cannot be traced back
    /// to a tunnel is not a list that is running.
    func theListOfNowIsTheOneThatWentIn(identityOfNow: String) -> Bool {
        guard let identity, theAttemptTheIdentityIsOf == attempt,
              theTunnelOfNowIsTheTunnelOfTheStartOfNow else { return false }
        return identity == identityOfNow
    }
}

// What an answer of an older start may still do.
//
// The start of the tunnel is asked for on the threads of the system, and the
// answer of it comes back later. A start that was given up on has an answer
// that comes back later still - the reason of the system - and a tunnel may
// have come up in between: the repair that the answer asks for takes the
// saved network configuration out of the system, and that stops a tunnel that
// is up. What tells the repair whether it may go on is asked at the moment
// the answer came back, and not the moment the start failed.
enum TheAnswerOfAnOlderStart {

    /// Whether the repair of a start that was given up on may go on.
    ///
    /// The repair takes the saved network configuration out of the system and
    /// asks for the extension again, and that stops a tunnel that is up. It is
    /// bound to the attempt that failed: a start that was asked for after it
    /// - handed out the moment it is asked for, and not when the main queue
    /// gets to it - and a tunnel that came up after it are not the start that
    /// failed, and they are not touched by its repair.
    ///
    /// The number of the tunnel that is up is compared and not only whether a
    /// tunnel is up: a tunnel that came up and went down again after the
    /// failure is a tunnel that the failure says nothing about.
    static func theRepairMayGoOn(theLastTokenHandedOut: Int,
                                 theAttemptThatFailed: Int,
                                 aTunnelIsUp: Bool,
                                 theNumberOfTheTunnelWhenItFailed: Int,
                                 theNumberOfTheTunnelThatIsUp: Int) -> Bool {
        return theLastTokenHandedOut == theAttemptThatFailed
            && !aTunnelIsUp
            && theNumberOfTheTunnelThatIsUp == theNumberOfTheTunnelWhenItFailed
    }
}

// What was true when a stop of the tunnel was asked for.
//
// The answer of the stop comes later, and a start may have been asked for in
// between - handed out the moment it is asked for - or a tunnel may have come
// up in between, under the same token and through the same object of the
// session. What tells the tunnel that the stop was asked for apart from what
// came after it is the last token handed out and the number of the tunnel
// that was up, read together and under the lock of the tokens.
//
// The stop itself, and the restart that waits for the tunnel to be down
// after it, are both bound to this one value: a start that was asked for
// after it overtakes both, and the one value is what says so. It is captured
// once, when the stop is asked for, and not again when the answer comes.
struct TheStopThatWasAskedFor {
    let theLastTokenHandedOut: Int
    let theNumberOfTheTunnelThatIsUp: Int
    /// Whether the stop was the stop of the tunnel of now from the start.
    ///
    /// The stop is asked for after a start. When the tunnel that is up is the
    /// tunnel of the attempt of now - or no tunnel of the app is up - the stop
    /// is the stop of the tunnel of now. When the tunnel that is up is the
    /// tunnel of another attempt, a start was asked for since and its tunnel
    /// came up, and the stop was asked for too late: the number of the tunnel
    /// that was up says so only later, when that tunnel goes down. This is
    /// asked at once, and it does not become true again.
    let theStopWasTheStopOfTheTunnelOfNowFromTheStart: Bool

    /// Reads what is true now, under the lock of the tokens.
    static func ofNow(_ theTokens: TunnelStartTokens,
                      theNumberOfTheTunnelThatIsUp: () -> Int,
                      theAttemptOfTheTunnelThatIsUp: () -> Int?) -> TheStopThatWasAskedFor {
        return theTokens.askUnderTheLock { theLastTokenHandedOut, theAttemptOfNow in
            let theAttemptOfTheTunnel = theAttemptOfTheTunnelThatIsUp()
            return TheStopThatWasAskedFor(
                theLastTokenHandedOut: theLastTokenHandedOut,
                theNumberOfTheTunnelThatIsUp: theNumberOfTheTunnelThatIsUp(),
                theStopWasTheStopOfTheTunnelOfNowFromTheStart: theAttemptOfTheTunnel == nil || theAttemptOfTheTunnel == theAttemptOfNow)
        }
    }

    /// Whether nothing came after this stop: no start was asked for since,
    /// and no tunnel came up since.
    ///
    /// A tunnel that came up and went down again since the stop moved the
    /// number, and the stop says nothing about it either. And a stop that was
    /// asked for while the tunnel of another attempt was up was the stop of
    /// something that is over from the start.
    func nothingCameAfter(theLastTokenHandedOut: Int,
                          theNumberOfTheTunnelThatIsUp: Int) -> Bool {
        return theStopWasTheStopOfTheTunnelOfNowFromTheStart
            && theLastTokenHandedOut == self.theLastTokenHandedOut
            && theNumberOfTheTunnelThatIsUp == self.theNumberOfTheTunnelThatIsUp
    }

    /// Whether the work of a stop may still be done.
    ///
    /// A stop by hand is not excused from what came after it, and it is not
    /// excused from the tunnel that came up after it either: the number of
    /// the tunnel that is up is compared whatever the stop is, and a start
    /// that was asked for after the stop - a token that came after the one
    /// the stop was asked for - overtakes it as well.
    ///
    /// What it is excused from is the one mismatch that the asking of the
    /// stop makes itself: the stop is asked for while a start of the restart
    /// is on its way - its token was handed out, but its tunnel did not come
    /// up - and the tunnel that is up is the tunnel of the attempt before.
    /// The tunnel that is up is the tunnel the person wants down, and the
    /// attempt of the start that is on its way is taken away by the stop
    /// itself. The stop was asked for while that mismatch was there, and the
    /// mismatch does not overtake it.
    ///
    /// An automatic stop is bound to the value that was captured when it was
    /// asked for: a start that came after it, or a tunnel that came up after
    /// it, overtook it, and it does nothing.
    static func theStopMayGoOn(_ theStop: TheStopThatWasAskedFor,
                               theStopIsByHand: Bool,
                               theLastTokenHandedOut: Int,
                               theNumberOfTheTunnelThatIsUp: Int) -> Bool {
        if theStopIsByHand,
           theStop.theLastTokenHandedOut == theLastTokenHandedOut {
            return theStop.theNumberOfTheTunnelThatIsUp == theNumberOfTheTunnelThatIsUp
        }
        return theStop.nothingCameAfter(theLastTokenHandedOut: theLastTokenHandedOut,
                                        theNumberOfTheTunnelThatIsUp: theNumberOfTheTunnelThatIsUp)
    }
}

// A round that was begun for a tunnel that is up, and the session of that
// tunnel.
//
// The session is handed back with the round because the round may be begun by
// a notice of another session: a notice that says the tunnel is up can be the
// notice of the tunnel that was up before, and the tunnel of the attempt of
// now is then read again - and its round is begun for the session of the
// attempt of now, which is not the session of the notice.
struct TheRoundThatWasBegunForATunnel {
    let round: Int
    let session: NSObject
}

// What the notices of the tunnel may do.
//
// The app is told that a tunnel came up and that a tunnel went down, and both
// notices may be about a tunnel that is not the one of the attempt of now.
// What each of them does is decided here and nowhere else, so that the whole
// order of it can be asked about without an app: the gate of a notice that
// says the tunnel is up, the reading again of the tunnel of the attempt of
// now when the notice began nothing, and the reading again after the tunnel
// that was up went down.
//
// The reading again is part of these and not a thing the caller may forget:
// the tunnel of the attempt of now may have come up while the tunnel that was
// up before was still up, and its own notice is not going to come again.
struct TheNoticesOfTheTunnel {

    /// The one place where a round is begun for a tunnel that is up.
    ///
    /// The attempt of now is read from the register at this moment and not
    /// from a snapshot: the register is written the moment a start is asked
    /// for, and a notice of the attempt before must not begin the round.
    ///
    /// The round is begun under the lock of the tokens, and the list of the
    /// start is bound to the tunnel under it too: a start that is asked for
    /// in between waits, the notice of the attempt before is not the one that
    /// begins the round, and the list of the start is bound only to the
    /// tunnel that was begun for its own attempt.
    ///
    /// A notice that comes before the attempt was written begins nothing: the
    /// tunnel is read again when the attempt is written, and that is where it
    /// gets its round.
    static func theRoundIsBegun(ofTheSession session: NSObject,
                                token: Int,
                                theTokens: TunnelStartTokens,
                                theSilence: inout ProviderChannelSilence,
                                theList: inout TheListThatGoesInWithTheStart) -> TheRoundThatWasBegunForATunnel? {
        var theRoundThatWasBegun: Int?
        let theRoundWasBegun = theTokens.runIfTheNoticeIsOfTheAttemptOfNow(
            (attempt: token, session: session)) { theAttemptOfNow, _ in
            guard theList.isTheStartOfNow(theAttemptOfNow) else { return false }
            guard let round = theSilence.theTunnelCameUp(
                ofTheSession: ObjectIdentifier(session), attempt: token, theAttemptOfNow: theAttemptOfNow) else { return false }
            theList.theTunnelCameUp(withTheToken: theAttemptOfNow)
            theRoundThatWasBegun = round
            return true
        }
        guard theRoundWasBegun, let round = theRoundThatWasBegun else { return nil }
        return TheRoundThatWasBegunForATunnel(round: round, session: session)
    }

    /// The tunnel of the attempt of now is read again, and it is said to be up
    /// when it is up.
    ///
    /// A notice that says the tunnel is up can be the notice of the tunnel
    /// that was up before: the tunnel of the attempt of now came up while the
    /// other one was up, and its own notice was the one that was told to be
    /// about that tunnel. The status is asked of the caller now, and it is
    /// asked on the main queue, where the notices come: nothing is begun for
    /// a state that is not there any more.
    static func theTunnelOfNowIsReadAgain(theTokens: TunnelStartTokens,
                                          theSilence: inout ProviderChannelSilence,
                                          theList: inout TheListThatGoesInWithTheStart,
                                          theTunnelOfNowIsUp: (NSObject) -> Bool) -> TheRoundThatWasBegunForATunnel? {
        guard let it = theTokens.theAttemptOfNowAndItsSession() else { return nil }
        guard theTunnelOfNowIsUp(it.session) else { return nil }
        // The attempt of the register is handed in as the attempt of now, and
        // the attempt of the register is what the register says now - not the
        // snapshot that was read a line before.
        return theRoundIsBegun(ofTheSession: it.session, token: it.attempt,
                               theTokens: theTokens, theSilence: &theSilence, theList: &theList)
    }

    /// A notice says the tunnel is up.
    ///
    /// The notice may be about a start that is not the one of now, or about a
    /// tunnel of the app that was up already. The tunnel of the start of now
    /// may have come up in the meantime, and this is the moment to look.
    static func aNoticeSaidTheTunnelIsUp(ofTheSession session: NSObject,
                                         token: Int,
                                         theTokens: TunnelStartTokens,
                                         theSilence: inout ProviderChannelSilence,
                                         theList: inout TheListThatGoesInWithTheStart,
                                         theTunnelOfNowIsUp: (NSObject) -> Bool) -> TheRoundThatWasBegunForATunnel? {
        if let begun = theRoundIsBegun(ofTheSession: session, token: token,
                                       theTokens: theTokens, theSilence: &theSilence, theList: &theList) {
            return begun
        }
        return theTunnelOfNowIsReadAgain(theTokens: theTokens, theSilence: &theSilence, theList: &theList,
                                         theTunnelOfNowIsUp: theTunnelOfNowIsUp)
    }

    /// A notice says the tunnel is down.
    ///
    /// The round is ended without asking the token. The notice is about the
    /// session, and the status is read now: a session that is down has no
    /// tunnel of the app up, whatever attempt is the one of now. An observer of
    /// an attempt that is over sees the same session and ends the round just
    /// as well - otherwise a tunnel that goes down while another start is being
    /// asked for would keep its round, and a callback of its handshake would
    /// still write the count of the silent tunnels.
    ///
    /// The list that went in with a start belongs to that attempt, and it
    /// belongs to the first tunnel of that start: only the attempt of now may
    /// say that its tunnel went down. A tunnel that comes up again under the
    /// same token is a tunnel of its own, and the list of the start does not
    /// become the list that is running for it.
    ///
    /// The tunnel that was up went down, and the tunnel of the attempt of now
    /// may be up already: its notice was about the tunnel that was up before,
    /// and it is not going to come again. So the tunnel of now is read again
    /// here, and not by the caller.
    static func aNoticeSaidTheTunnelIsDown(ofTheSession session: NSObject,
                                           theTokens: TunnelStartTokens,
                                           theSilence: inout ProviderChannelSilence,
                                           theList: inout TheListThatGoesInWithTheStart,
                                           theTunnelOfNowIsUp: (NSObject) -> Bool) -> TheRoundThatWasBegunForATunnel? {
        // The tunnel hands back the attempt whose tunnel went down, and the
        // list of that attempt is the list that was running in it. The
        // attempt of now may be another one by now: the keeper and the wait
        // for the tunnel to be down come here without a token of their own.
        if let theAttemptThatWentDown = theSilence.theTunnelIsDown(ofTheSession: ObjectIdentifier(session)),
           theList.isTheStartOfNow(theAttemptThatWentDown) {
            theList.theTunnelOfTheStartWentDown()
        }
        return theTunnelOfNowIsReadAgain(theTokens: theTokens, theSilence: &theSilence, theList: &theList,
                                         theTunnelOfNowIsUp: theTunnelOfNowIsUp)
    }
}
