// Does a long-lived process see a value that another process writes?
//
// The question matters for the tunnel restart: the app that restarts the
// tunnel reads "proxyRules" from its own UserDefaults, and the value that was
// written from the outside has to arrive there.
//
// The test uses a domain of its own, so that nothing of the person is
// touched. The mechanism is the same one for every domain: the daemon of the
// system tells the processes that something changed, and they let go of what
// they had cached.
//
//   swift tools/cache_visibility_probe.swift <seconds>

import Foundation

let domain = "com.sdpong.prcacheprobe" as CFString
let key = "probeValue" as CFString
let seconds = Double(CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "20") ?? 20

// The first read: the value is there, and the process holds it.
let first = CFPreferencesCopyAppValue(key, domain) as? Int ?? 0
print("first read: \(first)")

// Wait for the other side to write a new value.
Thread.sleep(forTimeInterval: seconds)

// The second read: the same process, the same UserDefaults, no reload asked for.
let second = CFPreferencesCopyAppValue(key, domain) as? Int ?? 0
print("second read: \(second)")
print(second == first + 1
    ? "RESULT: a long-lived process sees what another process wrote"
    : "RESULT: a long-lived process does NOT see it (the value it holds is the one it read before)")

// Leave the domain as it was.
CFPreferencesSetAppValue(key, first as NSNumber, domain)
CFPreferencesAppSynchronize(domain)
