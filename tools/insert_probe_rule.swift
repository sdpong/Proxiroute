// Inserts the probe rule into the proxyRules key of the app's preferences.
//
// Only the "proxyRules" key is written. Everything else in the domain is left
// alone, and the file is written through CFPreferences so that the daemon of
// the system (cfprefsd) is the one that holds it, the same way the app reads
// it.
//
// The rule goes in at the top of the list: the extension walks the list from
// the top and the first rule that matches decides, and the window shows only
// the first rows of the table, so a rule that stands further down is not even
// there to be looked at.
//
//   swift tools/insert_probe_rule.swift

import Foundation

let appID = "com.sdpong.ProxiRoute" as CFString
let key = "proxyRules" as CFString

// The name of the probe program, and the action the rule carries.
let probeName = "zzPrProbe9x7"

func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(("probe: " + message + "\n").data(using: .utf8)!)
    exit(code)
}

// Read what is saved right now.
guard let raw = CFPreferencesCopyAppValue(key, appID) as? [[String: Any]] else {
    fail("cannot read proxyRules", 2)
}
print("read \(raw.count) rule(s)")

// The list has to have one "Default", and the probe must not be in it yet.
let defaults = raw.filter { ($0["name"] as? String) == "Default" }
guard defaults.count == 1 else {
    fail("there are \(defaults.count) rules named Default, there has to be one", 3)
}

if raw.contains(where: { (($0["processNames"] as? String) ?? "").contains(probeName) }) {
    fail("a rule that names \(probeName) is already in the list", 4)
}

// The rule itself. The fields are the ones the app writes (ProxyRule.toDict).
let probe: [String: Any] = [
    "localId": UUID().uuidString,
    "name": "\(probeName) BLOCK probe",
    "processNames": probeName,
    "targetHosts": "",
    "targetPorts": "",
    "protocol": "TCP",
    "action": "BLOCK",
    "enabled": true
]

var rules = raw
rules.insert(probe, at: 0)

// Write it back: one key, through the daemon of the system.
CFPreferencesSetAppValue(key, rules as NSArray, appID)
guard CFPreferencesAppSynchronize(appID) else {
    fail("the daemon did not take the value", 5)
}

print("wrote \(rules.count) rule(s)")
print("the probe rule stands at index 0")
print("localId \(probe["localId"] as? String ?? "?")")
