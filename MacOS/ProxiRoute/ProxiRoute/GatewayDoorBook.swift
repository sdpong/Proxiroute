import Foundation

// When a line of the book of the door is said.
//
// It is a value and not a program: it can be looked at and tried without a
// door and without a root.
//
// The questions come in at the same time and the counter goes past the
// multiples without standing on them: the count is nine, three questions come
// in, and the count is twelve. A line that is said only when the count is
// exactly ten is never said at all, and that is what happened with the lines
// of ten and of twenty and of thirty of the tunnel.
//
// So the line is said when the count **crosses** a multiple: the last count
// that was said is remembered, and the line is said when the count is in a
// part of the way that the last one was not in.
//
// Both books of the door use this one, so that the two roads are told about
// in the same way. Two roads and two ways of counting would be two truths in
// two spellings, and that is worse than a dead name.
struct GatewayLineDue {
    // how many questions go by before the line is said again
    static let sayEvery = 10

    // the count of the last line that was said
    private(set) var lastSaid = 0

    // Is the line due at this count?
    //
    // The first line is always said: the first time a road is used, the
    // person who watches the machine wants to see it at once.
    //
    // The same count asked twice says the line once: a book that is asked
    // about a count it has already answered must not say the line again, or
    // the line would be said twice for one question. It happened here: the
    // rule was "the count is one, so the line is said", and a count of one
    // that was asked twice said it twice.
    mutating func isDue(count: Int) -> Bool {
        guard count > 0 else { return false }
        let band = count / GatewayLineDue.sayEvery
        let lastBand = lastSaid / GatewayLineDue.sayEvery
        guard lastSaid == 0 || band > lastBand else { return false }
        lastSaid = count
        return true
    }
}

// The book of the road that speaks tls.
//
// It is a value and not a program: the whole thing can be looked at and
// tried without a door and without a root.
//
// The road is asked when it works, and it is not asked at all when it is
// believed to be closed - the questions go by and none of them is put on the
// road. There was no line for that time: the book of this road was silent
// exactly when it mattered most, and the time when the road was closed and
// every question of the terminals went the other way was the time when
// somebody would want to know what the road was doing.
//
// The waits are kept in two books and not in one, because they are two
// different things: the wait of a question that was answered, and the wait of
// a question that was not. The first one is what the road costs when it
// works, and the second one is what it costs when it does not.
struct GatewayDoorTLSBook {
    // how many of the last waits are kept
    static let limit = 200

    // the questions that asked the road
    private(set) var questions = 0
    // the ones the road answered
    private(set) var answered = 0
    // the ones the road did not answer
    private(set) var noAnswer = 0
    // the ones that did not even ask: the road was believed to be closed
    private(set) var skipped = 0
    // how long the wait of the ones that were answered took
    private(set) var waitsAnswered: [Double] = []
    // how long the wait of the ones that were not answered took
    private(set) var waitsNoAnswer: [Double] = []
    // how many questions were skipped since the road was asked the last time
    private var skippedSinceAsk = 0
    // when the line is due
    private var due = GatewayLineDue()
    // the road was asked again after a time of being closed
    private var cameBack = false

    // The road was asked, and it answered or it did not.
    //
    // The road that comes back is remembered: it is asked after a time of
    // being believed closed, and that is worth a line of its own. The person
    // who watches the machine wants to see the moment the road opens again and
    // not the tenth question after it.
    mutating func noteAsked(seconds: TimeInterval, answered: Bool) {
        questions += 1
        if answered {
            self.answered += 1
            waitsAnswered.append(seconds * 1000)
            if waitsAnswered.count > GatewayDoorTLSBook.limit { waitsAnswered.removeFirst() }
        } else {
            noAnswer += 1
            waitsNoAnswer.append(seconds * 1000)
            if waitsNoAnswer.count > GatewayDoorTLSBook.limit { waitsNoAnswer.removeFirst() }
        }
        cameBack = skippedSinceAsk > 0
        skippedSinceAsk = 0
    }

    // The road was not asked: it was believed to be closed.
    //
    // The question did not wait for it at all, and that is the point of the
    // book: the questions that go the other way do not pay for this road.
    mutating func noteSkipped() {
        skipped += 1
        skippedSinceAsk += 1
    }

    // Is the line of the road due now?
    //
    // The count is the number of the questions that came to the road, the ones
    // that asked it and the ones that did not: the line is said every ten of
    // them, and the first one, and the first time the road is asked again
    // after a time of being closed.
    //
    // The questions that did not ask the road are counted in it, and that is
    // the part that was missing: the line of this road was said only when
    // the road was asked, and the questions that went the other way said
    // nothing about it at all.
    mutating func isLineDue() -> Bool {
        let band = due.isDue(count: came)
        if cameBack {
            cameBack = false
            return true
        }
        return band
    }

    // The questions that came to the road.
    //
    // Both of them came: the ones that asked it, and the ones that did not
    // ask it because it was believed to be closed. The second kind is the one
    // that was missing from the book.
    var came: Int { questions + skipped }

    // The line of the road.
    //
    // The times that are in it are the times of the machine: the time the road
    // was believed closed, and the time since the book began.
    func summary(closedSeconds: TimeInterval, sinceSeconds: TimeInterval) -> String {
        let share = sinceSeconds > 0 ? Int(closedSeconds * 100 / sinceSeconds) : 0
        return "DNS door tls: \(questions) question(s) went to the road that speaks tls, "
            + "\(answered) were answered"
            + ", the wait of the ones that were answered: " + GatewayDoorTLSBook.describe(waitsAnswered)
            + ", the wait of the ones that were not: " + GatewayDoorTLSBook.describe(waitsNoAnswer)
            + ", \(noAnswer) question(s) got no answer"
            + ", \(skipped) question(s) did not ask because the road was believed closed and did not wait"
            + ", \(came) question(s) came to the road"
            + ", the road was believed closed for \(Int(closedSeconds)) of \(Int(sinceSeconds)) seconds (\(share) %)"
    }

    // What a book of waits says.
    //
    // The middle is the one that is said about a time, and the most is the one
    // that is said about the worst question. The two are kept and not the
    // least: a question that was quick says nothing about the road.
    static func describe(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "no question yet" }
        let sorted = values.sorted()
        return "\(values.count) question(s), \(Int(sorted[sorted.count / 2])) ms at the middle, "
            + "\(Int(sorted.last ?? 0)) ms at the most"
    }
}
