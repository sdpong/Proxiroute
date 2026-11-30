import Foundation

// The room of the questions that are waiting for a worker.
//
// The helper of the gateway mode takes a connection and answers the question
// that comes on it. The questions are answered by eight workers, and the
// connections that are waiting for a worker are in this room.
//
// The room is bounded: the number of questions in it is never more than the
// number the helper says it is. A question that does not fit in it is refused
// with an answer - the client hears that the helper is busy, and the kernel
// does not have to refuse the connection for it.
//
// The kernel refused them before. It was measured on this machine on the
// first of December 2026 that a burst of two hundred questions lost twelve of
// them, all of them between the eighteenth and the twenty-sixth millisecond of
// the burst, and that the helper said that it was busy seventy three times in
// that same burst. The refusals were in the middle of the burst and not at its
// end: they were there while the helper was answering.
//
// The reason was the accept loop: it waited for a place in the room of the
// workers before it started the thread of the question, so it was not
// accepting while it waited, the room of the kernel filled up, and the
// connections that came when it was full were refused by the system.
//
// So the accept loop does not wait for anything: it puts the connection in
// this room and goes back to the kernel at once. The workers take the
// connections out of the room.
//
// The room is shared by the accept loop and by the workers, so it has a lock.
final class TheRoomOfTheWaitingQuestions {

    // The condition of the room: the workers wait on it, and the accept loop
    // wakes them up.
    private let condition = NSCondition()

    // The questions that are waiting, and the moment each of them was taken.
    private var questions: [(fd: Int32, takenAt: Date)] = []

    // How many questions may be in the room.
    private let limit: Int

    // Has the room been closed?
    private var closed = false

    init(limit: Int) {
        self.limit = limit
    }

    // A question goes into the room.
    //
    // It says whether it fit: a question that does not fit is refused, and
    // the client is told that the helper is busy.
    //
    // It never waits. The accept loop must not wait: a loop that waits is a
    // loop that is not accepting, and a kernel that is not accepting refuses
    // the connections that come after it.
    func put(_ fd: Int32, at takenAt: Date) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !closed else { return false }
        guard questions.count < limit else { return false }
        questions.append((fd, takenAt))
        condition.signal()
        return true
    }

    // A worker takes a question out of the room.
    //
    // It waits for one, and the wait has a deadline of its own: a worker that
    // waits for ever is a worker that can never be told to stop, and the
    // helper of the gateway mode is a program of root that runs for days.
    //
    // It says nothing when the room is closed and there is no question left.
    func take(deadline: TimeInterval) -> (fd: Int32, takenAt: Date)? {
        let limitOfTheWait = Date().addingTimeInterval(deadline)
        condition.lock()
        defer { condition.unlock() }
        while questions.isEmpty && !closed {
            if !condition.wait(until: limitOfTheWait) {
                // The wait is over and there is no question: the worker has
                // nothing to do and it says so.
                return nil
            }
        }
        guard !questions.isEmpty else { return nil }
        return questions.removeFirst()
    }

    // The room is closed: the workers stop waiting for a question.
    func close() {
        condition.lock()
        defer { condition.unlock() }
        closed = true
        condition.broadcast()
    }
}
