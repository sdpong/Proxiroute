import Foundation

// The proxies a dns question may go through.
//
// The list of a profile holds every proxy it ever knew. Most of them are in no
// rule at all: a rule names the proxy that the traffic of a program or of a
// host goes through, and a proxy that no rule names is not used by the traffic
// of the machine.
//
// A dns question is traffic too. It goes out through the proxy that carries
// the traffic, so the servers the dns proxy may use are the ones the rules
// name - and a proxy that no rule names is not one of them, whether it is
// there or not.
//
// A rule that names a chain names the way out: the last proxy of the chain is
// the one that faces the internet, and it is the one that can ask a resolver
// out there. A proxy in the middle of the chain is a stop on the way, and a
// question asked there would be answered in the wrong place.
//
// Both the app and the extension build their list here: the app writes it into
// the configuration of the dns proxy, and the extension writes it into the
// container the dns proxy reads it back from. One rule, two places.
enum RelaySelection {
    // A proxy of the profile, as far as a dns question is concerned.
    struct Proxy {
        let id: String
        let type: String
        let host: String
        let port: Int
        let username: String
        let password: String
    }

    // The prefix a rule uses to point at a chain.
    //
    // The app has it as ProxyChain.actionPrefix and the extension as
    // ChainAction.prefix; this is the one place it is written down.
    static let chainPrefix = "chain:"

    // The ids of the proxies a dns question may go through.
    //
    // The actions are the actions of the rules that are on, and the proxy of
    // the global mode when it is on. The chains are the chains of the profile:
    // the id of a chain and the proxies it walks through, in order.
    //
    // The known are the proxies the profile has. A name that is no proxy is
    // not in the answer: "DIRECT" and "BLOCK" name no proxy, and a chain
    // that does not exist names none either.
    static func proxyIds(actions: [String],
                         chains: [String: [String]],
                         among known: Set<String>) -> Set<String> {
        var out = Set<String>()
        for action in actions {
            let action = action.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !action.isEmpty else { continue }
            if action.hasPrefix(chainPrefix) {
                let id = String(action.dropFirst(chainPrefix.count))
                // the way out of the chain
                guard let exit = chains[id]?.last, known.contains(exit) else { continue }
                out.insert(exit)
                continue
            }
            guard known.contains(action) else { continue }
            out.insert(action)
        }
        return out
    }

    // The servers a dns question may go through, in the form the dns proxy
    // provider reads them.
    //
    // Only a socks5 server can: an http proxy has no way to carry a datagram,
    // so it is of no use for a question that goes out as one.
    //
    // Only the proxies the actions name are on the list. The actions are the
    // actions of the rules that are on, and the proxy of the global mode when
    // it is on.
    static func wire(_ proxies: [Proxy],
                      chains: [String: [String]],
                      actions: [String]) -> [[String: Any]] {
        let known = Set(proxies.map { $0.id })
        let selected = RelaySelection.proxyIds(actions: actions, chains: chains, among: known)
        var out: [[String: Any]] = []
        for proxy in proxies where selected.contains(proxy.id) {
            guard proxy.type.lowercased() == "socks5" else { continue }
            out.append([
                "id": proxy.id,
                "host": proxy.host,
                "port": proxy.port,
                "username": proxy.username,
                "password": proxy.password
            ])
        }
        return out
    }
}
