// Turns the probe rule off or on.
//
// Only the key that holds the list is written, and it is written with the
// three-argument call, so that the daemon is told and the change is really
// on disk. The list of the profile that is active is written as well, because
// the working key is a copy of it: a rule that is only in the working key is
// gone when the person switches to another profile and back.
//
//   swift tools/toggle_probe_rule.swift on|off

import Foundation

let appID = "com.sdpong.ProxiRoute" as CFString
let probeName = "zzPrProbe9x7 BLOCK probe"

func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(("probe: " + message + "\n").data(using: .utf8)!)
    exit(code)
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fail("usage: toggle_probe_rule on|off", 2)
}
let wanted = arguments[1]
guard wanted == "on" || wanted == "off" else {
    fail("the switch is on or off", 2)
}
let enabled = (wanted == "on")

guard let active = CFPreferencesCopyAppValue("activeProfile" as CFString, appID) as? String,
      !active.isEmpty else {
    fail("cannot read activeProfile", 3)
}

// Writes one key and tells the daemon about it.
func write(_ key: String, _ list: [[String: Any]]) {
    CFPreferencesSetAppValue(key as CFString, list as NSArray, appID)
    guard CFPreferencesAppSynchronize(appID) else {
        fail("the daemon did not take \(key)", 5)
    }
}

func flip(_ list: [[String: Any]], where key: String) -> [[String: Any]]? {
    var found = false
    var out: [[String: Any]] = []
    for rule in list {
        var rule = rule
        if (rule["name"] as? String) == probeName {
            found = true
            rule["enabled"] = enabled
        }
        out.append(rule)
    }
    if !found { return nil }
    write(key, out)
    return out
}

guard let working = CFPreferencesCopyAppValue("proxyRules" as CFString, appID) as? [[String: Any]] else {
    fail("cannot read proxyRules", 4)
}
print("the working key holds \(working.count) rule(s)")
guard flip(working, where: "proxyRules") != nil else {
    fail("the probe rule is not in the working key", 6)
}

let snapshotKey = "profile.\(active).proxyRules"
if let snapshot = CFPreferencesCopyAppValue(snapshotKey as CFString, appID) as? [[String: Any]] {
    print("the snapshot held \(snapshot.count) rule(s)")
    if flip(snapshot, where: snapshotKey) == nil {
        print("the probe rule is not in the snapshot")
    }
}
print("the probe rule is now \(wanted)")
print("done")
