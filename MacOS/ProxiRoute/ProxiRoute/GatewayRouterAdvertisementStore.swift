import Foundation

// Where the IPv6 Router Advertisement settings of this machine are kept.
//
// The settings are a setting of the machine and not of a profile: they say
// which clients of the network are told that this machine is their IPv6
// default router. They are stored under a key of their own beside the access
// policy, so that the routing options and the profiles keep their shape.
//
// A stored value that cannot be read is the old behaviour: no Router
// Advertisement is sent and no client is named.
enum GatewayRouterAdvertisementStore {

    static let storageKey = "gatewayRouterAdvertisement"

    static func load(from defaults: UserDefaults = .standard) -> GatewayProtocol.RouterAdvertisement {
        guard let data = defaults.data(forKey: storageKey),
              let stored = try? JSONDecoder().decode(GatewayProtocol.RouterAdvertisement.self, from: data) else {
            return GatewayProtocol.RouterAdvertisement(enabled: false, clients: [])
        }
        // The clients are normalized on the way in, so that a value written
        // by hand or by an older build is read the same way as one that was
        // typed in the window.
        let clients = IPv6RouterAdvertisement.clientTexts(from: stored.clients.joined(separator: "\n"))
        return GatewayProtocol.RouterAdvertisement(enabled: stored.enabled, clients: clients)
    }

    static func save(_ settings: GatewayProtocol.RouterAdvertisement, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: storageKey)
    }

    // The clients as they are typed in the window: one per line, or
    // separated by commas. Only valid clients are kept, normalized and
    // without duplicates; invalid lines are shown by invalidClients.
    static func parseClients(_ text: String) -> [String] {
        return IPv6RouterAdvertisement.clientTexts(from: text)
    }

    static func formatClients(_ clients: [String]) -> String {
        let parsed = IPv6RouterAdvertisement.parseClients(clients.joined(separator: "\n"))
        return IPv6RouterAdvertisement.formatClients(parsed)
    }

    static func invalidClients(_ text: String) -> [String] {
        return IPv6RouterAdvertisement.invalidClientTexts(text)
    }
}
