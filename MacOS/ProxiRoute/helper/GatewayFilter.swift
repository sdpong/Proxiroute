import Foundation

// The rules of the packet filter, and the forwarding of the machine.
//
// This is the part of the helper that needs root, and the part that changes
// the machine. Everything here is written so that the machine can be put back
// the way it was: the rules of the machine are read from the file the system
// itself reads, and that file is what goes back when the gateway is turned
// off.
//
// What the rules do, and why each of them is there:
//
//   - the traffic that comes in from the network is redirected to a port of
//     this machine, where the app is listening. That is the whole point of
//     the gateway mode.
//   - the traffic of this machine itself is not redirected, or the machine
//     would take its own traffic in and send it out again, for ever.
//   - the machine is turned into a router for the traffic that is not
//     redirected, and the address of the clients is kept, so that the way
//     back comes through this machine.
//
// The rules go into the translation part of the ruleset, which has to come
// before the filtering part: the filter refuses a file where a rule of the
// filtering part comes before a rule of the translation part. That is why
// they are put in front of the first filtering rule and not at the end of
// the file.
//
// Nothing else may come after the first filtering rule either. The filter
// keeps the part of the ruleset it is reading, and it refuses a rule that
// belongs to an earlier part once it has moved on: an "rdr-anchor" or a
// "nat-anchor" that is written after the filtering rules is refused with
// "Rules must be in order: options, normalization, queueing, translation,
// filtering". That is what the anchor of the gateway used to do, and it
// stopped the gateway mode from ever coming up on a Mac whose own rules
// have a filtering rule in them - which is every Mac.
//
// The rules of the gateway do not go into the rules of the machine at all,
// when the machine can be asked for it: they go into an anchor of their own,
// and the point of that anchor is the one the machine put there itself. The
// rules of the machine are then not read, not written and not replaced, and
// a reload of the rules of the machine - which macOS does whenever the
// network comes and goes - brings the rules of the gateway back with it.
//
// The anchor of the gateway is written in a second file, in the file of the
// anchor, and not in the file of the rules of the machine: an anchor that is
// declared in the same file as the rules next to it lives exactly as long as
// they do, and protects nothing.
//
// When the machine has no point of an anchor that takes the rules of the
// gateway in, the rules go into the rules of the machine, the way they
// always did. That is the older way, and it is the way that loses the rules
// of the gateway every time the machine reads its own rules again - but it
// is better than a gateway that does not come up at all.

enum GatewayFilter {

    // Why something did not work.
    //
    // The reason is a word that can be shown to the person in front of the
    // window, so it is kept as a value and not as a number.
    struct Failure: Error {
        let reason: String
        // What this attempt turned on and has to be put back when the
        // gateway could not be turned on.
        //
        // The steps are named by the plan that decides what the machine
        // looks like then, so that the decision and the action can be
        // tried apart.
        let putBack: [GatewayEnablePlan.Step]
        // The file the rules of this attempt were written into.
        //
        // There are two of them - the file of the anchor and the file of the
        // rules of the machine - and only one of them was written. The one
        // that was not written is not put back: the file of the anchor holds
        // the rules of a gateway that is working, and a refusal in the old
        // way of putting the rules in has nothing to do with it.
        let theFileOfTheRules: GatewayEnablePlan.RulesFile
        init(_ reason: String,
             theFileOfTheRules: GatewayEnablePlan.RulesFile,
             putBack: [GatewayEnablePlan.Step] = []) {
            self.reason = reason
            self.putBack = putBack
            self.theFileOfTheRules = theFileOfTheRules
        }
    }

    // Whether a switch of the machine was turned on by this attempt, or was
    // on before it.
    //
    // The machine may have had the filter on before the gateway mode came up,
    // and then it is not the gateway mode that may turn it off again.
    enum SwitchState: Equatable {
        case wasAlreadyOn
        case wasTurnedOnHere
    }

    // MARK: - the rules

    // The rules of the gateway, for one interface.
    //
    // The interface is the one the traffic of the network comes in through,
    // the address is the address of this machine on it, and the subnet is the
    // network the clients are on.
    struct Rules: Equatable {
        let interface: String
        // the address of this machine on that interface. The traffic of the
        // network is redirected to it, and not to the loopback: the answer
        // of the filter has to come from the same place the traffic was sent
        // to, or the kernel does not recognise it as the answer of the
        // traffic it redirected.
        let address: String
        let subnet: String
        let redirectPort: Int
        // every address of this machine. The traffic of this machine is not
        // redirected, whichever address it goes out with, and a machine may
        // have more than one address on the network of the clients.
        let ownAddresses: [String]
        // the addresses of the proxies of the app. The traffic to a proxy
        // does not go through a proxy, or the proxy would be talking to
        // itself.
        let proxyAddresses: [String]
        // WP05: who may use the gateway. A missing policy, or a policy that
        // is not enabled, is the old behaviour: every client on the subnet is
        // taken in. The policy is part of the value so that putting the rules
        // back from the armed copy puts the policy back with them.
        let accessPolicy: GatewayAccessControl?
        // WP14: the ipv6 address of this machine on the network of the
        // clients and the ipv6 network of the clients, when the card has
        // them. Nil keeps the rules of the old shape: ipv4 only.
        let addressV6: String?
        let subnetV6: String?
        // The client whose UDP 500/4500 are redirected in the WFC-only mode
        // of the proxy server. Nil keeps the full gateway rules.
        let wfcClient: String?

        init(interface: String,
             address: String,
             subnet: String,
             redirectPort: Int,
             ownAddresses: [String] = [],
             proxyAddresses: [String] = [],
             addressV6: String? = nil,
             subnetV6: String? = nil,
             wfcClient: String? = nil,
             accessPolicy: GatewayAccessControl? = nil) {
            self.interface = interface
            self.address = address
            self.subnet = subnet
            self.redirectPort = redirectPort
            self.ownAddresses = ownAddresses
            self.proxyAddresses = proxyAddresses
            self.accessPolicy = accessPolicy
            self.addressV6 = addressV6
            self.subnetV6 = subnetV6
            self.wfcClient = wfcClient
        }

        // The policy that is really enforced, or nil when the old behaviour is
        // in force. Invalid entries are left out of the text here as well:
        // the helper refuses an invalid policy before it gets this far, and a
        // rule text with a broken address in it is refused by the filter.
        private var activePolicy: GatewayAccessControl? {
            guard let policy = accessPolicy, policy.enabled else { return nil }
            return policy
        }

        // The valid CIDRs of one family of a list of clients, normalized and
        // in the order they were given. WP14: the ipv6 entries of a policy
        // are written into the rules of the filter with the ipv6 family.
        private static func clientCIDRs(_ rules: [AccessClientRule], ipv6: Bool) -> [String] {
            var seen = Set<String>()
            var out: [String] = []
            for rule in rules {
                guard let normalized = rule.normalized else { continue }
                if ipv6 {
                    guard rule.isIPv6CIDR else { continue }
                } else {
                    guard rule.isIPv4CIDR else { continue }
                }
                if seen.insert(normalized.cidr).inserted { out.append(normalized.cidr) }
            }
            return out
        }

        // The addresses of this machine that the rules name.
        //
        // The address of the interface is the first one, and it is always
        // there even when the list of the other addresses is empty.
        //
        // The address of the redirect is in the list as well. The filter
        // reads the rules again for a packet that it has redirected, and the
        // packet then carries the address of the redirect as its
        // destination. A rule that names that address is what keeps the
        // packet from being redirected a second time: a packet that is
        // redirected again would go round and round, and the client would
        // wait for an answer that never comes.
        //
        // The rule that names them comes after the rules that redirect the
        // traffic to this machine on the ports of the web, so that the
        // traffic of the clients is taken in and the traffic that is meant
        // for a server that runs on this machine is not.
        private func guardedAddresses(ipv6: Bool) -> [String] {
            var seen = Set<String>()
            var out: [String] = []
            let candidates: [String]
            if ipv6 {
                candidates = (addressV6.map { [$0] } ?? []) + ownAddresses
            } else {
                candidates = [address] + ownAddresses
            }
            for candidate in candidates where !candidate.isEmpty {
                let isV6 = GatewayNetwork.isIPv6Address(candidate)
                if isV6 != ipv6 { continue }
                if seen.insert(candidate).inserted { out.append(candidate) }
            }
            return out
        }

        // The ports of the web that the traffic of the clients is taken in on.
        //
        // The traffic of the clients arrives at the address of this machine:
        // the name they asked for became this address, so that the filter
        // only has to change the port of the traffic and not its address.
        //
        // The port may be changed and the address may not: the checksum of
        // the transport carries the address and not the port, and a filter
        // that changes an address leaves the checksum wrong. The machine
        // throws such a packet away without a word, and it never reaches the
        // program that should take it in.
        static let webPorts = [80, 443]

        // The rules themselves.
        //
        // The order matters: the rule that keeps the traffic of this machine
        // out of the redirect comes first, because the rule that redirects
        // would otherwise catch it too.
        var text: String {
            if let client = wfcClient {
                return wfcOnlyText(client: client)
            }
            var out = ""

            // The traffic of this machine is not redirected, or the machine
            // would take its own traffic in and send it out again.
            //
            // Every address of this machine gets a rule of its own: the
            // machine may have more than one address on this network - a
            // second card, or an address that was added by hand - and a rule
            // that names one of them leaves the others open.
            for own in guardedAddresses(ipv6: false) {
                out += "no rdr on \(interface) from \(own) to any\n"
                out += "no nat on \(interface) from \(own) to any\n"
            }

            // WP05: the clients of the access policy.
            //
            // A denied client is kept out of the translation before any rule
            // that takes a client in: the filter takes the first rule that
            // fits, and these rules are after the rules of this machine and
            // before the rules of the clients. A range that is both trusted
            // and denied is denied here as well: denied wins over trusted.
            //
            // With the default policy deny only the trusted clients are
            // taken in at all. A denied entry is still kept out first, so a
            // trusted range that covers a denied address cannot take it in.
            //
            // When the default is deny and no trusted client is left, the
            // whole subnet is kept out by a no rdr / no nat rule of its own,
            // and the redirect rules of the subnet below are left in the
            // text without an effect: the check of the rules of the gateway
            // in the filter looks for the redirect rule, and a gateway whose
            // rules are all there must not look like a gateway whose rules
            // were taken away.
            let policy = activePolicy
            let denied = policy.map { GatewayFilter.Rules.clientCIDRs($0.deniedClients, ipv6: false) } ?? []
            let deniedV6 = policy.map { GatewayFilter.Rules.clientCIDRs($0.deniedClients, ipv6: true) } ?? []
            var sources = [subnet]
            if let policy, policy.defaultPolicy == .deny {
                let trusted = GatewayFilter.Rules.clientCIDRs(policy.trustedClients, ipv6: false)
                    .filter { !denied.contains($0) }
                if trusted.isEmpty {
                    out += "no rdr on \(interface) from \(subnet) to any\n"
                    out += "no nat on \(interface) from \(subnet) to any\n"
                } else {
                    sources = trusted
                }
            }
            for cidr in denied {
                out += "no rdr on \(interface) from \(cidr) to any\n"
                out += "no nat on \(interface) from \(cidr) to any\n"
            }

            // The dns of the clients is taken in as well, even when it is
            // meant for this machine.
            //
            // A client of the network may use this machine as its resolver,
            // and then the query comes to the address of this machine. The
            // rule that keeps the traffic meant for this machine out of the
            // redirect comes after this one, so that the query is taken in
            // and answered by the app: the name of a place is the only thing
            // that says which place it is, and without it the rules that
            // name a host cannot match the traffic of the clients.
            //
            // The traffic of this machine itself is not in this rule: it was
            // let go of above, or the machine would ask itself for a name
            // and wait for the answer for ever.
            //
            // The rule that names this machine is the one that works: only
            // the port is changed, and the address stays the one the client
            // sent to. A rule that named any place at all would have to
            // change the address as well, and the machine would throw the
            // query away without a word.
            for source in sources {
                out += "rdr pass on \(interface) proto udp from \(source) to \(address) port 53 -> \(address) port \(redirectPort)\n"
                out += "rdr pass on \(interface) proto tcp from \(source) to \(address) port 53 -> \(address) port \(redirectPort)\n"
                // The rule that names any place is there for the clients that use
                // another resolver. It changes the address of the query, and the
                // machine may throw it away - but it is better than a query that
                // goes around the rules of the app.
                out += "rdr pass on \(interface) proto udp from \(source) to any port 53 -> \(address) port \(redirectPort)\n"
                out += "rdr pass on \(interface) proto tcp from \(source) to any port 53 -> \(address) port \(redirectPort)\n"
            }

            // The traffic of the clients that is meant for the web is taken in
            // as well.
            //
            // The clients are given the address of this machine when they ask
            // for a name, so the traffic comes here already carrying this
            // address. Only the port is changed, and the port is not part of
            // the checksum of the transport: the packet stays good and the
            // program takes it in.
            //
            // These rules come before the rule that keeps the traffic meant
            // for this machine out of the redirect, or the traffic of the
            // clients would never be taken in.
            for source in sources {
                for port in GatewayFilter.Rules.webPorts {
                    out += "rdr pass on \(interface) proto tcp from \(source) to \(address) port \(port) -> \(address) port \(redirectPort)\n"
                }
                // the same for the datagrams of the web
                out += "rdr pass on \(interface) proto udp from \(source) to \(address) port 443 -> \(address) port \(redirectPort)\n"
            }

            // The traffic that is meant for this machine is not redirected
            // either: a client that wants to reach a server that runs on this
            // machine has to be able to reach it.
            //
            // The address of the redirect is in this list. The filter reads
            // the rules again for a packet that it has redirected, and the
            // packet then carries that address as its destination: a rule
            // that did not name it would take the packet in a second time,
            // and a packet that is taken in twice goes round and round.
            //
            // This rule comes after the rules that take the traffic of the
            // clients in, so that the traffic of the clients is still taken
            // in and the traffic that is meant for a server that runs on
            // this machine is not.
            for own in guardedAddresses(ipv6: false) {
                out += "no rdr on \(interface) to \(own)\n"
            }

            // The traffic to a proxy does not go through a proxy, or the
            // proxy would be talking to itself.
            //
            // The address the traffic is redirected to is left out of this
            // list. The filter reads the rules again for a redirected packet,
            // and the packet carries that address as its destination: a rule
            // that names it would let the packet go before it is taken in.
            // The traffic of the machine is already kept out of the redirect
            // by the rule above.
            for source in sources {
                for proxy in proxyAddresses
                where proxy != address && GatewayNetwork.isIPv4Address(proxy) {
                    out += "no rdr on \(interface) from \(source) to \(proxy)\n"
                }
            }

            // The traffic of the clients that is meant for the web is taken
            // in even when the client did not use the DNS of this machine.
            //
            // A client may ask another resolver - the router over IPv6, for
            // example - and it then gets the real address of the web server,
            // or even a poisoned address from the network it is on. Without
            // a rule here that traffic goes out through the translation
            // below unread, and the client is not carried by the proxy.
            //
            // The rule sits after the exceptions above, so the local network
            // and the proxies are not redirected. The filter changes the
            // address and the port of the packet; the program that takes it
            // in asks the filter where the connection was really going and
            // reads the name from the TLS handshake when it is there.
            //
            // This was measured again on the twenty seventh of December
            // with the current system: a phone with its gateway pointed at
            // this machine and a different DNS server was carried by the
            // proxy and answered on the web through this rule.
            for source in sources {
                for port in GatewayFilter.Rules.webPorts {
                    out += "rdr pass on \(interface) proto tcp from \(source) to ! \(subnet) port \(port) -> \(address) port \(redirectPort)\n"
                }
                // The datagrams of the web: QUIC is the web over udp, and a
                // client that uses another resolver would otherwise send it
                // around the app through the translation rule below. The
                // program reads the name out of the greeting of QUIC the
                // same way it reads it out of the handshake of tls.
                out += "rdr pass on \(interface) proto udp from \(source) to ! \(subnet) port 443 -> \(address) port \(redirectPort)\n"
            }

            // The traffic that is not the web keeps its destination and goes
            // out through the translation rule below: the filter fixes the
            // checksum of that one, because it changes the source of the
            // packet and not its destination. The traffic of clients that is
            // neither TCP web traffic nor the datagrams of QUIC is not read
            // by the app.

            // The traffic of the clients goes out with the address of this
            // machine, so that the way back comes through this machine.
            //
            // The clients do not keep their own address on the way out: the
            // filter gives them the address of this machine. It was measured
            // on the nineteenth of November that the filter fixes the
            // checksum of this change - the source of the packet is changed
            // and not its destination - and that the traffic of the clients
            // went out and came back while it was in place.
            for source in sources {
                out += "nat on \(interface) from \(source) to any -> (\(interface))\n"
            }

            // WP14: the traffic of the ipv6 clients.
            //
            // The same rules are written for the ipv6 family: the filter
            // takes the family of a rule from the word inet6, and a rule
            // without it is a rule of ipv4 only. The clients are given the
            // ipv6 address of this machine when they ask for a name, and
            // the port of the traffic is changed as it is for ipv4.
            //
            // When the card has an ipv6 network but the app does not wait on
            // an ipv6 address, no translation rule is written for ipv6 and
            // the filter block further down drops the traffic of the ipv6
            // clients: a client whose rules say proxy must not fall out
            // straight to the router of the network.
            var sourcesV6: [String] = []
            if let addressV6, let subnetV6 {
                for own in guardedAddresses(ipv6: true) {
                    out += "no rdr on \(interface) inet6 from \(own) to any\n"
                    out += "no nat on \(interface) inet6 from \(own) to any\n"
                }
                sourcesV6 = [subnetV6]
                if let policy, policy.defaultPolicy == .deny {
                    let trustedV6 = GatewayFilter.Rules.clientCIDRs(policy.trustedClients, ipv6: true)
                        .filter { !deniedV6.contains($0) }
                    if trustedV6.isEmpty {
                        out += "no rdr on \(interface) inet6 from \(subnetV6) to any\n"
                        out += "no nat on \(interface) inet6 from \(subnetV6) to any\n"
                    } else {
                        sourcesV6 = trustedV6
                    }
                }
                for cidr in deniedV6 {
                    out += "no rdr on \(interface) inet6 from \(cidr) to any\n"
                    out += "no nat on \(interface) inet6 from \(cidr) to any\n"
                }
                for source in sourcesV6 {
                    out += "rdr pass on \(interface) inet6 proto udp from \(source) to \(addressV6) port 53 -> \(addressV6) port \(redirectPort)\n"
                    out += "rdr pass on \(interface) inet6 proto tcp from \(source) to \(addressV6) port 53 -> \(addressV6) port \(redirectPort)\n"
                    out += "rdr pass on \(interface) inet6 proto udp from \(source) to any port 53 -> \(addressV6) port \(redirectPort)\n"
                    out += "rdr pass on \(interface) inet6 proto tcp from \(source) to any port 53 -> \(addressV6) port \(redirectPort)\n"
                }
                for source in sourcesV6 {
                    for port in GatewayFilter.Rules.webPorts {
                        out += "rdr pass on \(interface) inet6 proto tcp from \(source) to \(addressV6) port \(port) -> \(addressV6) port \(redirectPort)\n"
                    }
                    out += "rdr pass on \(interface) inet6 proto udp from \(source) to \(addressV6) port 443 -> \(addressV6) port \(redirectPort)\n"
                    // The same wildcard as the ipv4 family: a client whose
                    // ipv6 gateway is this machine reaches the real places
                    // without the dns of this app, and the web of both
                    // protocols is taken in.
                    for port in GatewayFilter.Rules.webPorts {
                        out += "rdr pass on \(interface) inet6 proto tcp from \(source) to ! \(subnetV6) port \(port) -> \(addressV6) port \(redirectPort)\n"
                    }
                    out += "rdr pass on \(interface) inet6 proto udp from \(source) to ! \(subnetV6) port 443 -> \(addressV6) port \(redirectPort)\n"
                }
                for own in guardedAddresses(ipv6: true) {
                    out += "no rdr on \(interface) inet6 to \(own)\n"
                }
                for source in sourcesV6 {
                    for proxy in proxyAddresses
                    where proxy != addressV6 && GatewayNetwork.isIPv6Address(proxy) {
                        out += "no rdr on \(interface) inet6 from \(source) to \(proxy)\n"
                    }
                }
                for source in sourcesV6 {
                    out += "nat on \(interface) inet6 from \(source) to any -> (\(interface))\n"
                }
            }

            // WP05: the explicit deny of the policy.
            //
            // A denied client is dropped (or refused with a return) as soon
            // as the packet comes in on the interface of the network. The
            // rule is a rule of the filtering part, and it comes after every
            // rule of the translation part: the filter refuses a file where a
            // rule of the filtering part comes before one of the translation
            // part. "in" keeps the traffic of this machine out of it: only
            // what a client sends in is refused.
            //
            // The translation rules above already keep a denied client out
            // of the redirect and out of the translation; this rule is the
            // second half, so that a denied client cannot go straight out
            // either. It is only written when a policy is on: the rules of
            // the old behaviour have no rule of the filtering part in them.
            if let policy {
                let action = policy.rejectAction == .reject ? "block return" : "block drop"
                for cidr in denied {
                    out += "\(action) in quick on \(interface) from \(cidr) to any\n"
                }
                // WP14: the denied ipv6 clients are refused by the same
                // policy, and the rule names the ipv6 family.
                for cidr in deniedV6 {
                    out += "\(action) in quick on \(interface) inet6 from \(cidr) to any\n"
                }
            }
            // The card has an ipv6 network but the app does not wait on an
            // ipv6 address: the ipv6 traffic of the clients is dropped
            // rather than let straight out to the router of the network.
            if let subnetV6, addressV6 == nil {
                out += "block drop in quick on \(interface) inet6 from \(subnetV6) to any\n"
            }
            return out
        }

        // The rules of the Wi-Fi Calling redirect in the proxy server mode.
        //
        // Only the ePDG datagrams of the one client are taken in (UDP 500 and
        // 4500); the rest of its traffic is forwarded and translated as a
        // normal client of this machine, without taking over the web or DNS.
        private func wfcOnlyText(client: String) -> String {
            var out = ""
            for own in guardedAddresses(ipv6: false) {
                out += "no rdr on \(interface) from \(own) to any\n"
                out += "no nat on \(interface) from \(own) to any\n"
            }
            // The traffic meant for this machine is not redirected. The
            // rule sits before the redirect rules, the same order the full
            // gateway rules use for the wildcard web rule of the redirect.
            for own in guardedAddresses(ipv6: false) {
                out += "no rdr on \(interface) to \(own)\n"
            }
            for port in [500, 4500] {
                out += "rdr pass on \(interface) proto udp from \(client) to ! \(subnet) port \(port) -> \(address) port \(redirectPort)\n"
            }
            out += "nat on \(interface) from \(client) to any -> (\(interface))\n"
            return out
        }
    }

    // The file the rules of the machine are in.
    //
    // The system reads this file when it starts, and it is the file that
    // puts the machine back the way it was. It is not "pfctl -sr": that one
    // prints the filtering rules only, so the anchors of the translation
    // would be lost on the way.
    static let baseRulesPath = "/etc/pf.conf"

    // Where the rules of the gateway are written while they are in place.
    //
    // They have to be in a file, because the filter reads a file and not a
    // list of rules.
    //
    // This file is the one of the older way: the rules of the machine with
    // the rules of the gateway put in. It is only written when the machine
    // has no point of an anchor that takes the rules of the gateway in.
    static let gatewayRulesPath = "/var/run/com.sdpong.proxiroute.pf.rules"

    // Where the rules of the gateway are, when they are in an anchor.
    //
    // The rules of the gateway are in an anchor of their own, and not in the
    // rules of the machine. The rules of the machine are then never read and
    // never replaced, and a reload of them - which macOS does whenever the
    // network comes and goes - brings the rules of the gateway back with it.
    //
    // Whether they are in an anchor or in the rules of the machine is
    // remembered here, because the way back is different: an anchor is
    // emptied, and the rules of the machine are left alone.
    static var theRulesAreInAnAnchor = false

    // The options of the filter.
    //
    // They belong to the first part of the ruleset, and the filter refuses a
    // file in which they come later: "set timeout" in the middle of the file
    // is refused with "Rules must be in order: options, normalization,
    // queueing, translation, filtering". So they go in front of everything,
    // and not next to the rules of the gateway.
    //
    // The times of udp in the filter are short: a state of udp that has had
    // one packet dies after thirty seconds, and a state that has had more
    // dies after a minute. A phone that talks over udp says something every
    // few seconds and is quiet in between, and a filter that forgets the
    // state of the udp in between cuts the talk in pieces.
    static let options = """
    set timeout udp.multiple 300
    set timeout udp.single 120
    """

    // The rules of the machine with the rules of the gateway put in.
    //
    // The rules of the gateway go in front of the first filtering rule of
    // the machine. If there is no filtering rule, they go at the end: the
    // filter will still take them, and the machine has no rule of its own
    // that they could be in the wrong order with.
    //
    // Nothing is added after the rules of the machine. The filter keeps the
    // part of the ruleset it is reading, and a rule of the translation part
    // that comes after a rule of the filtering part is refused.
    //
    // The options go in front of the rules of the machine as well, for the
    // reason that is written down with them.
    static func mergedRules(base: String, gateway: Rules) -> String {
        let ours = gateway.text
        var out: [String] = [options]
        var placed = false

        for line in base.components(separatedBy: .newlines) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if !placed && !text.isEmpty && !text.hasPrefix("#") {
                // the first rule of the filtering part: the rules of the
                // translation part have to come before it
                if text.hasPrefix("anchor ") || text.hasPrefix("pass ")
                    || text.hasPrefix("block ") || text.hasPrefix("match ") {
                    out.append(ours)
                    placed = true
                }
            }
            out.append(line)
        }
        if !placed {
            out.append(ours)
        }

        return out.joined(separator: "\n") + "\n"
    }

    // MARK: - the filter

    // Is the filter on right now?
    static func filterEnabled() -> Bool {
        // pfctl says it in the first line: "Status: Enabled for 0 days ..."
        guard let result = ToolRunner.run("/sbin/pfctl", ["-s", "info"]) else { return false }
        return result.text.contains("Status: Enabled")
    }

    // Whether the filter was turned on by the gateway mode.
    //
    // The filter of the machine is a switch of its own: the machine may have
    // it on before the gateway mode comes up, and then it is not the gateway
    // mode that may turn it off again. The gateway mode turns it on only
    // when it was off, and it turns it off only when it was the one that
    // turned it on - so that the machine is the way it was.
    static var filterEnabledByTheGateway = false

    // Is the forwarding of the machine on right now?
    //
    // The filter does not forward packets between interfaces by itself: the
    // forwarding is a separate switch of the kernel. Both are needed for the
    // traffic of the network to pass through this machine.
    static func forwardingEnabled() -> Bool {
        guard let result = ToolRunner.run("/usr/sbin/sysctl", ["-n", "net.inet.ip.forwarding"]) else { return false }
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    // Is the ipv6 forwarding of the machine on right now?
    //
    // WP14: the ipv6 traffic of the clients is carried through this machine
    // as well, and the forwarding of ipv6 is a switch of its own.
    static func forwarding6Enabled() -> Bool {
        guard let result = ToolRunner.run("/usr/sbin/sysctl", ["-n", "net.inet6.ip6.forwarding"]) else { return false }
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    // Whether the ipv4 forwarding was turned on by the gateway mode. It is
    // turned off again only when this gateway turned it on, the same rule as
    // the filter of the machine and the ipv6 forwarding.
    static var forwardingEnabledByTheGateway = false

    // Whether the ipv6 forwarding was turned on by the gateway mode. It is
    // turned off again only when this attempt turned it on, the same rule as
    // the filter of the machine.
    static var forwarding6EnabledByTheGateway = false

    // Are the rules of the gateway in the filter right now?
    //
    // The helper remembers that it put them there, and the filter may be
    // taken over by the machine: a network that comes and goes makes macOS
    // read its own rules again, and the rules of the gateway are then gone
    // while the filter is still on and the forwarding is still on.
    //
    // A helper that only remembered what it had done would say that the
    // gateway is on, and the traffic of the clients would go straight to the
    // router of the network - which is the one thing the gateway mode is
    // there to stop.
    //
    // The question is asked of the filter itself: the rule that takes the
    // traffic of the clients in is the one that says where the traffic was
    // going, and it is the rule that is looked for.
    //
    // The rules of the gateway are in an anchor of their own, and the rules
    // of an anchor are not in the rules of the machine: "pfctl -s all" does
    // not show them. So both places are looked at, and the answer is "yes"
    // when the rule is in either of them.
    static func rulesInPlace(address: String, port: Int, addressV6: String? = nil) -> Bool {
        // the rules in the anchor only count when the point of the machine
        // that takes them in is still there: an anchor that nothing points at
        // is a rule that is never applied.
        if GatewayAnchor.isAttached() {
            let text = GatewayAnchor.rulesSnapshot()
            if GatewayAnchor.rulesInPlace(text: text, address: address, port: port) { return true }
            if let addressV6, !addressV6.isEmpty,
               GatewayAnchor.rulesInPlace(text: text, address: addressV6, port: port) { return true }
        }

        guard let result = ToolRunner.run("/sbin/pfctl", ["-s", "all"]) else { return false }
        return rulesInPlace(text: result.text, address: address, port: port, addressV6: addressV6)
    }

    // Are the rules of the gateway in the text of the filter?
    //
    // The text is what the filter says about itself, and the rule of the
    // gateway is the one that points at the address and the port of this
    // machine: "-> 192.168.254.205 port 18081".
    static func rulesInPlace(text: String, address: String, port: Int, addressV6: String? = nil) -> Bool {
        guard !address.isEmpty, port > 0 else { return false }
        if let addressV6, !addressV6.isEmpty {
            // The rules of the gateway carry both families when the card
            // has an ipv6 address: both redirects have to be there.
            guard text.contains("-> \(addressV6) port \(port)") else { return false }
        }
        let needle = "-> \(address) port \(port)"
        return text.contains(needle)
    }

    // What the filter says about itself.
    //
    // The filter is asked with "pfctl -s info", and it answers with how long
    // it has been on and with how many rules it holds. Those two numbers are
    // the fingerprint of the ruleset: when the ruleset is replaced, they are
    // the ones of the rules that replaced it.
    static func filterInfo() -> String {
        guard let result = ToolRunner.run("/sbin/pfctl", ["-s", "info"]) else { return "" }
        return result.text
    }

    // What is in the filter right now.
    //
    // It is the rules of everybody who is in the filter: the rules of the
    // machine, the rules of the gateway, and the rules of anybody else who
    // uses the filter. When the rules of the gateway are gone, this is what
    // took their place.
    static func rulesSnapshot() -> String {
        guard let result = ToolRunner.run("/sbin/pfctl", ["-s", "all"]) else { return "" }
        return result.text
    }

    // Which anchors are in the filter right now.
    //
    // The rules of everybody else are not in the ruleset itself: they are in
    // anchors, and the anchor is named. So this is the list of the names of
    // the rules of the machine that are in the filter - the name of a firewall
    // or of a vpn client is in it, and that is what says whose rules took the
    // place of ours.
    static func anchorsSnapshot() -> String {
        guard let result = ToolRunner.run("/sbin/pfctl", ["-s", "Anchors"]) else { return "" }
        return result.text
    }

    // The rules of the translation right now.
    //
    // They are the rules of the redirect, and a ruleset of somebody else has
    // its own. They are read apart from the rules of the filtering, because
    // "pfctl -s all" leaves them out.
    static func natSnapshot() -> String {
        guard let result = ToolRunner.run("/sbin/pfctl", ["-s", "nat"]) else { return "" }
        return result.text
    }

    // Put the rules of the gateway in place and turn the forwarding on.
    //
    // The rules go into an anchor of their own when the machine has a point
    // of an anchor that takes them in. Then the rules of the machine are not
    // read, not written and not replaced, and a reload of the rules of the
    // machine brings the rules of the gateway back with it.
    //
    // When the machine has no such point, the rules go into the rules of the
    // machine, the way they always did.
    static func enable(rules: Rules) -> Result<String, Failure> {
        if GatewayAnchor.isAttached() {
            return enableInAnchor(rules: rules)
        }
        return enableInTheRulesOfTheMachine(rules: rules)
    }

    // Put the rules of the gateway into the anchor of their own.
    //
    // Nothing of the machine is touched: not the file of its rules, and not
    // the rules that are in the filter now. The rules of the gateway go into
    // the anchor, and the anchor is a point that the machine itself put
    // there - so the rules of the gateway are applied, and they are applied
    // again every time the machine reads its own rules.
    private static func enableInAnchor(rules: Rules) -> Result<String, Failure> {
        // What this attempt turns on and has to put back when it fails.
        var putBack: [GatewayEnablePlan.Step] = []

        // The filter is turned on before the rules go into it.
        //
        // The rules go into /dev/pf, and that door is closed while the filter
        // is off. The filter is off in exactly the moment the gateway mode
        // took the gateway back and turned it off with it - and then the
        // gateway could never be turned on again.
        switch turnTheFilterOn(theFileOfTheRules: .theAnchor) {
        case .failure(let failure):
            return .failure(Failure(failure.reason, theFileOfTheRules: .theAnchor, putBack: putBack))
        case .success(let state):
            if state == .wasTurnedOnHere { putBack.append(.theFilterOfTheMachine) }
        }

        // the rules are written into the file of the anchor, and the file is
        // loaded into the anchor: the filter reads a file and not a list of
        // rules.
        switch GatewayAnchor.write(rules.text) {
        case .failure(let failure):
            putBack.append(.theFileOfTheRules(.theAnchor))
            return .failure(Failure(failure.reason, theFileOfTheRules: .theAnchor, putBack: putBack))
        case .success:
            putBack.append(.theFileOfTheRules(.theAnchor))
        }

        switch GatewayAnchor.load() {
        case .failure(let failure):
            return .failure(Failure(failure.reason, theFileOfTheRules: .theAnchor, putBack: putBack))
        case .success:
            break
        }

        // the rules of the gateway are in the anchor now
        theRulesAreInAnAnchor = true

        // the file of the rules of the gateway in the old place is not used
        // any more, and it is taken away so that nobody reads rules that are
        // not applied
        try? FileManager.default.removeItem(atPath: gatewayRulesPath)

        // and now the machine forwards: the traffic of the network is taken
        // in by the rules, and it is carried out by the machine.
        switch turnTheForwardingOn(theFileOfTheRules: .theAnchor,
                                   needsIPv6: rules.addressV6 != nil && rules.subnetV6 != nil) {
        case .failure(let failure):
            return .failure(Failure(failure.reason, theFileOfTheRules: .theAnchor, putBack: putBack))
        case .success(let state):
            if state == .wasTurnedOnHere { putBack.append(.theForwardingOfTheMachine) }
        }
        return .success("The gateway is on.")
    }

    // Put the rules of the gateway into the rules of the machine.
    //
    // This is the older way. The rules of the machine are read, the rules of
    // the gateway are written into them, and the whole thing is loaded - so
    // the rules of the machine are replaced, and the rules of the gateway go
    // with them the next time the machine reads its own rules again.
    //
    // It is still here for the machine that has no point of an anchor that
    // takes the rules of the gateway in.
    private static func enableInTheRulesOfTheMachine(rules: Rules) -> Result<String, Failure> {
        guard let base = try? String(contentsOfFile: baseRulesPath, encoding: .utf8) else {
            return .failure(Failure("The rules of the machine are not at \(baseRulesPath).",
                                    theFileOfTheRules: .theMachine))
        }

        let merged = mergedRules(base: base, gateway: rules)

        // the file is written to a temporary place first, and moved into place
        // in one step, so a rule set that is half written is never loaded
        let temporary = gatewayRulesPath + ".new"
        do {
            try merged.write(toFile: temporary, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: gatewayRulesPath)
            try FileManager.default.moveItem(atPath: temporary, toPath: gatewayRulesPath)
        } catch {
            return .failure(Failure("The rules of the gateway could not be written: \(error.localizedDescription)",
                                    theFileOfTheRules: .theMachine))
        }

        // What this attempt turns on and has to put back when it fails.
        // What this attempt turns on and has to be put back when it fails.
        //
        // The file of the rules of the machine is the file of this way of
        // putting the rules in, and it is the only file that is put back
        // here: the file of the anchor holds the rules of another way, and
        // this attempt did not write it.
        var putBack: [GatewayEnablePlan.Step] = [.theFileOfTheRules(.theMachine)]

        // The filter is turned on before the rules are loaded into it: the
        // rules go into /dev/pf, and that door is closed while the filter is
        // off.
        switch turnTheFilterOn(theFileOfTheRules: .theMachine) {
        case .failure(let failure):
            return .failure(Failure(failure.reason, theFileOfTheRules: .theMachine, putBack: putBack))
        case .success(let state):
            if state == .wasTurnedOnHere { putBack.append(.theFilterOfTheMachine) }
        }

        // the file is checked before it is loaded
        //
        // A tool that could not be started at all is a refusal as well: the
        // rules would not be in the filter, and the helper would say that the
        // gateway is on.
        guard let check = ToolRunner.run("/sbin/pfctl", ["-n", "-f", gatewayRulesPath]) else {
            return .failure(Failure("The filter could not be asked whether it would take these rules.",
                                    theFileOfTheRules: .theMachine, putBack: putBack))
        }
        if check.wasRefused {
            return .failure(Failure("The filter would not take these rules: \(check.text)",
                                    theFileOfTheRules: .theMachine, putBack: putBack))
        }

        // the rules go in
        guard let load = ToolRunner.run("/sbin/pfctl", ["-f", gatewayRulesPath]) else {
            return .failure(Failure("The filter could not be asked to take these rules.",
                                    theFileOfTheRules: .theMachine, putBack: putBack))
        }
        if load.wasRefused {
            return .failure(Failure("The filter refused these rules: \(load.text)",
                                    theFileOfTheRules: .theMachine, putBack: putBack))
        }

        // the rules are in the rules of the machine now
        theRulesAreInAnAnchor = false

        // and now the machine forwards.
        switch turnTheForwardingOn(theFileOfTheRules: .theMachine,
                                   needsIPv6: rules.addressV6 != nil && rules.subnetV6 != nil) {
        case .failure(let failure):
            return .failure(Failure(failure.reason, theFileOfTheRules: .theMachine, putBack: putBack))
        case .success(let state):
            if state == .wasTurnedOnHere { putBack.append(.theForwardingOfTheMachine) }
        }
        return .success("The gateway is on.")
    }

    // Turns the filter of the machine on.
    //
    // The rules go into /dev/pf, and that door is closed while the filter is
    // off: rules cannot be loaded into a filter that is not running.
    //
    // So the filter is turned on before the rules go in, and not after. It
    // was a way out of a refusal that was not understood at the time - the
    // filter was on all the while, and the refusal came from somewhere
    // else (see the twenty-seventh round of the report). The order is right
    // all the same, and it is kept because it is right: the rules cannot go
    // into a filter that is not running.
    private static func turnTheFilterOn(theFileOfTheRules file: GatewayEnablePlan.RulesFile) -> Result<SwitchState, Failure> {
        if filterEnabled() {
            return .success(.wasAlreadyOn)
        }
        let enableFilter = ToolRunner.run("/sbin/pfctl", ["-E"])
        if enableFilter?.wasRefused ?? true {
            // the filter could not be turned on: the rules are in place
            // but nothing is going through them
            return .failure(Failure("The filter could not be turned on: \(enableFilter?.text ?? "the filter could not be asked.")",
                                    theFileOfTheRules: file))
        }
        // the gateway mode turned the filter on, so it is the one that has
        // to turn it off again
        filterEnabledByTheGateway = true
        return .success(.wasTurnedOnHere)
    }

    // Turns the forwarding of the machine on.
    //
    // The forwarding goes on after the rules are in place: the traffic of the
    // network has to be taken in before it is carried anywhere.
    private static func turnTheForwardingOn(theFileOfTheRules file: GatewayEnablePlan.RulesFile,
                                           needsIPv6: Bool) -> Result<SwitchState, Failure> {
        // whether the machine was already forwarding is asked before it is
        // told to: a forwarding that was on before is not this attempt's to
        // turn off again
        let wasOn = forwardingEnabled()
        let forward = ToolRunner.run("/usr/sbin/sysctl", ["-w", "net.inet.ip.forwarding=1"])
        if forward?.wasRefused ?? true {
            // the rules are in place and the traffic of the network is
            // taken in, but it is not forwarded anywhere: the machine is
            // not a router, so the traffic goes nowhere
            return .failure(Failure("The forwarding of the machine could not be turned on: \(forward?.text ?? "the machine could not be asked.")",
                                    theFileOfTheRules: file))
        }
        if !wasOn { forwardingEnabledByTheGateway = true }
        // WP14: the ipv6 forwarding goes on with the ipv4 one when the rules
        // of the gateway carry an ipv6 family. A gateway whose rules have no
        // ipv6 redirect leaves the ipv6 switch as it was, so that an ipv6
        // packet of the clients is never routed out behind the rules.
        guard needsIPv6 else {
            return .success(wasOn ? .wasAlreadyOn : .wasTurnedOnHere)
        }
        let wasOn6 = forwarding6Enabled()
        let forward6 = ToolRunner.run("/usr/sbin/sysctl", ["-w", "net.inet6.ip6.forwarding=1"])
        if forward6?.wasRefused ?? true {
            // The ipv4 switch was just turned on here: it is put back so
            // that a failed attempt leaves no half-open forwarding behind.
            if !wasOn {
                forwardingEnabledByTheGateway = false
                _ = ToolRunner.run("/usr/sbin/sysctl", ["-w", "net.inet.ip.forwarding=0"])
            }
            return .failure(Failure("The ipv6 forwarding of the machine could not be turned on: \(forward6?.text ?? "the machine could not be asked.")",
                                    theFileOfTheRules: file))
        }
        if !wasOn6 { forwarding6EnabledByTheGateway = true }
        return .success((wasOn && wasOn6) ? .wasAlreadyOn : .wasTurnedOnHere)
    }

    // Where the file of the rules of one way is.
    //
    // It is a path and not an action, so that it can be looked at and tried
    // without a root and without touching the machine: the file of the anchor
    // and the file of the rules of the machine are two different files, and
    // only the one that was written may be taken away.
    static func path(of file: GatewayEnablePlan.RulesFile) -> String {
        switch file {
        case .theAnchor: return GatewayAnchor.rulesPath
        case .theMachine: return gatewayRulesPath
        }
    }

    // Puts the machine back the way it was when the gateway could not be
    // turned on.
    //
    // Only the steps that are named are undone: the filter and the
    // forwarding of the machine are put back only when this attempt is the
    // one that turned them on.
    //
    // What was put back is written down, so that the log says what was done
    // and not only what was refused.
    @discardableResult
    static func putBack(_ steps: [GatewayEnablePlan.Step]) -> [String] {
        var done: [String] = []
        for step in steps {
            switch step {
            case .theFileOfTheRules(let file):
                // The file of the rules says that the rules are in the
                // filter. They are not, so the file goes: a file that lies
                // is worse than no file at all.
                //
                // Only the file that was written goes. The two files of the
                // rules are not the same file, and the one that this attempt
                // did not write is not touched by it: the file of the anchor
                // holds the rules of a gateway that is working, and a
                // refusal in the old way of putting the rules in has
                // nothing to do with it.
                try? FileManager.default.removeItem(atPath: path(of: file))
                done.append("the file of the rules")
            case .theFilterOfTheMachine:
                if filterEnabled() {
                    _ = ToolRunner.run("/sbin/pfctl", ["-d"])
                }
                filterEnabledByTheGateway = false
                done.append("the filter of the machine")
            case .theForwardingOfTheMachine:
                if forwardingEnabledByTheGateway {
                    forwardingEnabledByTheGateway = false
                    _ = ToolRunner.run("/usr/sbin/sysctl", ["-w", "net.inet.ip.forwarding=0"])
                }
                if forwarding6EnabledByTheGateway {
                    forwarding6EnabledByTheGateway = false
                    _ = ToolRunner.run("/usr/sbin/sysctl", ["-w", "net.inet6.ip6.forwarding=0"])
                }
                done.append("the forwarding of the machine")
            }
        }
        return done
    }

    // What the file of the rules looks like now.
    //
    // It is written down when the gateway could not be turned on: a file
    // that says that the rules are in the filter is the first thing that is
    // looked at afterwards.
    static func rulesFileState() -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: GatewayAnchor.rulesPath) else {
            return "the file of the rules is not there"
        }
        let size = (attributes[.size] as? Int) ?? 0
        let written = (attributes[.modificationDate] as? Date) ?? Date()
        return "the file of the rules: \(size) bytes, written at \(GatewayFilter.stamp(written))"
    }

    // The time, in a form that a person can read.
    //
    // It is here and not in the helper: the filter is a library that the
    // helper is made of, and a library does not reach up into the program
    // that uses it. The helper asks this one, so that both say the same
    // thing about the same moment.
    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }

    // Put the machine back the way it was.
    //
    // The rules of the gateway go out of the anchor, and the rules of the
    // machine are left alone when they were left alone all along: the rules
    // of the gateway were in an anchor of their own, and an empty anchor is
    // the way back.
    //
    // When the rules of the gateway were in the rules of the machine, the
    // rules of the machine go back first, and then the forwarding goes off.
    // The order is the other way round from turning it on: the traffic of the
    // network has to stop being taken in before the forwarding stops, or
    // there is a moment where the traffic of the network is forwarded but not
    // taken in, and it goes nowhere.
    static func disable() -> Result<String, Failure> {
        // the rules of the gateway go out of the anchor
        GatewayAnchor.flush()
        try? FileManager.default.removeItem(atPath: GatewayAnchor.rulesPath)

        if theRulesAreInAnAnchor {
            // the rules of the machine were never touched, and they are not
            // touched now
            theRulesAreInAnAnchor = false
        } else {
            // the rules of the machine go back: that file is what the system
            // itself reads, so the machine is the way it was
            _ = ToolRunner.run("/sbin/pfctl", ["-f", baseRulesPath])
        }

        // the forwarding goes off only when this gateway turned it on. A
        // switch that was on before is left the way it was.
        if forwardingEnabledByTheGateway {
            forwardingEnabledByTheGateway = false
            if forwardingEnabled() {
                _ = ToolRunner.run("/usr/sbin/sysctl", ["-w", "net.inet.ip.forwarding=0"])
            }
        }
        // WP14: the ipv6 forwarding goes off too when this gateway turned it
        // on. A switch that was on before is left the way it was.
        if forwarding6EnabledByTheGateway {
            forwarding6EnabledByTheGateway = false
            if forwarding6Enabled() {
                _ = ToolRunner.run("/usr/sbin/sysctl", ["-w", "net.inet6.ip6.forwarding=0"])
            }
        }

        // the rules of the gateway are not needed any more
        try? FileManager.default.removeItem(atPath: gatewayRulesPath)

        // the filter goes off as well, if it is the gateway mode that turned
        // it on: a machine whose filter was off before the gateway mode came
        // up is a machine whose filter has to be off again when it goes.
        // The rules of the machine are back by now, so the filter has nothing
        // of ours left to do.
        if filterEnabledByTheGateway {
            filterEnabledByTheGateway = false
            if filterEnabled() {
                // "-d" is what turns the filter off. There is no "-X": the
                // tool says "option requires an argument" and the filter
                // stays on.
                _ = ToolRunner.run("/sbin/pfctl", ["-d"])
            }
        }

        return .success("The gateway is off.")
    }

    // MARK: - running things
}
