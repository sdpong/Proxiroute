// Does a long-lived process see a value that another process writes, when it
// reads it the way the app reads it?
//
// The app that restarts the tunnel reads "proxyRules" with
// UserDefaults.standard. That is NSUserDefaults, and it keeps its own copy of
// what it has read. The question is therefore not whether the value is on the
// disk, but whether the copy that is already in the process is let go of.
//
// The test uses a domain of its own, so that nothing of the person is
// touched. The way of reading is the one of the app: NSUserDefaults, through
// a suite.
//
//   swift tools/nsdefaults_visibility_probe.swift <seconds>

import Foundation

let domain = "com.sdpong.prnsprobe"
let key = "probeValue"

let seconds = Double(CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "20") ?? 20

// The app reads through UserDefaults.standard, and a suite is the way to
// point that same machinery at a domain of this test.
let defaults = UserDefaults(suiteName: domain)!

// The first read: the value is there.
let first = defaults.integer(forKey: key)
print("first read: \(first)")

// Wait for the other side to write a new value.
Thread.sleep(forTimeInterval: seconds)

// The second read: the same process, the same UserDefaults, nothing asked to
// be reloaded.
let second = defaults.integer(forKey: key)
print("second read: \(second)")
print(second == first + 1
    ? "RESULT: NSUserDefaults lets go of what another process wrote"
    : "RESULT: NSUserDefaults kept what it had read before (the change did not arrive)")

// Leave the domain as it was.
defaults.set(first, forKey: key)
defaults.synchronize()
