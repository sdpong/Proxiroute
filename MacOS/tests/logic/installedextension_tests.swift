import Foundation
import SystemExtensions

// Whether the app asks macOS for its system extension again.
//
// The rule: it asks when the extension of this build is not in the system,
// and it does not ask when it is.
//
// Why it matters: asking again does not update the record that is already
// there. macOS makes a new one, under a new folder in
// /Library/SystemExtensions, and the old one is marked "terminated waiting
// to uninstall on reboot". The records pile up, and the network
// configuration of the app can end up bound to one that is on its way out,
// so macOS says "the VPN app used by this configuration is not installed" and
// nothing is proxied.
//
// The state comes from macOS itself, through the request that asks for the
// properties of the installed extensions. That request changes nothing.
//
// Compiled as main.swift by run.sh.

var fails = 0
func check(_ name: String, _ ok: Bool) {
    if ok {
        print("  ok   \(name)")
    } else {
        fails += 1
        print("FAIL \(name)")
    }
}

// The answer of macOS is turned into the answer of the app.
//
// The turning is what the app relies on, so it is what is checked here. The
// properties of macOS are read-only, so the judgement about a record is
// what is checked, and the answer of the app is built out of it.
func information(current: Int, stale: Int, total: Int) -> InstalledExtension.Information {
    var information = InstalledExtension.Information()
    information.isCurrent = current > 0
    information.hasStaleRecord = stale > 0
    information.recordCount = total
    return information
}

// the extension of this build is in the system and in use: no request
let onlyCurrent = information(current: 1, stale: 0, total: 1)
check("the extension of this build is in use: no request is needed",
      !onlyCurrent.needsActivationRequest)
check("the extension of this build is in use: it is the current one",
      onlyCurrent.isCurrent)
check("the extension of this build is in use: there is no old record",
      !onlyCurrent.hasStaleRecord)

// the extension is not in the system: the request is made
let missing = information(current: 0, stale: 0, total: 0)
check("the extension is not in the system: the request is made",
      missing.needsActivationRequest)

// the extension is there but it is on its way out: the request is made
let uninstalling = information(current: 0, stale: 1, total: 1)
check("the extension is on its way out: the request is made",
      uninstalling.needsActivationRequest)
check("the extension is on its way out: it is an old record",
      uninstalling.hasStaleRecord)

// this build is in use and an old record is on its way out: no request
let both = information(current: 1, stale: 1, total: 2)
check("this build is in use and an old record is there: no request is needed",
      !both.needsActivationRequest)
check("this build is in use and an old record is there: the old record is seen",
      both.hasStaleRecord)
check("this build is in use and an old record is there: both are counted",
      both.recordCount == 2)

// the bundle id of the extension is the one the system knows
check("the bundle id of the extension is the one of the system",
      InstalledExtension.bundleIdentifier == "com.sdpong.proxiroute.extension")

// The judgement about a record of macOS.
//
// A record that is in use is enabled, is not waiting for the approval of the
// person and is not on its way out.
check("the record of the system is read as the one that is in use",
      InstalledExtension.isInUse(enabled: true, awaitingApproval: false, uninstalling: false))
check("a record that waits for the approval is not the one that is in use",
      !InstalledExtension.isInUse(enabled: true, awaitingApproval: true, uninstalling: false))
check("a record that is on its way out is not the one that is in use",
      !InstalledExtension.isInUse(enabled: false, awaitingApproval: false, uninstalling: true))
check("a record that is not enabled is not the one that is in use",
      !InstalledExtension.isInUse(enabled: false, awaitingApproval: false, uninstalling: false))

// The request, after the old records have been taken out of the system.
//
// This is the rule that was missing: taking the records out takes the record
// that is in use with them, because the tool of the system cannot take out
// one record of a bundle id, only all of them. So after a cleanup the
// extension is not in the system any more, and asking for it again is what
// puts it back. Skipping that ask is what left the app with no extension at
// all and no tunnel.
check("after a cleanup the extension is asked for again, even when it was in use",
      InstalledExtension.needsActivationRequest(isCurrent: true, hasStaleRecord: true, didCleanUp: true))
check("after a cleanup the extension is asked for again, even when nothing was stale",
      InstalledExtension.needsActivationRequest(isCurrent: true, hasStaleRecord: false, didCleanUp: true))
check("without a cleanup the extension that is in use is not asked for again",
      !InstalledExtension.needsActivationRequest(isCurrent: true, hasStaleRecord: false, didCleanUp: false))
check("without a cleanup an extension that is not there is asked for",
      InstalledExtension.needsActivationRequest(isCurrent: false, hasStaleRecord: false, didCleanUp: false))
check("without a cleanup a record on its way out does not make the app ask",
      !InstalledExtension.needsActivationRequest(isCurrent: true, hasStaleRecord: true, didCleanUp: false))

// The version of the extension of this build.
//
// The defect this covers: the app looked at the system, saw a record of the
// bundle id that was in use, and took it for the extension of this build. It
// never asked macOS for its own extension, so a build that brought new code
// kept running the code of the build before it - and the new build was
// measured with the old code in it.
//
// The version is what tells the two apart: macOS uses the same number when
// it asks whether the extension that is installed may be replaced.
check("a record in use of another version is not the extension of this build",
      !InstalledExtension.isCurrent(enabled: true, awaitingApproval: false, uninstalling: false,
                                    installedVersion: "20", thisBuildVersion: "21"))
check("a record in use of the same version is the extension of this build",
      InstalledExtension.isCurrent(enabled: true, awaitingApproval: false, uninstalling: false,
                                   installedVersion: "21", thisBuildVersion: "21"))
check("a record on its way out is never the extension of this build",
      !InstalledExtension.isCurrent(enabled: false, awaitingApproval: false, uninstalling: true,
                                    installedVersion: "21", thisBuildVersion: "21"))
check("a record that waits for the approval is not the extension of this build",
      !InstalledExtension.isCurrent(enabled: true, awaitingApproval: true, uninstalling: false,
                                    installedVersion: "21", thisBuildVersion: "21"))

// A version that cannot be read is not a reason to ask again.
//
// Asking for the extension on every start of the app is what made the records
// pile up. A version that cannot be read is only a reason to stop looking.
check("a version of this build that cannot be read keeps the old rule",
      InstalledExtension.isCurrent(enabled: true, awaitingApproval: false, uninstalling: false,
                                   installedVersion: "20", thisBuildVersion: nil))
check("a version in the system that cannot be read keeps the old rule",
      InstalledExtension.isCurrent(enabled: true, awaitingApproval: false, uninstalling: false,
                                   installedVersion: nil, thisBuildVersion: "21"))

// The comparison of the two versions.
check("the same version matches",
      InstalledExtension.versionsMatch(installed: "21", thisBuild: "21"))
check("another version does not match",
      !InstalledExtension.versionsMatch(installed: "20", thisBuild: "21"))
check("an empty version in the system is not a version",
      InstalledExtension.versionsMatch(installed: "", thisBuild: "21"))
check("an empty version of this build is not a version",
      InstalledExtension.versionsMatch(installed: "20", thisBuild: ""))
check("a version of this build that is not known matches",
      InstalledExtension.versionsMatch(installed: "20", thisBuild: nil))
check("a version in the system that is not known matches",
      InstalledExtension.versionsMatch(installed: nil, thisBuild: "21"))

// The app asks for the extension when the one in the system is another
// version - and that is the whole point of the comparison.
check("the app asks for the extension when the one in the system is another version",
      InstalledExtension.needsActivationRequest(isCurrent: false, hasStaleRecord: true, didCleanUp: false))
check("the app does not ask for the extension when the one in the system is this build's",
      !InstalledExtension.needsActivationRequest(isCurrent: true, hasStaleRecord: true, didCleanUp: false))

// The version is read out of the extension inside the app bundle.
let fakeBundle = FileManager.default.temporaryDirectory
    .appendingPathComponent("pr-installedext-\(UUID().uuidString)")
let fakeContents = fakeBundle.appendingPathComponent("Contents")
try? FileManager.default.createDirectory(at: fakeContents, withIntermediateDirectories: true)
if let data = try? PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "21"],
                                                  format: .xml, options: 0) {
    try? data.write(to: fakeContents.appendingPathComponent("Info.plist"))
}
check("the version of the extension is read out of the bundle",
      InstalledExtension.bundledExtensionVersion(at: fakeBundle) == "21")
check("a bundle that is not there reads as no version",
      InstalledExtension.bundledExtensionVersion(at: fakeBundle.appendingPathComponent("nowhere")) == nil)
try? FileManager.default.removeItem(at: fakeBundle)

// The folder of the extension inside the app bundle.
//
// This is the part that was broken, and the test above did not see it: the
// version was read out of a bundle that was made up by the test, and the app
// reads it out of the extension that is inside its own bundle.
//
// The extension is in Contents/Library/SystemExtensions and not in the
// resources of the app. A lookup of a resource with a subdirectory is made in
// the resources, so the folder was never found, the version of the extension
// of this build was always nil, and the app never asked macOS for the
// extension it carries: a new build kept running the code of the old one.
//
// So the folder is built out of the bundle here, with the extension in the
// place where macOS keeps it.
let realBundle = FileManager.default.temporaryDirectory
    .appendingPathComponent("pr-appbundle-\(UUID().uuidString)")
let realExtension = realBundle
    .appendingPathComponent("Contents/Library/SystemExtensions")
    .appendingPathComponent("com.sdpong.proxiroute.extension.systemextension")
try? FileManager.default.createDirectory(at: realExtension.appendingPathComponent("Contents"),
                                         withIntermediateDirectories: true)
if let data = try? PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "26"],
                                                  format: .xml, options: 0) {
    try? data.write(to: realExtension.appendingPathComponent("Contents/Info.plist"))
}
let found = InstalledExtension.embeddedExtensionURL(in: realBundle)
check("the extension inside the app bundle is found",
      found?.path == realExtension.path)
check("the version of the extension inside the app bundle is read",
      InstalledExtension.bundledExtensionVersion(at: found) == "26")
try? FileManager.default.removeItem(at: realBundle)

// The wiring: the answer of the app is built out of the version.
//
// A judgement that is never asked for is not a judgement. These lines are
// here so that the version cannot quietly go out of the code again: the
// comparison has to be the one that builds the answer, and the version has
// to be the one of the extension inside the app bundle.
func callsIt(_ source: String, _ call: String) -> Bool {
    for line in source.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        if trimmed.contains(call) { return true }
    }
    return false
}
let appSources = ProcessInfo.processInfo.environment["PROXIRoute_APP"] ?? ""
let installedExtensionSource = (try? String(contentsOfFile: appSources + "/InstalledExtension.swift",
                                             encoding: .utf8)) ?? ""
check("the answer of the app is built out of the version of the record",
      callsIt(installedExtensionSource, "versionsMatch(installed: property.bundleVersion"))
check("the version that is compared is the one of the extension in the app bundle",
      callsIt(installedExtensionSource, "thisBuildVersion: String? = bundledExtensionVersion()"))

if fails == 0 {
    print("installed extension tests: ALL PASS")
} else {
    print("installed extension tests: \(fails) FAILED")
    exit(1)
}
