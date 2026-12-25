import Foundation

// WP06: the search, the filters and the order of the live connections table.
//
// The table of the live connections is redrawn every second. The rules of
// what is shown are here, without a view, so that they can be checked on
// their own. The rows are small values: the view maps its flows to them and
// maps the answer back by the id of the row.
enum LiveConnectionFilter {

    // How long a connection has to be quiet to count as idle. The table
    // paints the idle time orange from this moment on.
    static let idleThreshold: TimeInterval = 30

    // The state of a connection: the two words the filter offers.
    enum State: String, CaseIterable, Equatable {
        case all
        case active
        case idle
    }

    // The column the table is ordered by.
    enum Sort: String, CaseIterable, Equatable {
        case defaultOrder
        case application
        case destination
        case proxy
        case sent
        case received
        case total
        case idle
        case connections
    }

    // One row of the table.
    struct Row: Equatable {
        let id: UInt64
        let process: String
        let destination: String
        let port: Int
        let proxy: String
        let protocolName: String
        let bytesUp: Int64
        let bytesDown: Int64
        let idle: TimeInterval
        let connections: Int

        var destinationText: String {
            return port > 0 ? "\(destination):\(port)" : destination
        }

        var isIdle: Bool {
            return idle >= LiveConnectionFilter.idleThreshold
        }

        var totalBytes: Int64 {
            return bytesUp + bytesDown
        }
    }

    // What the person asked for. An empty filter shows everything.
    struct Query: Equatable {
        var search: String = ""
        var application: String = ""
        var destination: String = ""
        var proxy: String = ""
        var state: State = .all
        var sort: Sort = .defaultOrder
        var ascending: Bool = false
    }

    // The rows that are shown, in the order they are shown.
    static func filter(_ rows: [Row], query: Query) -> [Row] {
        let search = query.search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let destination = query.destination.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = rows.filter { row in
            if !query.application.isEmpty, row.process != query.application { return false }
            if !query.proxy.isEmpty, row.proxy != query.proxy { return false }
            if !destination.isEmpty, !row.destinationText.lowercased().contains(destination) { return false }
            switch query.state {
            case .all:
                break
            case .active:
                if row.isIdle { return false }
            case .idle:
                if !row.isIdle { return false }
            }
            if !search.isEmpty {
                let words = [row.process,
                             row.destinationText,
                             row.proxy,
                             row.protocolName,
                             row.isIdle ? "idle" : "active"]
                    .joined(separator: " ")
                    .lowercased()
                if !words.contains(search) { return false }
            }
            return true
        }
        guard query.sort != .defaultOrder else { return filtered }
        return filtered.sorted { lhs, rhs in
            let order = compare(lhs, rhs, by: query.sort)
            if order != 0 { return query.ascending ? order < 0 : order > 0 }
            // Two rows that are the same on the column asked for keep a
            // place that is the same on every run.
            return lhs.id < rhs.id
        }
    }

    private static func compareText(_ lhs: String, _ rhs: String) -> Int {
        let left = lhs.lowercased()
        let right = rhs.lowercased()
        if left < right { return -1 }
        if left > right { return 1 }
        if lhs < rhs { return -1 }
        if lhs > rhs { return 1 }
        return 0
    }

    private static func compareNumber<T: Comparable>(_ lhs: T, _ rhs: T) -> Int {
        if lhs < rhs { return -1 }
        if lhs > rhs { return 1 }
        return 0
    }

    private static func compare(_ lhs: Row, _ rhs: Row, by sort: Sort) -> Int {
        switch sort {
        case .defaultOrder:
            return 0
        case .application:
            return compareText(lhs.process, rhs.process)
        case .destination:
            return compareText(lhs.destinationText, rhs.destinationText)
        case .proxy:
            return compareText(lhs.proxy, rhs.proxy)
        case .sent:
            return compareNumber(lhs.bytesUp, rhs.bytesUp)
        case .received:
            return compareNumber(lhs.bytesDown, rhs.bytesDown)
        case .total:
            return compareNumber(lhs.totalBytes, rhs.totalBytes)
        case .idle:
            return compareNumber(lhs.idle, rhs.idle)
        case .connections:
            return compareNumber(lhs.connections, rhs.connections)
        }
    }
}
