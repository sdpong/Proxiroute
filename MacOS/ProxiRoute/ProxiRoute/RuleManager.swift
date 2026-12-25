import Foundation
import NetworkExtension

struct RuleManager {

    static func clearRules(
        session: NETunnelProviderSession,
        from whereFrom: String = "the app",
        completion: @escaping (Bool, String) -> Void
    ) {
        clearRulesAnswering(session: session, from: whereFrom) { answer, message in
            completion(answer == .done, message)
        }
    }

    // The same, with the answer of the system and not only the fact of it.
    //
    // It matters here more than anywhere else: when the table was not
    // cleared, what is running is the old list with the new rules on top of
    // it, and only the start of the tunnel replaces the whole table.
    static func clearRulesAnswering(
        session: NETunnelProviderSession,
        from whereFrom: String = "the app",
        completion: @escaping (RuleSyncAnswer, String) -> Void
    ) {
        sendMessage(session: session, action: "clearRules", params: [:], from: whereFrom) { success, result in
            let answer = RuleSyncAnswer.of(success: success, result: result)
            let message = success
                ? L10n.f("Cleared %@ rule(s)", "\(result?["cleared"] as? Int ?? 0)")
                : (result?["message"] as? String ?? L10n.t("Unknown error"))
            completion(answer, message)
        }
    }
    
    // The diagnostic of one message to the extension.
    //
    // The three ways a message can fail look the same from the outside: the
    // caller gets (false, nil) in every one of them. So a person who changes
    // a rule and sees nothing happen cannot tell "the message was never sent"
    // from "the message was sent and no answer came" from "the answer came
    // and could not be read".
    //
    // The diagnostic says which one it was, and it carries a number that is
    // the same in the line of the app and in the line of the extension, so
    // the two can be put next to each other.
    struct Diagnostic {
        /// The number of this message. The same number is in the line of the
        /// extension, so the answer of the extension can be found.
        let requestID: String

        /// What the message was.
        let action: String

        /// Where it was sent from.
        let from: String

        /// The moment it was handed over to the system.
        let startedAt: UInt64

        /// How it ended.
        enum Outcome: String {
            /// The system answered and the answer said ok.
            case answered = "the extension answered ok"
            /// The system answered and the answer said something else.
            case refused = "the extension answered with a refusal"
            /// The message could not be handed over to the system.
            case notSent = "the message was not handed over to the system"
            /// The message was handed over and no answer came.
            case noAnswer = "the message was handed over and no answer came"
            /// The answer came but could not be read.
            case unreadable = "the answer came but could not be read"
            /// The answer did not come within the time that was given to it.
            ///
            /// This one is only written down. It never changes what the caller
            /// is told and it never makes the caller wait: the answer of the
            /// system is still the answer, whenever it comes.
            case tooLate = "the answer did not come in time"
        }

        /// The line that is written down.
        ///
        /// Only what is safe goes into it: the number, the action, the outcome
        /// and the counts. The text of the answer of the extension does not go
        /// into it: that text can hold the name of a program or of a proxy, and
        /// the log is read by anybody who has the machine.
        func theLine(_ outcome: Outcome, count: Int? = nil, skipped: Int? = nil,
                     theError: String? = nil, waitedMs: Int? = nil) -> String {
            var line = "rule sync \(requestID): \(action) from \(from): \(outcome.rawValue)"
            if let count { line += ", \(count) rule(s) applied" }
            if let skipped { line += ", \(skipped) rejected" }
            if let waitedMs { line += ", the answer waited \(waitedMs) ms" }
            if let theError { line += " [\(theError)]" }
            return line
        }
    }

    /// The numbers of the diagnostics, one for each message.
    private static let requestCounter = Counter()

    /// A counter that is safe to use from several threads.
    private final class Counter {
        private let lock = NSLock()
        private var value: UInt64 = 0
        func next() -> UInt64 {
            lock.lock(); defer { lock.unlock() }
            value += 1
            return value
        }
    }

    /// Makes the number of a diagnostic.
    static func makeDiagnostic(action: String, from: String) -> Diagnostic {
        return Diagnostic(requestID: "r\(requestCounter.next())",
                          action: action,
                          from: from,
                          startedAt: AppLog.MonotonicClock.now())
    }

    /// How long the answer of the system is given before it is said that it
    /// did not come in time.
    ///
    /// The answer that is late is still the answer, and it is still given to
    /// the caller when it comes. This time is only for the line in the log:
    /// a message whose answer never comes leaves a line that says so, instead
    /// of leaving nothing at all.
    private static let answerDeadlineMs = 5000

    /// Writes one line when the answer of the system does not come in time.
    ///
    /// It changes nothing: it does not call the completion, it does not try
    /// again, and it does not stop the message that is on its way.
    private static func noteThatTheAnswerIsLate(_ diag: Diagnostic) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(answerDeadlineMs)) {
            let waited = AppLog.MonotonicClock.milliseconds(since: diag.startedAt)
            AppLog.write(diag.theLine(.tooLate, waitedMs: waited), level: "WARN")
        }
    }

    private static func sendMessage(
        session: NETunnelProviderSession,
        action: String,
        params: [String: Any],
        from whereFrom: String = "the app",
        diagnostic: Diagnostic? = nil,
        completion: @escaping (Bool, [String: Any]?) -> Void
    ) {
        var message = params
        message["action"] = action
        // The number goes with the message, so the line of the extension can be
        // found by it. It is harmless for an extension that does not know it.
        let diag = diagnostic ?? makeDiagnostic(action: action, from: whereFrom)
        message["requestId"] = diag.requestID

        guard let data = try? JSONSerialization.data(withJSONObject: message) else {
            AppLog.write(diag.theLine(.unreadable,
                                     theError: "the message could not be turned into json"),
                         level: "ERROR")
            completion(false, nil)
            return
        }

        do {
            // The line that says the answer did not come in time is written
            // down while the message is on its way. It does not change what
            // the caller is told.
            noteThatTheAnswerIsLate(diag)
            try session.sendProviderMessage(data) { response in
                let answeredAt = AppLog.MonotonicClock.now()
                guard let responseData = response else {
                    AppLog.write(diag.theLine(.noAnswer,
                                             waitedMs: AppLog.MonotonicClock.milliseconds(
                                                from: diag.startedAt, to: answeredAt)),
                                 level: "ERROR")
                    completion(false, nil)
                    return
                }
                guard let result = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
                      let status = result["status"] as? String else {
                    AppLog.write(diag.theLine(.unreadable,
                                             waitedMs: AppLog.MonotonicClock.milliseconds(
                                                from: diag.startedAt, to: answeredAt)),
                                 level: "ERROR")
                    completion(false, nil)
                    return
                }

                let count = result["count"] as? Int
                let skipped = result["skipped"] as? Int
                if status == "ok" {
                    AppLog.write(diag.theLine(.answered, count: count, skipped: skipped,
                                             waitedMs: AppLog.MonotonicClock.milliseconds(
                                                from: diag.startedAt, to: answeredAt)),
                                 level: "INFO")
                } else {
                    // The text of the refusal is not written down: it can hold
                    // the name of a program or of a proxy, and the log is read
                    // by anybody who has the machine. What the extension said
                    // about which field was wrong is said by the extension
                    // itself, in its own line.
                    AppLog.write(diag.theLine(.refused, count: count, skipped: skipped,
                                             waitedMs: AppLog.MonotonicClock.milliseconds(
                                                from: diag.startedAt, to: answeredAt)),
                                 level: "ERROR")
                }
                completion(status == "ok", result)
            }
        } catch {
            // The message could not even be sent. The system checks this channel
            // against the app's signature, and a build that is not signed by a
            // developer is refused - so the answer will never come. The caller
            // must not wait for it: this is what stops the tunnel, and a tunnel
            // that cannot be stopped is worse than one that is not cleared.
            //
            // Only the domain and the code of the refusal are written down, and
            // not the text of it: the text of a refusal of the system can hold
            // the path of a file.
            AppLog.write(diag.theLine(.notSent,
                                     theError: AppLog.theDomainAndTheCode(of: error)),
                         level: "ERROR")
            completion(false, nil)
        }
    }

    static func resyncRules(
        session: NETunnelProviderSession,
        from whereFrom: String = "the app",
        gate: RuleSyncGate? = nil,
        completion: @escaping (RuleSyncOutcome) -> Void
    ) {
        applyRulesFromUserDefaults(session: session, from: whereFrom, gate: gate, completion: completion)
    }

    static func loadRulesFromUserDefaults(
        session: NETunnelProviderSession,
        gate: RuleSyncGate? = nil,
        completion: @escaping (RuleSyncOutcome) -> Void
    ) {
        applyRulesFromUserDefaults(session: session, gate: gate, completion: completion)
    }

    // the whole saved list goes to the extension in one message and replaces the
    // running list atomically, so there is no moment where rules are missing
    private static func applyRulesFromUserDefaults(
        session: NETunnelProviderSession,
        from whereFrom: String = "the app",
        gate: RuleSyncGate? = nil,
        completion: @escaping (RuleSyncOutcome) -> Void
    ) {
        let rules = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
        applyRules(session: session, rules: rules, from: whereFrom, gate: gate, completion: completion)
    }

    // replaces the extension's rule list with these rules (as saved by the app). also used
    // by the command line, which has its rules in memory instead of in the preferences
    static func applyRules(
        session: NETunnelProviderSession,
        rules: [[String: Any]],
        from whereFrom: String = "the app",
        gate: RuleSyncGate? = nil,
        completion: @escaping (RuleSyncOutcome) -> Void
    ) {
        applyRulesReporting(session: session, rules: rules, from: whereFrom, gate: gate, completion: completion)
    }

    // the stable id of a rule of the preferences.
    //
    // The id is what the hits of a rule are counted by (WP04b), so it has to
    // be the same after the rule is edited, reordered or sent to the
    // extension again. The new id wins; a rule written before the id existed
    // keeps its localId, and the aliases of the old Windows layout are read
    // as well. A rule with no id at all has an empty one.
    static func stableRuleID(of rule: [String: Any]) -> String {
        for key in ["id", "localId", "Id", "LocalId"] {
            if let value = rule[key] as? String, !value.isEmpty { return value }
        }
        return ""
    }

    // the rules in the shape the extension reads them. the same shape is written
    // into the shared container, so the two ways of delivering them cannot drift
    static func rulePayload(_ rules: [[String: Any]]) -> [[String: Any]] {
        return rules.map { rule in
            var payload: [String: Any] = [
                "ruleID": stableRuleID(of: rule),
                "processNames": rule["processNames"] as? String ?? "",
                "targetHosts": rule["targetHosts"] as? String ?? "",
                "targetPorts": rule["targetPorts"] as? String ?? "",
                "ruleProtocol": rule["protocol"] as? String ?? "BOTH",
                "ruleAction": rule["action"] as? String ?? "DIRECT",
                "enabled": rule["enabled"] as? Bool ?? true
            ]
            // WP08: the client conditions go with the rule so that the
            // identity of the list is the same on both sides.
            if let clientMatch = RuleClientMatchCodec.dictionary(RuleClientMatchCodec.match(from: rule["clientMatch"])) {
                payload["clientMatch"] = clientMatch
            }
            // WP13a: the outbound interface goes with the rule when one is
            // named. A rule without one writes the same payload as before,
            // so its identity does not move.
            if let outboundInterface = RuleInterface.name(rule["outboundInterface"] as? String) {
                payload["outboundInterface"] = outboundInterface
            }
            return payload
        }
    }

    // the same, but the extension's own answer comes back as well. The command line
    // needs it: "some rules were rejected" is not something a person can act on,
    // but "the field 'ruleProtocol' is missing" is.
    static func applyRulesReporting(
        session: NETunnelProviderSession,
        rules: [[String: Any]],
        from whereFrom: String = "the app",
        gate: RuleSyncGate? = nil,
        completion: @escaping (RuleSyncOutcome) -> Void
    ) {
        let payload = rulePayload(rules)
        // The identity of the list that has to be running.
        //
        // The extension says which list is in its table, and the two names
        // are compared. The number of the rules cannot be used for it: two
        // different lists can have the same number of rules, and the app
        // would think that its list is running while it is not.
        let identity = RuleListIdentity.identity(of: payload)
        let diag = makeDiagnostic(action: "setRules", from: whereFrom)
        let budget = RuleChunks.maxMessageBytes()

        // The order of the messages and the gate between them are said in the
        // file that has no dependency on the system, so that the race between
        // two changes can be checked on its own.
        //
        // A caller that has no gate (the command line, the rules that go with
        // the start of the tunnel) gets one that lets every message out.
        let everyMessage: RuleSyncGate = { body in body(); return true }
        let theGate = gate ?? everyMessage
        putTheRulesIntoTheExtension(
            payload: payload,
            identity: identity,
            gate: theGate,
            sendTheList: { done in
                sendTheListToTheExtension(session: session,
                                          payload: payload,
                                          requestID: diag.requestID,
                                          budget: budget,
                                          from: whereFrom,
                                          diagnostic: diag,
                                          gate: theGate,
                                          done: done)
            },
            askWhatIsRunning: { done in
                askWhatTheExtensionIsRunning(session: session, from: whereFrom, completion: done)
            },
            completion: { outcome in
                // What came of it is said out loud.
                //
                // The words are about the table of the extension and not
                // about the message of the app: a message that did not go
                // through says nothing about what is running.
                AppLog.write("rule sync \(diag.requestID): \(outcome.theWords)", level: outcome.theLevel)
                DispatchQueue.main.async { completion(outcome) }
            }
        )
    }

    // Sends the list to the extension: in one message when it fits in one,
    // and in pieces when it does not.
    //
    // The channel does not take a message of any size: a list of rules that
    // is big enough does not arrive at all, and the app is told that the
    // rules did not go in while they are, in fact, running. The message that
    // did not arrive takes the channel with it: the small messages that come
    // after it do not arrive either.
    private static func sendTheListToTheExtension(
        session: NETunnelProviderSession,
        payload: [[String: Any]],
        requestID: String,
        budget: Int,
        from whereFrom: String,
        diagnostic: Diagnostic,
        gate: @escaping RuleSyncGate,
        done: @escaping (RuleSyncAnswer, [String: Any]?) -> Void
    ) {
        let oneMessage = RuleChunks.wholeListBytes(rules: payload, requestID: requestID)
        if oneMessage <= budget {
            // One message: the way every extension knows.
            sendMessage(session: session, action: "setRules", params: ["rules": payload],
                        from: whereFrom, diagnostic: diagnostic) { success, result in
                done(RuleSyncAnswer.of(success: success, result: result), result)
            }
            return
        }
        let pieces = RuleChunks.pieces(of: payload, requestID: requestID, maxMessageBytes: budget)
        AppLog.write("rule sync \(requestID): the list is \(oneMessage) bytes and does not fit in one message (the limit is \(budget)), it goes in \(pieces.count) piece(s)",
                     level: "INFO")
        sendThePieces(session: session, pieces: pieces, from: whereFrom,
                      diagnostic: diagnostic, gate: gate) { answer, result in
            done(answer, result)
        }
    }

    // Sends the pieces one after the other.
    //
    // The order is said in the file that has no dependency on the system, so
    // that it can be checked on its own: the answer of each piece is waited
    // for before the next one goes out, and the gate is asked before each
    // one.
    private static func sendThePieces(
        session: NETunnelProviderSession,
        pieces: [RuleChunks.Piece],
        from whereFrom: String,
        diagnostic: Diagnostic,
        gate: @escaping RuleSyncGate,
        done: @escaping (RuleSyncAnswer, [String: Any]?) -> Void
    ) {
        sendThePiecesInOrder(pieces: pieces, gate: gate, send: { piece, answer in
            sendMessage(session: session, action: "setRulesPart",
                        params: ["rules": piece.rules, "index": piece.index, "total": pieces.count],
                        from: whereFrom, diagnostic: diagnostic) { success, result in
                if !success, let result = result, result["status"] as? String == "error" {
                    // The piece was refused. The reason is worth a line of its
                    // own: it says what the extension did not take.
                    AppLog.write("rule sync \(diagnostic.requestID): the piece number \(piece.index + 1) of \(pieces.count) was refused: \(result["message"] as? String ?? L10n.t("Unknown error"))",
                                 level: "ERROR")
                }
                answer(RuleSyncAnswer.of(success: success, result: result), result)
            }
        }, completion: { answer, result in
            done(answer, result)
        })
    }

    // What the extension says about the table that is running.
    //
    // The app asks this when the message did not go through. The app is the
    // one that sent the message, and a message that did not go through
    // leaves the app without a word about the table. The extension is the
    // one that has the table, and it is the one that says what is in it.
    static func askWhatTheExtensionIsRunning(
        session: NETunnelProviderSession,
        from whereFrom: String = "the app",
        completion: @escaping (RuleTableReport?) -> Void
    ) {
        sendMessage(session: session, action: "getRulesState", params: [:], from: whereFrom) { success, result in
            guard success, let result = result,
                  let identity = result["identity"] as? String,
                  let count = result["count"] as? Int else {
                completion(nil)
                return
            }
            completion(RuleTableReport(identity: identity,
                                       count: count,
                                       source: result["source"] as? String ?? "?"))
        }
    }
}
