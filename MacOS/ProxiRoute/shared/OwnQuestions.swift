import Foundation

// The questions the app asks the proxy about itself.
//
// The app measures its own dns proxy by asking it a name that no resolver
// on earth answers: a name that is new every time, under a domain that is
// reserved for this and never resolves (RFC 6761).
//
// The proxy answers those questions - it has to, the app is measuring it
// with them - and every one of them was written in the log. Measured on this
// machine on the second of December 2026: forty two thousand five hundred and
// forty nine lines in twenty four hours, and almost every one of them the
// same sentence about a name that only the app knows the meaning of.
//
// So the shape of these names is written down in one place, and both sides
// use it: the app makes the names, and the proxy recognises them and keeps
// them out of its log.
//
// A name that only the app knows is not a name of the machine, and the log
// of the machine is not the place for it.
enum OwnQuestions {
    // The domain of the question about the road.
    //
    // It is under .test, which is reserved for this and never resolves, so
    // that the question cannot be anybody's.
    static let roadDomain = "proxiroute.test"
    // The domain of the question about the proxy itself.
    static let probeDomain = "probe.proxiroute"

    // The name of a question about the road.
    //
    // It is a new one every time: the resolver of the machine keeps the
    // answers it has, and a name that is asked again is answered from that
    // memory - the road is not asked at all, and the answer says nothing
    // about the road.
    static func roadName(epoch: Int, serial: Int) -> String {
        return "p\(epoch)-\(serial).\(roadDomain)"
    }

    // The name of a question about the proxy itself.
    //
    // The "?" is what makes it a thing that is not a name: the proxy
    // refuses a thing that is not a name at once, and the answer it makes
    // carries no record at all - and that refusal is the mark of the proxy
    // of this app (see DNSProxyProbe.isOurAnswer).
    static func probeName(epoch: Int, serial: Int) -> String {
        return "alive?\(epoch)-\(serial).\(probeDomain)"
    }

    // Is this name one of ours?
    //
    // The name is looked at as it comes: the proxy reads the name of a
    // question out of a packet, and a packet carries it in small letters.
    //
    // A name that only looks like ours is not ours. The label in front of
    // the domain has to be the label of ours, digit for digit: "p12-3" is
    // ours, "p12-3x" is not, and "x.p12-3.proxiroute.test" is a name of
    // somebody else that has ours at its end.
    //
    // nil is not a name at all, and not one of ours.
    static func isOurs(_ name: String?) -> Bool {
        guard let name else { return false }
        let lower = name.lowercased()
        if lower.hasSuffix(".\(probeDomain)") {
            return isProbeLabel(labelInFront(lower, of: ".\(probeDomain)"))
        }
        if lower.hasSuffix(".\(roadDomain)") {
            return isRoadLabel(labelInFront(lower, of: ".\(roadDomain)"))
        }
        return false
    }

    // Is this the answer of a question of ours?
    //
    // The name that is in the answer and the name that was asked are both
    // looked at: the name that was asked is ours whatever the answer says,
    // and the name that is in the answer is ours when the answer is the
    // answer of a question of ours.
    static func isOurs(answered: String?, asked: String?) -> Bool {
        return isOurs(answered) || isOurs(asked)
    }

    // The label in front of the domain of the name.
    //
    // The domain of a road name is two labels and the domain of a probe
    // name is two labels as well, so what is left in front of it is the
    // one label that says which question it is.
    private static func labelInFront(_ name: String, of suffix: String) -> String {
        return String(name.dropLast(suffix.count))
    }

    // The label of a road name: p<the seconds of the clock>-<the number of
    // the question>.
    private static func isRoadLabel(_ label: String) -> Bool {
        guard label.hasPrefix("p") else { return false }
        return isClockAndNumber(String(label.dropFirst()))
    }

    // The label of a probe name: alive?<the seconds of the clock>-<the
    // number of the question>.
    private static func isProbeLabel(_ label: String) -> Bool {
        guard label.hasPrefix("alive?") else { return false }
        return isClockAndNumber(String(label.dropFirst("alive?".count)))
    }

    // A number, a dash and a number.
    private static func isClockAndNumber(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        return isNumber(parts[0]) && isNumber(parts[1])
    }

    // A number in the letters of the alphabet of the numbers.
    //
    // The digits of other alphabets are numbers as well, and they are not
    // the digits of a clock.
    private static func isNumber(_ text: Substring) -> Bool {
        guard !text.isEmpty else { return false }
        for ch in text {
            guard ch.isASCII, ch.isNumber else { return false }
        }
        return true
    }
}
