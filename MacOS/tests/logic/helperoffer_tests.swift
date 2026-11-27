import Foundation

// The way to install the helper of the gateway mode.
//
// The helper is named after the gateway mode, and the running mode used to
// say whether it could be installed at all: the button that puts it in place
// was in the card of the gateway, and that card was only shown in the
// gateway mode. A machine that ran the tunnel had no way to get the helper.
//
// That matters because of the dns: the helper is the one program of root
// that can take the ipv6 resolver of the card away, and the questions of the
// machine that go to an ipv6 resolver are not taken into the tunnel - they
// go out of the machine in plain text, with the names in them. The round 97
// found the account of it: "a machine in the tunnel mode has no helper, so
// the fix of the dns has no hand of root to do it with".
//
// The decision is a rule of its own, and it is asked here with the running
// mode, the state of the helper and the state of the resolvers.
//
// What is checked here:
//   - the gateway mode with the helper there: nothing to install
//   - the gateway mode without the helper: the way is offered
//   - the tunnel mode without the helper: the way is offered too
//   - the tunnel mode with the helper: nothing to install
//   - the server mode without the helper: the way is offered
//   - a mode the app does not know yet: nothing is offered
//   - the resolver of the card is taken away: nothing is offered
//   - nobody has said what the card is given: the way is offered
//   - the mode does not decide whether the way is there
//   - the card of the helper is not behind the gate of the running mode
//   - the button that installs the helper is in the card of the helper
//   - the rule does not ask the app anything
//   - the window of the dns offers the way
//   - the words of the reason are in the table of the texts, in Chinese too

// The two reasons of the rule, named short: they are told apart in every
// check below, and the name of them is long.
typealias OfferWhy = HelperOffer.Why
typealias OfferBecause = HelperOffer.Because

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("helper offer tests:")

// ---------------------------------------------------------------- the gateway mode

// The gateway mode and the helper there: there is nothing to install, and
// the button would be a button that does nothing.
let gatewayWithHelper = HelperOffer.shouldOffer(runtimeMode: .gateway,
                                                helperIsInstalled: true,
                                                resolverState: .noHelper)
check(!gatewayWithHelper.isOffered,
      "the gateway mode with the helper there: nothing is offered")
check(gatewayWithHelper.because == OfferBecause.theHelperIsThere,
      "the reason is that the helper is on the machine")

// The gateway mode without the helper: the gateway does not work without it,
// and the way to put it in place is offered.
let gatewayWithoutHelper = HelperOffer.shouldOffer(runtimeMode: .gateway,
                                                   helperIsInstalled: false,
                                                   resolverState: .noHelper)
check(gatewayWithoutHelper.isOffered,
      "the gateway mode without the helper: the way to install it is offered")
check(gatewayWithoutHelper.why == OfferWhy.theGatewayNeedsIt,
      "the reason is that the gateway mode needs the helper")

// ---------------------------------------------------------------- the tunnel mode

// The tunnel mode without the helper: the way is offered as well. This is
// the case the round 97 found - the card of the gateway was the only place
// with the button in it, and the card of the gateway is not shown in the
// tunnel mode.
let tunnelWithoutHelper = HelperOffer.shouldOffer(runtimeMode: .local,
                                                   helperIsInstalled: false,
                                                   resolverState: .noHelper)
check(tunnelWithoutHelper.isOffered,
      "the tunnel mode without the helper: the way to install it is offered")
check(tunnelWithoutHelper.why == OfferWhy.theNamesGoOutInPlainText,
      "the reason is that the names of this Mac go out in plain text over ipv6")

// The tunnel mode with the helper: there is nothing to install.
let tunnelWithHelper = HelperOffer.shouldOffer(runtimeMode: .local,
                                                helperIsInstalled: true,
                                                resolverState: .noHelper)
check(!tunnelWithHelper.isOffered,
      "the tunnel mode with the helper there: nothing is offered")

// The server mode is a tunnel as well: the way is offered there too.
let serverWithoutHelper = HelperOffer.shouldOffer(runtimeMode: .server,
                                                  helperIsInstalled: false,
                                                  resolverState: .noHelper)
check(serverWithoutHelper.isOffered,
      "the server mode without the helper: the way to install it is offered")

// A mode the app does not know yet: nothing is offered, because the app does
// not ask for the password of an administrator on a guess.
let modeUnknown = HelperOffer.shouldOffer(runtimeMode: nil,
                                           helperIsInstalled: false,
                                           resolverState: .noHelper)
check(!modeUnknown.isOffered,
      "a mode that is not known yet: nothing is offered")
check(modeUnknown.because == OfferBecause.theModeIsNotKnown,
      "the reason is that the mode is not known")

// ---------------------------------------------------------------- the state of the resolvers

// The card is already as it should be: the helper took the ipv6 resolver
// away, and there is nothing to fix.
let takenAway = HelperOffer.shouldOffer(runtimeMode: .local,
                                         helperIsInstalled: false,
                                         resolverState: .takenAway)
check(!takenAway.isOffered,
      "the resolver of the card is taken away: nothing is offered")
check(takenAway.because == OfferBecause.theResolversAreTakenAway,
      "the reason is that the resolvers of the card are taken away")

// Nobody has said what the card is given: the way is offered, because the
// helper is the one that can say it and the one that can change it.
let unknownState = HelperOffer.shouldOffer(runtimeMode: .local,
                                            helperIsInstalled: false,
                                            resolverState: .unknown)
check(unknownState.isOffered,
      "the state of the resolvers is not known: the way is offered")
check(unknownState.why == OfferWhy.theStateIsNotKnown,
      "the reason is that nobody has said what the card is given")

// The card is given the resolvers it had, and the helper is not there: the
// names still go out in plain text over ipv6, so the way is offered.
let inPlace = HelperOffer.shouldOffer(runtimeMode: .local,
                                       helperIsInstalled: false,
                                       resolverState: .inPlace)
check(inPlace.isOffered,
      "the card is given the resolvers it had and the helper is not there: the way is offered")

// ---------------------------------------------------------------- the mode does not decide

// The mode does not decide whether the way is there: a machine that is not
// the gateway of its network is given the way to install the helper as well.
for mode in RuntimeMode.allCases {
    let verdict = HelperOffer.shouldOffer(runtimeMode: mode,
                                          helperIsInstalled: false,
                                          resolverState: .noHelper)
    check(verdict.isOffered,
          "the way to install the helper is offered in the mode \(mode.rawValue)")
}

// The helper is on the machine in every mode: there is nothing to install.
for mode in RuntimeMode.allCases {
    let verdict = HelperOffer.shouldOffer(runtimeMode: mode,
                                          helperIsInstalled: true,
                                          resolverState: .noHelper)
    check(!verdict.isOffered,
          "the helper is on the machine in the mode \(mode.rawValue): nothing is offered")
}

// ---------------------------------------------------------------- the words of the reason

// Every reason of the offer has words, and the two that are shown in the
// windows are not said in the same words: a machine that is the gateway of
// its network and a machine that runs the tunnel are told different things.
check(!HelperOffer.Why.theGatewayNeedsIt.words.isEmpty,
      "the reason of the gateway mode has words")
check(!HelperOffer.Why.theNamesGoOutInPlainText.words.isEmpty,
      "the reason of the tunnel mode has words")
check(HelperOffer.Why.theGatewayNeedsIt.words != HelperOffer.Why.theNamesGoOutInPlainText.words,
      "the two reasons are not said in the same words")

// ---------------------------------------------------------------- the shape of the app

// The sources are found through the place the test was run from.
let appDir: URL
if let app = ProcessInfo.processInfo.environment["PROXIRoute_APP"], !app.isEmpty {
    appDir = URL(fileURLWithPath: app)
} else if let tests = ProcessInfo.processInfo.environment["PROXIRoute_TESTS"] {
    appDir = URL(fileURLWithPath: tests)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/ProxiRoute")
} else {
    appDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/ProxiRoute")
}
func source(_ name: String) -> String {
    let path = appDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}

let settings = source("SettingsTabView.swift")
let dnsSettings = source("DNSSettingsView.swift")
let offer = source("HelperOffer.swift")

check(!settings.isEmpty && !dnsSettings.isEmpty && !offer.isEmpty,
      "the sources of the app are there to be looked at")

// The card of the helper is not behind the gate of the running mode.
//
// The gate is the line that shows the card of the gateway, and the card of
// the helper has to come before it: a card that is inside the gate is a
// card that a machine in the tunnel mode never sees, and that is the shape
// the round 97 found.
if let body = settings.range(of: "var body: some View {"),
   let gate = settings.range(of: "if viewModel.runtimeMode == .gateway {") {
    let beforeTheGate = settings[body.upperBound..<gate.lowerBound]
    check(beforeTheGate.contains("helperCard"),
          "the card of the helper is not behind the gate of the running mode")
} else {
    check(false,
          "the card of the helper is not behind the gate of the running mode")
}

// The button that installs the helper is in the card of the helper, and it
// is in the file once: two buttons would be two ways to do the same thing,
// and the card of the gateway would have one that says "in this card".
let installs = settings.components(separatedBy: "viewModel.gateway.installHelper()")
check(installs.count - 1 == 1,
      "the button that installs the helper is in the file of the settings once")
if let card = settings.range(of: "private var helperCard: some View {"),
   let end = settings.range(of: "// MARK: - the gateway") {
    let theCard = settings[card.lowerBound..<end.lowerBound]
    check(theCard.contains("viewModel.gateway.installHelper()"),
          "the button that installs the helper is in the card of the helper")
    check(!settings[end.lowerBound...].contains("viewModel.gateway.installHelper()"),
          "the card of the gateway does not have a second button that installs the helper")
} else {
    check(false,
          "the button that installs the helper is in the card of the helper")
    check(false,
          "the card of the gateway does not have a second button that installs the helper")
}

// The rule is a rule of its own: it is asked with three things and it does
// not ask the app anything.
check(offer.contains("static func shouldOffer(runtimeMode: RuntimeMode?,"),
      "the rule is asked with the mode, the helper and the resolvers")
check(!offer.contains("ProxiRouteViewModel") && !offer.contains("GatewayController"),
      "the rule does not ask the app anything")

// The window of the dns says the way out: the rule is asked there, and the
// button that puts the helper in place is with it.
check(dnsSettings.contains("HelperOffer.shouldOffer("),
      "the window of the dns asks the rule whether the way is offered")
check(dnsSettings.contains("viewModel.gateway.installHelper()"),
      "the window of the dns has the button that puts the helper in place")

// The words of the reasons are in the table of the texts, and they are in
// Chinese as well: a text without a translation stays English, and nobody
// notices.
//
// The words of a reason are said in the language of the app, and the key of
// a translation is the English text: so the key is the words themselves when
// the app is in English, and the key of the entry that says these words when
// it is in Chinese.
func keyOf(_ reason: HelperOffer.Why) -> String {
    let words = reason.words
    if L10n.translations[words] != nil { return words }
    return L10n.translations.first { $0.value == words }?.key ?? ""
}

let reasons: [(HelperOffer.Why, String)] = [
    (.theGatewayNeedsIt, "the reason of the gateway mode"),
    (.theNamesGoOutInPlainText, "the reason of the tunnel mode"),
    (.theStateIsNotKnown, "the reason of the state that is not known")
]
for (reason, name) in reasons {
    let key = keyOf(reason)
    check(!key.isEmpty,
          "the words of \(name) are in the table of the texts")
    let chinese = L10n.translations[key] ?? ""
    check(!chinese.isEmpty && chinese != key,
          "the words of \(name) are in Chinese as well")
}

// The button of the window of the dns has its words in the table as well.
check(L10n.translations["Install the Helper"] != nil,
      "the button that installs the helper has its words in the table")

print("helper offer tests: ok")
