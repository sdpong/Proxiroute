import Foundation

// Why the WLOC settings cannot be used.
enum WLocSettingsProblem: Equatable {
    case hosts
    case location
    case port
}

// The settings of the virtual PAC proxy and the WLOC location rewrite.
//
// The virtual PAC proxy has a listener of its own, so it can run beside the
// proxy server and the gateway mode.
struct WLocSettings: Codable, Equatable {
    var enabled: Bool = false
    var port: Int = 18888
    var hosts: [String] = WLocProtocol.defaultHosts
    var rewriteLocation: Bool = false
    var latitude: Double = 39.9042
    var longitude: Double = 116.4074
    var altitude: Double = 10
    var horizontalAccuracy: Int64 = 4
    var verticalAccuracy: Int64 = 10

    static let storageKey = "wlocSettings"

    enum CodingKeys: String, CodingKey {
        case enabled
        case port
        case hosts
        case rewriteLocation
        case latitude
        case longitude
        case altitude
        case horizontalAccuracy
        case verticalAccuracy
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 18888
        hosts = try container.decodeIfPresent([String].self, forKey: .hosts) ?? WLocProtocol.defaultHosts
        rewriteLocation = try container.decodeIfPresent(Bool.self, forKey: .rewriteLocation) ?? false
        latitude = try container.decodeIfPresent(Double.self, forKey: .latitude) ?? 39.9042
        longitude = try container.decodeIfPresent(Double.self, forKey: .longitude) ?? 116.4074
        altitude = try container.decodeIfPresent(Double.self, forKey: .altitude) ?? 10
        horizontalAccuracy = try container.decodeIfPresent(Int64.self, forKey: .horizontalAccuracy) ?? 4
        verticalAccuracy = try container.decodeIfPresent(Int64.self, forKey: .verticalAccuracy) ?? 10
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(port, forKey: .port)
        try container.encode(hosts, forKey: .hosts)
        try container.encode(rewriteLocation, forKey: .rewriteLocation)
        try container.encode(latitude, forKey: .latitude)
        try container.encode(longitude, forKey: .longitude)
        try container.encode(altitude, forKey: .altitude)
        try container.encode(horizontalAccuracy, forKey: .horizontalAccuracy)
        try container.encode(verticalAccuracy, forKey: .verticalAccuracy)
    }

    static func load(from defaults: UserDefaults = .standard) -> WLocSettings {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(WLocSettings.self, from: data) else {
            return WLocSettings()
        }
        return decoded
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: WLocSettings.storageKey)
    }

    func normalized() -> WLocSettings {
        var copy = self
        copy.hosts = WLocProtocol.normalizedHosts(hosts)
        return copy
    }

    func problem() -> WLocSettingsProblem? {
        guard !WLocProtocol.normalizedHosts(hosts).isEmpty,
              WLocProtocol.invalidHosts(in: hosts).isEmpty else {
            return .hosts
        }
        guard (-90...90).contains(latitude), (-180...180).contains(longitude),
              altitude.isFinite, horizontalAccuracy >= 0, verticalAccuracy >= 0 else {
            return .location
        }
        guard (1...65535).contains(port) else { return .port }
        return nil
    }

    func lockedLocation() -> WLocLockedLocation? {
        guard rewriteLocation else { return nil }
        return WLocLockedLocation(latitude: latitude,
                                  longitude: longitude,
                                  altitude: altitude,
                                  horizontalAccuracy: horizontalAccuracy,
                                  verticalAccuracy: verticalAccuracy)
    }
}
