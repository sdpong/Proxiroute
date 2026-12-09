// Dumps the accessibility tree of one window of a running app.
//
// usage: axdump <process name> [window title] [max depth]
//
// It prints one line per element: role/subrole, title, value, description.
// The point of it is to read what a window shows without touching it: a table
// that lists the rules is a window that says what the running app has in its
// UserDefaults, and a window that is only looked at cannot change anything.

import Foundation
import AppKit
import ApplicationServices

func stringAttribute(_ element: AXUIElement, _ key: String) -> String {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else {
        return ""
    }
    if let text = value as? String { return text }
    if let number = value as? NSNumber { return number.stringValue }
    return ""
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else {
        return []
    }
    return (value as? [AXUIElement]) ?? []
}

func dump(_ element: AXUIElement, depth: Int, maxDepth: Int, into out: inout String) {
    let role = stringAttribute(element, kAXRoleAttribute)
    let subrole = stringAttribute(element, kAXSubroleAttribute)
    let title = stringAttribute(element, kAXTitleAttribute)
    let value = stringAttribute(element, kAXValueAttribute)
    let description = stringAttribute(element, kAXDescriptionAttribute)
    let indent = String(repeating: "  ", count: depth)
    out += "\(indent)\(role)/\(subrole) title=[\(title)] value=[\(value)] desc=[\(description)]\n"
    if depth >= maxDepth { return }
    for child in children(element) {
        dump(child, depth: depth + 1, maxDepth: maxDepth, into: &out)
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    FileHandle.standardError.write("usage: axdump <process name> [window title] [max depth]\n".data(using: .utf8)!)
    exit(2)
}

let processName = arguments[1]
let windowTitle = arguments.count >= 3 ? arguments[2] : ""
let maxDepth = arguments.count >= 4 ? (Int(arguments[3]) ?? 8) : 8

guard let application = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == processName })
    ?? NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.sdpong.ProxiRoute" }) else {
    FileHandle.standardError.write("the app \(processName) is not running\n".data(using: .utf8)!)
    exit(1)
}

let app = AXUIElementCreateApplication(application.processIdentifier)
var windowsValue: CFTypeRef?
guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsValue) == .success,
      let windows = windowsValue as? [AXUIElement] else {
    FileHandle.standardError.write("the windows of the app cannot be read\n".data(using: .utf8)!)
    exit(1)
}

var out = ""
var found = false
for window in windows {
    let title = stringAttribute(window, kAXTitleAttribute)
    let identifier = stringAttribute(window, kAXIdentifierAttribute)
    if windowTitle.isEmpty || title.contains(windowTitle) || identifier.contains(windowTitle) {
        found = true
        out += "=== window title=[\(title)] id=[\(identifier)] ===\n"
        dump(window, depth: 0, maxDepth: maxDepth, into: &out)
    }
}

if !found {
    let names = windows.map { stringAttribute($0, kAXTitleAttribute) }.joined(separator: ", ")
    FileHandle.standardError.write("no window matches \(windowTitle); the windows are: \(names)\n".data(using: .utf8)!)
    exit(1)
}

print(out, terminator: "")
