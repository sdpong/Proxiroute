import Foundation

// The resolvers of the card of the machine, and the names that go out over
// ipv6 in plain text.
//
// The dns proxy of this app takes the questions of the machine into the
// tunnel - but only the ones that go to an ipv4 resolver. It was measured on
// the twenty sixth of November 2026 on this machine: with the entry of the
// dns proxy on, the questions that went to the ipv6 resolver of the router
// went out in plain text, with the names in them, and the questions that went
// to the ipv4 resolver never left the machine.
//
// The proof is in the capture of the round: in the same minute, on the same
// card, the questions for the same names went out twice - once to
// 192.168.254.254, which never showed up on the wire, and once to
// fd46:f2b5:48cc::1, which showed up with the name in it.
//
// So the machine must not be given the ipv6 resolver while the entry of the
// dns proxy is on. The helper takes it away and puts it back.
//
// The helper is the one that can do it: the app is a program of the person
// in front of the machine, and the resolvers of the card are a thing of the
// system. The app says when the entry is on and when it is off, and the
// helper does the work of the system.

enum DNSResolvers {

    // The card of the machine that carries the questions of the machine.
    struct Card: Equatable {
        // the name of the service of the card, e.g. "Wi-Fi"
        let service: String
        // the card itself, e.g. "en0"
        let interface: String
        // the resolvers the card is given now
        let servers: [String]
        // whether they come from the network or were set by hand
        let fromDHCP: Bool
    }

    // What was there before the ipv6 resolver was taken away.
    //
    // The helper remembers it, because the machine has to be put back the way
    // it was: the card of a machine that had no resolvers of its own goes
    // back to the ones the network gives it.
    struct Memory: Equatable {
        // the service of the card
        let service: String
        // the card itself
        let interface: String
        // the resolvers the card was given before
        let original: [String]
        // whether they came from the network
        let fromDHCP: Bool
        // the resolvers that were set instead
        let hidden: [String]
    }

    // What has to be done.
    //
    // The plan is a value of its own, so that it can be tried without a
    // machine and without a root: the rules of what has to be done are the
    // ones that are hard to get right, and they are the ones that are worth
    // looking at.
    enum Plan: Equatable {
        // the card is the way it should be
        case nothing
        // the ipv6 resolvers are taken away, and the card is given the rest
        case hide(keep: [String], memory: Memory)
        // the resolvers the card had before are put back
        case restore(memory: Memory)
        // the memory of what was taken away is dropped
        //
        // The card is not the one the helper set any more - the network gave
        // it other resolvers, or a person set them by hand - so there is
        // nothing of the helper in it to put back.
        case forget
    }

    // What has to be done, given what is known.
    //
    // The entry is on or off, the card is what it is now, and the memory is
    // what the helper remembers from the last time it took something away.
    static func plan(entryIsOn: Bool, card: Card?, memory: Memory?) -> Plan {
        guard let card else { return .nothing }

        // the card is the one the helper set
        if let memory, card.service == memory.service, card.servers == memory.hidden {
            if entryIsOn {
                // it is already the way it should be
                return .nothing
            }
            // the entry is off: the machine gets its resolvers back
            return .restore(memory: memory)
        }

        // the card is not the one the helper set any more
        if memory != nil {
            if entryIsOn {
                // the network gave the card other resolvers, and some of them
                // are ipv6 ones: they are taken away again, and what is
                // remembered is what the card has now
                return hide(card: card)
            }
            // the entry is off and the card is not the helper's: there is
            // nothing of the helper in it to put back
            return .forget
        }

        // nothing was taken away yet
        if entryIsOn {
            return hide(card: card)
        }
        return .nothing
    }

    // The ipv6 resolvers of the card are taken away.
    //
    // The card keeps the ipv4 ones: they are the ones the provider of the
    // app takes into the tunnel, and a card without a resolver of its own
    // would have no way out to the names at all.
    private static func hide(card: Card) -> Plan {
        let ipv4 = card.servers.filter { !isIPv6($0) }
        let ipv6 = card.servers.filter { isIPv6($0) }
        // there is nothing to take away
        guard !ipv6.isEmpty else { return .nothing }
        // a card that has no ipv4 resolver would lose its way out to the
        // names: the names would not be asked at all
        guard !ipv4.isEmpty else { return .nothing }
        let memory = Memory(service: card.service,
                            interface: card.interface,
                            original: card.servers,
                            fromDHCP: card.fromDHCP,
                            hidden: ipv4)
        return .hide(keep: ipv4, memory: memory)
    }

    // Whether an address is an ipv6 one.
    //
    // The address is the text of the machine, and the text is all there is:
    // an ipv6 address has a colon in it and an ipv4 one has not.
    static func isIPv6(_ address: String) -> Bool {
        return address.contains(":")
    }

    // MARK: - the machine

    // Where the helper remembers what it took away.
    //
    // The file is in /var/db and not in /var/run: the setting of the
    // resolvers of a card is kept by the system when the machine is shut down
    // and started again, and a memory that is gone would leave the card of the
    // machine without its ipv6 resolver for ever.
    static let memoryPath = "/var/db/com.sdpong.proxiroute.resolvers"

    // The card of the machine that carries the questions of the machine.
    //
    // It is the card that has the way out to the internet, and it is the card
    // whose resolvers the machine asks.
    static func theCard() -> Card? {
        guard let interface = theInterfaceOfTheWayOut() else { return nil }
        guard let service = theService(of: interface) else { return nil }
        let set = theSetResolvers(of: service)
        let servers = set.isEmpty ? theResolversOfTheSystem() : set
        return Card(service: service, interface: interface, servers: servers, fromDHCP: set.isEmpty)
    }

    // The card that has the way out to the internet.
    private static func theInterfaceOfTheWayOut() -> String? {
        guard let answer = ToolRunner.run("/sbin/route", ["-n", "get", "default"]) else { return nil }
        for line in answer.text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("interface:") else { continue }
            let name = trimmed.replacingOccurrences(of: "interface:", with: "")
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return name }
        }
        return nil
    }

    // The service of a card.
    //
    // The services of the machine are named by the person, and the card is
    // named by the system: the list of the services says which card every
    // one of them is on.
    static func theService(of interface: String) -> String? {
        guard let answer = ToolRunner.run("/usr/sbin/networksetup", ["-listnetworkserviceorder"]) else { return nil }
        return theService(in: answer.text, of: interface)
    }

    // The service of a card, out of the list of the services.
    //
    // The list looks like this:
    //
    //   (4) Wi-Fi
    //   (Hardware Port: Wi-Fi, Device: en0)
    //
    // The name of the service is behind a number, and the line under it says
    // which card the service is on. The line under it begins with a word and
    // not with a number, and that is how the two are told apart.
    static func theService(in list: String, of interface: String) -> String? {
        var service: String?
        for line in list.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("("), let end = trimmed.firstIndex(of: ")") {
                let number = trimmed[trimmed.index(after: trimmed.startIndex)..<end]
                if !number.isEmpty, number.allSatisfy({ $0.isNumber }) {
                    service = String(trimmed[trimmed.index(after: end)...])
                        .trimmingCharacters(in: .whitespaces)
                    continue
                }
            }
            guard trimmed.contains("Device:") else { continue }
            guard let device = trimmed.components(separatedBy: "Device:").last?
                .trimmingCharacters(in: CharacterSet(charactersIn: " )"))
                .components(separatedBy: ",").first?
                .trimmingCharacters(in: CharacterSet(charactersIn: " )")), device == interface else { continue }
            if let service, !service.isEmpty { return service }
        }
        return nil
    }

    // The resolvers that were set on a card by hand.
    //
    // A card that has none of them is given the ones the network gives it,
    // and the tool says so in words instead of naming an address.
    static func theSetResolvers(of service: String) -> [String] {
        guard let answer = ToolRunner.run("/usr/sbin/networksetup", ["-getdnsservers", service]) else { return [] }
        return theSetResolvers(in: answer.text)
    }

    // The resolvers that were set on a card, out of what the tool said.
    //
    // The words of a card that has no resolvers of its own are not addresses:
    // the tool says so instead of naming one, and the sentence has spaces in
    // it - an address has none.
    static func theSetResolvers(in text: String) -> [String] {
        var out: [String] = []
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard !trimmed.contains(" ") else { continue }
            guard trimmed.contains(".") || trimmed.contains(":") else { continue }
            out.append(trimmed)
        }
        return out
    }

    // The resolvers the machine is given right now.
    //
    // The file of the machine is what a program of the machine reads, and it
    // is written by the system out of the resolvers of the card.
    static func theResolversOfTheSystem() -> [String] {
        guard let answer = ToolRunner.run("/bin/cat", ["/etc/resolv.conf"]) else { return [] }
        return theResolvers(in: answer.text)
    }

    // The resolvers of the machine, out of the file of the machine.
    static func theResolvers(in text: String) -> [String] {
        var out: [String] = []
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("nameserver") else { continue }
            let address = trimmed.replacingOccurrences(of: "nameserver", with: "")
                .trimmingCharacters(in: .whitespaces)
            if !address.isEmpty { out.append(address) }
        }
        return out
    }

    // Sets the resolvers of a card.
    //
    // The empty list is the card of the machine that has no resolvers of its
    // own: the ones the network gives it are used again.
    @discardableResult
    static func setResolvers(_ servers: [String], of service: String) -> Bool {
        var arguments = ["-setdnsservers", service]
        arguments.append(contentsOf: servers.isEmpty ? ["empty"] : servers)
        guard let answer = ToolRunner.run("/usr/sbin/networksetup", arguments) else { return false }
        return answer.status == 0
    }

    // MARK: - the memory

    // What the helper remembers.
    static func readMemory() -> Memory? {
        guard let data = FileManager.default.contents(atPath: memoryPath) else { return nil }
        guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let service = parsed["service"] as? String,
              let interface = parsed["interface"] as? String,
              let original = parsed["original"] as? [String],
              let hidden = parsed["hidden"] as? [String] else { return nil }
        let fromDHCP = parsed["fromDHCP"] as? Bool ?? false
        return Memory(service: service, interface: interface, original: original,
                      fromDHCP: fromDHCP, hidden: hidden)
    }

    // What the helper remembers is written down.
    //
    // It is written down before the card is changed: a helper that dies
    // between the two would take the resolvers of the machine away and
    // forget what they were.
    static func writeMemory(_ memory: Memory) -> Bool {
        let parsed: [String: Any] = [
            "service": memory.service,
            "interface": memory.interface,
            "original": memory.original,
            "fromDHCP": memory.fromDHCP,
            "hidden": memory.hidden
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: parsed, options: [.prettyPrinted]) else {
            return false
        }
        do {
            try data.write(to: URL(fileURLWithPath: memoryPath), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: memoryPath)
            return true
        } catch {
            return false
        }
    }

    // What the helper remembers is thrown away.
    static func forgetMemory() {
        try? FileManager.default.removeItem(atPath: memoryPath)
    }
}
