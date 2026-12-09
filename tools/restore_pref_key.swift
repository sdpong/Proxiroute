// Puts one key of the preferences back to the value it had before.
//
// The snapshot of the active profile is restored from a file that was taken
// before anything was changed. Nothing else is touched.
//
//   swift tools/restore_pref_key.swift <file.plist> <key>

import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write("usage: restore_pref_key <file.plist> <key>\n".data(using: .utf8)!)
    exit(2)
}
let file = arguments[1]
let key = arguments[2]

let appID = "com.sdpong.ProxiRoute" as CFString

guard let data = FileManager.default.contents(atPath: file) else {
    FileHandle.standardError.write("cannot read \(file)\n".data(using: .utf8)!)
    exit(3)
}
guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      let old = plist[key] else {
    FileHandle.standardError.write("the file does not hold \(key)\n".data(using: .utf8)!)
    exit(4)
}

let description = (old as? [Any])?.count ?? 1
print("restoring \(key): \(description) entries")

CFPreferencesSetAppValue(key as CFString, old as CFPropertyList, appID)
guard CFPreferencesAppSynchronize(appID) else {
    FileHandle.standardError.write("the daemon did not take the value\n".data(using: .utf8)!)
    exit(5)
}
print("done")
