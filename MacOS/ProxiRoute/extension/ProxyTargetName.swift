import Foundation
import Network

// The name that a proxy server is told about a destination.
//
// The transparent proxy sees an address, not a name: the system resolved the
// name before the application got its socket. A proxy server that is given an
// address cannot route by name.
//
// A proxy like Clash matches its own rules on the name it is given. A rule
// that says "DOMAIN-SUFFIX,binance.com" never sees a bare address, so the
// traffic falls through to the default group of the proxy: a different
// country than the rest of the traffic, a site that only gives out money but
// refuses to trade, and a sign-in that fails with an error that says nothing
// about the reason.
//
// So the name is sent whenever it is known, and three things say whether it
// is the name that is sent:
//
//   1. the rule that took the traffic. A rule that says "*.binance.com" is
//      about that name, and the proxy that carries the traffic is told it.
//      A rule that took the traffic by its program says nothing about a name,
//      and then the map of the names is asked.
//   2. the DNS policy. It says who resolves the name. In remote mode and
//      under leak protection the proxy server resolves it, and the answer of
//      this machine is not used at all - so how old that answer is does not
//      matter. In local mode the proxy server must not resolve names, and
//      the address is sent.
//   3. the setting of the proxy, when the policy leaves the question to it.
//
// The age of an answer only matters in the third case. There the name is sent
// while the answer is fresh, as it was before: an old answer may name a place
// the address does not serve any more.
//
// Before, the age of the answer decided on its own. The rules were matched on
// the names of the map whatever their age, and the proxy was given the
// address alone as soon as the answer was five minutes old. The two were out
// of step: the traffic still went to the proxy the rule named, and the proxy
// could no longer tell which site it was carrying.
enum ProxyTargetName {

    // how long an answer stays good enough to name a destination, when the
    // policy leaves the question to the setting of the proxy
    static let maxAge: TimeInterval = 300

    // The name to send about a destination, nil when the address is sent.
    //
    //   destination     the address the flow goes to
    //   matchedByRule   the name a rule matched, when a name made it match
    //   newest          the newest name the map knows for the address, with
    //                   the age of the answer that mentioned it
    //   policy          the DNS policy of this machine
    //   sendDomain      the setting of the proxy: true when the proxy server
    //                   is to resolve the name itself
    static func decide(destination: String,
                       matchedByRule: String? = nil,
                       newest: (name: String, age: TimeInterval)? = nil,
                       policy: DNSPolicy,
                       sendDomain: Bool) -> String? {
        // the destination is a name already: it goes as it is
        guard IPv4Address(destination) != nil || IPv6Address(destination) != nil else { return nil }

        // The name that is considered, and the age of the answer behind it.
        //
        // The name a rule matched has no age: the rule is the statement of the
        // person that this traffic is about that name, and it is the name the
        // traffic is sent to the proxy under.
        var name = matchedByRule
        var age: TimeInterval? = nil
        if name == nil, let newest = newest {
            name = newest.name
            age = newest.age
        }
        guard let candidate = name else { return nil }

        // a name comes out of a dns packet: only a plain one may go to a proxy
        guard DNSMapStore.isSafeHostname(candidate) else { return nil }

        // the policy has the last word
        switch policy.addressing(for: candidate) {
        case .some(.hostname):
            // the proxy server resolves the name. the answer of this machine
            // is not used, so how old it is does not matter.
            return candidate
        case .some(.address):
            // the proxy server must not resolve names
            return nil
        case .none:
            // the setting of the proxy decides. a name that is only good while
            // the answer is fresh is the name that is sent: an old answer may
            // name a place the address does not serve any more.
            if let age = age, age > ProxyTargetName.maxAge { return nil }
            return sendDomain ? candidate : nil
        }
    }
}
