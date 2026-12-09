// Finds a window by its on-screen title through Quartz, then reaches its
// accessibility tree through a hit test at the middle of that window.
//
// usage: axhit <process name> <window title> [max depth]
//
// Why this way: the windows attribute of the app can come back as a tree that
// has no window in it, and a window that is on the screen can still be found
// by asking the system what it drew.

import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

func stringAttribute(_ element: AXUIElement, _ key: String) -> String {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return "" }
    if let text = value as? String { return text }
    if let number = value as? NSNumber { return number.stringValue }
    return ""
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
    return (value as? [AXUIElement]) ?? []
}

func dump(_ element: AXUIElement, depth: Int, maxDepth: Int, into out: inout String) {
    let role = stringAttribute(element, kAXRoleAttribute)
    let subrole = stringAttribute(element, kAXSubroleAttribute)
    let title = stringAttribute(element, kAXTitleAttribute)
    let value = stringAttribute(element, kAXValueAttribute)
    let description = stringAttribute(element, kAXDescriptionAttribute)
    out += String(repeating: "  ", count: depth) + "\(role)/\(subrole) title=[\(title)] value=[\(value)] desc=[\(description)]\n"
    if depth >= maxDepth { return }
    for child in children(element) { dump(child, depth: depth + 1, maxDepth: maxDepth, into: &out) }
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write("usage: axhit <process name> <window title> [max depth]\n".data(using: .utf8)!)
    exit(2)
}
let processName = arguments[1]
let windowTitle = arguments[2]
let maxDepth = arguments.count >= 4 ? (Int(arguments[3]) ?? 8) : 8

guard let application = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == processName })
    ?? NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.sdpong.ProxiRoute" }) else {
    FileHandle.standardError.write("the app \(processName) is not running\n".data(using: .utf8)!)
    exit(1)
}
let pid = application.processIdentifier

let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
guard let window = list.first(where: { info in
    let ownerPid = info[kCGWindowOwnerPID as String] as? Int ?? -1
    let name = info[kCGWindowName as String] as? String ?? ""
    return ownerPid == pid && name.contains(windowTitle)
}), let bounds = window[kCGWindowBounds as String] as? [String: Any],
   let x = bounds["X"] as? Double, let y = bounds["Y"] as? Double,
   let w = bounds["Width"] as? Double, let h = bounds["Height"] as? Double else {
    FileHandle.standardError.write("no on-screen window of \(processName) is titled \(windowTitle)\n".data(using: .utf8)!)
    exit(1)
}

// The origin of Quartz is at the top of the screen and the origin of the
// accessibility hit test is at the bottom of it.
let point = CGPoint(x: x + w / 2, y: y + h / 2)
var hit: AXUIElement?
let systemWide = AXUIElementCreateSystemWide()
let status = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(y), &hit)
guard status == .success, let hit else {
    FileHandle.standardError.write("the hit test failed: \(status.rawValue)\n".data(using: .utf8)!)
    exit(1)
}

// The element at that point is a piece of the window; the window is above it.
var top = hit
var walkUp = true
while walkUp {
    var parentValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(top, kAXParentAttribute as CFString, &parentValue) == .success,
          let parent = parentValue else { break }
    // The value is an AXUIElement, but the cast is told to the compiler:
    // a conditional cast of a CoreFoundation type is always true, and the
    // compiler says so.
    top = unsafeBitCast(parent, to: AXUIElement.self)
    if stringAttribute(top, kAXRoleAttribute) == "AXWindow" { walkUp = false }
    if stringAttribute(top, kAXTitleAttribute) == windowTitle { walkUp = false }
}

print("=== the window found at the middle of \(windowTitle): title=[\(stringAttribute(top, kAXTitleAttribute))] role=[\(stringAttribute(top, kAXRoleAttribute))] ===")
var out = ""
dump(top, depth: 0, maxDepth: maxDepth, into: &out)
print(out, terminator: "")
