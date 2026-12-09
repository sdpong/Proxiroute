import Foundation

// Putting a list of rules into the extension.
//
// The list goes out in one message when it fits in one, and in pieces when
// it does not. The pieces are put together by the extension, and the table is
// swapped in one step when the last one arrives: the table is never empty,
// and never half a list.
//
// The table is never cleared to make room for a list.
//
// The old way was to clear the table and to put the rules in one by one, and
// it had two traps in it. The clear empties the table, and the traffic that
// arrives while the table is empty matches nothing and goes straight out.
// And a list that is put in one by one is a half-built list for as long as
// it takes, and the traffic that arrives in that time is matched against
// half of the list.
//
// When the message does not go through, the tunnel is restarted instead: the
// list goes in with the start of the tunnel, and that path does not use the
// message channel at all.
//
// The change that is running is the last one. An older change must not touch
// the table of the extension: the list that has to be running is the last
// one, and an older list would put itself on top of it.
//
// The gate is asked before the message goes out, and the check and the
// sending are one thing, under one lock: a change that begins in between
// must not let an older message go out.
//
// The sending is left to the caller, so that the order of the answers can be
// made up in a test: the case that matters is an answer that comes late,
// after the rules of the next change have gone in.

/// Puts a list of rules into the extension, and says what came of it.
///
/// - Parameters:
///   - payload: the list that has to be running, in the shape the extension
///     reads it.
///   - identity: the identity of that list, so that the answer of the
///     extension can be compared with it.
///   - gate: says whether this change is still the one that has to be
///     running, and says it while the message goes out.
///   - sendTheList: sends the list, in one message or in pieces.
///   - askWhatIsRunning: asks the extension what is in its table. It is
///     asked when the message did not go through: the app's own word about
///     the table is not a word at all, and the extension is the one that has
///     the table.
///   - completion: says what came of it.
func putTheRulesIntoTheExtension(
    payload: [[String: Any]],
    identity: String,
    gate: @escaping RuleSyncGate,
    sendTheList: @escaping (_ done: @escaping (RuleSyncAnswer, [String: Any]?) -> Void) -> Void,
    askWhatIsRunning: @escaping (_ done: @escaping (RuleTableReport?) -> Void) -> Void,
    completion: @escaping (RuleSyncOutcome) -> Void
) {
    let asked = payload.count

    // An older change must not touch the table of the extension. The check
    // and the sending are one thing, so that a change that begins in between
    // cannot let this message go out.
    let theListWentOut = gate {
        sendTheList { answer, result in
            // The answer may come after a newer change has taken over. The
            // gate is asked once more, and the list is said to be left behind
            // when it says no: an older change must not say anything about
            // the tunnel of the change that is running, and it must not ask
            // for a restart of its own.
            var thisIsStillTheChangeThatIsRunning = false
            _ = gate { thisIsStillTheChangeThatIsRunning = true }
            guard thisIsStillTheChangeThatIsRunning else {
                completion(.theRulesWereLeftBehind)
                return
            }
            switch answer {
            case .leftBehind:
                // A newer change took over while the list was on its way.
                // The newer change decides what happens with the tunnel.
                completion(.theRulesWereLeftBehind)
            case .refused:
                // The extension read the message and said no. The rules are
                // not in it, and a restart would have them refused again.
                completion(.of(answer: answer,
                               result: result,
                               identityAsked: identity,
                               asked: asked,
                               report: nil))
            case .done:
                // The extension answered, and it says which list is in its
                // table. That is the end of it.
                if result?["identity"] as? String != nil {
                    completion(.of(answer: answer,
                                   result: result,
                                   identityAsked: identity,
                                   asked: asked,
                                   report: nil))
                    return
                }
                // It did not say. It is asked: the number of the rules cannot
                // say which list is in the table.
                askWhatIsRunning { report in
                    completion(.of(answer: answer,
                                   result: result,
                                   identityAsked: identity,
                                   asked: asked,
                                   report: report))
                }
            case .noAnswer:
                // The message did not go through. That says nothing about the
                // table, and the extension is asked what is in it.
                askWhatIsRunning { report in
                    completion(.of(answer: answer,
                                   result: result,
                                   identityAsked: identity,
                                   asked: asked,
                                   report: report))
                }
            }
        }
    }
    if !theListWentOut {
        completion(.theRulesWereLeftBehind)
    }
}

/// Sends the pieces of a list one after the other.
///
/// The answer of each piece is waited for before the next one goes out, and
/// the gate is asked before each one: a newer change that takes over in the
/// middle of a list must not have the rest of the old list put on top of it.
///
/// Only one piece is on its way at a time. That is what keeps two lists from
/// being on their way at the same time: the extension puts the pieces of one
/// list together, and a piece of another list must not end up in it.
///
/// The last piece is the one that puts the list in: the extension swaps the
/// table in one step when it arrives, so the table is never empty.
///
/// - Parameters:
///   - pieces: the pieces of the list, in order.
///   - gate: says whether this change is still the one that has to be
///     running, and says it while the piece goes out.
///   - send: sends one piece.
///   - completion: says what came of it.
func sendThePiecesInOrder(
    pieces: [RuleChunks.Piece],
    gate: @escaping RuleSyncGate,
    send: @escaping (_ piece: RuleChunks.Piece,
                     _ done: @escaping (RuleSyncAnswer, [String: Any]?) -> Void) -> Void,
    completion: @escaping (RuleSyncAnswer, [String: Any]?) -> Void
) {
    guard !pieces.isEmpty else {
        completion(.noAnswer, nil)
        return
    }
    func sendPiece(_ index: Int) {
        let piece = pieces[index]
        // The check and the sending are one thing: the piece goes out only
        // when this change is still the one that has to be running.
        let wentOut = gate {
            send(piece) { answer, result in
                guard answer == .done else {
                    // The piece did not go in. The list is not going in, and
                    // the app has to know that instead of waiting for the
                    // pieces that will not come.
                    completion(.noAnswer, nil)
                    return
                }
                if index + 1 < pieces.count {
                    sendPiece(index + 1)
                    return
                }
                // The last piece: the answer carries the identity of the list
                // that is in the table now.
                completion(answer, result)
            }
        }
        if !wentOut {
            // A newer change took over: this list is left behind.
            completion(.leftBehind, nil)
        }
    }
    sendPiece(0)
}
