// Reads the state of a switch in a row of a table, without touching it.
//
// usage: axread <process name> <window title> <text in the row> [control index]
//
// It only reads: the value of the control is asked for and nothing is
// pressed, so the running app is not changed by the reading of it.

import Foundation
import AppKit
import ApplicationServices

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

final class Rows {
    var rows: [[AXUIElement]] = []
    private var current: [AXUIElement]?
    func walk(_ element: AXUIElement) {
        let role = stringAttribute(element, kAXRoleAttribute)
        if role == "AXRow" { current = [] }
        current?.append(element)
        for child in children(element) { walk(child) }
        if role == "AXRow", let row = current { rows.append(row); current = nil }
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 4 else {
    FileHandle.standardError.write("usage: axread <process name> <window title> <text in the row> [control index]\n".data(using: .utf8)!)
    exit(2)
}
let processName = arguments[1]
let windowTitle = arguments[2]
let wanted = arguments[3]
let index = arguments.count >= 5 ? (Int(arguments[4]) ?? 1) : 1

guard let application = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == processName }) else {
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
guard let window = windows.first(where: { stringAttribute($0, kAXTitleAttribute).contains(windowTitle) }) else {
    FileHandle.standardError.write("no window titled \(windowTitle)\n".data(using: .utf8)!)
    exit(1)
}
let collector = Rows()
collector.walk(window)
guard let row = collector.rows.first(where: { row in
    row.contains { stringAttribute($0, kAXValueAttribute).contains(wanted) }
}) else {
    FileHandle.standardError.write("no row holds the text \(wanted)\n".data(using: .utf8)!)
    exit(1)
}
let switches = row.filter { stringAttribute($0, kAXRoleAttribute) == "AXCheckBox" }
guard switches.count >= index else {
    FileHandle.standardError.write("the row holds \(switches.count) switch(es), there is no number \(index)\n".data(using: .utf8)!)
    exit(1)
}
let control = switches[index - 1]
print("the switch of the row that holds \(wanted): value=[\(stringAttribute(control, kAXValueAttribute))] subrole=[\(stringAttribute(control, kAXSubroleAttribute))]")
