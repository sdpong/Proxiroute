import Foundation

// The places where the connections may be opened.
//
// The account is the round 117 (report 30.99.40.1): the road that speaks tls
// opens a connection for every question that finds no connection that was
// kept open, and every new connection makes the network framework walk its
// path again, and the walk goes over every connection the process has open.
// The state that says "the connection is open" comes on that same lane, so it
// waits for the walk to be done: the connection says that it is open long
// after it is.
//
// The rules that are checked here:
//   - the number of places comes from a file, and a file that is not there
//     means that there is no limit
//   - a number that is not a number of places means that there is no limit
//   - the question waits for a place before the connection is made, and the
//     wait is inside the opening of the question
//   - a question that finds no place in the time it had is not asked of
//     anybody, and it is counted
//   - a check of the road does not wait for a place: a check that does not
//     get one would say that the road is closed, which is another thing

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("the places of the openings:")

// ------------------------------------------------------------- the number of places

check(DNSOverTLSPlaces.limit(in: nil) == DNSOverTLSPlaces.noLimit,
      "a file that is not there means that there is no limit")
check(DNSOverTLSPlaces.limit(in: "4") == 4,
      "a file that says four means four places")
check(DNSOverTLSPlaces.limit(in: "  4  \n") == 4,
      "a file that says four with spaces around it means four places")
check(DNSOverTLSPlaces.limit(in: "0") == 0,
      "a file that says zero means no place at all")
check(DNSOverTLSPlaces.limit(in: "") == DNSOverTLSPlaces.noLimit,
      "a file that says nothing means that there is no limit")
check(DNSOverTLSPlaces.limit(in: "four") == DNSOverTLSPlaces.noLimit,
      "a file that says something that is not a number means that there is no limit")
check(DNSOverTLSPlaces.limit(in: "-1") == DNSOverTLSPlaces.noLimit,
      "a negative number of places means that there is no limit")
check(DNSOverTLSPlaces.limit(in: "2.5") == DNSOverTLSPlaces.noLimit,
      "a number of places that is not whole means that there is no limit")

// --------------------------------------------------------------- the source of the road

let sharedDir: URL
if let tests = ProcessInfo.processInfo.environment["PROXIRoute_TESTS"] {
    sharedDir = URL(fileURLWithPath: tests)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/shared")
} else {
    sharedDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ProxiRoute/shared")
}
func source(_ name: String) -> String {
    let path = sharedDir.appendingPathComponent(name)
    return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
}
let road = source("DNSOverTLS.swift")
check(!road.isEmpty, "the source of the road is there")

// the place is taken before the connection is made: the wait for a place has
// to be before the connection, or the connection is already open and the wait
// is somewhere it cannot be seen
if let ask = road.range(of: "private static func askOnNew") {
    let body = road[ask.upperBound...]
    let take = body.range(of: "places.take(until:")
    let make = body.range(of: "let connection = NWConnection(")
    if let take = take, let make = make {
        check(take.lowerBound < make.lowerBound,
              "the question waits for a place before the connection is made")
    } else {
        check(false, "the question waits for a place before the connection is made")
    }
} else {
    check(false, "the question waits for a place before the connection is made")
}

// the wait is inside the opening: the opening is measured from mark0, and the
// wait for a place happens after mark0 and before the connection is made
check(road.contains("DNSCosts.shared.notePlaceWait(Date().timeIntervalSince(markPlace))"),
      "the wait for a place is counted")
check(road.contains("opened.mark(now.timeIntervalSince(mark0), on: now)"),
      "the opening is measured from the moment the question began")
check(road.contains("DNSCosts.shared.noteNowhereToOpen()"),
      "a question that found no place is counted")

// the place is taken on the way that opens the connection, and a check of the
// road does not take one: a check that does not get a place would say that
// the road is closed, which is another thing
check(road.contains("""
        if !isProbe {
            guard places.take(until: Date().addingTimeInterval(timeout)) else {
"""),
      "the question takes a place on the way that opens the connection")
check(road.contains("defer { if !isProbe { places.giveBack() } }"),
      "the place is given back when the question is done with the connection")

// the time that is left for the connection is what is left of the budget of
// the question after the wait: the wait must not be paid twice
check(road.contains("let left = isProbe ? timeout : max(0.05, timeout - Date().timeIntervalSince(markPlace))"),
      "the connection gets what is left of the budget of the question")

// the places and the opening of the connection on its own are told apart
check(road.contains("func placesSummary() -> String"),
      "the places say what they cost")
check(road.contains("the opening of the connection on its own"),
      "the opening of the connection on its own is told apart from the wait for a place")

print("the places of the openings: ok")
