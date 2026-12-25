import Foundation

// The anchor of the rules of the gateway.
//
// The rules of the gateway used to go into the rules of the machine: the file
// of the machine was read, the rules of the gateway were written into it, and
// the whole thing was loaded with "pfctl -f". The filter then held the rules of
// the gateway - and nothing of them was written down anywhere the machine
// reads.
//
// macOS reads its own rules again whenever the network comes and goes, and
// then the rules of the gateway are gone: the filter holds the rules of the
// machine and the rules of the gateway is not among them. The helper puts them
// back, but there is a moment between the two in which the traffic of the
// clients is not taken in and goes straight to the router of the network. That
// moment is the whole of the trouble this anchor is here to end.
//
// An anchor is the way out of it. The rules of the gateway go into an anchor
// of their own, and the rules of the machine point at that anchor - so a
// reload of the rules of the machine brings the rules of the gateway back
// with it, and there is no moment in between.
//
// The point of the anchor is the one the machine put there itself: the file of
// the machine says that "com.apple/*" is a point where the rules of the
// translation of everybody who is named like that are in. That is what the
// point is for: a service of the machine that needs rules of its own puts
// them in an anchor of that name, and they are applied.
//
// What was measured on this machine on the seventeenth of November, with the
// counter that pf keeps for every rule:
//
//   - an anchor of our own name, with nothing in the rules of the machine
//     that points at it, holds the rules and is never applied: the counter of
//     its rules stayed at zero while the traffic of the machine was going
//     through it.
//
//   - an anchor under the name of the machine, "com.apple/proxiroute", is
//     applied, and it is applied after the machine has read its own rules
//     again: the counter of its rules grew from 28 to 25850 in a few seconds
//     of ordinary traffic.
//
// So the anchor of the gateway is "com.apple/proxiroute", and the file of the
// machine is not read, not written and not replaced - not even once.
//
// The times of udp are left to the machine in this way.
//
// The options of the filter - "set timeout udp.single 120" and the like - may
// only be given in a file that is loaded as the rules of the machine, and
// loading that file replaces the rules of the machine. So the times of udp
// are the machine's own times when the rules of the gateway are in an anchor,
// and the times of the machine are its own business: the times of udp in the
// filter of macOS are thirty seconds for a flow of one packet and a minute
// for a flow of more, and a client that says something every few seconds is
// well inside of them. The rule that keeps the traffic of the clients in is
// worth more than a longer time, and the longer time is only worth it when
// the rules of the machine can be replaced - which is what the other way
// round does.
enum GatewayAnchor {

    // Why something did not work.
    //
    // The reason is a word that can be shown to the person in front of the
    // window, so it is kept as a value and not as a number.
    struct Failure: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    // MARK: - the anchor

    // The name of the anchor of the rules of the gateway.
    //
    // The name is under the name of the machine, because that is where the
    // point of the machine is: the rules of the machine say that
    // "com.apple/*" is a point where the rules of the translation are in, and
    // a rule that is in an anchor of that name is applied.
    //
    // The name of the anchor is not ours alone: it is the name of the machine
    // with our own name under it. It is the way the other tools of this
    // machine do it as well - a firewall or a client that needs rules of the
    // translation puts them in an anchor under this name, and the machine
    // applies them without being asked.
    static let name = "com.apple/proxiroute"

    // The point of the machine that takes ours in.
    //
    // It is a wildcard: every anchor whose name begins with "com.apple/" is a
    // point where the rules of the translation are in.
    static let machinePoint = "com.apple/"

    // Where the rules of the gateway are written while they are in place.
    //
    // It is in the folder of the anchors of the machine, because that is where
    // the rules of everybody else are, and the folder is watched - so a change
    // of this file is seen and written down.
    //
    // The name of the file is not the name of the anchor: only the helper
    // reads this file, and the name of ours says who wrote it.
    static let rulesPath = "/etc/pf.anchors/com.sdpong.proxiroute"

    // MARK: - the point of the machine

    // Is the point of the machine there?
    //
    // The question is asked of the filter itself: the point is a rule of the
    // translation of the machine, and "pfctl -s nat" says it.
    static func isAttached() -> Bool {
        guard let result = ToolRunner.run("/sbin/pfctl", ["-s", "nat"]) else { return false }
        return isAttached(text: result.text)
    }

    // Is the point of the machine there, as the text of the filter says it?
    //
    // The point is a rule of the translation of the machine, and the rule
    // looks like this:
    //
    //     @0 nat-anchor "com.apple/*" all
    //     @0 rdr-anchor "com.apple/*" all
    //
    // Only the rules of the translation are in it: the rules of the filtering
    // are not, and a rule of the translation that is in the filtering part is
    // a rule the filter would refuse.
    static func isAttached(text: String) -> Bool {
        return text.contains("nat-anchor \"\(machinePoint)*\"")
            || text.contains("rdr-anchor \"\(machinePoint)*\"")
    }

    // MARK: - the rules of the anchor

    // The rules of the anchor, as the filter has them.
    //
    // They are read on their own, with the name of the anchor: the rules of
    // the anchor are not in the rules of the machine, and "pfctl -s all" does
    // not show them.
    static func rulesSnapshot() -> String {
        guard let result = ToolRunner.run("/sbin/pfctl", ["-a", name, "-s", "nat"]) else { return "" }
        return result.text
    }

    // Are the rules of the gateway in the text of the anchor?
    //
    // The text is what the filter says about the anchor, and the rule of the
    // gateway is the one that points at the address and the port of this
    // machine: "-> 192.168.254.205 port 18081".
    static func rulesInPlace(text: String, address: String, port: Int, addressV6: String? = nil) -> Bool {
        guard !address.isEmpty, port > 0 else { return false }
        if let addressV6, !addressV6.isEmpty {
            guard text.contains("-> \(addressV6) port \(port)") else { return false }
        }
        return text.contains("-> \(address) port \(port)")
    }

    // MARK: - writing and loading

    // Write the rules of the gateway into the file of the anchor.
    //
    // The file is written to a temporary place first and moved into place in
    // one step, so that a rule set that is half written is never loaded.
    static func write(_ rules: String) -> Result<String, Failure> {
        let temporary = rulesPath + ".new"
        do {
            try rules.write(toFile: temporary, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: rulesPath)
            try FileManager.default.moveItem(atPath: temporary, toPath: rulesPath)
        } catch {
            return .failure(Failure("The rules of the anchor could not be written: \(error.localizedDescription)"))
        }
        return .success(rulesPath)
    }

    // Put the rules of the anchor into the filter.
    //
    // The file is checked before it is loaded: pfctl reads the file without
    // touching the filter when it is given -n. A file that the filter would
    // refuse is caught here, and the machine is left alone.
    //
    // The rules go into the anchor and nowhere else: the rules of the machine
    // are not touched, and the rules of everybody else keep their own place.
    static func load() -> Result<String, Failure> {
        guard let check = ToolRunner.run("/sbin/pfctl", ["-n", "-a", name, "-f", rulesPath]) else {
            return .failure(Failure("The filter could not be asked whether it would take these rules."))
        }
        if check.wasRefused {
            return .failure(Failure("The filter would not take these rules: \(check.text)"))
        }

        guard let load = ToolRunner.run("/sbin/pfctl", ["-a", name, "-f", rulesPath]) else {
            return .failure(Failure("The filter could not be asked to take these rules."))
        }
        if load.wasRefused {
            return .failure(Failure("The filter refused these rules: \(load.text)"))
        }

        return .success("The rules of the gateway are in the anchor \(name).")
    }

    // Empty the anchor.
    //
    // The rules of the gateway go out of the filter, and the rules of the
    // machine are not touched on the way.
    static func flush() {
        _ = ToolRunner.run("/sbin/pfctl", ["-a", name, "-F", "all"])
    }
}
