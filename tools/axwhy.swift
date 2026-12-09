// Says why the accessibility tree of an app cannot be read.
//
// usage: axwhy <process name>
//
// The tools that read the tree hide the errors, so that a tree that is not
// there is not a crash. This one prints the error codes, so that the reason
// can be told apart: no permission, an app that does not answer, or an app
// that has no window right now.

import Foundation
import AppKit
import ApplicationServices

func describe(_ error: AXError) -> String {
    switch error.rawValue {
    case 0: return "success"
    case -1: return "failure"
    case -2: return "the api is disabled"
    case -3: return "no value"
    case -4: return "cannot complete"
    case -25200: return "not permitted"
    default: return "error \(error.rawValue)"
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    FileHandle.standardError.write("usage: axwhy <process name>\n".data(using: .utf8)!)
    exit(2)
}
let processName = arguments[1]

guard let application = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == processName }) else {
    print("the app \(processName) is not running")
    exit(1)
}
print("pid: \(application.processIdentifier)  active: \(application.isActive)  hidden: \(application.isHidden)")

let element = AXUIElementCreateApplication(application.processIdentifier)

var value: CFTypeRef?
let error = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value)
print("kAXWindowsAttribute: \(describe(error))")
if error == .success {
    let windows = (value as? [AXUIElement]) ?? []
    print("windows: \(windows.count)")
    for window in windows {
        var title: CFTypeRef?
        let titleError = AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
        let text = (title as? String) ?? ""
        print("  window: title=[\(text)] \(describe(titleError))")
    }
}

var focused: CFTypeRef?
let focusedError = AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &focused)
print("kAXFocusedWindowAttribute: \(describe(focusedError))")

var role: CFTypeRef?
let roleError = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
print("kAXRoleAttribute: \(describe(roleError)) role=\((role as? String) ?? "")")
