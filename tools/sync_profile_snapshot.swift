// Puts the probe rule into the snapshot of the active profile as well.
//
// The live "proxyRules" key is a copy of the lists of the profile that is
// active. When the person switches to another profile and back, the copy is
// made again from the snapshot of the profile, and a rule that is only in the
// working key is gone.
//
// So the same list goes into both places: the working key and the snapshot of
// the profile that is active.
//
//   swift tools/sync_profile_snapshot.swift

import Foundation

let appID = "com.sdpong.ProxiRoute" as CFString

func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(("probe: " + message + "\n").data(using: .utf8)!)
    exit(code)
}

guard let active = CFPreferencesCopyAppValue("activeProfile" as CFString, appID) as? String,
      !active.isEmpty else {
    fail("cannot read activeProfile", 2)
}
print("active profile: \(active)")

guard let rules = CFPreferencesCopyAppValue("proxyRules" as CFString, appID) as? [[String: Any]] else {
    fail("cannot read proxyRules", 3)
}
print("the working key holds \(rules.count) rule(s)")

let snapshotKey = "profile.\(active).proxyRules" as CFString
if let old = CFPreferencesCopyAppValue(snapshotKey, appID) as? [[String: Any]] {
    print("the snapshot held \(old.count) rule(s)")
} else {
    print("the snapshot was not there")
}

CFPreferencesSetAppValue(snapshotKey, rules as NSArray, appID)
guard CFPreferencesAppSynchronize(appID) else {
    fail("the daemon did not take the value", 5)
}
print("the snapshot now holds \(rules.count) rule(s)")
