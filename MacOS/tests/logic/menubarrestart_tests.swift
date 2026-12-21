import Foundation

// The command in the menu bar that restarts the tunnel.
//
// The window says that the traffic of this machine is not proxied, and the
// tunnel of the app is not always the tunnel that takes the traffic over: it
// may be up while the extension does not answer it.  A start alone would not
// change that, because the tunnel that is up is the one that does not work.
// So the tunnel goes down first, and it comes up again when it says that it
// is down.
//
// The decision is checked on its own, and the places that carry it out are
// looked at in the sources: the menu of the status bar has the item, the
// item calls the method of the view model, and the method of the view model
// takes the mark of a stop by hand away, stops the tunnel without clearing
// the rules, and starts the tunnel again when it is down.
//
// The double click is checked as well.  There were two windows in it, and
// both of them are closed now:
//
//   - the window of the stop and of the wait: the tunnel is still up, or it
//     is going down, and the restart that the first click asked for is on its
//     way.  A second click there asked for a second stop, and a second wait,
//     and a second start.
//   - the window of the asking of the start: the tunnel is down, the start of
//     the first click is on its way, but the token of it is not handed out
//     yet - the token is handed out in the answer of the loading of the
//     preferences.  Nothing said that a start was on its way in that window,
//     and a second click there asked for a second start.
//
// The marks of a tunnel that is coming up close both windows: they are set
// before the app asks the system for the tunnel, and before the tunnel goes
// down.  The second click is answered with nothing to do while the tunnel is
// coming up.
//
// The gate that is asked before the tunnel is started is checked as well: it
// is blind before the token of the first start is handed out, and that is
// written down as it is.  The marks close the windows above, and the gate is
// the second line of defence behind them.
//
// Compiled as main.swift by run.sh.

var fails = 0
func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        fails += 1
        print("  FAIL \(what)")
    }
}

// ---------------------------------------------------------------- the decision

// The tunnel is up, and it does not take the traffic over: it has to go
// down first, and it comes up again when it says that it is down.
check(TunnelRestartByHand.decide(tunnelIsUp: true, theTunnelIsComingUp: false)
        == .stopTheTunnelAndStartItAgain,
      "the tunnel is up: it goes down and comes up again")

// The tunnel is down: it is started.
check(TunnelRestartByHand.decide(tunnelIsUp: false, theTunnelIsComingUp: false)
        == .startTheTunnel,
      "the tunnel is down: it is started")

// A tunnel that is coming up is not overtaken: the tunnel of that start is
// the tunnel that is coming up, and a second start would be a second tunnel.
check(TunnelRestartByHand.decide(tunnelIsUp: true, theTunnelIsComingUp: true)
        == .nothingToDo,
      "a tunnel that is coming up is not overtaken")
check(TunnelRestartByHand.decide(tunnelIsUp: false, theTunnelIsComingUp: true)
        == .nothingToDo,
      "a tunnel that is coming up is not overtaken, whatever the tunnel does")

// The question of a restart is not the question of the person: the tunnel is
// started again only when it is down and nobody is asking the system for it.
check(TunnelRestartByHand.theTunnelIsToBeStarted(tunnelIsUp: false, aStartIsOnItsWay: false),
      "the tunnel is down and nobody is starting it: it is started")
check(!TunnelRestartByHand.theTunnelIsToBeStarted(tunnelIsUp: false, aStartIsOnItsWay: true),
      "a start is on its way: the tunnel is not started a second time")
check(!TunnelRestartByHand.theTunnelIsToBeStarted(tunnelIsUp: true, aStartIsOnItsWay: false),
      "the tunnel is up: it is not started")

// ---------------------------------------------------------------- the marks

// A mark that is not set says that nothing is coming up.
let theMarks = TheTunnelThatIsComingUp()
let theNow = Date()
check(!theMarks.isComingUp(at: theNow),
      "nothing is coming up when nothing was asked for")
check(!theMarks.isAStartOnItsWay(at: theNow),
      "no start is on its way when nothing was asked for")

// A start that is on its way: the tunnel is coming up.
let theMarksOfTheStart = TheTunnelThatIsComingUp()
theMarksOfTheStart.aStartIsOnItsWayNow(until: theNow.addingTimeInterval(30))
check(theMarksOfTheStart.isAStartOnItsWay(at: theNow),
      "a start that is on its way is on its way")
check(theMarksOfTheStart.isComingUp(at: theNow),
      "a start that is on its way means the tunnel is coming up")

// A restart that is on its way: the tunnel is coming up, but no start has
// been asked of the system yet.
let theMarksOfTheRestart = TheTunnelThatIsComingUp()
theMarksOfTheRestart.aRestartIsOnItsWayNow(until: theNow.addingTimeInterval(30))
check(theMarksOfTheRestart.isComingUp(at: theNow),
      "a restart that is on its way means the tunnel is coming up")
check(!theMarksOfTheRestart.isAStartOnItsWay(at: theNow),
      "a restart that is on its way is not a start that is on its way")

// The restart is over: the tunnel may still be coming up because of another
// start, so only the mark of the restart goes away.
let theMarksOfTheRestartThatIsOver = TheTunnelThatIsComingUp()
theMarksOfTheRestartThatIsOver.aRestartIsOnItsWayNow(until: theNow.addingTimeInterval(30))
theMarksOfTheRestartThatIsOver.theRestartIsOver()
check(!theMarksOfTheRestartThatIsOver.isComingUp(at: theNow),
      "the restart is over: the tunnel is not coming up because of it any more")

// The tunnel is up, or the start was given up on: nothing is coming up.
let theMarksThatAreOver = TheTunnelThatIsComingUp()
theMarksThatAreOver.aStartIsOnItsWayNow(until: theNow.addingTimeInterval(30))
theMarksThatAreOver.aRestartIsOnItsWayNow(until: theNow.addingTimeInterval(30))
theMarksThatAreOver.theTunnelIsNotComingUpAnyMore()
check(!theMarksThatAreOver.isComingUp(at: theNow),
      "the tunnel is not coming up any more: the mark is taken away")
check(!theMarksThatAreOver.isAStartOnItsWay(at: theNow),
      "the tunnel is not coming up any more: there is no start on its way")

// A mark that is left over must not say for ever that the tunnel is coming
// up: a start that has not gone through in thirty seconds is given up on.
let theMarksThatTimeOut = TheTunnelThatIsComingUp()
theMarksThatTimeOut.aStartIsOnItsWayNow(until: theNow.addingTimeInterval(30))
check(theMarksThatTimeOut.isComingUp(at: theNow.addingTimeInterval(29)),
      "the mark is still there before the limit")
check(!theMarksThatTimeOut.isComingUp(at: theNow.addingTimeInterval(30)),
      "the mark is taken away when the limit is passed")
check(!theMarksThatTimeOut.isAStartOnItsWay(at: theNow.addingTimeInterval(31)),
      "the mark of the start is taken away when the limit is passed")

// ---------------------------------------------------------------- the first window
//
// The person clicks the item of the menu bar twice.
//
// The first window: the tunnel is still up, or it is going down, and the
// restart that the first click asked for is on its way.  Before the marks,
// the second click saw a tunnel that is up and nothing that is on its way,
// and it asked for a second stop - and a second wait, and a second start.
//
// The first click: the tunnel is up and nothing is coming up.
check(TunnelRestartByHand.decide(tunnelIsUp: true, theTunnelIsComingUp: false)
        == .stopTheTunnelAndStartItAgain,
      "the first click: the tunnel goes down and comes up again")

// The first click sets the mark of the restart.
let theMarksOfTheFirstWindow = TheTunnelThatIsComingUp()
theMarksOfTheFirstWindow.aRestartIsOnItsWayNow(until: theNow.addingTimeInterval(30))

// The second click, while the tunnel is still up.
check(TunnelRestartByHand.decide(tunnelIsUp: true,
                                 theTunnelIsComingUp: theMarksOfTheFirstWindow.isComingUp(at: theNow))
        == .nothingToDo,
      "the second click in the window of the stop: nothing is done")

// The second click, while the tunnel is going down.
check(TunnelRestartByHand.decide(tunnelIsUp: false,
                                 theTunnelIsComingUp: theMarksOfTheFirstWindow.isComingUp(at: theNow))
        == .nothingToDo,
      "the second click in the window of the stop, whatever the tunnel does: nothing is done")

// ---------------------------------------------------------------- the second window
//
// The second window: the tunnel is down, the wait asked for the start, and
// the token of the attempt is not handed out yet - the token is handed out in
// the answer of the loading of the preferences.  Before the marks, nothing
// said that a start was on its way in that window, and a second click asked
// for a second start.
//
// The start is on its way: the app has asked the system for the tunnel and
// the tunnel has not come up yet.
let theMarksOfTheSecondWindow = TheTunnelThatIsComingUp()
theMarksOfTheSecondWindow.aStartIsOnItsWayNow(until: theNow.addingTimeInterval(30))

// The second click, while the tunnel is down and the start is on its way.
check(TunnelRestartByHand.decide(tunnelIsUp: false,
                                 theTunnelIsComingUp: theMarksOfTheSecondWindow.isComingUp(at: theNow))
        == .nothingToDo,
      "the second click in the window of the asking of the start: nothing is done")

// Without the mark, the second click would have started the tunnel: that is
// what the window was, and it is written down here as it is.
check(TunnelRestartByHand.decide(tunnelIsUp: false, theTunnelIsComingUp: false)
        == .startTheTunnel,
      "without the mark, a second click in that window would start the tunnel")

// The restart of the person is over: the mark of the restart goes away, and
// the mark of a start stays.  This is the case of the stop that did not go
// out: the restart asks whether the tunnel is to be started, and the answer
// is about the tunnel and not about the restart.
let theMarksOfTheStopThatDidNotGoOut = TheTunnelThatIsComingUp()
theMarksOfTheStopThatDidNotGoOut.aRestartIsOnItsWayNow(until: theNow.addingTimeInterval(30))
theMarksOfTheStopThatDidNotGoOut.theRestartIsOver()
check(!theMarksOfTheStopThatDidNotGoOut.isComingUp(at: theNow),
      "the restart is over: the tunnel may be started again")
check(TunnelRestartByHand.theTunnelIsToBeStarted(
        tunnelIsUp: false,
        aStartIsOnItsWay: theMarksOfTheStopThatDidNotGoOut.isAStartOnItsWay(at: theNow)),
      "the tunnel is down and no start is on its way: the restart starts it")

// ---------------------------------------------------------------- the gate
//
// The gate that is asked before the tunnel is started - "something else came
// after this stop, so this restart stops" - is what keeps a second wait from
// starting the tunnel a second time.  It sees the token of the start of the
// first wait: a start that was asked for after the stop overtakes it.
//
// The token of a start is handed out when the start is asked of the system,
// and that is after the wait has asked the gate.  So the gate is blind in the
// window before the token.  The marks close the windows above, and the gate
// is the second line of defence behind them.  What the gate says is checked
// here as it is.

let theTokens = TunnelStartTokens()
let theTokenOfTheTunnelThatIsUp = theTokens.handOutAToken()

// The stop of the first click is bound to the token of the tunnel that is up.
let theStopOfTheFirstClick = TheStopThatWasAskedFor.ofNow(
    theTokens,
    theNumberOfTheTunnelThatIsUp: { 1 },
    theAttemptOfTheTunnelThatIsUp: { nil })
check(theStopOfTheFirstClick.theLastTokenHandedOut == theTokenOfTheTunnelThatIsUp,
      "the stop of the first click is bound to the token of the tunnel that is up")

// The stop of the second click: nothing was asked for in between, so it is
// bound to the same value.
let theStopOfTheSecondClick = TheStopThatWasAskedFor.ofNow(
    theTokens,
    theNumberOfTheTunnelThatIsUp: { 1 },
    theAttemptOfTheTunnelThatIsUp: { nil })
check(theStopOfTheSecondClick.theLastTokenHandedOut == theStopOfTheFirstClick.theLastTokenHandedOut,
      "the second click is bound to the same token as the first one")
check(theStopOfTheSecondClick.theNumberOfTheTunnelThatIsUp == theStopOfTheFirstClick.theNumberOfTheTunnelThatIsUp,
      "the second click is bound to the same number of the tunnel that is up as the first one")

// The wait of the first click may go on: nothing came after the stop.
check(theTokens.runIfTheStopMayGoOn(theStopOfTheFirstClick,
                                    theStopIsByHand: false,
                                    theNumberOfTheTunnelThatIsUp: { 1 },
                                    {}),
      "the wait of the first click of the double click may go on")

// The wait of the second click is not overtaken yet: the start of the first
// one has not been asked of the system, so nothing came after the stop.
// This is the window of the gate, and it is written down as it is: the
// second wait is not stopped here.
check(theTokens.runIfTheStopMayGoOn(theStopOfTheSecondClick,
                                    theStopIsByHand: false,
                                    theNumberOfTheTunnelThatIsUp: { 1 },
                                    {}),
      "the wait of the second click is not overtaken before the start of the first one is asked for")

// The start of the first wait asks for the tunnel, and that start hands out
// a token of its own.
let theTokenOfTheStartOfTheFirstWait = theTokens.handOutAToken()
check(theTokenOfTheStartOfTheFirstWait == theTokenOfTheTunnelThatIsUp + 1,
      "the start of the first wait hands out a token of its own")

// And now the wait of the second click is overtaken: the start came after
// the stop, so the second wait does not start the tunnel.
check(!theTokens.runIfTheStopMayGoOn(theStopOfTheSecondClick,
                                     theStopIsByHand: false,
                                     theNumberOfTheTunnelThatIsUp: { 1 },
                                     {}),
      "the wait of the second click is overtaken by the start of the first one: the gate refuses it")

// ---------------------------------------------------------------- the sources

// The folder of the app sources is given by the environment, because the
// test is compiled in a temporary folder.
let appFolder: URL
if let fromEnvironment = ProcessInfo.processInfo.environment["PROXIRoute_APP"] {
    appFolder = URL(fileURLWithPath: fromEnvironment)
} else {
    appFolder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // logic
        .deletingLastPathComponent()   // tests
        .deletingLastPathComponent()   // ProxiRoute
        .appendingPathComponent("ProxiRoute")
}

func read(_ name: String) -> String {
    let path = appFolder.appendingPathComponent(name)
    guard let text = try? String(contentsOf: path, encoding: .utf8) else {
        print("  FAIL cannot read \(name)")
        exit(1)
    }
    return text
}

// The body of a function of the app, so that the checks are about it and not
// about the whole file.  The end of it is the line that closes the function
// itself: the braces of it are deeper than that.
func body(of source: String, after marker: String) -> String {
    guard let start = source.range(of: marker) else { return "" }
    let rest = source[start.upperBound...]
    guard let end = rest.range(of: "\n    }\n") else { return "" }
    return String(rest[..<end.lowerBound])
}

let guiSource = read("ProxiRouteGUI.swift")
let viewModelSource = read("ProxiRouteViewModel.swift")
let theMarksSource = read("TheTunnelThatIsComingUp.swift")

// ---------------------------------------------------------------- the menu of the status bar

check(guiSource.contains("L10n.t(\"Restart the Tunnel\")"),
      "the menu of the status bar has the item that restarts the tunnel")
check(guiSource.contains("menu.addItem(restart)"),
      "the item is in the menu of the status bar")
check(guiSource.contains("#selector(restartTheTunnel)"),
      "the item of the status bar calls the action of the restart")
check(guiSource.contains("@objc private func restartTheTunnel()"),
      "the action of the restart is there")
check(guiSource.contains("AppDelegate.viewModel?.restartTheTunnelByHand()"),
      "the action of the restart asks the view model to do it")

// ---------------------------------------------------------------- the view model

check(viewModelSource.contains("func restartTheTunnelByHand()"),
      "the view model has the method that restarts the tunnel")
check(!viewModelSource.contains("private func restartTheTunnelByHand()"),
      "the method of the restart is not private: the menu of the status bar has to reach it")

let theMethod = body(of: viewModelSource, after: "func restartTheTunnelByHand() {")
check(!theMethod.isEmpty, "the method of the restart has a body")

// The mark of a stop by hand is taken away: the person is asking for the
// tunnel to be up, and this asking is later than a stop that the person
// made before.
check(theMethod.contains("manualStop.wantedAgain(isARestart: false)"),
      "the asking of the person takes the mark of a stop by hand away")

// The decision is asked, and the three things it can say are all there.
check(theMethod.contains("TunnelRestartByHand.decide("),
      "the method of the restart asks the decision")
check(theMethod.contains("case .startTheTunnel:"),
      "the method of the restart starts the tunnel that is down")
check(theMethod.contains("case .stopTheTunnelAndStartItAgain:"),
      "the method of the restart stops the tunnel that is up and starts it again")
check(theMethod.contains("case .nothingToDo:"),
      "the method of the restart does nothing when the tunnel is coming up")

// The decision of the person is asked about the tunnel that is coming up, and
// not only about the start of the attempt: the mark of the attempt is set
// after the attempt is begun.
check(theMethod.contains("theTunnelIsComingUp: theTunnelThatIsComingUp.isComingUp(at: Date())"),
      "the decision of the restart asks about the tunnel that is coming up")
check(theMethod.contains("|| tunnelStartPending"),
      "the decision of the restart asks about the mark of the attempt as well")

// The mark of the restart is set before the tunnel goes down: the second
// click in the time of the stop and of the wait has to be refused.
let thePlaceOfTheMarkOfTheRestart = theMethod.range(of: "aRestartIsOnItsWayNow")
let thePlaceOfTheStop = theMethod.range(of: "stopTheTunnelAndStartItAgain()")
check(thePlaceOfTheMarkOfTheRestart != nil && thePlaceOfTheStop != nil
        && thePlaceOfTheMarkOfTheRestart!.lowerBound < thePlaceOfTheStop!.lowerBound,
      "the mark of the restart is set before the tunnel goes down")

let theHelper = body(of: viewModelSource, after: "private func stopTheTunnelAndStartItAgain() {")
check(!theHelper.isEmpty, "the way of the restart has a body")

// The rules are not cleared in between: a clear while the tunnel is still up
// empties the table of the extension, and the traffic that arrives in that
// time goes straight out.
check(theHelper.contains("stopTheTunnel(clearsTheRules: false)"),
      "the tunnel goes down without clearing the rules")

// The start waits for the tunnel to say that it is down: a tunnel that is
// started while the old one is still going down is a tunnel that stays down.
//
// The wait is handed the one value that was captured when the stop was asked
// for, and not a new one: that is the value the wait asks whether the
// restart was overtaken with.
check(theHelper.contains("startTheTunnelWhenItIsDown(session: session, theStopThatWasAskedFor: theStopThatWasAskedFor)"),
      "the tunnel is started again when it says that it is down, with the value that was captured when the stop was asked for")

// The stop that did not go out is not left alone: a tunnel that went down by
// itself in the meantime is started, and a start that is on its way is not
// overtaken.  The mark of the restart goes away there, so that the question
// is about the tunnel and not about the restart.
check(theHelper.contains("TunnelRestartByHand.theTunnelIsToBeStarted("),
      "the case of a stop that did not go out is asked about")
check(theHelper.contains("self.theTunnelThatIsComingUp.theRestartIsOver()"),
      "the mark of the restart goes away when the stop did not go out")

// That start is the start of a restart: it does not take away the mark of a
// stop by hand that came after the asking.
check(theHelper.contains("self.startProxy(isARestart: true)"),
      "the start of the fallback does not overrule a stop by hand that came later")

// ---------------------------------------------------------------- the mark of the start
//
// The mark of a start is set before the app asks the system for the tunnel:
// the asking is in more than one step, and in the window between the asking
// of it and the moment the attempt is begun, nothing else says that a start
// is on its way.
let theStart = body(of: viewModelSource, after: "func startProxy(isARestart: Bool = false) {")
check(!theStart.isEmpty, "the start of the tunnel has a body")
let thePlaceOfTheMarkOfTheStart = theStart.range(of: "aStartIsOnItsWayNow")
let thePlaceOfTheAsking = theStart.range(of: "startProxyNow()")
check(thePlaceOfTheMarkOfTheStart != nil && thePlaceOfTheAsking != nil
        && thePlaceOfTheMarkOfTheStart!.lowerBound < thePlaceOfTheAsking!.lowerBound,
      "the mark of a start is set before the tunnel is asked of the system")

// The mark of the attempt is set by the watch of the start, and the watch
// begins when the start has been asked of the system.  It is a different
// mark, and it is still set in one place only.
let theWatchOfTheStart = body(of: viewModelSource,
                               after: "private func watchTunnelStart(session: NETunnelProviderSession, token: Int) {")
check(!theWatchOfTheStart.isEmpty, "the watch of the start has a body")
check(theWatchOfTheStart.contains("tunnelStartPending = true"),
      "the mark of the attempt is set by the watch of the start")
check(!theMethod.contains("tunnelStartPending = true"),
      "the restart does not set the mark of the attempt itself")

let thePlacesWhereTheMarkIsSet = viewModelSource.components(separatedBy: "tunnelStartPending = true").count - 1
check(thePlacesWhereTheMarkIsSet == 1,
      "the mark of the attempt is set in one place only")

// The marks are taken away when the tunnel is not coming up any more: it is
// up, the start was given up on, the restart gave up, or the person stopped
// it by hand.  A mark that is left over would say that the tunnel is coming
// up when it is not, and the person could not ask for a restart.
check(viewModelSource.contains("theTunnelThatIsComingUp.theTunnelIsNotComingUpAnyMore()"),
      "the marks are taken away when the tunnel is not coming up any more")
let thePlacesWhereTheMarksAreTakenAway =
    viewModelSource.components(separatedBy: "theTunnelThatIsComingUp.theTunnelIsNotComingUpAnyMore()").count - 1
check(thePlacesWhereTheMarksAreTakenAway >= 5,
      "the marks are taken away in every place where the tunnel is not coming up")

// The mark of the restart goes away on its own when the stop did not go out.
check(theHelper.contains("theRestartIsOver()"),
      "the mark of the restart goes away when the restart is over")

// The marks have a limit of their own: a start that has not gone through in
// thirty seconds is given up on, the same limit the watch of the attempt
// gives it up on.
check(theMarksSource.contains("static let theLimitOfTheStart: TimeInterval = 30"),
      "the marks have a limit of thirty seconds")
check(theMarksSource.contains("private let lock = NSLock()"),
      "the marks have a lock of their own: they are read and written from more than one thread")
check(theMarksSource.contains("aStartIsOnItsWayNow(until when: Date)"),
      "the mark of a start is set with the time it has to go through in")
check(theMarksSource.contains("aRestartIsOnItsWayNow(until when: Date)"),
      "the mark of a restart is set with the time it has to go through in")

// The wait for the tunnel to be down asks the gate with the stop that was
// asked for, and it does not excuse that stop: the stop is bound to the
// value that was captured when it was asked for.
let theWaitForTheTunnelToBeDown = body(of: viewModelSource,
                                       after: "private func startTheTunnelWhenItIsDown(session: NETunnelProviderSession?,")
check(!theWaitForTheTunnelToBeDown.isEmpty, "the wait for the tunnel to be down has a body")
check(theWaitForTheTunnelToBeDown.contains("runIfTheStopMayGoOn(theStopThatWasAskedFor"),
      "the wait asks the gate with the stop that was asked for")
check(theWaitForTheTunnelToBeDown.contains("theStopIsByHand: false"),
      "the wait asks the gate without excusing the stop: the stop is bound to the value that was captured")
check(theWaitForTheTunnelToBeDown.contains("self.startProxy(isARestart: true)"),
      "the wait starts the tunnel again when it says that it is down")

// The token of a start is handed out when the start is asked of the system:
// in the answer of the loading of the preferences.  The wait asks the gate
// before that, and so there is a window in which the second wait of the
// double click is not overtaken.  The marks close the windows of the second
// click; the gate is what is behind them.
let theStartOfTheTunnel = body(of: viewModelSource,
                               after: "private func reloadAndStartTunnel(manager: NETransparentProxyManager) {")
check(!theStartOfTheTunnel.isEmpty, "the start of the tunnel has a body")
check(theStartOfTheTunnel.contains("manager.loadFromPreferences"),
      "the start of the tunnel goes through the loading of the preferences")
check(theStartOfTheTunnel.contains("theStartIsAskedFor(ofTheSession: session)"),
      "the token of the start is handed out in the function that loads the preferences")

// The token is handed out in one place only.
let thePlacesWhereTheTokenIsHandedOut = viewModelSource.components(separatedBy: "theStartIsAskedFor(ofTheSession:").count - 1
check(thePlacesWhereTheTokenIsHandedOut == 1,
      "the token of a start is handed out in one place only")

// ---------------------------------------------------------------- the restart of the rules

// The restart of the rules (the rule sync restart) is not overtaken by a
// tunnel that is coming up: the mark of the restart and the mark of the
// attempt are asked before it goes down, and it sets the same mark of a
// restart as the person.  In that way the restart of the rules and the click
// of the person do not make two stops and two waits.
let theRuleRestart = body(of: viewModelSource, after: "private func restartTunnelNow() {")
check(!theRuleRestart.isEmpty, "the restart of the rules has a body")
check(theRuleRestart.contains("theTunnelThatIsComingUp.isComingUp(at: Date())"),
      "the restart of the rules asks whether the tunnel is coming up")
check(theRuleRestart.contains("|| tunnelStartPending"),
      "the restart of the rules asks the mark of the attempt as well")
let thePlaceOfTheRuleRestartMark = theRuleRestart.range(of: "aRestartIsOnItsWayNow")
let thePlaceOfTheRuleRestartStop = theRuleRestart.range(of: "stopTheTunnel(clearsTheRules: false)")
check(thePlaceOfTheRuleRestartMark != nil && thePlaceOfTheRuleRestartStop != nil
        && thePlaceOfTheRuleRestartMark!.lowerBound < thePlaceOfTheRuleRestartStop!.lowerBound,
      "the mark of the restart is set before the rules restart the tunnel")
check(theRuleRestart.contains("self.theTunnelThatIsComingUp.theRestartIsOver()"),
      "the mark of the restart goes away when the stop of the rules did not go out")

// ---------------------------------------------------------------- the strings

check(L10n.translate("Restart the Tunnel", language: .chinese) == "重起隧道",
      "the item of the menu bar is in Chinese")
check(L10n.translate("The tunnel is restarted from the menu bar.", language: .chinese)
        == "隧道从菜单栏被重起了。",
      "the line of the log is in Chinese")
check(L10n.translate("The tunnel is being started already.", language: .chinese)
        == "隧道已经在起来了。",
      "the second line of the log is in Chinese")

print(fails == 0 ? "menu bar restart tests: ALL PASS" : "menu bar restart tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
