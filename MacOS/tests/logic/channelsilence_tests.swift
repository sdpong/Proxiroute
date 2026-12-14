import Foundation

// The silence of the provider channel: what the app has seen of the channel
// since it started, and what it does about the rule sync messages because of
// it.
//
// The account C6 of the book says that on a build that is signed ad hoc
// every rule sync message is handed over and never answered, and that the
// log says so again on every start of the tunnel. The messages are held back
// when the channel has answered nothing for a row of tunnels - and not on the
// signature of the build, and not after one tunnel without an answer.
//
// What is checked here:
//   - one tunnel without an answer does not hold the list back, two in a row
//     do, and so does every count after them
//   - an answer begins the count again at nothing, whichever build answered
//   - the one line of the start and the one line of the window say why the
//     list is not sent and where the rules went, each for its own moment,
//     and they do not say that the rules are in the extension: only the
//     extension says that
//   - the handshake is not changed: it gives up after the same number of
//     tries, with the same wait between them, and it counts the tunnel it
//     gives up on; an answer takes the count away
//   - every tunnel has a number of its own, and only the tunnel of now may
//     change the count and the state of the channel: a callback of the tunnel
//     of before changes nothing
//   - the list that goes in with the start of the tunnel belongs to that one
//     start: a start that threw, a tunnel that was asked to stop, a tunnel
//     that went down and a start that was given up on leave no list behind,
//     and a list that was saved after the start is another list
//   - the list that goes with the start of the tunnel is held back before
//     the message, and the line of the start is written in its place
//   - the rules window keeps its own short circuit for a closed channel, and
//     holds the list back on an unknown channel only when the row is there,
//     before the message and with the restart asked for
//   - an open channel is never held back, and the signature of the build is
//     not what decides it
//   - the two deadlines are not touched: the watchdog of the rule sync that
//     only writes a line, and the wait of the window that restarts the tunnel

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("channel silence tests:")

// ---------------------------------------------------------------- the count and the threshold

check(ProviderChannelSilence.holdBackAfter == 2,
      "one tunnel without an answer is not enough, two in a row are")
check(ProviderChannelSilence.holdsTheRuleSync(handshakesWithoutAnswer: 0) == false,
      "nothing without an answer does not hold the list back")
check(ProviderChannelSilence.holdsTheRuleSync(handshakesWithoutAnswer: 1) == false,
      "one tunnel without an answer does not hold the list back: that is not a row")
check(ProviderChannelSilence.holdsTheRuleSync(handshakesWithoutAnswer: 2) == true,
      "two tunnels in a row without an answer hold the list back")
check(ProviderChannelSilence.holdsTheRuleSync(handshakesWithoutAnswer: 3) == true,
      "three tunnels in a row without an answer hold the list back")
check(ProviderChannelSilence.holdsTheRuleSync(handshakesWithoutAnswer: ProviderChannelSilence.holdBackAfter + 1) == true,
      "every count past the threshold holds the list back")
check(ProviderChannelSilence.holdsTheRuleSync(handshakesWithoutAnswer: ProviderChannelSilence.holdBackAfter - 1) == false,
      "the count just under the threshold does not hold the list back")

// ---------------------------------------------------------------- the memory of the handshakes

var silence = ProviderChannelSilence()
check(silence.handshakesWithoutAnswer == 0,
      "the app starts with no tunnel that ended without an answer")
check(!silence.holdsTheRuleSync,
      "the app starts without holding the list back")

let theFirstRound = silence.aNewRoundBegans()
silence.theHandshakeEndedWithoutAnswer(round: theFirstRound)
check(silence.handshakesWithoutAnswer == 1,
      "a handshake that gives up is one tunnel without an answer")
check(!silence.holdsTheRuleSync,
      "the first tunnel of the app does not hold the list back: the extension may be slow")

let theSecondRound = silence.aNewRoundBegans()
silence.theHandshakeEndedWithoutAnswer(round: theSecondRound)
check(silence.handshakesWithoutAnswer == 2,
      "a second handshake that gives up is a row")
check(silence.holdsTheRuleSync,
      "the row holds the list back")

let theThirdRound = silence.aNewRoundBegans()
silence.theHandshakeEndedWithoutAnswer(round: theThirdRound)
check(silence.handshakesWithoutAnswer == 3 && silence.holdsTheRuleSync,
      "a third tunnel without an answer keeps the list held back")

silence.theHandshakeWasAnswered(round: theThirdRound)
check(silence.handshakesWithoutAnswer == 0,
      "an answer takes the row away")
check(!silence.holdsTheRuleSync,
      "after an answer the list goes out again")

silence.theHandshakeEndedWithoutAnswer(round: theThirdRound)
check(silence.handshakesWithoutAnswer == 1 && !silence.holdsTheRuleSync,
      "after an answer the row begins again at one, and one is not a row")
silence.theHandshakeEndedWithoutAnswer(round: theThirdRound)
check(silence.holdsTheRuleSync,
      "and the second tunnel without an answer after it is a row again")

var answeredAtOnce = ProviderChannelSilence()
answeredAtOnce.aNewRoundBegans()
answeredAtOnce.theHandshakeWasAnswered(round: answeredAtOnce.currentRound)
check(answeredAtOnce.handshakesWithoutAnswer == 0 && !answeredAtOnce.holdsTheRuleSync,
      "an answer when nothing was counted counts nothing")

// ---------------------------------------------------------------- the round of every tunnel

// The session of the provider is the same object for every tunnel, so the
// answer of the tunnel of before can come late - after the tunnel of now is
// up. A late answer says something about the tunnel of before, and it is not
// allowed to change the count of the tunnels of now.
var rounds = ProviderChannelSilence()
let theRoundOfBefore = rounds.aNewRoundBegans()
check(rounds.isFromTheRoundNow(theRoundOfBefore),
      "the tunnel of now is the round of now")
rounds.theHandshakeEndedWithoutAnswer(round: theRoundOfBefore)
rounds.theHandshakeEndedWithoutAnswer(round: theRoundOfBefore)
check(rounds.handshakesWithoutAnswer == 2,
      "two tunnels in a row without an answer are a row")
let theRoundOfNow = rounds.aNewRoundBegans()
check(!rounds.isFromTheRoundNow(theRoundOfBefore),
      "the round of the tunnel of before is not the round of now")
check(rounds.isFromTheRoundNow(theRoundOfNow),
      "the tunnel of now has a round of its own")
rounds.theHandshakeWasAnswered(round: theRoundOfBefore)
check(rounds.handshakesWithoutAnswer == 2,
      "a late answer of the tunnel of before takes nothing away")
rounds.theHandshakeEndedWithoutAnswer(round: theRoundOfBefore)
check(rounds.handshakesWithoutAnswer == 2,
      "a late give-up of the tunnel of before counts nothing")
rounds.theHandshakeWasAnswered(round: theRoundOfNow)
check(rounds.handshakesWithoutAnswer == 0,
      "the answer of the tunnel of now takes the row away")
rounds.theHandshakeEndedWithoutAnswer(round: theRoundOfNow)
check(rounds.handshakesWithoutAnswer == 1,
      "the give-up of the tunnel of now counts one tunnel without an answer")

// The round of a tunnel that is over is over for good: a callback of it that
// comes after it is over changes nothing.
var over = ProviderChannelSilence()
let theRoundOfTheTunnelThatIsOver = over.aNewRoundBegans()
over.theHandshakeEndedWithoutAnswer(round: theRoundOfTheTunnelThatIsOver)
check(over.handshakesWithoutAnswer == 1,
      "the tunnel of the round is counted")
over.theRoundIsOver()
check(!over.isFromTheRoundNow(theRoundOfTheTunnelThatIsOver),
      "the round of a tunnel that is over is not the round of now")
over.theHandshakeWasAnswered(round: theRoundOfTheTunnelThatIsOver)
check(over.handshakesWithoutAnswer == 1,
      "a late answer of a tunnel that is over takes nothing away")
over.theHandshakeEndedWithoutAnswer(round: theRoundOfTheTunnelThatIsOver)
check(over.handshakesWithoutAnswer == 1,
      "a late give-up of a tunnel that is over counts nothing")

// ---------------------------------------------------------------- the list that went in with the start

// The list of the rules goes in with the start of the tunnel, and that is the
// way in that does not use the provider channel. The identity of that list
// belongs to that one start, and to nothing else.
var theList = TheListThatGoesInWithTheStart()
check(!theList.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "no start has been made: no list went in with a tunnel")
theList.aStartIsBeingMade()
check(!theList.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a start that is being made carries no list yet: the list is sent")
theList.theStartWentThrough(withTheIdentityOf: "a")
check(!theList.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "the list that went in with the start is not the list of now until the tunnel of now is the tunnel of that start")
theList.theTunnelCameUp(withTheToken: 1)
check(theList.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "the list that went in with the start is the list of now: the message is left out")
check(!theList.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "a list that was saved after the start is another list: the message goes out")

// A start that did not go through carries no list at all.
var theStartThatThrew = TheListThatGoesInWithTheStart()
theStartThatThrew.aStartIsBeingMade()
theStartThatThrew.theStartWentThrough(withTheIdentityOf: "a")
theStartThatThrew.aStartIsBeingMade()
theStartThatThrew.theStartDidNotGoThrough()
check(!theStartThatThrew.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a start that threw carries no list: the message goes out")

// A tunnel that was asked to stop carries no list any more.
var theTunnelThatWasStopped = TheListThatGoesInWithTheStart()
theTunnelThatWasStopped.aStartIsBeingMade()
theTunnelThatWasStopped.theStartWentThrough(withTheIdentityOf: "a")
theTunnelThatWasStopped.theTunnelIsGone()
check(!theTunnelThatWasStopped.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a tunnel that was asked to stop carries no list: the message goes out")

// A tunnel that went down carries no list any more.
var theTunnelThatWentDown = TheListThatGoesInWithTheStart()
theTunnelThatWentDown.aStartIsBeingMade()
theTunnelThatWentDown.theStartWentThrough(withTheIdentityOf: "a")
theTunnelThatWentDown.theTunnelIsGone()
check(!theTunnelThatWentDown.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a tunnel that went down carries no list: the message goes out")

// A start that was given up on never brought a tunnel up, so the tunnel that
// the system brings up later carries no list of the app.
var theStartThatWasGivenUpOn = TheListThatGoesInWithTheStart()
theStartThatWasGivenUpOn.aStartIsBeingMade()
theStartThatWasGivenUpOn.theStartWentThrough(withTheIdentityOf: "a")
theStartThatWasGivenUpOn.theStartDidNotGoThrough()
check(!theStartThatWasGivenUpOn.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a start that was given up on leaves no list behind for a tunnel of the system")

// A new start of the tunnel takes the list of the start before away: the
// tunnel of this start may be a different tunnel.
var theNewStart = TheListThatGoesInWithTheStart()
theNewStart.aStartIsBeingMade()
theNewStart.theStartWentThrough(withTheIdentityOf: "a")
theNewStart.aStartIsBeingMade()
check(!theNewStart.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a new start of the tunnel takes the list of the start before away")

// ---------------------------------------------------------------- the tokens of the starts

// Every start of the tunnel gets a token of its own, and every callback of
// that start carries it: the answer of the system comes late, and a late
// answer of a start that is over must not write anything for the start of
// now.
//
// The token is handed out under a lock, because the start of the tunnel is
// asked for on a thread of the system and the answer comes on another one.
var theTokens = TunnelStartTokens()
let theTokenOfTheFirstStart = theTokens.handOutAToken()
let theTokenOfTheSecondStart = theTokens.handOutAToken()
check(theTokenOfTheFirstStart != theTokenOfTheSecondStart,
      "two starts of the tunnel never get the same token")
let theTokenOfTheThirdStart = theTokens.handOutAToken()
check(theTokenOfTheThirdStart != theTokenOfTheSecondStart,
      "every start of the tunnel gets a token of its own")
check(theTokens.askUnderTheLock { theLastTokenHandedOut, _ in theLastTokenHandedOut } == theTokenOfTheThirdStart,
      "the last token handed out is known the moment the start is asked for")

// The token and the session of a start are written at once, and they are read
// together: a session is never read with the token of a start that came after
// it, and a token is never the attempt of now before the start is asked for.
let theStarts = TunnelStartTokens()
check(theStarts.theAttemptOfNowAndItsSession() == nil,
      "no start has been asked for: there is no attempt of now with a session")
let theSessionOfTheFirstStart = NSObject()
let theTokenOfTheFirstStartOfTheStarts = theStarts.theStartIsAskedFor(ofTheSession: theSessionOfTheFirstStart)
check(theStarts.theAttemptOfNow == theTokenOfTheFirstStartOfTheStarts,
      "the attempt of now is the token the moment the start is asked for, and not when the main queue gets to it")
check(theStarts.theAttemptOfNowAndItsSession()?.attempt == theTokenOfTheFirstStartOfTheStarts
        && theStarts.theAttemptOfNowAndItsSession()?.session === theSessionOfTheFirstStart,
      "the attempt of now and its session are read together")
let theSessionOfTheSecondStart = NSObject()
let theTokenOfTheSecondStartOfTheStarts = theStarts.theStartIsAskedFor(ofTheSession: theSessionOfTheSecondStart)
check(theStarts.theAttemptOfNowAndItsSession()?.attempt == theTokenOfTheSecondStartOfTheStarts
        && theStarts.theAttemptOfNowAndItsSession()?.session === theSessionOfTheSecondStart,
      "a newer start takes the attempt of now and its session at once: the session of the start before is not read with the token of the start of now")

// ---------------------------------------------------------------- the two gates of the start of the tunnel

// The rule sync message of the start of the tunnel is left out only when
// both of the gates hold: the row of the tunnels that answered nothing, and
// the list that went in with the start of the tunnel of now.
//
// The decision of the app is written out here in the same way, so that the
// checks below walk through the decision and not only through the parts of
// it that are a state of their own.
func theTwoGatesHold(_ silence: ProviderChannelSilence,
                     _ list: TheListThatGoesInWithTheStart,
                     identityOfNow: String) -> Bool {
    return silence.holdsTheRuleSync && list.theListOfNowIsTheOneThatWentIn(identityOfNow: identityOfNow)
}

// ---------------------------------------------------------------- a callback of a start that is over

// The success of a start that is over comes late: the tunnel of now may be
// the tunnel of another attempt, and the list of that attempt must not be
// taken away by it.
var theLateSuccess = TheListThatGoesInWithTheStart()
theLateSuccess.aStartIsBeingMade(withTheToken: 1)
theLateSuccess.theStartWentThrough(withTheIdentityOf: "a")
theLateSuccess.theTunnelCameUp(withTheToken: 1)
// The attempt of now begins: it may be a different tunnel.
theLateSuccess.aStartIsBeingMade(withTheToken: 2)
theLateSuccess.theStartWentThrough(withTheIdentityOf: "b")
theLateSuccess.theTunnelCameUp(withTheToken: 2)
check(theLateSuccess.isTheStartOfNow(1) == false,
      "the token of the attempt before is not the token of the attempt of now")
// The success of the attempt before comes late, and the app asks the token
// before it writes anything.
if theLateSuccess.isTheStartOfNow(1) {
    theLateSuccess.theStartWentThrough(withTheIdentityOf: "a")
}
check(theLateSuccess.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "the success of the attempt before did not take the list of the attempt of now away")
check(!theLateSuccess.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "the list of the attempt before did not become the list of the attempt of now")

// The failure of a start that is over comes late as well.
var theLateFailure = TheListThatGoesInWithTheStart()
theLateFailure.aStartIsBeingMade(withTheToken: 1)
theLateFailure.theStartWentThrough(withTheIdentityOf: "a")
theLateFailure.aStartIsBeingMade(withTheToken: 2)
theLateFailure.theStartWentThrough(withTheIdentityOf: "b")
theLateFailure.theTunnelCameUp(withTheToken: 2)
if theLateFailure.isTheStartOfNow(1) {
    theLateFailure.theStartDidNotGoThrough()
}
check(theLateFailure.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "the failure of the attempt before did not take the list of the attempt of now away")

// ---------------------------------------------------------------- a tunnel that the system brought up

// The session of the provider is the same object for every tunnel, so the
// notice that says the tunnel is up does not say which start brought it up.
// A tunnel that the system brought up on its own carries no list of the
// app, and the list of the preferences goes to it over the channel.
var theTunnelOfTheSystem = TheListThatGoesInWithTheStart()
theTunnelOfTheSystem.aStartIsBeingMade(withTheToken: 1)
// The start of the app was given up on: the tunnel that comes up is not the
// tunnel of that start.
theTunnelOfTheSystem.theStartDidNotGoThrough()
theTunnelOfTheSystem.theTunnelCameUp(withTheToken: 1)
check(!theTunnelOfTheSystem.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a tunnel that the system brought up carries no list of the app")

// The row of the tunnels that answered nothing is there, and the list of
// the preferences is the list of the attempt of now: the two gates of the
// start of the tunnel do not hold for a tunnel of the system, so the list
// goes out.
var theRowOfTheSilentTunnels = ProviderChannelSilence()
theRowOfTheSilentTunnels.aNewRoundBegans()
theRowOfTheSilentTunnels.theHandshakeEndedWithoutAnswer(round: theRowOfTheSilentTunnels.currentRound)
theRowOfTheSilentTunnels.aNewRoundBegans()
theRowOfTheSilentTunnels.theHandshakeEndedWithoutAnswer(round: theRowOfTheSilentTunnels.currentRound)
check(theRowOfTheSilentTunnels.holdsTheRuleSync,
      "two tunnels without an answer hold the list back")
check(!theTwoGatesHold(theRowOfTheSilentTunnels, theTunnelOfTheSystem, identityOfNow: "a"),
      "the two gates of the start of the tunnel do not hold for a tunnel of the system: the list goes out")

// The tunnel of a start of the app holds both of the gates: the list went
// in with the start, and it is the list of the preferences of now.
var theTunnelOfTheApp = TheListThatGoesInWithTheStart()
theTunnelOfTheApp.aStartIsBeingMade(withTheToken: 1)
theTunnelOfTheApp.theStartWentThrough(withTheIdentityOf: "a")
theTunnelOfTheApp.theTunnelCameUp(withTheToken: 1)
check(theTwoGatesHold(theRowOfTheSilentTunnels, theTunnelOfTheApp, identityOfNow: "a"),
      "the two gates of the start of the tunnel hold for the tunnel of a start of the app: the message is left out")

// ---------------------------------------------------------------- one tunnel is counted once

// The tunnel of the app is the same tunnel after a stop that did not take:
// the round of it is over and no new round begins, so the tunnel is not
// counted a second time.
var theTunnelThatStayedUp = ProviderChannelSilence()
let theRoundOfTheTunnelThatStayedUp = theTunnelThatStayedUp.aNewRoundBegans()
theTunnelThatStayedUp.theRoundIsOver()
check(!theTunnelThatStayedUp.isFromTheRoundNow(theRoundOfTheTunnelThatStayedUp),
      "the round of the tunnel that stayed up is over: it is not counted a second time")
theTunnelThatStayedUp.theHandshakeEndedWithoutAnswer(round: theRoundOfTheTunnelThatStayedUp)
check(theTunnelThatStayedUp.handshakesWithoutAnswer == 0,
      "the tunnel that stayed up is not counted a second time")

// ---------------------------------------------------------------- one tunnel that is up is one tunnel

// The system says again that the tunnel is connected for a tunnel that is
// up: the tunnel goes to reasserting and comes back to connected. That is
// the same tunnel, and it does not begin a second round - a tunnel that
// answered nothing would be counted twice.
let theObjectOfTheSessionOfA = NSObject()
let theObjectOfTheSessionOfB = NSObject()
let theSessionOfA = ObjectIdentifier(theObjectOfTheSessionOfA)
let theSessionOfB = ObjectIdentifier(theObjectOfTheSessionOfB)
check(theSessionOfA != theSessionOfB,
      "the two objects of the sessions are two objects of their own")
var oneTunnel = ProviderChannelSilence()
check(!oneTunnel.aTunnelIsUp,
      "no tunnel of the app is up at the start")
let theRoundOfTheOneTunnel = oneTunnel.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1)
check(theRoundOfTheOneTunnel != nil,
      "a tunnel that comes up begins a round of its own")
// A notice of a start that is not the one of now begins nothing: the attempt
// of the start of now is known the moment its token is handed out, and the
// notice of the attempt before must not take the round from the tunnel of the
// start of now.
var theNoticeOfTheAttemptBefore = ProviderChannelSilence()
check(theNoticeOfTheAttemptBefore.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 2) == nil,
      "a notice that says the tunnel is up for a start that is not the one of now begins nothing")
check(!theNoticeOfTheAttemptBefore.aTunnelIsUp,
      "and it does not say that a tunnel is up")
let theRoundOfTheTunnelOfTheStartOfNow = theNoticeOfTheAttemptBefore.theTunnelCameUp(ofTheSession: theSessionOfB, attempt: 2, theAttemptOfNow: 2)
check(theRoundOfTheTunnelOfTheStartOfNow != nil && theNoticeOfTheAttemptBefore.aTunnelIsUp,
      "the tunnel of the start of now begins its round after it")
// B came up first and was told that the tunnel that was up before is the one
// that is up; then A says it is down. B is read again and gets its round -
// once.
var bCameUpWhileAWasUp = ProviderChannelSilence()
let theTokensOfAB = TunnelStartTokens()
let theTokenOfTheStartOfAWhileAWasUp = theTokensOfAB.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfA)
let theRoundOfTheTunnelOfA = bCameUpWhileAWasUp.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: theTokenOfTheStartOfAWhileAWasUp, theAttemptOfNow: theTokensOfAB.theAttemptOfNow)!
let theTokenOfTheStartOfBWhileAWasUp = theTokensOfAB.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfB)
check(bCameUpWhileAWasUp.theTunnelCameUp(ofTheSession: theSessionOfB, attempt: theTokenOfTheStartOfBWhileAWasUp, theAttemptOfNow: theTokensOfAB.theAttemptOfNow) == nil,
      "B comes up while A is up: its notice is about the tunnel that is up, and it begins nothing")
check(bCameUpWhileAWasUp.isFromTheRoundNow(theRoundOfTheTunnelOfA),
      "the round of A is still the one of now")
check(bCameUpWhileAWasUp.theTunnelIsDown(ofTheSession: theSessionOfA) == theTokenOfTheStartOfAWhileAWasUp,
      "A says it is down and hands back its attempt")
check(bCameUpWhileAWasUp.theTunnelCameUp(ofTheSession: theSessionOfB, attempt: theTokenOfTheStartOfBWhileAWasUp, theAttemptOfNow: theTokensOfAB.theAttemptOfNow) != nil,
      "B is read again after A went down, and it gets its round")
check(bCameUpWhileAWasUp.theTunnelCameUp(ofTheSession: theSessionOfB, attempt: theTokenOfTheStartOfBWhileAWasUp, theAttemptOfNow: theTokensOfAB.theAttemptOfNow) == nil,
      "and only once: a notice that says B is connected again is about the tunnel that is up")
check(oneTunnel.aTunnelIsUp && oneTunnel.theSessionThatSaidItIsUp == theSessionOfA,
      "the session that said the tunnel is up is remembered")
check(oneTunnel.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1) == nil,
      "the same tunnel told to be connected again does not begin a second round")
check(oneTunnel.currentRound == theRoundOfTheOneTunnel,
      "the round of the tunnel that is up did not move for the notice that says connected again")
check(oneTunnel.isFromTheRoundNow(theRoundOfTheOneTunnel!),
      "the handshake of the tunnel that is up is still the one that counts")
// The same tunnel looked at through another object of the session: the
// managers are loaded again for every start, and the connection of a manager
// that was loaded again is not the object of the connection before.
check(oneTunnel.theTunnelCameUp(ofTheSession: theSessionOfB, attempt: 1, theAttemptOfNow: 1) == nil,
      "the tunnel that is up, told to be connected again through another object of the session, does not begin a second round")
check(oneTunnel.currentRound == theRoundOfTheOneTunnel,
      "the round of the tunnel that is up did not move for another object of the session")
check(oneTunnel.theSessionThatSaidItIsUp == theSessionOfA,
      "the session that said the tunnel is up is still the one that said it")
// A session that did not say that the tunnel is up says nothing about it.
oneTunnel.theTunnelIsDown(ofTheSession: theSessionOfB)
check(oneTunnel.aTunnelIsUp && oneTunnel.isFromTheRoundNow(theRoundOfTheOneTunnel!),
      "a session that carries no tunnel of the app does not end the round of the tunnel that is up")
// The session that said it is up says that it is down.
oneTunnel.theTunnelIsDown(ofTheSession: theSessionOfA)
check(!oneTunnel.aTunnelIsUp && oneTunnel.theSessionThatSaidItIsUp == nil,
      "the session that said the tunnel is up says that it is down: no tunnel of the app is up")
check(!oneTunnel.isFromTheRoundNow(theRoundOfTheOneTunnel!),
      "the round of the tunnel that went down is over at once")
let theRoundOfTheNextTunnel = oneTunnel.theTunnelCameUp(ofTheSession: theSessionOfB, attempt: 1, theAttemptOfNow: 1)
check(theRoundOfTheNextTunnel != nil && theRoundOfTheNextTunnel != theRoundOfTheOneTunnel,
      "a tunnel that comes up after the tunnel before it was down begins a round of its own")
oneTunnel.theHandshakeEndedWithoutAnswer(round: theRoundOfTheOneTunnel!)
check(oneTunnel.handshakesWithoutAnswer == 0,
      "the late give-up of the tunnel that went down counts nothing")

// A tunnel that is told to be connected again is counted once.
var countedOnce = ProviderChannelSilence()
let theRoundOfTheCountedTunnel = countedOnce.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1)!
countedOnce.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1)
countedOnce.theTunnelCameUp(ofTheSession: theSessionOfB, attempt: 1, theAttemptOfNow: 1)
countedOnce.theHandshakeEndedWithoutAnswer(round: theRoundOfTheCountedTunnel)
check(countedOnce.handshakesWithoutAnswer == 1,
      "a tunnel that is told to be connected again is counted once")
countedOnce.theHandshakeWasAnswered(round: theRoundOfTheCountedTunnel)
check(countedOnce.handshakesWithoutAnswer == 0,
      "the answer of the tunnel that is up takes the row away, whatever notices came again")

// A start that was given up on ends the round of the handshake in flight,
// and it does not end the round of a tunnel that is up.
var givenUpWithNoTunnelUp = ProviderChannelSilence()
let theRoundOfTheStartThatFailed = givenUpWithNoTunnelUp.aNewRoundBegans()
givenUpWithNoTunnelUp.theHandshakeEndedWithoutAnswer(round: theRoundOfTheStartThatFailed)
givenUpWithNoTunnelUp.theRoundIsOverUnlessATunnelIsUp()
check(!givenUpWithNoTunnelUp.isFromTheRoundNow(theRoundOfTheStartThatFailed),
      "a start that was given up on while no tunnel is up ends the round of the handshake in flight")
var givenUpWhileATunnelIsUp = ProviderChannelSilence()
let theRoundOfTheTunnelThatIsUp = givenUpWhileATunnelIsUp.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1)!
givenUpWhileATunnelIsUp.theRoundIsOverUnlessATunnelIsUp()
check(givenUpWhileATunnelIsUp.isFromTheRoundNow(theRoundOfTheTunnelThatIsUp),
      "a start that was given up on while a tunnel is up does not end the round of the tunnel that is up")

// A tunnel that was asked to stop may be up still: the round of the handshake
// is over, and the tunnel is not said to be down.
var askedToStop = ProviderChannelSilence()
let theRoundOfTheTunnelThatWasAskedToStop = askedToStop.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1)!
askedToStop.theRoundIsOver()
check(askedToStop.aTunnelIsUp,
      "a tunnel that was asked to stop is not said to be down by the request")
check(askedToStop.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1) == nil,
      "the tunnel that was asked to stop and is up still does not begin a second round")

// ---------------------------------------------------------------- the tunnel that went down

// The tunnel goes down and the keeper has not noticed it yet. The round of
// it is over at once, and the callbacks of the handshake of it that come
// after that write nothing: not the count and not the state of the channel.
//
// The session of the provider is the same object for every tunnel, so the
// tunnel can come up again on the same session, and the callbacks of the
// tunnel of before are still the callbacks of the tunnel of before.
var afterTheDisconnect = ProviderChannelSilence()
let theRoundOfTheTunnelThatWentDown = afterTheDisconnect.aNewRoundBegans()
afterTheDisconnect.theHandshakeEndedWithoutAnswer(round: theRoundOfTheTunnelThatWentDown)
check(afterTheDisconnect.handshakesWithoutAnswer == 1,
      "the tunnel that answered nothing is counted")
// The tunnel goes down: the round of it is over at once.
afterTheDisconnect.theRoundIsOver()
// The same session comes up again: the tunnel of the second time is a
// tunnel of its own, and it gets a round of its own.
let theRoundOfTheTunnelThatCameUpAgain = afterTheDisconnect.aNewRoundBegans()
check(afterTheDisconnect.isFromTheRoundNow(theRoundOfTheTunnelThatCameUpAgain),
      "the tunnel that came up again has a round of its own")
// The answer of the tunnel of before comes late.
afterTheDisconnect.theHandshakeWasAnswered(round: theRoundOfTheTunnelThatWentDown)
check(afterTheDisconnect.handshakesWithoutAnswer == 1,
      "the late answer of the tunnel of before takes nothing away")
afterTheDisconnect.theHandshakeEndedWithoutAnswer(round: theRoundOfTheTunnelThatWentDown)
check(afterTheDisconnect.handshakesWithoutAnswer == 1,
      "the late give-up of the tunnel of before counts nothing")

// The list that went in with the tunnel that went down is not running any
// more, and the late callbacks do not make it the list that is running.
var theListAfterTheDisconnect = TheListThatGoesInWithTheStart()
theListAfterTheDisconnect.aStartIsBeingMade(withTheToken: 1)
theListAfterTheDisconnect.theStartWentThrough(withTheIdentityOf: "a")
theListAfterTheDisconnect.theTunnelCameUp(withTheToken: 1)
check(theListAfterTheDisconnect.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "the list that went in with the start is running in the tunnel of now")
theListAfterTheDisconnect.theTunnelIsGone()
check(!theListAfterTheDisconnect.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "the list of the tunnel that went down is not running any more")
if theListAfterTheDisconnect.isTheStartOfNow(1) {
    theListAfterTheDisconnect.theStartWentThrough(withTheIdentityOf: "a")
}
check(!theListAfterTheDisconnect.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "the late callback of the tunnel of before does not make its list the list that is running")

// ---------------------------------------------------------------- the answer of a stop that was asked for before

// The stop is asked for, and the answer of it comes later. A start may have
// been asked for in between - handed out the moment it is asked for, and not
// when the main queue gets to it - or a tunnel may have come up in between,
// under the same token and through the same object of the session. The
// question and the work are done under one lock, so that a start that is
// asked for in between waits for the work.
var theTokensOfTheStop = TunnelStartTokens()
let theTokenOfA = theTokensOfTheStop.theStartIsAskedFor(ofTheSession: NSObject())
var theTunnelOfA = ProviderChannelSilence()
let theRoundOfA = theTunnelOfA.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: theTokenOfA, theAttemptOfNow: theTokenOfA)!
var theWorkWasDone = 0
// The stop is asked for while the tunnel of the attempt of now is up.
let theStopOfA = TheStopThatWasAskedFor.ofNow(theTokensOfTheStop,
                                              theNumberOfTheTunnelThatIsUp: { theTunnelOfA.theNumberOfTheTunnelThatIsUp },
                                              theAttemptOfTheTunnelThatIsUp: { theTunnelOfA.theAttemptOfTheTunnelThatIsUp })
check(theTokensOfTheStop.runIfTheStopMayGoOn(theStopOfA, theStopIsByHand: false, theNumberOfTheTunnelThatIsUp: { theTunnelOfA.theNumberOfTheTunnelThatIsUp },
                                               { theWorkWasDone += 1 }),
      "the answer of a stop that was asked for before stops the tunnel when nothing came after it")
check(theWorkWasDone == 1,
      "and the work was done")

// A start was asked for after the stop: the token was handed out, and the
// main queue has not written anything yet.
let theTokenOfB = theTokensOfTheStop.theStartIsAskedFor(ofTheSession: NSObject())
check(!theTokensOfTheStop.runIfTheStopMayGoOn(theStopOfA, theStopIsByHand: false, theNumberOfTheTunnelThatIsUp: { theTunnelOfA.theNumberOfTheTunnelThatIsUp },
                                                { theWorkWasDone += 1 }),
      "the answer of a stop that was asked for before does nothing when a token was handed out after it, even though the main queue wrote nothing yet")
check(theWorkWasDone == 1,
      "and the work was not done")

// The gate of the stop of the app is built by the one maker of gates, the
// one the app calls: it captures the snapshot of the stop, the by-hand mark,
// the tokens and the box of the silence - the reference, and not the value.
// The same tunnel then says that it is down: the notice reads the tunnel of
// the same attempt again, the round moves in that same box - the token stays
// the one of before - and the gate of the stop of before is refused. The box
// is a reference, so the gate reads what is true when it runs, and not what
// was true when it was built.
var theTokensOfTheGate = TunnelStartTokens()
let theObjectOfTheSessionOfTheGate = NSObject()
let theSessionOfTheGate = ObjectIdentifier(theObjectOfTheSessionOfTheGate)
let theTokenOfTheGateStart = theTokensOfTheGate.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheGate)
let theBoxOfTheGate = ChannelSilenceBox()
var theListOfTheGate = TheListThatGoesInWithTheStart()
theListOfTheGate.aStartIsBeingMade(withTheToken: theTokenOfTheGateStart)
let theRoundOfTheGate = theBoxOfTheGate.theSilence.theTunnelCameUp(ofTheSession: theSessionOfTheGate, attempt: theTokenOfTheGateStart, theAttemptOfNow: theTokenOfTheGateStart)!
let theStopOfTheGate = TheStopThatWasAskedFor.ofNow(theTokensOfTheGate,
                                                    theNumberOfTheTunnelThatIsUp: { theBoxOfTheGate.theSilence.theNumberOfTheTunnelThatIsUp },
                                                    theAttemptOfTheTunnelThatIsUp: { theBoxOfTheGate.theSilence.theAttemptOfTheTunnelThatIsUp })
let theGateOfTheStop = theTokensOfTheGate.theGateOfTheStop(theStop: theStopOfTheGate,
                                                           theStopIsByHand: false,
                                                           theSilenceBox: theBoxOfTheGate)
theWorkWasDone = 0
check(theGateOfTheStop({ theWorkWasDone += 1 }),
      "the gate of the app reads the round of now through the box when nothing came after it")
check(theWorkWasDone == 1,
      "and the work was done")
let theBegunByTheDownOfTheGate = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsDown(
    ofTheSession: theObjectOfTheSessionOfTheGate,
    theTokens: theTokensOfTheGate,
    theSilence: &theBoxOfTheGate.theSilence,
    theList: &theListOfTheGate,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheGate })
check(theBegunByTheDownOfTheGate != nil && theBegunByTheDownOfTheGate?.round != theRoundOfTheGate,
      "the notice that says the tunnel is down reads the tunnel of the same attempt again, and the round in the box moves")
let theStopAfterTheDown = TheStopThatWasAskedFor.ofNow(theTokensOfTheGate,
                                                       theNumberOfTheTunnelThatIsUp: { theBoxOfTheGate.theSilence.theNumberOfTheTunnelThatIsUp },
                                                       theAttemptOfTheTunnelThatIsUp: { theBoxOfTheGate.theSilence.theAttemptOfTheTunnelThatIsUp })
check(theStopAfterTheDown.theLastTokenHandedOut == theStopOfTheGate.theLastTokenHandedOut,
      "the token is still the one the stop was asked for")
check(theStopAfterTheDown.theNumberOfTheTunnelThatIsUp != theStopOfTheGate.theNumberOfTheTunnelThatIsUp,
      "and the round of now has moved in the box the gate reads")
check(!theGateOfTheStop({ theWorkWasDone += 1 }),
      "so the gate of the app refuses the stop of before, with the token of before, because the box moved")
check(theWorkWasDone == 1,
      "and the work was not done")
_ = theRoundOfTheGate

// The stop was asked for while the tunnel of another attempt was up: B came
// up while A was up, A went down, and now B is the tunnel that is up. The
// stop of A was asked for too late, and it is not the stop of B.
var theTunnelsOfTheLateStop = ProviderChannelSilence()
let theTokensOfTheLateStop = TunnelStartTokens()
let theTokenOfTheStartOfA = theTokensOfTheLateStop.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfA)
_ = theTunnelsOfTheLateStop.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: theTokenOfTheStartOfA, theAttemptOfNow: theTokenOfTheStartOfA)!
// B was asked for while A is up, and B was given the same object of the
// session as A. The stop of A is asked for now: the tunnel that is up is the
// tunnel of A, and the attempt of now is B - the stop is the stop of
// something that is over from the start.
let theTokenOfTheStartOfBForTheLateStop = theTokensOfTheLateStop.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfA)
let theStopAskedForTooLate = TheStopThatWasAskedFor.ofNow(theTokensOfTheLateStop,
                                                          theNumberOfTheTunnelThatIsUp: { theTunnelsOfTheLateStop.theNumberOfTheTunnelThatIsUp },
                                                          theAttemptOfTheTunnelThatIsUp: { theTunnelsOfTheLateStop.theAttemptOfTheTunnelThatIsUp })
check(!theStopAskedForTooLate.theStopWasTheStopOfTheTunnelOfNowFromTheStart,
      "a stop that was asked for while the tunnel of another attempt was up was the stop of something that is over from the start")
check(!theTokensOfTheLateStop.runIfTheStopMayGoOn(theStopAskedForTooLate, theStopIsByHand: false, theNumberOfTheTunnelThatIsUp: { theTunnelsOfTheLateStop.theNumberOfTheTunnelThatIsUp },
                                                    { theWorkWasDone += 1 }),
      "and it does nothing, even though the token and the number of the tunnel did not change")
check(theWorkWasDone == 1,
      "and the work was not done")
// A goes down after it, and B comes up on the same object of the session:
// the stop does not become the stop of the tunnel of now again.
_ = theTunnelsOfTheLateStop.theTunnelIsDown(ofTheSession: theSessionOfA)
check(!theTokensOfTheLateStop.runIfTheStopMayGoOn(theStopAskedForTooLate, theStopIsByHand: false, theNumberOfTheTunnelThatIsUp: { theTunnelsOfTheLateStop.theNumberOfTheTunnelThatIsUp },
                                                    { theWorkWasDone += 1 }),
      "and the stop does not come back to life when the tunnel that was up went down")
_ = theTunnelsOfTheLateStop.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: theTokenOfTheStartOfBForTheLateStop, theAttemptOfNow: theTokenOfTheStartOfBForTheLateStop)
check(!theTokensOfTheLateStop.runIfTheStopMayGoOn(theStopAskedForTooLate, theStopIsByHand: false, theNumberOfTheTunnelThatIsUp: { theTunnelsOfTheLateStop.theNumberOfTheTunnelThatIsUp },
                                                    { theWorkWasDone += 1 }),
      "and not when the tunnel of the newer start came up either")
check(theWorkWasDone == 1,
      "and the work was not done")

// The number of the tunnel that is up is compared as well: a tunnel that came
// up under the same token is not the tunnel that the stop was asked for.
let theTokensOfTheSecondStop = TunnelStartTokens()
let theOnlyToken = theTokensOfTheSecondStop.theStartIsAskedFor(ofTheSession: NSObject())
var theTunnelsOfOneToken = ProviderChannelSilence()
let theRoundOfTheFirstTunnelOfOneToken = theTunnelsOfOneToken.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: theOnlyToken, theAttemptOfNow: theOnlyToken)!
let theStopOfTheFirstTunnelOfOneToken = TheStopThatWasAskedFor.ofNow(theTokensOfTheSecondStop,
                                                                     theNumberOfTheTunnelThatIsUp: { theTunnelsOfOneToken.theNumberOfTheTunnelThatIsUp },
                                                                     theAttemptOfTheTunnelThatIsUp: { theTunnelsOfOneToken.theAttemptOfTheTunnelThatIsUp })
_ = theTunnelsOfOneToken.theTunnelIsDown(ofTheSession: theSessionOfA)
let theRoundOfTheSecondTunnelOfOneToken = theTunnelsOfOneToken.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: theOnlyToken, theAttemptOfNow: theOnlyToken)!
check(theRoundOfTheSecondTunnelOfOneToken != theRoundOfTheFirstTunnelOfOneToken,
      "a tunnel that comes up again after its session said it was down is a tunnel of its own, under the same token")
check(!theTokensOfTheSecondStop.runIfTheStopMayGoOn(theStopOfTheFirstTunnelOfOneToken, theStopIsByHand: false, theNumberOfTheTunnelThatIsUp: { theTunnelsOfOneToken.theNumberOfTheTunnelThatIsUp },
                                                      { theWorkWasDone += 1 }),
      "the answer of a stop that was asked for before does nothing when a tunnel came up after it under the same token")
check(theWorkWasDone == 1,
      "and the work was not done")

// The tunnel hands back the attempt whose tunnel went down, so that the list
// of that attempt and of no other one is taken away. The keeper and the wait
// for the tunnel to be down come without a token of their own, and the
// attempt of now may be another one by then.
check(theTunnelOfA.theAttemptOfTheTunnelThatIsUp == theTokenOfA,
      "the tunnel that is up knows the attempt whose tunnel it is")
check(theTunnelOfA.theTunnelIsDown(ofTheSession: theSessionOfB) == nil,
      "a session that did not say the tunnel is up ends nothing and hands back nothing")
check(theTunnelOfA.aTunnelIsUp,
      "and the tunnel that is up is still up")
check(theTunnelOfA.theTunnelIsDown(ofTheSession: theSessionOfA) == theTokenOfA,
      "the session that said the tunnel is up hands back the attempt whose tunnel went down")
check(theTunnelOfA.theAttemptOfTheTunnelThatIsUp == nil && !theTunnelOfA.aTunnelIsUp,
      "and no tunnel of the app is up after it")

// The state that the answer leaves alone: the list of the start that came
// after the stop is still the list that is running.
var theStopThatWasAskedForBefore = TheListThatGoesInWithTheStart()
theStopThatWasAskedForBefore.aStartIsBeingMade(withTheToken: 1)
theStopThatWasAskedForBefore.theStartWentThrough(withTheIdentityOf: "a")
theStopThatWasAskedForBefore.theTunnelCameUp(withTheToken: 1)
theStopThatWasAskedForBefore.aStartIsBeingMade(withTheToken: 2)
theStopThatWasAskedForBefore.theStartWentThrough(withTheIdentityOf: "b")
theStopThatWasAskedForBefore.theTunnelCameUp(withTheToken: 2)
// The stop of the first start is asked for while its tunnel is up, and the
// second start comes after it: the answer of that stop does not take the
// list of the second start away.
let theTokensOfTheStopOfTheList = TunnelStartTokens()
let theTunnelsOfTheStopOfTheList = ProviderChannelSilence()
_ = theTokensOfTheStopOfTheList.theStartIsAskedFor(ofTheSession: NSObject())
let theStopOfTheFirstListOfAll = TheStopThatWasAskedFor.ofNow(theTokensOfTheStopOfTheList,
                                                              theNumberOfTheTunnelThatIsUp: { theTunnelsOfTheStopOfTheList.theNumberOfTheTunnelThatIsUp },
                                                              theAttemptOfTheTunnelThatIsUp: { theTunnelsOfTheStopOfTheList.theAttemptOfTheTunnelThatIsUp })
// The second start is asked for after the stop.
_ = theTokensOfTheStopOfTheList.theStartIsAskedFor(ofTheSession: NSObject())
theStopThatWasAskedForBefore.aStartIsBeingMade(withTheToken: 1)
theStopThatWasAskedForBefore.theStartWentThrough(withTheIdentityOf: "a")
theStopThatWasAskedForBefore.theTunnelCameUp(withTheToken: 1)
theStopThatWasAskedForBefore.aStartIsBeingMade(withTheToken: 2)
theStopThatWasAskedForBefore.theStartWentThrough(withTheIdentityOf: "b")
theStopThatWasAskedForBefore.theTunnelCameUp(withTheToken: 2)
if !theTokensOfTheStopOfTheList.runIfTheStopMayGoOn(theStopOfTheFirstListOfAll, theStopIsByHand: false, theNumberOfTheTunnelThatIsUp: { theTunnelsOfTheStopOfTheList.theNumberOfTheTunnelThatIsUp },
                                                      { theStopThatWasAskedForBefore.theTunnelIsGone() }) {
    // nothing: the answer of the stop of the tunnel before does nothing
}
check(theStopThatWasAskedForBefore.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "the answer of a stop that was asked for before does not take the list of the start that came after it away")
check(!theStopThatWasAskedForBefore.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "the list of the start before it is not the list that is running")

// The state of the silence cannot tell two tunnels apart on the same object
// of the session, and it does not try to: a tunnel that is up is one tunnel
// until its session says that it is down. What keeps the answer of the stop of
// the tunnel before away from the tunnel of the start that came after it is
// the gate above, and the app asks it.
var theSameObjectOfTheSession = ProviderChannelSilence()
let theRoundOfTheFirstTunnelOnTheObject = theSameObjectOfTheSession.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1)!
check(theSameObjectOfTheSession.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1) == nil,
      "a second notice of the same object of the session is about the tunnel that is up")
check(theSameObjectOfTheSession.isFromTheRoundNow(theRoundOfTheFirstTunnelOnTheObject),
      "the round of the tunnel that is up is not ended by a notice of the object of its session")

// The repair of a start that was given up on is bound to the attempt that
// failed: a start that was asked for after it, or a tunnel that came up
// after it, is not touched by its repair. The repair takes the saved network
// configuration out of the system and asks for the extension again, and that
// stops a tunnel that is up.
check(TheAnswerOfAnOlderStart.theRepairMayGoOn(theLastTokenHandedOut: 3, theAttemptThatFailed: 3, aTunnelIsUp: false,
                                               theNumberOfTheTunnelWhenItFailed: 1, theNumberOfTheTunnelThatIsUp: 1),
      "the repair of a start that was given up on goes on when nothing came after the attempt that failed")
check(!TheAnswerOfAnOlderStart.theRepairMayGoOn(theLastTokenHandedOut: 4, theAttemptThatFailed: 3, aTunnelIsUp: false,
                                                theNumberOfTheTunnelWhenItFailed: 1, theNumberOfTheTunnelThatIsUp: 1),
      "the repair does nothing when a start was asked for after the attempt that failed, even though no tunnel is up")
check(!TheAnswerOfAnOlderStart.theRepairMayGoOn(theLastTokenHandedOut: 3, theAttemptThatFailed: 3, aTunnelIsUp: true,
                                                theNumberOfTheTunnelWhenItFailed: 1, theNumberOfTheTunnelThatIsUp: 2),
      "the repair does nothing while a tunnel of the app is up")
check(!TheAnswerOfAnOlderStart.theRepairMayGoOn(theLastTokenHandedOut: 3, theAttemptThatFailed: 3, aTunnelIsUp: false,
                                                theNumberOfTheTunnelWhenItFailed: 1, theNumberOfTheTunnelThatIsUp: 2),
      "the repair does nothing when a tunnel came up and went down again after the failure: the failure says nothing about it")

// The number of the tunnel that is up moves with every tunnel that comes up,
// and it does not move for a notice that says the tunnel that is up is
// connected again.
var theNumbersOfTheTunnels = ProviderChannelSilence()
check(theNumbersOfTheTunnels.theNumberOfTheTunnelThatIsUp == 0,
      "no tunnel of the app has come up at the start")
theNumbersOfTheTunnels.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1)
check(theNumbersOfTheTunnels.theNumberOfTheTunnelThatIsUp == 1,
      "the first tunnel that comes up is the first one")
theNumbersOfTheTunnels.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1)
check(theNumbersOfTheTunnels.theNumberOfTheTunnelThatIsUp == 1,
      "the notice that says the tunnel that is up is connected again is not another tunnel")
theNumbersOfTheTunnels.theTunnelIsDown(ofTheSession: theSessionOfA)
theNumbersOfTheTunnels.theTunnelCameUp(ofTheSession: theSessionOfA, attempt: 1, theAttemptOfNow: 1)
check(theNumbersOfTheTunnels.theNumberOfTheTunnelThatIsUp == 2,
      "a tunnel that comes up after the one before it was down is another tunnel")

// ---------------------------------------------------------------- the one line of each moment

var heldBack = ProviderChannelSilence()
heldBack.aNewRoundBegans()
heldBack.theHandshakeEndedWithoutAnswer(round: heldBack.currentRound)
heldBack.aNewRoundBegans()
heldBack.theHandshakeEndedWithoutAnswer(round: heldBack.currentRound)
check(heldBack.holdsTheRuleSync,
      "two tunnels without an answer hold the list back")

let theLineOfTheStart = heldBack.theLineOfTheStart()
check(theLineOfTheStart.hasPrefix("rule sync: "),
      "the line of the start is a line of the rule sync")
check(theLineOfTheStart.contains("the list is not sent over the provider channel"),
      "the line of the start says that the list is not sent")
check(theLineOfTheStart.contains("the list is given to the tunnel with this start"),
      "the line of the start says where the list went: with the start of the tunnel")
check(theLineOfTheStart.contains("whether the extension runs it is said by the line of the extension itself"),
      "the line of the start says that the extension is the one that says whether it runs the list")
check(!theLineOfTheStart.contains("it went in with the start of the tunnel"),
      "the line of the start does not say that the rules are in the extension")
check(!theLineOfTheStart.contains("restarted"),
      "the line of the start does not ask for a restart: the start already happened")
check(theLineOfTheStart.contains("the last \(heldBack.handshakesWithoutAnswer) tunnel start(s)"),
      "the line of the start says how long the row is")

let theLineOfTheWindow = heldBack.theLineOfTheWindow()
check(theLineOfTheWindow.hasPrefix("rule sync: "),
      "the line of the window is a line of the rule sync")
check(theLineOfTheWindow.contains("the list is not sent over the provider channel"),
      "the line of the window says that the list is not sent")
check(theLineOfTheWindow.contains("the tunnel is restarted and the list is given to it with the start"),
      "the line of the window says where the rules go: with a restart of the tunnel")
check(!theLineOfTheWindow.contains("the rules go in with it"),
      "the line of the window does not say that the rules are already in")
check(!theLineOfTheWindow.contains("went in with the start"),
      "the line of the window does not say that the list went in with a start that already happened")
check(theLineOfTheWindow.contains("the last \(heldBack.handshakesWithoutAnswer) tunnel start(s)"),
      "the line of the window says how long the row is")
check(theLineOfTheWindow != theLineOfTheStart,
      "the two lines are not the same line: the two moments are told apart")

// ---------------------------------------------------------------- the notices of the tunnel
//
// The order of what a notice of the tunnel does is asked of the one place
// that decides it in the app - the notices of the tunnel - and not of the
// pieces one by one: a notice that says the tunnel is up, a notice that says
// the tunnel is down, and the reading again of the tunnel of the attempt of
// now that belongs to both of them. The app does nothing but what comes out
// of here, so a notice that is handled here is handled the way the app
// handles it.

let theObjectOfTheSessionOfTheFirst = NSObject()
let theObjectOfTheSessionOfTheSecond = NSObject()
let theSessionOfTheFirstOfTheTwo = ObjectIdentifier(theObjectOfTheSessionOfTheFirst)
let theSessionOfTheSecondOfTheTwo = ObjectIdentifier(theObjectOfTheSessionOfTheSecond)

// A is up. B is started and comes up while A is up: its notice is told to be
// about the tunnel that is up, and it begins nothing. Then A says it is down,
// and B gets its round - through the notice that says the tunnel is down, and
// not through a second notice that is never going to come.
var theTokensOfTheTwoStarts = TunnelStartTokens()
var theSilenceOfTheTwoStarts = ProviderChannelSilence()
var theListOfTheTwoStarts = TheListThatGoesInWithTheStart()
let theTokenOfTheFirstStartOfTheTwo = theTokensOfTheTwoStarts.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheFirst)
theListOfTheTwoStarts.aStartIsBeingMade(withTheToken: theTokenOfTheFirstStartOfTheTwo)
theListOfTheTwoStarts.theStartWentThrough(withTheIdentityOf: "the list of the first start")
let theFirstCameUp = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsUp(
    ofTheSession: theObjectOfTheSessionOfTheFirst, token: theTokenOfTheFirstStartOfTheTwo,
    theTokens: theTokensOfTheTwoStarts,
    theSilence: &theSilenceOfTheTwoStarts,
    theList: &theListOfTheTwoStarts,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheSecond })
check(theFirstCameUp != nil && theFirstCameUp?.session === theObjectOfTheSessionOfTheFirst,
      "the notice of the first start begins its round, for the session of the notice")
let theRoundOfTheTunnelOfTheFirstStart = theFirstCameUp!.round

let theTokenOfTheSecondStartOfTheTwo = theTokensOfTheTwoStarts.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheSecond)
theListOfTheTwoStarts.aStartIsBeingMade(withTheToken: theTokenOfTheSecondStartOfTheTwo)
theListOfTheTwoStarts.theStartWentThrough(withTheIdentityOf: "the list of the second start")
let theSecondCameUpWhileTheFirstWasUp = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsUp(
    ofTheSession: theObjectOfTheSessionOfTheSecond, token: theTokenOfTheSecondStartOfTheTwo,
    theTokens: theTokensOfTheTwoStarts,
    theSilence: &theSilenceOfTheTwoStarts,
    theList: &theListOfTheTwoStarts,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheSecond })
check(theSecondCameUpWhileTheFirstWasUp == nil,
      "B comes up while A is up: its notice begins nothing, and the tunnel of now is not begun behind the tunnel that is up")
check(theSilenceOfTheTwoStarts.isFromTheRoundNow(theRoundOfTheTunnelOfTheFirstStart),
      "the round of the tunnel that is up is still the one of now")
check(!theListOfTheTwoStarts.theTunnelOfNowIsTheTunnelOfTheStartOfNow,
      "and the list of the second start is not bound to a tunnel that is not up")

// The tunnel that was up says it is down. This notice is the only one that is
// going to come: the tunnel of the attempt of now is read again inside it.
let theSecondBegunByTheNoticeThatSaysDown = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsDown(
    ofTheSession: theObjectOfTheSessionOfTheFirst,
    theTokens: theTokensOfTheTwoStarts,
    theSilence: &theSilenceOfTheTwoStarts,
    theList: &theListOfTheTwoStarts,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheSecond })
check(theSecondBegunByTheNoticeThatSaysDown != nil,
      "the notice that says the tunnel is down reads the tunnel of the attempt of now again, and B gets its round")
check(theSecondBegunByTheNoticeThatSaysDown?.session === theObjectOfTheSessionOfTheSecond,
      "and the round is begun for the session of the attempt of now, and not for the session of the notice")
check(theSecondBegunByTheNoticeThatSaysDown?.round != theRoundOfTheTunnelOfTheFirstStart,
      "the round of B is a round of its own")
check(theListOfTheTwoStarts.theListOfNowIsTheOneThatWentIn(identityOfNow: "the list of the second start"),
      "the list that went in with the second start is the list of the tunnel that is up")
check(!theListOfTheTwoStarts.theListOfNowIsTheOneThatWentIn(identityOfNow: "the list of the first start"),
      "the list of the first start is not the list of the tunnel that is up: the attempt that went down does not take the identity of the attempt of now")
let theSecondToldToBeConnectedAgain = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsUp(
    ofTheSession: theObjectOfTheSessionOfTheSecond, token: theTokenOfTheSecondStartOfTheTwo,
    theTokens: theTokensOfTheTwoStarts,
    theSilence: &theSilenceOfTheTwoStarts,
    theList: &theListOfTheTwoStarts,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheSecond })
check(theSecondToldToBeConnectedAgain == nil,
      "and B is begun once only: a notice that says it is connected again is about the tunnel that is up")
let theFirstComingLate = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsUp(
    ofTheSession: theObjectOfTheSessionOfTheFirst, token: theTokenOfTheFirstStartOfTheTwo,
    theTokens: theTokensOfTheTwoStarts,
    theSilence: &theSilenceOfTheTwoStarts,
    theList: &theListOfTheTwoStarts,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheSecond })
check(theFirstComingLate == nil,
      "a notice of the start that is over begins nothing, and it does not take the round of the tunnel that is up")
check(theSilenceOfTheTwoStarts.aTunnelIsUp && theSilenceOfTheTwoStarts.theSessionThatSaidItIsUp == theSessionOfTheSecondOfTheTwo,
      "the tunnel that is up is still the one of the second start")

// The tunnel of the second start goes down and comes up again under the same
// token: it is a tunnel of its own, and the list of the start is not the list
// that is running in it.
let theSecondStartWentDown = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsDown(
    ofTheSession: theObjectOfTheSessionOfTheSecond,
    theTokens: theTokensOfTheTwoStarts,
    theSilence: &theSilenceOfTheTwoStarts,
    theList: &theListOfTheTwoStarts,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheSecond })
check(theSecondStartWentDown != nil,
      "a tunnel that went down and is up again under the same token is read again, and it begins a round of its own")
check(!theListOfTheTwoStarts.theListOfNowIsTheOneThatWentIn(identityOfNow: "the list of the second start"),
      "and the list that went in with the start is not the list that is running in the tunnel that came up again")
let theSecondWentDownForGood = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsDown(
    ofTheSession: theObjectOfTheSessionOfTheSecond,
    theTokens: theTokensOfTheTwoStarts,
    theSilence: &theSilenceOfTheTwoStarts,
    theList: &theListOfTheTwoStarts,
    theTunnelOfNowIsUp: { _ in false })
check(theSecondWentDownForGood == nil,
      "and when it is not up any more, nothing is begun for it")

// A notice that comes before the attempt of now was written to the list of
// the start begins nothing, and the tunnel gets its round when the attempt is
// written and the tunnel is read again.
var theTokensOfTheLateWrite = TunnelStartTokens()
var theSilenceOfTheLateWrite = ProviderChannelSilence()
var theListOfTheLateWrite = TheListThatGoesInWithTheStart()
let theTokenOfTheLateWrite = theTokensOfTheLateWrite.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheFirst)
let theCameUpBeforeTheAttemptWasWritten = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsUp(
    ofTheSession: theObjectOfTheSessionOfTheFirst, token: theTokenOfTheLateWrite,
    theTokens: theTokensOfTheLateWrite,
    theSilence: &theSilenceOfTheLateWrite,
    theList: &theListOfTheLateWrite,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheFirst })
check(theCameUpBeforeTheAttemptWasWritten == nil,
      "a notice that comes before the attempt was written to the list of the start begins nothing: the list could not be bound to it")
check(!theSilenceOfTheLateWrite.aTunnelIsUp,
      "and it does not say that a tunnel is up")
theListOfTheLateWrite.aStartIsBeingMade(withTheToken: theTokenOfTheLateWrite)
theListOfTheLateWrite.theStartWentThrough(withTheIdentityOf: "the list of the late write")
let theReadAgainAfterTheAttemptWasWritten = TheNoticesOfTheTunnel.theTunnelOfNowIsReadAgain(
    theTokens: theTokensOfTheLateWrite,
    theSilence: &theSilenceOfTheLateWrite,
    theList: &theListOfTheLateWrite,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheFirst })
check(theReadAgainAfterTheAttemptWasWritten != nil,
      "the tunnel is read again when the attempt is written, and that is where it gets its round")
check(theListOfTheLateWrite.theListOfNowIsTheOneThatWentIn(identityOfNow: "the list of the late write"),
      "and the list of that start is bound to it")

// The reading again asks about the session of the attempt of now and about no
// other one: the session of a start that is over is not the one that is asked.
let theReadAgainOfAnOlderStart = TheNoticesOfTheTunnel.theTunnelOfNowIsReadAgain(
    theTokens: theTokensOfTheTwoStarts,
    theSilence: &theSilenceOfTheTwoStarts,
    theList: &theListOfTheTwoStarts,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheFirst })
check(theReadAgainOfAnOlderStart == nil,
      "the tunnel of the attempt of now is read again, and not the tunnel of an attempt that is over")

// ---------------------------------------------------------------- the shape of the app

// The path of the sources of the app, as the runner names it.
func source(_ name: String) -> String {
    if let folder = ProcessInfo.processInfo.environment["PROXIRoute_APP"] {
        let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/ProxiRoute/\(name)")
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
}
// The text between two marks, so that a branch of a switch can be looked at
// without the rest of the file.
func between(_ text: String, _ from: String, _ to: String) -> String {
    guard let start = text.range(of: from) else { return "" }
    let rest = text[start.upperBound...]
    guard let end = rest.range(of: to) else { return "" }
    return String(rest[rest.startIndex..<end.lowerBound])
}
// The text after a mark, to the end.
func after(_ text: String, _ mark: String) -> String {
    guard let start = text.range(of: mark) else { return "" }
    return String(text[start.upperBound...])
}
// How often a text is written in a text.
func times(_ needle: String, in text: String) -> Int {
    return text.components(separatedBy: needle).count - 1
}

let viewModel = source("ProxiRouteViewModel.swift")
let ruleManager = source("RuleManager.swift")
let theSilence = source("ProviderChannelSilence.swift")
check(!viewModel.isEmpty, "the source of the view model is there to be looked at")
check(!ruleManager.isEmpty, "the source of the rule manager is there to be looked at")
check(!theSilence.isEmpty, "the source of the silence of the channel is there to be looked at")

// The app holds the memory of the handshakes.
//
// The memory lives in a box of its own: the gate of a stop reads the round
// of now through the box while it holds nothing of the app - a value
// captured in the gate would freeze the round, and the app captured with it
// would be memory that is already going when the gate runs.
check(viewModel.contains("private let theSilenceOfTheChannel = ChannelSilenceBox()"),
      "the app keeps the row of the tunnels that answered nothing")
check(viewModel.contains("private var theListThatGoesInWithTheStart = TheListThatGoesInWithTheStart()"),
      "the app keeps the list that went in with the start of the tunnel")

// The handshake is not changed: it asks as often as before, with the same
// wait, and gives up at the same place.
let theRetry = between(viewModel,
                       "private func scheduleHandshakeRetry(session: NETunnelProviderSession, round: Int, attempt: Int)",
                       "private func reportExtensionMismatch(")
check(theRetry.contains("guard attempt < 3 else {"),
      "the handshake still gives up after the same number of tries")
check(theRetry.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 1.0)"),
      "the handshake still waits the same time between its tries")
check(theRetry.contains("self?.handshakeWithExtension(session: session, round: round, attempt: attempt + 1)"),
      "the handshake still asks again the way it did, and it carries the round with it")
check(between(viewModel, "private func handshakeWithExtension(", "private func handleHandshakeResponse(")
        .contains("let message = [\"action\": \"getInfo\"]"),
      "the handshake still asks the same thing")

// The handshake counts the tunnel it gives up on, and an answer takes the
// count away.
let theGiveUp = between(theRetry, "guard attempt < 3 else {", "canTerminateFlows = false")
check(theGiveUp.contains("channelSilence.theHandshakeEndedWithoutAnswer(round: round)"),
      "a handshake that gives up counts one tunnel without an answer")
let theAnswer = between(viewModel, "private func handleHandshakeResponse(", "private func scheduleHandshakeRetry(")
check(between(theAnswer, "case .ok(let api, let version):", "case .mismatch(let api):")
        .contains("self.channelSilence.theHandshakeWasAnswered(round: round)"),
      "an answer from this build takes the row away")
check(between(theAnswer, "case .mismatch(let api):", "case .noAnswer:")
        .contains("self.channelSilence.theHandshakeWasAnswered(round: round)"),
      "an answer from another build takes the row away as well: the channel carried a message")
check(!after(theAnswer, "case .noAnswer:").contains("channelSilence"),
      "one try without an answer is not counted: only a handshake that gives up is")

// Every tunnel has a number of its own, and only the tunnel of now may write
// the state of the channel and the count of the silent tunnels.
let theRound = between(viewModel,
                       "private func setupLogPolling(session: NETunnelProviderSession, round: Int)",
                       "private func keepWatchingTheTunnel(")
check(!theRound.contains("aNewRoundBegans()"),
      "the round is not begun where the handshake is asked: it is the round that the tunnel got when it came up")
check(theRound.contains("handshakeWithExtension(session: session, round: round)"),
      "the handshake of the tunnel carries the round of the tunnel")
let theHandshake = between(viewModel, "private func handshakeWithExtension(", "private func handleHandshakeResponse(")
check(theHandshake.contains("guard self.channelSilence.isFromTheRoundNow(round) else { return }"),
      "a handshake of a tunnel that is over asks nothing")
check(theHandshake.contains("handleHandshakeResponse(response, session: session, round: round, attempt: attempt)"),
      "the answer carries the round of the tunnel it belongs to")
check(theHandshake.contains("scheduleHandshakeRetry(session: session, round: round, attempt: attempt)"),
      "the retry carries the round of the tunnel it belongs to")
check(theAnswer.contains("guard self.channelSilence.isFromTheRoundNow(round) else { return }"),
      "a late answer writes nothing: not the count and not the state of the channel")
check(theRetry.contains("guard self.channelSilence.isFromTheRoundNow(round) else { return }"),
      "a late retry writes nothing: not the count and not the state of the channel")
if let theGuard = theAnswer.range(of: "guard self.channelSilence.isFromTheRoundNow(round) else { return }"),
   let theOpen = theAnswer.range(of: "self.extensionChannel = .open"),
   let theMismatch = theAnswer.range(of: "self.extensionChannel = .mismatch") {
    check(theGuard.lowerBound < theOpen.lowerBound && theGuard.lowerBound < theMismatch.lowerBound,
          "the round is asked before the state of the channel is written")
} else {
    check(false, "the round is asked before the state of the channel is written")
}
if let theGuard = theRetry.range(of: "guard self.channelSilence.isFromTheRoundNow(round) else { return }"),
   let theClosed = theRetry.range(of: "extensionChannel = .closed") {
    check(theGuard.lowerBound < theClosed.lowerBound,
          "the round is asked before the channel is closed")
} else {
    check(false, "the round is asked before the channel is closed")
}

// The round of a tunnel is over when the tunnel is over, and a callback of it
// that comes after that is a callback of a tunnel that is not the one of now.
let theDown = between(viewModel, "private func checkTunnelIsUp()", "private func repairStoppedTunnel()")
check(theDown.contains("theTunnelWentDown(ofTheSession: session)"),
      "a tunnel that went down ends its round where the keeper sees it, and only the session that said it was up ends it")
check(theDown.contains("if self.channelSilence.aTunnelIsUp { return }"),
      "the keeper does not say that the tunnel is down, and does not start it again, when another tunnel took over already")
let theGivenUpOn = between(viewModel,
                           "private func tunnelStartFailed(session: NETunnelProviderSession, theAttemptThatFailed: Int, why: String)",
                           "TunnelRepair.lastDisconnectReason(session)")
check(theGivenUpOn.contains("theListThatGoesInWithTheStart.theStartDidNotGoThrough()"),
      "a start that was given up on carries no list: a tunnel of the system carries none either")
check(theGivenUpOn.contains("channelSilence.theRoundIsOverUnlessATunnelIsUp()"),
      "the round of the handshake in flight is over when a start is given up on, and a tunnel that is up is not touched")

// Every start of the tunnel gets a token, and the token and the session are
// written at once: a session is never read with the token of a start that
// came after it.
let theStartOfTheTunnel = between(viewModel,
                                  "let token = self.theTokensOfTheStarts.theStartIsAskedFor(ofTheSession: session)",
                                  "let options = self.tunnelStartOptions()")
check(theStartOfTheTunnel.contains("self.theListThatGoesInWithTheStart.aStartIsBeingMade(withTheToken: token)"),
      "the attempt of now is written to the list of the start on the main queue")
check(theStartOfTheTunnel.contains("self.theTunnelOfTheStartOfNowIsReadAgain()"),
      "the tunnel of the start of now is read again when the attempt is written: the tunnel may have come up before the main queue got to it")
check(viewModel.contains("let token = self.theTokensOfTheStarts.theStartIsAskedFor(ofTheSession: session)"),
      "the token and the session of a start are written at once, the moment the start is asked for")

// The observer of the tunnel hands its notices to two places and writes
// nothing itself: the round, the list, the handshake, the configuration and
// the rules are written in those places and only there.
let theObserverOfTheTunnel = between(viewModel,
                                     "let observer = NotificationCenter.default.addObserver(",
                                     "// The observers of the attempts that are over are taken away")
check(!theObserverOfTheTunnel.contains("theTunnelIsGone()"),
      "the observer does not write the list itself")
check(!theObserverOfTheTunnel.contains("theRoundIsOver()"),
      "the observer does not write the round itself")
check(!theObserverOfTheTunnel.contains("isTheStartOfNow("),
      "the observer does not ask the token itself")
check(theObserverOfTheTunnel.contains("self.theTunnelWentDown(ofTheSession: session)"),
      "the notice that says the tunnel is down is handed over without asking the token: an observer of a start that is over sees the same session")
check(theObserverOfTheTunnel.contains("self.theTunnelCameUp(ofTheSession: session, token: token)"),
      "the notice that says the tunnel is connected is handed to the one place that begins a round")
check(!theObserverOfTheTunnel.contains("sendProxyConfigsToExtension(") && !theObserverOfTheTunnel.contains("RuleManager.loadRulesFromUserDefaults("),
      "the observer sends no configuration and no rules: a notice about the tunnel that was up before sends nothing")

// The tunnel that went down: the app hands the notice to the one place that
// decides what a notice that says the tunnel is down does, and does nothing
// itself. That place ends the round of the session that said it was up, takes
// the list of the attempt whose tunnel went down - and of no other one - away,
// and reads the tunnel of the start of now again.
let theWentDown = between(viewModel, "private func theTunnelWentDown(", "private func theTunnelOfTheStartOfNowIsReadAgain()")
check(theWentDown.contains("TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsDown("),
      "the notice that says the tunnel is down is handed to the one place that decides what it does")
check(theWentDown.contains("theTokens: self.theTokensOfTheStarts")
        && theWentDown.contains("theSilence: &self.theSilenceOfTheChannel.theSilence")
        && theWentDown.contains("theList: &self.theListThatGoesInWithTheStart"),
      "and the register, the row of the tunnels and the list of the start are handed over with it")
check(theWentDown.contains("theTunnelOfNowIsUp: self.theSessionSaysThatTheTunnelIsUp"),
      "and the status of the tunnel of now is asked of the app at the moment of the reading again")
check(!theWentDown.contains("self.theTunnelOfTheStartOfNowIsReadAgain()"),
      "the app does not read the tunnel again itself: the notice does it, so that no notice can forget it")
let theNoticeThatSaysDown = after(theSilence, "static func aNoticeSaidTheTunnelIsDown(")
check(theNoticeThatSaysDown.contains("let theAttemptThatWentDown = theSilence.theTunnelIsDown(ofTheSession: ObjectIdentifier(session)),"),
      "the tunnel hands back the attempt whose tunnel went down")
check(theNoticeThatSaysDown.contains("theList.isTheStartOfNow(theAttemptThatWentDown)"),
      "and the list of that attempt and of no other one is taken away")
check(theNoticeThatSaysDown.contains("theList.theTunnelOfTheStartWentDown()"),
      "and a tunnel that comes up again under the same token does not make the list of the start the list that is running")
check(theNoticeThatSaysDown.contains("return theTunnelOfNowIsReadAgain("),
      "the tunnel of the start of now is read again after the tunnel that was up went down")

// The round is begun in one place, under the lock of the register: the notice
// must be the notice of the attempt of now - the token and the session
// together - the attempt must be written to the list of the start, and the
// list is bound to the tunnel under the same lock. Everything that belongs to
// the first coming up of a tunnel is done right after it, once, by the app.
let theOneWhoBegins = between(theSilence, "static func theRoundIsBegun(", "static func theTunnelOfNowIsReadAgain(")
check(theOneWhoBegins.contains("theTokens.runIfTheNoticeIsOfTheAttemptOfNow("),
      "the register is asked, under its lock, whether the notice is the notice of the attempt of now")
check(theOneWhoBegins.contains("guard theList.isTheStartOfNow(theAttemptOfNow) else { return false }"),
      "and the round is not begun before the attempt is written to the list of the start")
check(theOneWhoBegins.contains("guard let round = theSilence.theTunnelCameUp("),
      "and the round is begun under the same lock")
check(theOneWhoBegins.contains("theList.theTunnelCameUp(withTheToken: theAttemptOfNow)"),
      "and the list of the start is bound to the tunnel under the same lock, to the attempt that was allowed to begin the round")
if let theLock = theOneWhoBegins.range(of: "runIfTheNoticeIsOfTheAttemptOfNow("),
   let theList = theOneWhoBegins.range(of: "theList.theTunnelCameUp(withTheToken: theAttemptOfNow)") {
    check(theLock.lowerBound < theList.lowerBound,
          "the list is bound inside the lock, after the notice was found to be the notice of the attempt of now")
} else {
    check(false, "the list is bound inside the lock, after the notice was found to be the notice of the attempt of now")
}
let theFirstComingUp = between(viewModel, "private func theFirstComingUpOfTheTunnel(", "private func theTunnelIsUp(session:")
check(theFirstComingUp.contains("self.setupLogPolling(session: session, round: round)"),
      "the handshake is begun where the round was begun, and only there")
check(theFirstComingUp.contains("self.theTunnelIsUp(session: session)"),
      "the configuration is sent where the round was begun, and only there")
check(theFirstComingUp.contains("self.theListOfTheStartGoesToTheTunnel(session: session)"),
      "the list of the start goes to the tunnel where the round was begun, and only there")
check(times("self.theFirstComingUpOfTheTunnel(ofTheSession:", in: viewModel) == 3,
      "and everything that belongs to the first coming up is done for the three notices that can begin a round, and for no other one")
check(times("private func setupLogPolling(session: NETunnelProviderSession, round: Int)", in: viewModel) == 1,
      "the handshake is asked from one place only")
check(times("self.setupLogPolling(", in: viewModel) == 1,
      "and that place is called from one place only")
check(times("self.theTunnelIsUp(session: session)", in: viewModel) == 1,
      "the tunnel is said to be up from one place only")
check(times("self.theListOfTheStartGoesToTheTunnel(session: session)", in: viewModel) == 1,
      "the list of the start goes to the tunnel from one place only")
check(!viewModel.contains("private func theListOfTheStartIsBoundToTheTunnel("),
      "there is no binding of the list apart from the one inside the lock")

// The re-reading of the tunnel of the start of now: the register is read
// together, the status is asked now, and the round is begun through the one
// place that begins it. The notice that says the tunnel is up goes through
// the one place first, and reads again only when nothing was begun.
let theReadAgain = between(theSilence, "static func theTunnelOfNowIsReadAgain(", "static func aNoticeSaidTheTunnelIsUp(")
check(theReadAgain.contains("theTokens.theAttemptOfNowAndItsSession()"),
      "the attempt of now and its session are read together when the tunnel is read again")
check(theReadAgain.contains("guard theTunnelOfNowIsUp(it.session) else { return nil }"),
      "the status is asked at the moment of the re-reading, and nothing is begun for a state that is not there any more")
check(theReadAgain.contains("theRoundIsBegun(ofTheSession: it.session, token: it.attempt"),
      "and the round is begun through the one place that begins it")
let theNoticeThatSaysUp = between(theSilence, "static func aNoticeSaidTheTunnelIsUp(", "static func aNoticeSaidTheTunnelIsDown(")
check(theNoticeThatSaysUp.contains("if let begun = theRoundIsBegun("),
      "a notice that says the tunnel is up goes through the one place that begins a round first")
check(theNoticeThatSaysUp.contains("return theTunnelOfNowIsReadAgain("),
      "and when it begins nothing, the tunnel of the attempt of now is read again")
check(viewModel.contains("private func theSessionSaysThatTheTunnelIsUp(_ session: NSObject) -> Bool {")
        && viewModel.contains("return (session as? NETunnelProviderSession)?.status == .connected"),
      "the app answers whether the tunnel of now is up by reading the status of the session at that moment")

// The observers of the starts that are over are taken away when a new start
// is registered - unless the tunnel that is up is the one of their session:
// that observer is the one that sees the tunnel that is up go down.
check(viewModel.contains("private var tunnelStatusObservers: [(observer: NSObjectProtocol, session: NETunnelProviderSession)] = []"),
      "the observers of the tunnel are kept with the session they watch")
let theTakingAwayOfTheObservers = between(viewModel,
                                           "// The observers of the attempts that are over are taken away",
                                           "self.watchTunnelStart(session: session, token: token)")
check(theTakingAwayOfTheObservers.contains("NotificationCenter.default.removeObserver(entry.observer)")
        && theTakingAwayOfTheObservers.contains("self.channelSilence.theSessionThatSaidItIsUp"),
      "an observer of a start that is over is taken away, unless the tunnel that is up is the one of its session")

// The stop of the tunnel: what was true when it was asked for is captured
// once, under the lock, and the same value is what the gate of the stop asks
// and what the caller that waits for the tunnel to be down gets. The work of
// the stop - the round and the list, the clearings, the stopping itself - is
// done inside the gate. The state of the app is not written before the gate
// said that this stop is still the stop of the tunnel of now.
let theStop = between(viewModel,
                       "private func stopTheTunnel(clearsTheRules: Bool = true",
                       "private func clearExtensionMemory(")
check(theStop.contains("let theStopThatWasAskedFor = TheStopThatWasAskedFor.ofNow(theTokensOfTheStarts,"),
      "what was true when the stop was asked for is read under the lock, once")
check(times("TheStopThatWasAskedFor.ofNow(", in: theStop) == 1,
      "and it is not read again when the answer comes")
// The gate itself is built by the one maker of gates, theGateOfTheStop of
// the tokens: the app hands it the snapshot, the by-hand mark and the box,
// and the asking of the gate lives in the sources of the silence.
check(theStop.contains("theTokensOfTheStarts.theGateOfTheStop(")
        && theStop.contains("theStop: theStopThatWasAskedFor,")
        && theStop.contains("theStopIsByHand: theStopIsByHand,")
        && theStop.contains("theSilenceBox: theSilenceOfTheChannel)"),
      "the gate of the stop is built by the one maker of gates, out of the snapshot, the by-hand mark and the box")
let theMakerOfTheGate = between(theSilence, "func theGateOfTheStop(", "struct ProviderChannelSilence {")
check(theMakerOfTheGate.contains("self.runIfTheStopMayGoOn(theStop,"),
      "the gate of the stop asks whether the stop may still go on: a stop by hand is excused only from the one mismatch that the asking of it makes, and a token that came after it overtakes it all the same")
check(theMakerOfTheGate.contains("theStopIsByHand: theStopIsByHand,"),
      "and the by-hand mark of the stop is asked under the same lock")
check(theMakerOfTheGate.contains("theNumberOfTheTunnelThatIsUp: { theSilenceBox.theSilence.theNumberOfTheTunnelThatIsUp },"),
      "and the question and the work of the stop are done under one lock, reading the round of now through the box")
check(times("[theStop, theStopIsByHand, self, theSilenceBox]", in: theMakerOfTheGate) == 1,
      "and the capture list of the gate names the snapshot, the by-hand mark and the two references")
check(!theMakerOfTheGate.contains("ProxiRouteViewModel"),
      "and the body of the gate does not touch the app itself: the pin says what the list names, and the body says what runs - neither proves the other")
check(times("runIfTheStopIsStillTheStopOfNow({", in: theStop) >= 2,
      "the round and the list are taken away inside the gate, and the tunnel is stopped inside it")
check(theStop.contains("theListThatGoesInWithTheStart.theTunnelIsGone()"),
      "a tunnel that is asked to stop carries no list any more")
check(theStop.contains("channelSilence.theRoundIsOver()"),
      "the round of a tunnel that is asked to stop is over")
check(theStop.contains("session.stopTunnel()"),
      "the tunnel that was captured when the stop was asked for is the one that is stopped, and not the first configuration of the system")
// The session of the stop is captured with the value of the stop, in the
// same synchronous frame, before any gate is asked, and it is this one
// value that the clearing and the stopping use. Which tunnel that value
// belongs to at any moment is said by the interleaving of the queues, and
// it is not asserted here: the pins say where the value is written and
// when it is read, and no more.
check(theStop.contains("let theSessionOfTheStop = tunnelSession"),
      "the session of the stop is captured together with the value of the stop, before any gate is asked")
check(times("let theSessionOfTheStop = tunnelSession", in: theStop) == 1,
      "and it is captured once, at the asking of the stop")
check(times("guard let session = theSessionOfTheStop else {", in: theStop) == 1,
      "and the clearing and the stopping look at the captured one: the gates ask the value of the stop, and no session of their own")
check(times("tunnelSession", in: theStop) == 2,
      "and the captured value is the only one that is read: the one other mention of the session of the tunnel in the stop is the write that clears it")
if let theCapture = theStop.range(of: "let theSessionOfTheStop = tunnelSession"),
   let theFirstGate = theStop.range(of: "if !runIfTheStopIsStillTheStopOfNow(theTunnelIsAskedToStop)") {
    check(theCapture.lowerBound < theFirstGate.lowerBound,
          "and the capture is read before the first gate is asked")
} else {
    check(false,
          "and the capture is read before the first gate is asked")
}
let theObserverOfTheStatus = between(viewModel, "let observer = NotificationCenter.default.addObserver(", ") { [weak self] _ in")
check(theObserverOfTheStatus.contains("queue: .main"),
      "the notices of the tunnel are taken on the main queue: the state that the stop asks and the session that it stops are one queue's business")
check(times("tunnelSession = session", in: viewModel) == 1
        && viewModel.contains("private func keepWatchingTheTunnel(session: NETunnelProviderSession) {\n        tunnelSession = session"),
      "the session of the tunnel is written in one place, when the watch of a tunnel that is up is taken up - and not when a start is only asked for")
check(between(viewModel, "private func setupLogPolling(session: NETunnelProviderSession, round: Int) {",
              "private func keepWatchingTheTunnel(session: NETunnelProviderSession) {").contains("keepWatchingTheTunnel(session: session)"),
      "and the watch is taken up when the first tunnel of the app comes up")
let theGivingUpOfTheWait = between(viewModel, "case .giveUp:", "DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: wait)")
check(theGivingUpOfTheWait.contains("self.channelSilence.theSessionThatSaidItIsUp == ObjectIdentifier(session)"),
      "and the watch that is put back after a stop that did not take is put back only on the session that said that the tunnel that is up is up: an older session is not written back while a newer tunnel is up")
check(!theStop.contains("managers?.first"),
      "the first configuration of the system is not stopped: it may be the configuration of another tunnel")
if let theGate = theStop.range(of: "let theStopWasIssued = runIfTheStopIsStillTheStopOfNow({"),
   let theStopOfTheTunnel = theStop.range(of: "session.stopTunnel()") {
    check(theGate.lowerBound < theStopOfTheTunnel.lowerBound,
          "the tunnel is stopped inside the gate: a start or a tunnel that came after the stop is not stopped by it")
} else {
    check(false, "the tunnel is stopped inside the gate: a start or a tunnel that came after the stop is not stopped by it")
}
// The state of the app that belongs to the stop - the keeper that must not
// bring the tunnel back, and the mark that says the tunnel was asked to stop
// - is written only after the gate said that this stop is still the stop of
// the tunnel of now. A stop that was overtaken changes nothing.
// The keeper and the mark are written inside `theTunnelIsAskedToStop`,
// which is only run inside the gate - the first gate and the one the clearing
// and the stopping ask are the same gate, for a stop by hand and for an
// automatic stop alike: a stop that was overtaken does not stop the keeper of
// the tunnel that took over, and it does not mark the tunnel as asked to stop.
let theHeadOfTheStop = between(theStop, "func theTunnelIsAskedToStop() {", "guard let session = theSessionOfTheStop else {")
check(theHeadOfTheStop.contains("tunnelStopRequested = true") && theHeadOfTheStop.contains("stopTunnelKeeper()"),
      "the keeper is stopped and the mark is written in one place")
check(times("tunnelStopRequested = true", in: theStop) == 1 && times("stopTunnelKeeper()", in: theStop) == 1,
      "and nowhere else in the stop")
check(times("!runIfTheStopIsStillTheStopOfNow(theTunnelIsAskedToStop)", in: theStop) == 1,
      "the head of the stop is done inside the gate, and the gate is asked once")
check(theStop.contains("theStopIsByHand: theStopIsByHand,"),
      "and the gate carries the distinction between a stop by hand and an automatic stop")
check(!theHeadOfTheStop.contains("runUnderTheLock { theTunnelIsAskedToStop() }"),
      "the head of the stop is not done outside the gate, not even for a stop by hand")
check(!theHeadOfTheStop.contains("manualStop.isStopped || runIfTheStopIsStillTheStopOfNow"),
      "the mark of a stop by hand does not let an automatic stop through")
check(theHeadOfTheStop.contains("theListThatGoesInWithTheStart.theAttemptOfTheRegisterIsOver(theStopThatWasAskedFor.theLastTokenHandedOut)"),
      "the attempt of the register that was captured when the stop was asked for is taken away inside the first gate, and not the one the lock says now")
check(times("theAttemptOfTheRegisterIsOver(", in: theStop) == 1,
      "and it is taken away in one place of the stop only")
check(theStop.contains("let theStopIsByHand = manualStop.isStopped"),
      "whether the stop is by hand is read once, when the stop is asked for")
check(!theHeadOfTheStop.contains("stopDNSCheckTimer()\n        // What says") ,
      "the dns check is stopped inside the gate as well")
check(times("guard theStopWasIssued, let theStopThatWasAskedFor else { return }", in: viewModel) == 2,
      "a caller that starts the tunnel again goes on only when the stop was issued and the value of the stop is there")

// The clearing of the extension is sent inside the gate as well: the clearing
// of the rules, and the clearing of the proxies after it. And the finish of
// the clearing comes back on the main queue and never synchronously, because
// the work that follows asks the lock of the register again.
let theClearing = between(viewModel, "private func clearExtensionMemory(", "private func startUnifiedLogTail(")
check(theClearing.contains("once.run { DispatchQueue.main.async { completion() } }"),
      "the finish of the clearing comes back on the main queue, and never inside the gate")
check(times("let itWasSent = runIfTheStopIsStillTheStopOfNow {", in: theClearing) == 2,
      "the clearing of the rules and the clearing of the proxies are both sent inside the gate")
if let theRules = theClearing.range(of: "RuleManager.clearRules(session: session)"),
   let theGateOfTheRules = theClearing.range(of: "let itWasSent = runIfTheStopIsStillTheStopOfNow {") {
    check(theGateOfTheRules.lowerBound < theRules.lowerBound,
          "the clearing of the rules is sent inside the gate: the gate comes before the message")
} else {
    check(false, "the clearing of the rules is sent inside the gate: the gate comes before the message")
}
check(theClearing.contains("guard once.mayRun else { return }"),
      "the clearing of the proxies is not sent when the wait is over already")

// A start that was given up on: the repair is bound to the attempt that
// failed, and it is asked - under the lock, before every step - whether
// nothing came after it. Both repairs go through it, and the removal of the
// saved configurations is done inside the gate.
let theRepair = between(viewModel,
                        "private func tunnelStartFailed(session: NETunnelProviderSession, theAttemptThatFailed: Int, why: String)",
                        "    // The completion is called when the tunnel is down. A caller that starts a")
check(times("runIfTheRepairMayGoOn {", in: theRepair) == 2,
      "both repairs of a start that was given up on ask before they take the saved configurations out")
check(times("TunnelRepair.removeSavedConfigurations(", in: theRepair) == 2,
      "and both of them take the configurations out")
check(times("runIfItMayRemove: { removal in", in: theRepair) == 2,
      "the removal of each configuration is done inside the gate of the repair")
check(times("self.theRepairMayStillGoOn(theAttemptThatFailed,", in: theRepair) == 3,
      "the repair asks when the reason came back, and the extension is asked for again only when nothing came while the configurations were taken out - for both repairs")
if let theGate = theRepair.range(of: "runIfTheRepairMayGoOn {"),
   let theRemoval = theRepair.range(of: "TunnelRepair.removeSavedConfigurations(") {
    check(theGate.lowerBound < theRemoval.lowerBound,
          "the repair asks before it takes the saved configurations out")
} else {
    check(false, "the repair asks before it takes the saved configurations out")
}
check(theRepair.contains("guard runIfTheRepairMayGoOn({}) else {"),
      "a start that was given up on while a tunnel is up, or after a newer start, leaves the tunnel that is up alone")
if let theGuard = theRepair.range(of: "guard runIfTheRepairMayGoOn({}) else {"),
   let theOff = theRepair.range(of: "isProxyActive = false") {
    check(theGuard.lowerBound < theOff.lowerBound,
          "the tunnel that is up is looked at before the app says that no tunnel of it is up")
} else {
    check(false, "the tunnel that is up is looked at before the app says that no tunnel of it is up")
}
let theRepairQuestion = between(viewModel, "    private func theRepairMayStillGoOn(", "    private func watchTunnelStart(")
check(theRepairQuestion.contains("theTokensOfTheStarts.askUnderTheLock {"),
      "the question of the repair is asked under the lock of the register")

// The first tunnel of the start is over when the tunnel is gone, whether it
// came up or not: a tunnel that comes up later under the same token does not
// make the list the list that is running. Only a new start begins again.
var stoppedBeforeItCameUp = TheListThatGoesInWithTheStart()
stoppedBeforeItCameUp.aStartIsBeingMade(withTheToken: 1)
stoppedBeforeItCameUp.theStartWentThrough(withTheIdentityOf: "a")
stoppedBeforeItCameUp.theTunnelIsGone()
check(!stoppedBeforeItCameUp.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a tunnel that was asked to stop before it came up carries no list")
// A success of the start that comes late, after the stop, does not bring the
// list back: the attempt of the start is still the one of now, so the caller
// would write it - and the first tunnel of the start is over all the same.
if stoppedBeforeItCameUp.isTheStartOfNow(1) {
    stoppedBeforeItCameUp.theStartWentThrough(withTheIdentityOf: "a")
}
stoppedBeforeItCameUp.theTunnelCameUp(withTheToken: 1)
check(!stoppedBeforeItCameUp.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a tunnel that comes up under the same token after the tunnel was asked to stop does not make the list the list that is running")
var stoppedAfterItCameUp = TheListThatGoesInWithTheStart()
stoppedAfterItCameUp.aStartIsBeingMade(withTheToken: 1)
stoppedAfterItCameUp.theStartWentThrough(withTheIdentityOf: "a")
stoppedAfterItCameUp.theTunnelCameUp(withTheToken: 1)
stoppedAfterItCameUp.theTunnelIsGone()
stoppedAfterItCameUp.theTunnelCameUp(withTheToken: 1)
check(!stoppedAfterItCameUp.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a tunnel that comes up again under the same token after a stop does not make the list of the start the list that is running")
var downAndUpAgain = TheListThatGoesInWithTheStart()
downAndUpAgain.aStartIsBeingMade(withTheToken: 1)
downAndUpAgain.theStartWentThrough(withTheIdentityOf: "a")
downAndUpAgain.theTunnelCameUp(withTheToken: 1)
downAndUpAgain.theTunnelOfTheStartWentDown()
downAndUpAgain.theTunnelCameUp(withTheToken: 1)
check(!downAndUpAgain.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a tunnel that comes up again under the same token after it went down does not make the list of the start the list that is running")
downAndUpAgain.aStartIsBeingMade(withTheToken: 1)
check(!downAndUpAgain.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "and only a new start begins at did-not-come-up again")

// The callback of a failure comes late as well, and it comes for the attempt
// that is still the one of now: a start that was given up on after its tunnel
// went down, or after it was asked to stop. The callback of the success that
// comes after it must not hand the list back to a tunnel that comes up under
// the same token.
var downThenGivenUpOn = TheListThatGoesInWithTheStart()
downThenGivenUpOn.aStartIsBeingMade(withTheToken: 1)
downThenGivenUpOn.theStartWentThrough(withTheIdentityOf: "a")
downThenGivenUpOn.theTunnelCameUp(withTheToken: 1)
downThenGivenUpOn.theTunnelOfTheStartWentDown()
downThenGivenUpOn.theStartDidNotGoThrough()
downThenGivenUpOn.theStartWentThrough(withTheIdentityOf: "a")
downThenGivenUpOn.theTunnelCameUp(withTheToken: 1)
check(!downThenGivenUpOn.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a tunnel that went down, then the start was given up on, then the success came late: the tunnel that comes up again carries no list")
var stoppedThenGivenUpOn = TheListThatGoesInWithTheStart()
stoppedThenGivenUpOn.aStartIsBeingMade(withTheToken: 1)
stoppedThenGivenUpOn.theStartWentThrough(withTheIdentityOf: "a")
stoppedThenGivenUpOn.theTunnelCameUp(withTheToken: 1)
stoppedThenGivenUpOn.theTunnelIsGone()
stoppedThenGivenUpOn.theStartDidNotGoThrough()
stoppedThenGivenUpOn.theStartWentThrough(withTheIdentityOf: "a")
stoppedThenGivenUpOn.theTunnelCameUp(withTheToken: 1)
check(!stoppedThenGivenUpOn.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "and the same after the tunnel was asked to stop: the start that is over is not given its list back")
var givenUpOnWhileItWasUp = TheListThatGoesInWithTheStart()
givenUpOnWhileItWasUp.aStartIsBeingMade(withTheToken: 1)
givenUpOnWhileItWasUp.theStartWentThrough(withTheIdentityOf: "a")
givenUpOnWhileItWasUp.theTunnelCameUp(withTheToken: 1)
givenUpOnWhileItWasUp.theStartDidNotGoThrough()
givenUpOnWhileItWasUp.theStartWentThrough(withTheIdentityOf: "a")
givenUpOnWhileItWasUp.theTunnelCameUp(withTheToken: 1)
check(!givenUpOnWhileItWasUp.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "and the same for a start that was given up on while its tunnel was up: the tunnel that comes up again is a tunnel of its own")
var givenUpOnBeforeItCameUp = TheListThatGoesInWithTheStart()
givenUpOnBeforeItCameUp.aStartIsBeingMade(withTheToken: 1)
givenUpOnBeforeItCameUp.theStartDidNotGoThrough()
check(!givenUpOnBeforeItCameUp.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "a start that was given up on before anything came up carries no list")
// The success of the same attempt comes late, and the tunnel of that attempt
// comes up for the first time: the list is not given back to it.
givenUpOnBeforeItCameUp.theStartWentThrough(withTheIdentityOf: "a")
givenUpOnBeforeItCameUp.theTunnelCameUp(withTheToken: 1)
check(!givenUpOnBeforeItCameUp.theListOfNowIsTheOneThatWentIn(identityOfNow: "a"),
      "the success that comes late after the start was given up on does not hand the list back to the tunnel of that attempt")
givenUpOnBeforeItCameUp.aStartIsBeingMade(withTheToken: 2)
givenUpOnBeforeItCameUp.theStartWentThrough(withTheIdentityOf: "b")
givenUpOnBeforeItCameUp.theTunnelCameUp(withTheToken: 2)
check(givenUpOnBeforeItCameUp.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "and only a new start binds its own list again")

// The start is asked for on a thread of the system, and the attempt of the
// register is written to the list on the main queue. A stop that comes in
// between is about the attempt of the register, and what is written in the
// list may still be the attempt before. The stops here are asked through the
// gates the app asks them through, and the list that is handed to the gate is
// the list that is looked at afterwards.
let theObjectOfTheSessionOfTheStoppedA = NSObject()
let theObjectOfTheSessionOfTheStoppedB = NSObject()

// An automatic stop that was overtaken: the tunnel of another attempt is up,
// so the stop is the stop of something that is over. It does not come through
// its gate, and the list that was handed to the gate is not touched.
let theTokensOfTheOvertaken = TunnelStartTokens()
var theSilenceOfTheOvertaken = ProviderChannelSilence()
var theListOfTheOvertaken = TheListThatGoesInWithTheStart()
let theTokenOfTheOvertakenA = theTokensOfTheOvertaken.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedA)
theListOfTheOvertaken.aStartIsBeingMade(withTheToken: theTokenOfTheOvertakenA)
theListOfTheOvertaken.theStartWentThrough(withTheIdentityOf: "a")
check(theSilenceOfTheOvertaken.theTunnelCameUp(ofTheSession: ObjectIdentifier(theObjectOfTheSessionOfTheStoppedA),
                                               attempt: theTokenOfTheOvertakenA,
                                               theAttemptOfNow: theTokensOfTheOvertaken.theAttemptOfNow) != nil,
      "the tunnel of the first start is up")
let theTokenOfTheOvertakenB = theTokensOfTheOvertaken.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedB)
let theStopThatCameTooLate = TheStopThatWasAskedFor.ofNow(
    theTokensOfTheOvertaken,
    theNumberOfTheTunnelThatIsUp: { theSilenceOfTheOvertaken.theNumberOfTheTunnelThatIsUp },
    theAttemptOfTheTunnelThatIsUp: { theSilenceOfTheOvertaken.theAttemptOfTheTunnelThatIsUp })
check(!theStopThatCameTooLate.theStopWasTheStopOfTheTunnelOfNowFromTheStart,
      "a stop that is asked for while the tunnel of another attempt is up is the stop of something that is over from the start")
check(!theTokensOfTheOvertaken.runIfTheStopMayGoOn(theStopThatCameTooLate, theStopIsByHand: false,                                                     theNumberOfTheTunnelThatIsUp: { theSilenceOfTheOvertaken.theNumberOfTheTunnelThatIsUp }) {
    theListOfTheOvertaken.theAttemptOfTheRegisterIsOver(theTokensOfTheOvertaken.theLastTokenHandedOutByTheHolder)
},
      "an automatic stop that was overtaken does not come through its gate")
theListOfTheOvertaken.aStartIsBeingMade(withTheToken: theTokenOfTheOvertakenB)
theListOfTheOvertaken.theStartWentThrough(withTheIdentityOf: "b")
theListOfTheOvertaken.theTunnelCameUp(withTheToken: theTokenOfTheOvertakenB)
check(theListOfTheOvertaken.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "and the list that was handed to the gate is not touched: the start that came after it binds its own list")

// A stop by hand is not excused from what came after it. What it is excused
// from is the one mismatch that the asking of the stop makes itself: the
// stop is asked for while the start of a restart is on its way - its token
// was handed out, but its tunnel did not come up - and the tunnel that is up
// is the tunnel of the attempt before, the one the person wants down. The
// token of the stop is the token of now there, and the number of the tunnel
// that is up has not moved.
let theTokensOfTheStopByHand = TunnelStartTokens()
var theSilenceOfTheStopByHand = ProviderChannelSilence()
var theListOfTheStopByHand = TheListThatGoesInWithTheStart()
let theTokenOfTheStopByHandA = theTokensOfTheStopByHand.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedA)
theListOfTheStopByHand.aStartIsBeingMade(withTheToken: theTokenOfTheStopByHandA)
theListOfTheStopByHand.theStartWentThrough(withTheIdentityOf: "a")
check(theSilenceOfTheStopByHand.theTunnelCameUp(ofTheSession: ObjectIdentifier(theObjectOfTheSessionOfTheStoppedA),
                                                attempt: theTokenOfTheStopByHandA,
                                                theAttemptOfNow: theTokensOfTheStopByHand.theAttemptOfNow) != nil,
      "the tunnel of the first start is up again")
let theTokenOfTheStopByHandB = theTokensOfTheStopByHand.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedB)
let theStopByHandWhileBWasAskedFor = TheStopThatWasAskedFor.ofNow(
    theTokensOfTheStopByHand,
    theNumberOfTheTunnelThatIsUp: { theSilenceOfTheStopByHand.theNumberOfTheTunnelThatIsUp },
    theAttemptOfTheTunnelThatIsUp: { theSilenceOfTheStopByHand.theAttemptOfTheTunnelThatIsUp })
check(!theStopByHandWhileBWasAskedFor.theStopWasTheStopOfTheTunnelOfNowFromTheStart,
      "the token of B is not the token of the tunnel that is up: the stop of the person was asked for after B was asked for")
check(theTokensOfTheStopByHand.runIfTheStopMayGoOn(theStopByHandWhileBWasAskedFor, theStopIsByHand: true,
                                                   theNumberOfTheTunnelThatIsUp: { theSilenceOfTheStopByHand.theNumberOfTheTunnelThatIsUp }) {
    theListOfTheStopByHand.theAttemptOfTheRegisterIsOver(theTokensOfTheStopByHand.theLastTokenHandedOutByTheHolder)
},
      "and a stop by hand still goes through: it stops the tunnel that is up, and it takes the attempt of the register away")
theListOfTheStopByHand.aStartIsBeingMade(withTheToken: theTokenOfTheStopByHandB)
theListOfTheStopByHand.theStartWentThrough(withTheIdentityOf: "b")
theListOfTheStopByHand.theTunnelCameUp(withTheToken: theTokenOfTheStopByHandB)
check(!theListOfTheStopByHand.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "a stop by hand takes the attempt of the register away, and the attempt that is written late does not get its list back")
let theTokenOfTheStopByHandC = theTokensOfTheStopByHand.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedA)
theListOfTheStopByHand.aStartIsBeingMade(withTheToken: theTokenOfTheStopByHandC)
theListOfTheStopByHand.theStartWentThrough(withTheIdentityOf: "c")
theListOfTheStopByHand.theTunnelCameUp(withTheToken: theTokenOfTheStopByHandC)
check(theListOfTheStopByHand.theListOfNowIsTheOneThatWentIn(identityOfNow: "c"),
      "and the start that comes after it binds its own list")
// A new token came after the stop by hand was asked for: the stop is over,
// and it does not touch what came after it.
var theWorkOfTheOldStopByHand = 0
check(!theTokensOfTheStopByHand.runIfTheStopMayGoOn(theStopByHandWhileBWasAskedFor, theStopIsByHand: true,
                                                    theNumberOfTheTunnelThatIsUp: { theSilenceOfTheStopByHand.theNumberOfTheTunnelThatIsUp }) {
    theWorkOfTheOldStopByHand += 1
},
      "a stop by hand that a newer token came after does nothing, even while the number of the tunnel is still the same")
check(theWorkOfTheOldStopByHand == 0,
      "and its work was not done")
// The token of the stop is still the one of now, but the tunnel that is up
// moved after the stop was asked for: A went down, and B - whose asking for
// is the one mismatch that a stop by hand is excused from - took over. The
// excuse is for the asking moment, where A was up and B was only asked for,
// and not for what is up when the gate is asked: the tunnel of B is not the
// tunnel that the stop was asked for, and it is not stopped by it. The
// number of the tunnel that is up is what says so here, because the token
// of the stop is still the one of now - no matter whether B took over with
// a session object of its own or with the object of the session that went
// down.
let theTokensOfTheTunnelThatMoved = TunnelStartTokens()
var theSilenceOfTheTunnelThatMoved = ProviderChannelSilence()
var theListOfTheTunnelThatMoved = TheListThatGoesInWithTheStart()
let theTokenOfTheTunnelThatMovedA = theTokensOfTheTunnelThatMoved.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedA)
theListOfTheTunnelThatMoved.aStartIsBeingMade(withTheToken: theTokenOfTheTunnelThatMovedA)
theListOfTheTunnelThatMoved.theStartWentThrough(withTheIdentityOf: "a")
let theTunnelOfAMovedUp = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsUp(
    ofTheSession: theObjectOfTheSessionOfTheStoppedA, token: theTokenOfTheTunnelThatMovedA,
    theTokens: theTokensOfTheTunnelThatMoved,
    theSilence: &theSilenceOfTheTunnelThatMoved,
    theList: &theListOfTheTunnelThatMoved,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheStoppedA })
check(theTunnelOfAMovedUp != nil && theTunnelOfAMovedUp?.session === theObjectOfTheSessionOfTheStoppedA,
      "the tunnel of A came up through the notice of the app, and B was asked for after it")
let theRoundOfTheTunnelOfAWhenItMoved = theTunnelOfAMovedUp!.round
let theTokenOfTheTunnelThatMovedB = theTokensOfTheTunnelThatMoved.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedB)
theListOfTheTunnelThatMoved.aStartIsBeingMade(withTheToken: theTokenOfTheTunnelThatMovedB)
theListOfTheTunnelThatMoved.theStartWentThrough(withTheIdentityOf: "b")
let theStopWhileTheTunnelWasAboutToMove = TheStopThatWasAskedFor.ofNow(
    theTokensOfTheTunnelThatMoved,
    theNumberOfTheTunnelThatIsUp: { theSilenceOfTheTunnelThatMoved.theNumberOfTheTunnelThatIsUp },
    theAttemptOfTheTunnelThatIsUp: { theSilenceOfTheTunnelThatMoved.theAttemptOfTheTunnelThatIsUp })
check(!theStopWhileTheTunnelWasAboutToMove.theStopWasTheStopOfTheTunnelOfNowFromTheStart,
      "the stop was asked for while A was up and B was only asked for")
// A says it is down, and B takes over: this one notice is all the app does -
// the taking away of the list of A, the round of B and the list of it come
// out of it.
let theTunnelOfBThatTookOver = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsDown(
    ofTheSession: theObjectOfTheSessionOfTheStoppedA,
    theTokens: theTokensOfTheTunnelThatMoved,
    theSilence: &theSilenceOfTheTunnelThatMoved,
    theList: &theListOfTheTunnelThatMoved,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheStoppedB })
check(theTunnelOfBThatTookOver != nil && theTunnelOfBThatTookOver?.session === theObjectOfTheSessionOfTheStoppedB,
      "and A went down, and B took over from it through the notice of the app")
check(theTunnelOfBThatTookOver!.round != theRoundOfTheTunnelOfAWhenItMoved
        && theSilenceOfTheTunnelThatMoved.isFromTheRoundNow(theTunnelOfBThatTookOver!.round),
      "and the round of B is a round of its own, and it is the round of now")
// Before the gate, against the value that the stop captured: the token of
// the stop is still the one handed out, the tunnel that is up has moved by
// one from the one the stop saw, and the list of B is the list that runs.
check(theTokensOfTheTunnelThatMoved.theLastTokenHandedOutByTheHolder == theStopWhileTheTunnelWasAboutToMove.theLastTokenHandedOut,
      "the token of the stop is still the one of now")
check(theSilenceOfTheTunnelThatMoved.theNumberOfTheTunnelThatIsUp == theStopWhileTheTunnelWasAboutToMove.theNumberOfTheTunnelThatIsUp + 1,
      "and the tunnel that is up has moved by one since the stop was asked for")
check(theListOfTheTunnelThatMoved.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "and the list of B is the list that is running in it")
var theWorkOfTheStopWhenTheTunnelMoved = 0
check(!theTokensOfTheTunnelThatMoved.runIfTheStopMayGoOn(theStopWhileTheTunnelWasAboutToMove, theStopIsByHand: true,
                                                         theNumberOfTheTunnelThatIsUp: { theSilenceOfTheTunnelThatMoved.theNumberOfTheTunnelThatIsUp }) {
    theWorkOfTheStopWhenTheTunnelMoved += 1
},
      "a stop by hand whose tunnel moved to B after it was asked for does nothing, even while the token of the stop is still the one of now")
check(theWorkOfTheStopWhenTheTunnelMoved == 0
        && theSilenceOfTheTunnelThatMoved.theAttemptOfTheTunnelThatIsUp == theTokenOfTheTunnelThatMovedB
        && theListOfTheTunnelThatMoved.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "and it stopped nothing: the tunnel of B was not asked to stop, and its attempt and its list stay as they are")
// and the same when B took over with the object of the session that went
// down: the object of the session being one for every tunnel does not make
// the tunnel of B the tunnel that the stop was asked for.
let theTokensOfTheTunnelThatMovedAgain = TunnelStartTokens()
var theSilenceOfTheTunnelThatMovedAgain = ProviderChannelSilence()
var theListOfTheTunnelThatMovedAgain = TheListThatGoesInWithTheStart()
let theTokenOfTheTunnelThatMovedAgainA = theTokensOfTheTunnelThatMovedAgain.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedA)
theListOfTheTunnelThatMovedAgain.aStartIsBeingMade(withTheToken: theTokenOfTheTunnelThatMovedAgainA)
theListOfTheTunnelThatMovedAgain.theStartWentThrough(withTheIdentityOf: "a")
let theTunnelOfAUpUnderTheSameObject = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsUp(
    ofTheSession: theObjectOfTheSessionOfTheStoppedA, token: theTokenOfTheTunnelThatMovedAgainA,
    theTokens: theTokensOfTheTunnelThatMovedAgain,
    theSilence: &theSilenceOfTheTunnelThatMovedAgain,
    theList: &theListOfTheTunnelThatMovedAgain,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheStoppedA })
check(theTunnelOfAUpUnderTheSameObject != nil,
      "the tunnel of A came up through the notice of the app under the object of its session, and B was asked for after it")
let theTokenOfTheTunnelThatMovedAgainB = theTokensOfTheTunnelThatMovedAgain.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedA)
theListOfTheTunnelThatMovedAgain.aStartIsBeingMade(withTheToken: theTokenOfTheTunnelThatMovedAgainB)
theListOfTheTunnelThatMovedAgain.theStartWentThrough(withTheIdentityOf: "b")
let theStopWhileTheSameObjectWasAboutToMove = TheStopThatWasAskedFor.ofNow(
    theTokensOfTheTunnelThatMovedAgain,
    theNumberOfTheTunnelThatIsUp: { theSilenceOfTheTunnelThatMovedAgain.theNumberOfTheTunnelThatIsUp },
    theAttemptOfTheTunnelThatIsUp: { theSilenceOfTheTunnelThatMovedAgain.theAttemptOfTheTunnelThatIsUp })
// A says it is down, and B takes over with the object of the session that
// went down: the object being one for every tunnel does not make the tunnel
// of B the tunnel that the stop was asked for, and the notice that decides
// it is the same one notice.
let theTunnelOfBUnderTheSameObject = TheNoticesOfTheTunnel.aNoticeSaidTheTunnelIsDown(
    ofTheSession: theObjectOfTheSessionOfTheStoppedA,
    theTokens: theTokensOfTheTunnelThatMovedAgain,
    theSilence: &theSilenceOfTheTunnelThatMovedAgain,
    theList: &theListOfTheTunnelThatMovedAgain,
    theTunnelOfNowIsUp: { $0 === theObjectOfTheSessionOfTheStoppedA })
check(theTunnelOfBUnderTheSameObject != nil,
      "and B took over with the object of the session that went down, and got its round through the notice of the app")
check(theTokensOfTheTunnelThatMovedAgain.theLastTokenHandedOutByTheHolder == theStopWhileTheSameObjectWasAboutToMove.theLastTokenHandedOut
        && theSilenceOfTheTunnelThatMovedAgain.theNumberOfTheTunnelThatIsUp == theStopWhileTheSameObjectWasAboutToMove.theNumberOfTheTunnelThatIsUp + 1
        && theListOfTheTunnelThatMovedAgain.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "the token of the stop is still the one of now, the tunnel that is up has moved by one, and the list of B is the list that is running")
var theWorkOfTheStopWhenTheSameObjectMoved = 0
check(!theTokensOfTheTunnelThatMovedAgain.runIfTheStopMayGoOn(theStopWhileTheSameObjectWasAboutToMove, theStopIsByHand: true,
                                                              theNumberOfTheTunnelThatIsUp: { theSilenceOfTheTunnelThatMovedAgain.theNumberOfTheTunnelThatIsUp }) {
    theWorkOfTheStopWhenTheSameObjectMoved += 1
},
      "a stop by hand whose tunnel moved to B under the object of the session that went down does nothing, even while the token of the stop is still the one of now")
check(theWorkOfTheStopWhenTheSameObjectMoved == 0
        && theSilenceOfTheTunnelThatMovedAgain.theAttemptOfTheTunnelThatIsUp == theTokenOfTheTunnelThatMovedAgainB
        && theListOfTheTunnelThatMovedAgain.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "and it stopped nothing here either: the tunnel of B was not asked to stop, and its attempt and its list stay as they are")
// A tunnel came up after the stop by hand was asked for: the stop is not
// excused from that, and it does not touch the tunnel that came up. The
// state that the stop is compared against is the state of now: the number of
// the tunnel that is up moved, and the token of the stop is not the token of
// now either.
let theTokenOfTheTunnelThatCameLate = theTokensOfTheStopByHand.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedB)
theListOfTheStopByHand.aStartIsBeingMade(withTheToken: theTokenOfTheTunnelThatCameLate)
theListOfTheStopByHand.theStartWentThrough(withTheIdentityOf: "late")
theListOfTheStopByHand.theTunnelCameUp(withTheToken: theTokenOfTheTunnelThatCameLate)
check(theSilenceOfTheStopByHand.theTunnelIsDown(ofTheSession: ObjectIdentifier(theObjectOfTheSessionOfTheStoppedA)) != nil,
      "the tunnel of A went down, and the tunnel of the start that came after the stop took over")
check(theSilenceOfTheStopByHand.theTunnelCameUp(ofTheSession: ObjectIdentifier(theObjectOfTheSessionOfTheStoppedB),
                                                attempt: theTokenOfTheTunnelThatCameLate,
                                                theAttemptOfNow: theTokensOfTheStopByHand.theAttemptOfNow) != nil,
      "the tunnel of the start that came after the stop is up")
var theWorkOfTheStopOfTheTunnelThatCameLate = 0
check(!theTokensOfTheStopByHand.runIfTheStopMayGoOn(theStopByHandWhileBWasAskedFor, theStopIsByHand: true,
                                                    theNumberOfTheTunnelThatIsUp: { theSilenceOfTheStopByHand.theNumberOfTheTunnelThatIsUp }) {
    theWorkOfTheStopOfTheTunnelThatCameLate += 1
    theListOfTheStopByHand.theAttemptOfTheRegisterIsOver(theTokensOfTheStopByHand.theLastTokenHandedOutByTheHolder)
},
      "a stop by hand does not touch the tunnel that came up after it was asked for")
check(theWorkOfTheStopOfTheTunnelThatCameLate == 0
        && theListOfTheStopByHand.theListOfNowIsTheOneThatWentIn(identityOfNow: "late"),
      "and the tunnel that came up after it keeps its list")

// The attempt of the register was written already when the stop by hand came:
// the list that went in with it is taken away at once, and a success that
// comes late does not bring it back.
let theTokensOfTheWrittenStop = TunnelStartTokens()
var theListOfTheWrittenStop = TheListThatGoesInWithTheStart()
let theTokenOfTheWrittenStop = theTokensOfTheWrittenStop.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedA)
theListOfTheWrittenStop.aStartIsBeingMade(withTheToken: theTokenOfTheWrittenStop)
theListOfTheWrittenStop.theStartWentThrough(withTheIdentityOf: "b")
theTokensOfTheWrittenStop.runUnderTheLock {
    theListOfTheWrittenStop.theAttemptOfTheRegisterIsOver(theTokensOfTheWrittenStop.theLastTokenHandedOutByTheHolder)
}
check(!theListOfTheWrittenStop.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "a stop by hand takes the list of the attempt of the register away at once, when the attempt was written already")
theListOfTheWrittenStop.theStartWentThrough(withTheIdentityOf: "b")
theListOfTheWrittenStop.theTunnelCameUp(withTheToken: theTokenOfTheWrittenStop)
check(!theListOfTheWrittenStop.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "and the success that comes late and the tunnel that comes up under the same token do not bring it back")

// An automatic stop that nothing came after goes through its gate, and it
// takes the attempt of the register away as well.
let theTokensOfTheStopOfNow = TunnelStartTokens()
var theSilenceOfTheStopOfNow = ProviderChannelSilence()
var theListOfTheStopOfNow = TheListThatGoesInWithTheStart()
let theTokenOfTheStopOfNow = theTokensOfTheStopOfNow.theStartIsAskedFor(ofTheSession: theObjectOfTheSessionOfTheStoppedA)
let theStopOfNow = TheStopThatWasAskedFor.ofNow(
    theTokensOfTheStopOfNow,
    theNumberOfTheTunnelThatIsUp: { theSilenceOfTheStopOfNow.theNumberOfTheTunnelThatIsUp },
    theAttemptOfTheTunnelThatIsUp: { theSilenceOfTheStopOfNow.theAttemptOfTheTunnelThatIsUp })
check(theStopOfNow.theStopWasTheStopOfTheTunnelOfNowFromTheStart,
      "a stop that is asked for while no tunnel of the app is up is the stop of the tunnel of the attempt of now")
check(theTokensOfTheStopOfNow.runIfTheStopMayGoOn(theStopOfNow, theStopIsByHand: false,                                                    theNumberOfTheTunnelThatIsUp: { theSilenceOfTheStopOfNow.theNumberOfTheTunnelThatIsUp }) {
    theListOfTheStopOfNow.theAttemptOfTheRegisterIsOver(theTokensOfTheStopOfNow.theLastTokenHandedOutByTheHolder)
},
      "and nothing came after it, so it goes through its gate")
theListOfTheStopOfNow.aStartIsBeingMade(withTheToken: theTokenOfTheStopOfNow)
theListOfTheStopOfNow.theStartWentThrough(withTheIdentityOf: "b")
theListOfTheStopOfNow.theTunnelCameUp(withTheToken: theTokenOfTheStopOfNow)
check(!theListOfTheStopOfNow.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "and the attempt of the register that was stopped before it was written gets no list back")
// The same without a stop in between: the attempt that is written late is an
// attempt like any other one.
var writtenLateWithoutAStop = TheListThatGoesInWithTheStart()
writtenLateWithoutAStop.aStartIsBeingMade(withTheToken: 1)
writtenLateWithoutAStop.theStartWentThrough(withTheIdentityOf: "a")
writtenLateWithoutAStop.theTunnelIsGone()
writtenLateWithoutAStop.aStartIsBeingMade(withTheToken: 2)
writtenLateWithoutAStop.theStartWentThrough(withTheIdentityOf: "b")
writtenLateWithoutAStop.theTunnelCameUp(withTheToken: 2)
check(writtenLateWithoutAStop.theListOfNowIsTheOneThatWentIn(identityOfNow: "b"),
      "and an attempt that was not asked to stop binds its list when it is written late")

// The wait for the tunnel to be down is bound to the one value that was
// captured when the stop was asked for, and every look of the wait asks
// whether it was overtaken before it starts the tunnel or puts the watch back.
let theWaitForTheTunnelToBeDown = between(viewModel,
                                           "private func startTheTunnelWhenItIsDown(",
                                           "private let tunnelDownWaitLimit")
check(theWaitForTheTunnelToBeDown.contains("theStopThatWasAskedFor: TheStopThatWasAskedFor) {"),
      "the wait gets the one value that was captured when the stop was asked for")
check(theWaitForTheTunnelToBeDown.contains("return !theTokensOfTheStarts.runIfTheStopMayGoOn(theStopThatWasAskedFor,")
        && theWaitForTheTunnelToBeDown.contains("theStopIsByHand: false,"),
      "and every look of the wait asks whether the restart was overtaken")
check(theWaitForTheTunnelToBeDown.contains("if theWaitWasOvertaken() {"),
      "at the top of every look, before anything is decided")
if let theOvertaken = theWaitForTheTunnelToBeDown.range(of: "if theWaitWasOvertaken() {"),
   let theStart = theWaitForTheTunnelToBeDown.range(of: "self.startProxy(isARestart: true)"),
   let theWatch = theWaitForTheTunnelToBeDown.range(of: "self.keepWatchingTheTunnel(session: session)") {
    check(theOvertaken.lowerBound < theStart.lowerBound && theOvertaken.lowerBound < theWatch.lowerBound,
          "the restart is not started, and the watch is not put back, before the wait asked whether it was overtaken")
} else {
    check(false, "the restart is not started, and the watch is not put back, before the wait asked whether it was overtaken")
}
check(theWaitForTheTunnelToBeDown.contains("self.channelSilence.theSessionThatSaidItIsUp == ObjectIdentifier(session)"),
      "the watch is put back only on the tunnel of the session the wait was about, and not on a tunnel of another start that took over")
// There are three callers of the wait now: the one of the new level of the
// log, the one of the rule sync, and the one of the restart that the person
// asks for in the menu bar.  Every one of them hands the wait the one value
// that was captured when the stop was asked for.
//
// The number of all the callers is counted as well: a caller that handed
// the wait something else would not be counted by the text above, so the
// count of the callers alone would not say that it is the only other one.
check(times("startTheTunnelWhenItIsDown(session: session, theStopThatWasAskedFor: theStopThatWasAskedFor)", in: viewModel) == 3,
      "all three callers hand the wait the one value that was captured when the stop was asked for")
check(times("self.startTheTunnelWhenItIsDown(", in: viewModel) == 3
      && times("private func startTheTunnelWhenItIsDown(", in: viewModel) == 1,
      "the wait has three callers and one definition, and no other call of it")

// The rule sync of the start of the tunnel is asked where the tunnel is said
// to be up: the row and the list before the message, and the line of the
// start in its place.
func theBracesOpenBefore(_ text: String, from: String, to: String) -> Int {
    guard let start = text.range(of: from), let end = text.range(of: to),
          start.upperBound <= end.lowerBound else { return -1 }
    let inside = text[start.upperBound..<end.lowerBound]
    return inside.filter { $0 == "{" }.count - inside.filter { $0 == "}" }.count
}
let theTunnelIsUp = between(viewModel, "private func theTunnelIsUp(session: NETunnelProviderSession)", "private func reloadAndStartTunnel(")
check(theTunnelIsUp.contains("sendProxyConfigsToExtension(session: session)"),
      "the configuration is sent to the tunnel where its round was begun")
check(theTunnelIsUp.contains("if channelSilence.holdsTheRuleSync,"),
      "the start of the tunnel asks the row before it sends the list")
check(theTunnelIsUp.contains("theListThatGoesInWithTheStart.theListOfNowIsTheOneThatWentIn("),
      "the start of the tunnel asks whether the list that went in with it is the list of now")
check(theTunnelIsUp.contains("AppLog.write(channelSilence.theLineOfTheStart(), level: \"WARN\")"),
      "the start of the tunnel says in one line that the list is not sent and where it went")
if let asked = theTunnelIsUp.range(of: "if channelSilence.holdsTheRuleSync,"),
   let theListOfNow = theTunnelIsUp.range(of: "theListThatGoesInWithTheStart.theListOfNowIsTheOneThatWentIn("),
   let sent = theTunnelIsUp.range(of: "RuleManager.loadRulesFromUserDefaults(") {
    check(asked.lowerBound < theListOfNow.lowerBound && theListOfNow.lowerBound < sent.lowerBound,
          "the question of the row and of the list comes before the message of the start")
} else {
    check(false, "the question of the row and of the list comes before the message of the start")
}
check(times("RuleManager.loadRulesFromUserDefaults(", in: viewModel) == 1,
      "the list goes out on the start of the tunnel in one place only, and that place asks the row")
check(theBracesOpenBefore(theTunnelIsUp,
                          from: "rememberTheListThatHasToBeRunning()",
                          to: "if channelSilence.holdsTheRuleSync,") == 0,
      "the rule sync of the start of the tunnel is not inside a guard of the origin of the tunnel: the list goes out when the origin cannot be confirmed")

// The identity of the list that went in with the start is the identity of
// the list of the options of the start, and not the identity of a list that
// is somewhere else: a list that was saved between the ask for the start and
// the tunnel being up is another list.
let theStartAttempt = between(viewModel,
                              "let options = self.tunnelStartOptions()",
                              "rule sync restart: the tunnel did not start")
check(theStartAttempt.contains("try session.startTunnel(options: options)"),
      "the tunnel is started with the options of the start")
check(theStartAttempt.contains("let identityOfTheListThatGoesIn = self.identityOfTheListThatGoesIn(with: options)"),
      "the identity of the list that goes in is read out of the options of the start")
check(theStartAttempt.contains("theStartWentThrough("),
      "the list that went in with the start is remembered when the start goes through")
check(theStartAttempt.contains("theStartDidNotGoThrough()"),
      "a start that did not go through remembers no list")
if let theAsk = theStartAttempt.range(of: "try session.startTunnel(options: options)"),
   let theRemember = theStartAttempt.range(of: "theStartWentThrough(") {
    check(theAsk.lowerBound < theRemember.lowerBound,
          "the list is remembered only after the start went through")
} else {
    check(false, "the list is remembered only after the start went through")
}
check(viewModel.contains("private func identityOfTheListThatGoesIn(with options: [String: Any]?) -> String? {"),
      "the identity of the list that goes in is a thing of its own")
check(between(viewModel, "private func identityOfTheListThatGoesIn(", "// Starts the proxy.")
        .contains("RuleListIdentity.identity(of: rules)"),
      "the identity of the list that goes in is made of the rules of the options")
check(viewModel.contains("private func identityOfTheListOfThePreferences() -> String {"),
      "the identity of the list of the preferences is a thing of its own")
check(between(viewModel, "private func identityOfTheListOfThePreferences()", "private func identityOfTheListThatGoesIn(")
        .contains("RuleListIdentity.identity(of: RuleManager.rulePayload(rules))"),
      "the identity of the list of the preferences is made the same way as everywhere else")
check(between(viewModel, "private func rememberTheListThatHasToBeRunning(theList:", "private func noteTheTableOfTheExtension(")
        .contains("theVerdictOfTheTable.ask(identity:"),
      "the list that has to be running is asked about with the same identity")

// The tunnel that stayed up is the same tunnel: it does not begin a new
// round and it does not begin a new handshake, so it is not counted twice.
let theGiveUpOfTheRestart = between(viewModel,
                                     "case .giveUp:",
                                     "The tunnel did not go down in time")
check(!theGiveUpOfTheRestart.contains("setupLogPolling("),
      "the tunnel that stayed up does not begin a new round: it is not counted a second time")
check(theGiveUpOfTheRestart.contains("keepWatchingTheTunnel(session: session)"),
      "the watch of the tunnel that stayed up is put back")

// The rules window keeps its own short circuit for a closed channel.
let theWindow = between(viewModel, "func rulesWereChangedInTheWindow(theListThatWasWritten:", "private let ruleSyncAnswerDeadline")
let theClosedBranch = between(theWindow, "case .closed:", "case .mismatch:")
check(theClosedBranch.contains("the extension does not answer over the provider channel; the tunnel is restarted so that the rules go in with it"),
      "the closed channel of this tunnel is still the short circuit of the window, with its own line")
check(theClosedBranch.contains("scheduleTunnelRestart(onlyIfChange: change, theListOfTheSave: theListThatWasWritten)"),
      "the closed channel of this tunnel still asks for the restart without sending, and the restart carries the list of this save")

// The window holds the list back on an unknown channel only when the row is
// there: before the message, and with the restart asked for.
check(theWindow.contains("if extensionChannel == .unknown, channelSilence.holdsTheRuleSync {"),
      "the window holds the list back on an unknown channel when the row is there, and only then")
let theRowBranch = between(theWindow,
                           "if extensionChannel == .unknown, channelSilence.holdsTheRuleSync {",
                           "let watchdog = DispatchWorkItem")
check(theRowBranch.contains("AppLog.write(channelSilence.theLineOfTheWindow(), level: \"ERROR\")"),
      "the window says in one line that the list is not sent and where the rules go")
check(theRowBranch.contains("scheduleTunnelRestart(onlyIfChange: change, theListOfTheSave: theListThatWasWritten)"),
      "the window asks for the restart when it holds the list back, and the restart carries the list of this save")
if let asked = theWindow.range(of: "if extensionChannel == .unknown, channelSilence.holdsTheRuleSync {"),
   let sent = theWindow.range(of: "RuleManager.applyRules(session: session, rules: theListThatWasWritten, from: \"the rules window\"") {
    check(asked.lowerBound < sent.lowerBound,
          "the question of the row comes before the message of the window")
} else {
    check(false, "the question of the row comes before the message of the window")
}
check(theWindow.contains("case .unknown, .open:\n            break"),
      "an unknown channel on its own still sends, and so does an open one")

// An open channel is never held back, whatever the tunnels before it did.
let theProfile = between(viewModel, "private func deliverChangeToExtension()", "private func deliverRulesToTheGateway(theListThatWasWritten written:")
check(theProfile.contains("if providerChannelAvailable {"),
      "the change of the profile goes out when the channel is open")
check(!theProfile.contains("channelSilence"),
      "the open channel is not asked about the row")

// The signature of the build is not what decides it.
check(!theSilence.contains("hasDeveloperSignature") && !theSilence.contains("teamIdentifier"),
      "the silence of the channel does not read the signature of the build")
check(!theRowBranch.contains("hasDeveloperSignature") && !theTunnelIsUp.contains("hasDeveloperSignature"),
      "the two places that hold the list back do not read the signature of the build either")
check(times("channelSilence.holdsTheRuleSync", in: viewModel) == 2,
      "the row is asked in two places: the start of the tunnel and the window")

// The two deadlines are not touched: the one that only writes a line, and
// the one that restarts the tunnel.
check(ruleManager.contains("private static let answerDeadlineMs = 5000"),
      "the watchdog of the rule sync still waits five seconds and still only writes a line")
check(viewModel.contains("private let ruleSyncAnswerDeadline: TimeInterval = 7"),
      "the window still waits seven seconds for the answer before it restarts the tunnel")
check(!theRowBranch.contains("ruleSyncAnswerDeadline") && !theTunnelIsUp.contains("ruleSyncAnswerDeadline"),
      "the row does not wait for an answer that will not come: the two times are not mixed")

// The way the rules go in when the channel is silent is the restart of the
// tunnel, and it is still wired the way it was.
let theRestart = between(viewModel, "private func restartTunnelNow()", "private func startTheTunnelWhenItIsDown(")
check(times("self.startTheTunnelWhenItIsDown(session: session, theStopThatWasAskedFor: theStopThatWasAskedFor)", in: viewModel) == 3,
      "the restarts still start the tunnel again when the old one is down, bound to the stop that was asked for")
check(viewModel.contains("stopTheTunnel(clearsTheRules: false)"),
      "the restart still does not clear the table of the extension on its way")

print("channel silence tests: ALL PASS")
