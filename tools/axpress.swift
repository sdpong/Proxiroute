// Presses a control in a row of a table, found by the text of the row.
//
// usage: axpress <process name> <window title> <text in the row> [control index]
//
// The row is found by a piece of text in it, so that the person does not have
// to count rows and the tool does not have to know what is in the window. The
// control is the n-th switch of that row (1 is the first).
//
// The tree is walked once, from the window down, and the rows are collected
// while it is walked: a row that is asked for its children on its own comes
// back empty, and the row that is found by its text is then never found.
//
// It says what it pressed and what the control says now, so that the result
// can be read without looking at the screen.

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

// One walk of the tree, and the rows are collected while it is walked.
final class Rows {
    var rows: [[AXUIElement]] = []
    private var current: [AXUIElement]?

    func walk(_ element: AXUIElement) {
        let role = stringAttribute(element, kAXRoleAttribute)
        if role == "AXRow" { current = [] }
        current?.append(element)
        for child in children(element) {
            walk(child)
        }
        if role == "AXRow", let row = current {
            rows.append(row)
            current = nil
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 4 else {
    FileHandle.standardError.write("usage: axpress <process name> <window title> <text in the row> [control index]\n".data(using: .utf8)!)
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
    FileHandle.standardError.write("the rows that were found: \(collector.rows.count)\n".data(using: .utf8)!)
    for (number, row) in collector.rows.enumerated() {
        let texts = row.filter { stringAttribute($0, kAXRoleAttribute) == "AXStaticText" }
            .map { stringAttribute($0, kAXValueAttribute) }
            .filter { !$0.isEmpty }
        FileHandle.standardError.write("row \(number): \(texts.prefix(4).joined(separator: " | "))\n".data(using: .utf8)!)
    }
    exit(1)
}

let switches = row.filter { stringAttribute($0, kAXRoleAttribute) == "AXCheckBox" }
guard switches.count >= index else {
    FileHandle.standardError.write("the row holds \(switches.count) switch(es), there is no number \(index)\n".data(using: .utf8)!)
    exit(1)
}

let control = switches[index - 1]
let before = stringAttribute(control, kAXValueAttribute)
print("the row that holds \(wanted)")
print("the switch before: value=\(before) subrole=\(stringAttribute(control, kAXSubroleAttribute))")

let result = AXUIElementPerformAction(control, "AXPress" as CFString)
print("the press: \(result == .success ? "went through" : "did not go through (\(result.rawValue))")")

Thread.sleep(forTimeInterval: 0.4)
print("the switch after: value=\(stringAttribute(control, kAXValueAttribute))")
