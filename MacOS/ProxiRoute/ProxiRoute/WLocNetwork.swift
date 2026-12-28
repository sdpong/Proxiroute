import Foundation

// Which IPv4 address of this Mac the WLOC portal binds to.
//
// The portal is only useful to the phone on the same LAN, and it must not be
// bound to the tunnel address of ProxiRoute itself (utun, 198.18.0.1) or to a
// link-local or loopback address. The interface the gateway mode uses is
// preferred, then en0, then any private LAN address.
enum WLocNetwork {

    static func isEligible(_ entry: LocalAddresses.Entry) -> Bool {
        let name = entry.name.lowercased()
        let excluded = [
            "lo", "utun", "awdl", "llw", "bridge", "ap", "anpi",
            "vmenet", "feth", "gif", "stf", "p2p", "pktap"
        ]
        if excluded.contains(where: { name == $0 || name.hasPrefix($0) }) {
            return false
        }
        let parts = entry.address.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, let first = UInt8(String(parts[0])) else { return false }
        guard parts.allSatisfy({ UInt8(String($0)) != nil }) else { return false }
        guard first != 0, first != 127, first < 224 else { return false }
        if entry.address.hasPrefix("169.254.") { return false }
        if entry.address.hasPrefix("198.18.") || entry.address.hasPrefix("198.19.") {
            return false
        }
        return true
    }

    static func chooseLANAddress(entries: [LocalAddresses.Entry],
                                 preferredInterface: String? = nil) -> String? {
        let preferred = preferredInterface?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var best: String? = nil
        var bestScore = -1
        for entry in entries where isEligible(entry) {
            var score = 0
            if !preferred.isEmpty, entry.name == preferred { score += 1000 }
            if entry.name == "en0" { score += 500 }
            if isPrivateIPv4(entry.address) { score += 100 }
            if score > bestScore {
                bestScore = score
                best = entry.address
            }
        }
        return best
    }

    private static func isPrivateIPv4(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { UInt8(String($0)) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 172, (16...31).contains(parts[1]) { return true }
        if parts[0] == 192, parts[1] == 168 { return true }
        return false
    }
}
