// The books of the door.
//
// The door has two roads: the one that speaks tls, and the tunnel of a server.
// The book of the tunnel had a line, and the book of the road that speaks tls
// had none at all while that road was closed - and that is exactly the time
// when somebody would want to know what it was doing.
//
// This file says what the book of the road that speaks tls does:
//   - the questions that did not even ask it are counted, and they are in the
//     count that says when the line is said
//   - the line is said when the road is skipped, and not only when it is asked
//   - the waits of the ones that were answered and the waits of the ones that
//     were not are kept apart: they are two different things
//   - the road that comes back after a time of being closed is said at once
//
// Compiled as main.swift by run.sh.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("  FAIL \(name)") } else { print("  ok   \(name)") } }

// ------------------------------------------------- when a line is said

var due = GatewayLineDue()
t("the line is not due before anything happened", !due.isDue(count: 0))
t("the first line is always said", due.isDue(count: 1))
t("the count of the last line that was said is remembered", due.lastSaid == 1)
t("the line is not said again at once", !due.isDue(count: 2))
t("the line is not said before the multiple", !due.isDue(count: GatewayLineDue.sayEvery - 1))
t("the line is said when the count crosses the multiple", due.isDue(count: GatewayLineDue.sayEvery))
t("the line is not said inside the same part of the way", !due.isDue(count: GatewayLineDue.sayEvery + 1))
t("the line is said when the count goes past the multiple without standing on it",
  due.isDue(count: GatewayLineDue.sayEvery * 2 + 2))

// the number of the lines in a number of bands
var bands = GatewayLineDue()
var lines = 0
for count in 1...(GatewayLineDue.sayEvery * 3) { if bands.isDue(count: count) { lines += 1 } }
t("the line is said once in every band of \(GatewayLineDue.sayEvery) questions, and once before the first band",
  lines == 4)

// ------------------------------------------------- the book of the road

var book = GatewayDoorTLSBook()
t("a book that was not used says that no question came to the road", book.came == 0)
t("the line of an empty book says that no question went to the road",
  book.summary(closedSeconds: 0, sinceSeconds: 100).contains("0 question(s) went to the road that speaks tls"))
t("the line of an empty book says that no question was waited for",
  book.summary(closedSeconds: 0, sinceSeconds: 100).contains("no question yet"))

// the road was asked and it answered
book.noteAsked(seconds: 0.25, answered: true)
t("the questions that asked the road are counted", book.questions == 1)
t("the ones the road answered are counted", book.answered == 1)
t("the wait of the ones that were answered is kept in milliseconds", book.waitsAnswered == [250])
t("the wait of the ones that were not is a book of its own", book.waitsNoAnswer.isEmpty)

// the road was asked and it did not answer
book.noteAsked(seconds: 1.25, answered: false)
t("the ones the road did not answer are counted", book.noAnswer == 1)
t("the wait of the ones that were not answered is kept apart from the wait of the ones that were answered",
  book.waitsNoAnswer == [1250] && book.waitsAnswered == [250])

// the road was not asked: it was believed to be closed
book.noteSkipped()
t("the questions that did not even ask the road are counted", book.skipped == 1)
t("the questions that came to the road are the ones that asked it and the ones that did not",
  book.came == book.questions + book.skipped)
t("the line says that the questions that did not ask the road did not wait",
  book.summary(closedSeconds: 30, sinceSeconds: 60)
    .contains("did not ask because the road was believed closed and did not wait"))
t("the line says the wait of the ones that were answered and the wait of the ones that were not",
  book.summary(closedSeconds: 30, sinceSeconds: 60).contains("the wait of the ones that were answered")
    && book.summary(closedSeconds: 30, sinceSeconds: 60).contains("the wait of the ones that were not"))
t("the line says how long the road was believed closed",
  book.summary(closedSeconds: 30, sinceSeconds: 60)
    .contains("the road was believed closed for 30 of 60 seconds (50 %)"))

// the waits are kept, and only the last ones are
var many = GatewayDoorTLSBook()
for _ in 0...(GatewayDoorTLSBook.limit) { many.noteAsked(seconds: 0.01, answered: true) }
t("the book keeps the last \(GatewayDoorTLSBook.limit) waits and no more",
  many.waitsAnswered.count == GatewayDoorTLSBook.limit)

// ------------------------------------------------- the line is said when the road is skipped

var skipping = GatewayDoorTLSBook()
skipping.noteSkipped()
t("the line of the road is said the first time the road is skipped", skipping.isLineDue())
t("the line of the road is not said again at once", !skipping.isLineDue())
var said = 1
for _ in 1..<GatewayLineDue.sayEvery {
    skipping.noteSkipped()
    if skipping.isLineDue() { said += 1 }
}
t("the line of the road is said again when the count of the skipped questions crosses the multiple",
  said == 2)

// the road is asked again after a time of being closed
var back = GatewayDoorTLSBook()
back.noteSkipped()
t("the line of the road is said the first time the road is skipped", back.isLineDue())
back.noteSkipped()
t("the line of the road is not said for every skipped question", !back.isLineDue())
back.noteAsked(seconds: 0.1, answered: true)
t("the line of the road is said at once when the road comes back", back.isLineDue())
t("the line of the road is not said again at once after the road came back", !back.isLineDue())

// the road that is asked from the first question is said at once as well
var fresh = GatewayDoorTLSBook()
fresh.noteAsked(seconds: 0.1, answered: true)
t("the line of the road is said at once when the road is used the first time", fresh.isLineDue())
t("the line of the road is not said again at once", !fresh.isLineDue())

// ------------------------------------------------- what a book of waits says

t("a book of waits that is empty says that no question was waited for",
  GatewayDoorTLSBook.describe([]) == "no question yet")
t("a book of waits says the middle and the most",
  GatewayDoorTLSBook.describe([30, 10, 20]) == "3 question(s), 20 ms at the middle, 30 ms at the most")
t("a book of waits says how many questions it holds",
  GatewayDoorTLSBook.describe([10, 20]).contains("2 question(s)"))

print(fails == 0 ? "  all the checks of the books of the door passed" : "  \(fails) check(s) failed")
if fails > 0 { exit(1) }
