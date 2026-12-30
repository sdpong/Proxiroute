import Foundation
import Combine

// The settings of Wi-Fi Calling in the gateway mode.
//
// The datagrams of UDP 500/4500 from the one phone are taken by the rules of
// the gateway and go by the same rules as the rest of the traffic. There is
// no listener of its own and the proxy server mode has no Wi-Fi Calling.
@MainActor
final class WfcController: ObservableObject {

    @Published private(set) var isEnabled: Bool
    @Published private(set) var settings: WfcSettings

    init() {
        let loaded = WfcSettings.load()
        settings = loaded
        isEnabled = loaded.enabled
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        settings.enabled = enabled
        settings.save()
        AppLog.write(enabled ? "Wi-Fi Calling gateway forwarding is enabled"
                             : "Wi-Fi Calling gateway forwarding is disabled")
    }

    @discardableResult
    func apply(_ newSettings: WfcSettings) -> Bool {
        var updated = newSettings.normalized()
        updated.enabled = isEnabled
        if let problem = updated.problem() {
            AppLog.write("The Wi-Fi Calling settings were not saved: \(WfcController.message(for: problem))", level: "ERROR")
            return false
        }
        settings = updated
        settings.save()
        return true
    }

    private static func message(for problem: WfcSettingsProblem) -> String {
        switch problem {
        case .clientAddress:
            return L10n.t("Enter the IPv4 address of the phone for Wi-Fi Calling.")
        }
    }
}
