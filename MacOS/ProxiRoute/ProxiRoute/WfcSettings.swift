import Foundation

enum WfcSettingsProblem: Equatable {
    case clientAddress
}

// The settings of the Wi-Fi Calling redirect in the proxy server mode.
struct WfcSettings: Codable, Equatable {
    var enabled: Bool = false
    var clientAddress: String = ""

    static let storageKey = "wfcSettings"

    enum CodingKeys: String, CodingKey {
        case enabled
        case clientAddress
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        clientAddress = try container.decodeIfPresent(String.self, forKey: .clientAddress) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(clientAddress, forKey: .clientAddress)
    }

    static func load(from defaults: UserDefaults = .standard) -> WfcSettings {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(WfcSettings.self, from: data) else {
            return WfcSettings()
        }
        return decoded
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: WfcSettings.storageKey)
    }

    func normalized() -> WfcSettings {
        var copy = self
        copy.clientAddress = clientAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        return copy
    }

    static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [UInt8] = []
        for part in parts {
            guard let value = UInt8(String(part)) else { return false }
            octets.append(value)
        }
        guard octets[0] != 0, octets[0] < 224 else { return false }
        if octets[0] == 127 { return false }
        return true
    }

    func problem() -> WfcSettingsProblem? {
        guard WfcSettings.isIPv4(clientAddress) else { return .clientAddress }
        return nil
    }
}
