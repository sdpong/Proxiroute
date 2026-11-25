import Foundation

// The book of the resolvers of the card of the machine.
//
// The round 88 found the state that the round 87 did not cover: the entry of
// the dns proxy was on, the provider was there, and the names of the machine
// went out of the machine in plain text anyway.
//
// It was measured on the twenty sixth of November 2026 on this machine. The
// provider of the dns proxy takes the questions that go to an ipv4 resolver
// into the tunnel, and the ones that go to an ipv6 resolver are not taken:
// they go out to the router in plain text, with the names in them. The
// capture of the round has them on the wire - "play.google.com",
// "ssl.gstatic.com", "apple.com" - next to the questions that never left the
// machine.
//
// So the card of the machine must not be given the ipv6 resolver while the
// entry is on. The helper of the gateway mode takes it away and puts it back.
//
// The rules that are checked here:
//   - the entry is on and the card has an ipv6 resolver: the ipv6 resolver is
//     taken away, and the ipv4 one is kept - it is the one the provider takes
//     into the tunnel
//   - the card that has no ipv6 resolver: nothing is to be done
//   - the card that has no ipv4 resolver: nothing is to be done either - a
//     card without a resolver of its own has no way out to the names
//   - the entry is off and nothing was taken away: nothing is to be done
//   - the entry goes off after the ipv6 resolver was taken away: the card is
//     given the resolvers it had, and the ones of the network when it had
//     none of its own
//   - the entry is on and the ipv6 resolver is already away: nothing is to be
//     done - the work is not done twice
//   - the card is not the one the helper set any more: the memory of what was
//     taken away is dropped, and the card is left alone
//   - the card is not the one the helper set any more and the entry is on:
//     the ipv6 resolver is taken away again, and what is remembered is what
//     the card has now

func check(_ condition: Bool, _ what: String) {
    if condition {
        print("  ok   \(what)")
    } else {
        print("  FAIL \(what)")
        exit(1)
    }
}

setvbuf(stdout, nil, _IONBF, 0)

print("dns resolvers tests:")

// ---------------------------------------------------------------- the addresses

check(DNSResolvers.isIPv6("fd46:f2b5:48cc::1"), "fd46:f2b5:48cc::1 is an ipv6 address")
check(DNSResolvers.isIPv6("2001:db8::1"), "2001:db8::1 is an ipv6 address")
check(!DNSResolvers.isIPv6("192.168.254.254"), "192.168.254.254 is not an ipv6 address")
check(!DNSResolvers.isIPv6(""), "nothing is not an ipv6 address")
check(DNSResolvers.isIPv6("::1"), "::1 is an ipv6 address")

// ---------------------------------------------------------------- the card of the machine

func card(_ servers: [String], fromDHCP: Bool = false) -> DNSResolvers.Card {
    return DNSResolvers.Card(service: "Wi-Fi", interface: "en0",
                              servers: servers, fromDHCP: fromDHCP)
}

let both = card(["192.168.254.254", "fd46:f2b5:48cc::1"], fromDHCP: true)
let onlyIPv4 = card(["192.168.254.254"], fromDHCP: false)
let onlyIPv6 = card(["fd46:f2b5:48cc::1"], fromDHCP: true)

// ---------------------------------------------------------------- the entry is on

switch DNSResolvers.plan(entryIsOn: true, card: both, memory: nil) {
case .hide(let keep, let memory):
    check(keep == ["192.168.254.254"], "the ipv4 resolver is kept")
    check(memory.original == ["192.168.254.254", "fd46:f2b5:48cc::1"],
          "what the card had is remembered")
    check(memory.fromDHCP, "the resolvers came from the network")
    check(memory.hidden == ["192.168.254.254"], "what the card is given instead is remembered")
    check(memory.service == "Wi-Fi", "the service of the card is remembered")
    check(memory.interface == "en0", "the card is remembered")
default:
    check(false, "the entry is on and the card has an ipv6 resolver: it is taken away")
}

check(DNSResolvers.plan(entryIsOn: true, card: onlyIPv4, memory: nil) == .nothing,
      "the card has no ipv6 resolver: nothing is to be done")
check(DNSResolvers.plan(entryIsOn: true, card: onlyIPv6, memory: nil) == .nothing,
      "the card has no ipv4 resolver: nothing is to be done")
check(DNSResolvers.plan(entryIsOn: true, card: nil, memory: nil) == .nothing,
      "there is no card: nothing is to be done")

// ---------------------------------------------------------------- the entry is off

check(DNSResolvers.plan(entryIsOn: false, card: both, memory: nil) == .nothing,
      "the entry is off and nothing was taken away: nothing is to be done")
check(DNSResolvers.plan(entryIsOn: false, card: nil, memory: nil) == .nothing,
      "the entry is off and there is no card: nothing is to be done")

// ---------------------------------------------------------------- the way back

let memory = DNSResolvers.Memory(service: "Wi-Fi", interface: "en0",
                                  original: ["192.168.254.254", "fd46:f2b5:48cc::1"],
                                  fromDHCP: true, hidden: ["192.168.254.254"])

switch DNSResolvers.plan(entryIsOn: false, card: onlyIPv4, memory: memory) {
case .restore(let back):
    check(back == memory, "the entry goes off: the card is given the resolvers it had")
    check(back.original.contains("fd46:f2b5:48cc::1"),
          "the ipv6 resolver of the router is put back")
default:
    check(false, "the entry goes off after the ipv6 resolver was taken away: it is put back")
}

check(DNSResolvers.plan(entryIsOn: true, card: onlyIPv4, memory: memory) == .nothing,
      "the entry is on and the ipv6 resolver is already away: nothing is to be done")

// ---------------------------------------------------------------- the card of somebody else

let other = card(["10.0.0.53", "fd00::53"], fromDHCP: true)

check(DNSResolvers.plan(entryIsOn: false, card: other, memory: memory) == .forget,
      "the card is not the one the helper set and the entry is off: the memory is dropped")

switch DNSResolvers.plan(entryIsOn: true, card: other, memory: memory) {
case .hide(let keep, let fresh):
    check(keep == ["10.0.0.53"], "the card is not the one the helper set: the ipv6 resolver is taken away again")
    check(fresh.original == ["10.0.0.53", "fd00::53"], "what the card has now is remembered")
    check(fresh.hidden == ["10.0.0.53"], "what the card is given instead is remembered now")
default:
    check(false, "the card is not the one the helper set and the entry is on: it is taken away again")
}

// ---------------------------------------------------------------- the list of the services

// The list of the services of the machine looks like this. The line under the
// name of a service says which card it is on, and it begins with a word and
// not with a number: that is how the two are told apart.
let list = """
An asterisk (*) denotes that a network service is disabled.
(1) USB 10/100 LAN
(Hardware Port: USB 10/100 LAN, Device: en7)

(2) USB 10/100/1000 LAN
(Hardware Port: USB 10/100/1000 LAN, Device: en9)

(3) AX88179A
(Hardware Port: AX88179A, Device: en11)

(4) Wi-Fi
(Hardware Port: Wi-Fi, Device: en0)

(5) Thunderbolt Bridge
(Hardware Port: Thunderbolt Bridge, Device: bridge0)
"""

check(DNSResolvers.theService(in: list, of: "en0") == "Wi-Fi",
      "the service of en0 is Wi-Fi")
check(DNSResolvers.theService(in: list, of: "en7") == "USB 10/100 LAN",
      "the service of en7 is the first one")
check(DNSResolvers.theService(in: list, of: "en11") == "AX88179A",
      "the service of en11 is the third one")
check(DNSResolvers.theService(in: list, of: "en4") == nil,
      "a card that is not in the list has no service")
check(DNSResolvers.theService(in: list, of: "bridge0") == "Thunderbolt Bridge",
      "the service of bridge0 is the last one")

// ---------------------------------------------------------------- the words of the tools

check(DNSResolvers.theSetResolvers(in: "There aren't any DNS Servers set on Wi-Fi.") == [],
      "a card that has no resolvers of its own has none that were set")
check(DNSResolvers.theSetResolvers(in: "192.168.254.254\nfd46:f2b5:48cc::1") == ["192.168.254.254", "fd46:f2b5:48cc::1"],
      "the resolvers that were set are read")
check(DNSResolvers.theSetResolvers(in: "  192.168.254.254  ") == ["192.168.254.254"],
      "the spaces around an address are not part of it")
check(DNSResolvers.theResolvers(in: """
#
# macOS Notice
#
search lan
nameserver 192.168.254.254
nameserver fd46:f2b5:48cc::1
""") == ["192.168.254.254", "fd46:f2b5:48cc::1"],
      "the resolvers of the machine are read out of the file of the machine")
check(DNSResolvers.theResolvers(in: "search lan\n") == [],
      "a file without a nameserver line has no resolvers")

// ---------------------------------------------------------------- the card of the machine itself

// The card of a machine that has no resolvers of its own is given the ones
// the network gives it, and that is what the helper puts back.
let byHand = DNSResolvers.Memory(service: "Wi-Fi", interface: "en0",
                                 original: ["192.168.254.254", "fd46:f2b5:48cc::1"],
                                 fromDHCP: false, hidden: ["192.168.254.254"])
switch DNSResolvers.plan(entryIsOn: false, card: onlyIPv4, memory: byHand) {
case .restore(let back):
    check(back.fromDHCP == false, "the resolvers were set by hand")
    check(back.original.count == 2, "both of them are put back")
default:
    check(false, "the card is given the resolvers it had")
}

// ---------------------------------------------------------------- the memory of the helper

// The memory is a file of the machine, and it is written down before the card
// is changed: a helper that dies between the two would take the resolvers
// away and forget what they were.
check(DNSResolvers.memoryPath.hasPrefix("/var/db/"),
      "the memory of the helper is in a place that survives the machine being shut down")

// ---------------------------------------------------------------- what the window says

check(DNSResolverState.from(nil) == .noHelper,
      "a helper that is not there: the window says the names go out in plain text")
check(DNSResolverState.from(GatewayProtocol.Response.success()) == .unknown,
      "a helper that did not say: the window does not guess")

var takenAway = GatewayProtocol.Response.success()
takenAway.resolversHidden = true
check(DNSResolverState.from(takenAway) == .takenAway,
      "the ipv6 resolver is taken away")

var inPlace = GatewayProtocol.Response.success()
inPlace.resolversHidden = false
check(DNSResolverState.from(inPlace) == .inPlace,
      "the card is given the resolvers it had")
check(DNSResolverState.takenAway.leaksOverIPv6 == false,
      "the ipv6 resolver is taken away: the names do not go out over ipv6")
check(DNSResolverState.inPlace.leaksOverIPv6 == true,
      "the card is given its resolvers: the names go out over ipv6")
check(DNSResolverState.noHelper.leaksOverIPv6 == true,
      "there is no helper: the names go out over ipv6")
check(DNSResolverState.unknown.leaksOverIPv6 == true,
      "the state is not known: the window does not say that the names are safe")

// ---------------------------------------------------------------- the helper that is not there

// A helper that is not there at all is a different thing from a helper that
// could not do what it was asked: the card of the machine is left alone, and
// the window says that the names go out in plain text over ipv6.
let missing = GatewayHelperClient.Result(
    response: GatewayProtocol.Response.failure(message: "The helper is not answering."),
    failure: GatewayHelperClient.notInstalledMessage)
check(missing.helperIsNotThere, "a helper that is not installed is told apart")
check(!missing.ok, "a helper that is not there did not do what it was asked")
let busy = GatewayHelperClient.Result(
    response: GatewayProtocol.Response.failure(message: "The helper did not answer."),
    failure: "The helper did not answer.")
check(!busy.helperIsNotThere, "a helper that is busy is not a helper that is not there")
check(GatewayHelperClient.Result(response: GatewayProtocol.Response.success(), failure: nil).helperIsNotThere == false,
      "a helper that answered is not a helper that is not there")

// ---------------------------------------------------------------- the words of the window

check(!DNSResolverState.takenAway.title.isEmpty, "the state of the resolvers has a title")
check(!DNSResolverState.takenAway.detail.isEmpty, "the state of the resolvers has words")
check(DNSResolverState.takenAway.detail.contains("IPv4"),
      "the window says that the names are asked of the ipv4 resolver only")

print("dns resolvers tests: done")
