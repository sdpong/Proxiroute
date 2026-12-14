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
// The double click is checked as well: the two clicks are two stops and two
// waits, and the two waits are bound to the same value.  The gate that is
// asked before the tunnel is started stops the second wait once the start of
// the first one has been asked of the system; before that there is a window
// in which it is not stopped, and that is written down as it is.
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
check(TunnelRestartByHand.decide(tunnelIsUp: true, aStartIsOnItsWay: false)
        == .stopTheTunnelAndStartItAgain,
      "the tunnel is up: it goes down and comes up again")

// The tunnel is down: it is started.
check(TunnelRestartByHand.decide(tunnelIsUp: false, aStartIsOnItsWay: false)
        == .startTheTunnel,
      "the tunnel is down: it is started")

// A start that is on its way is not overtaken: the tunnel of that start is
// the tunnel that is coming up, and a second start would be a second tunnel.
check(TunnelRestartByHand.decide(tunnelIsUp: true, aStartIsOnItsWay: true)
        == .nothingToDo,
      "a start that is on its way is not overtaken")
check(TunnelRestartByHand.decide(tunnelIsUp: false, aStartIsOnItsWay: true)
        == .nothingToDo,
      "a start that is on its way is not overtaken, whatever the tunnel does")

// ---------------------------------------------------------------- the double click
//
// The person clicks the item of the menu bar twice.
//
// The first click asks for the tunnel to go down and to come up again.  The
// second click comes before the start of the first one is on its way: the
// tunnel is still up, or it is down and nobody is starting it.  The decision
// of the second click is then one of the two decisions that are checked
// above - the tunnel goes down and comes up again, or it is started - and
// not the third one.
//
// So the two clicks are two stops and two waits.  The two waits are bound to
// the same value: nothing was asked for between them, so the value that was
// captured when the first stop was asked for is the value of the second stop
// as well.
//
// The gate that is asked before the tunnel is started - "something else came
// after this stop, so this restart stops" - is what keeps the second wait
// from starting the tunnel a second time.  It sees the token of the start of
// the first wait: a start that was asked for after the stop overtakes it.
//
// The token of a start is handed out when the start is asked of the system,
// and that is after the wait has asked the gate.  So there is a window in
// which the second wait is not overtaken yet.  What the source says is
// written down here as it is: in that window the second wait is not
// stopped, and the source does not say that a second start can never be
// asked for.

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
// This is the window of the present source, and it is written down as it
// is: the second wait is not stopped here.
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

// The other window of the double click: the tunnel is already down when the
// second click comes, and the start of the first one is not on its way yet.
// The second click starts the tunnel then, and that start hands out a token
// of its own - so the wait of the first click is overtaken by it.
let theTokensOfTheOtherWindow = TunnelStartTokens()
let theTokenOfTheTunnelThatWentDown = theTokensOfTheOtherWindow.handOutAToken()
let theStopOfTheFirstClickOfTheOtherWindow = TheStopThatWasAskedFor.ofNow(
    theTokensOfTheOtherWindow,
    theNumberOfTheTunnelThatIsUp: { 1 },
    theAttemptOfTheTunnelThatIsUp: { nil })
check(theStopOfTheFirstClickOfTheOtherWindow.theLastTokenHandedOut == theTokenOfTheTunnelThatWentDown,
      "the stop of the first click of the other window is bound to the token of the tunnel that went down")
let theTokenOfTheStartOfTheSecondClick = theTokensOfTheOtherWindow.handOutAToken()
check(!theTokensOfTheOtherWindow.runIfTheStopMayGoOn(theStopOfTheFirstClickOfTheOtherWindow,
                                                      theStopIsByHand: false,
                                                      theNumberOfTheTunnelThatIsUp: { 1 },
                                                      {}),
      "the wait of the first click of the other window is overtaken by the start of the second click")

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
      "the method of the restart does nothing when a start is on its way")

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
// overtaken.
check(theHelper.contains("TunnelRestartByHand.decide("),
      "the case of a stop that did not go out is asked about")

// That start is the start of a restart: it does not take away the mark of a
// stop by hand that came after the asking of the person.
check(theHelper.contains("self.startProxy(isARestart: true)"),
      "the start of the fallback does not overrule a stop by hand that came later")

// ---------------------------------------------------------------- the sources of the double click
//
// The decision of the second click is asked about the start that is on its
// way: that mark is what makes the second click a no-op.
check(theMethod.contains("aStartIsOnItsWay: tunnelStartPending"),
      "the decision of the restart asks about the start that is on its way")

// The mark of a start on its way is set by the watch of the start, and the
// watch begins when the start has been asked of the system.  The restart
// does not set it, so a second click in between is not stopped by it.
let theWatchOfTheStart = body(of: viewModelSource,
                               after: "private func watchTunnelStart(session: NETunnelProviderSession, token: Int) {")
check(!theWatchOfTheStart.isEmpty, "the watch of the start has a body")
check(theWatchOfTheStart.contains("tunnelStartPending = true"),
      "the mark of a start on its way is set by the watch of the start")
check(!theMethod.contains("tunnelStartPending = true"),
      "the restart does not set the mark of a start on its way itself")

// The mark is set in one place only.
let thePlacesWhereTheMarkIsSet = viewModelSource.components(separatedBy: "tunnelStartPending = true").count - 1
check(thePlacesWhereTheMarkIsSet == 1,
      "the mark of a start on its way is set in one place only")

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
// double click is not overtaken.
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
