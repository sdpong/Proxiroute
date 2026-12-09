// Presses a button of the app that is named by its description.
//
// usage: axpressbutton <process name> <window title> <button description>
//
// The tree is walked from the window down, and the first button whose
// description is the one that is asked for is pressed.
//
// It says what it pressed, so that the result can be read without looking at
// the screen.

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
    guard AXUIElementCopyAttributeValue(element, "AXChildren" as CFString, &value) == .success,
          let kids = value as? [AXUIElement] else {
        return []
    }
    return kids
}

let arguments = CommandLine.arguments
guard arguments.count >= 4 else {
    FileHandle.standardError.write("usage: axpressbutton <process name> <window title> <button description>\n".data(using: .utf8)!)
    exit(2)
}
let processName = arguments[1]
let windowTitle = arguments[2]
let buttonDescription = arguments[3]

let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.sdpong.ProxiRoute")
let pid = running.first?.processIdentifier
    ?? NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == processName })?.processIdentifier
guard let pid else {
    FileHandle.standardError.write("the app is not running\n".data(using: .utf8)!)
    exit(3)
}

let app = AXUIElementCreateApplication(pid)

func findWindow(_ element: AXUIElement) -> AXUIElement? {
    let role = stringAttribute(element, kAXRoleAttribute as String)
    if role == (kAXWindowRole as String), stringAttribute(element, kAXTitleAttribute as String) == windowTitle {
        return element
    }
    for child in children(element) {
        if let found = findWindow(child) { return found }
    }
    return nil
}

func findButton(_ element: AXUIElement) -> AXUIElement? {
    let role = stringAttribute(element, kAXRoleAttribute as String)
    if role == (kAXButtonRole as String), stringAttribute(element, kAXDescriptionAttribute as String) == buttonDescription {
        return element
    }
    for child in children(element) {
        if let found = findButton(child) { return found }
    }
    return nil
}

guard let window = findWindow(app) else {
    FileHandle.standardError.write("the window \(windowTitle) is not there\n".data(using: .utf8)!)
    exit(4)
}
guard let button = findButton(window) else {
    FileHandle.standardError.write("the button \(buttonDescription) is not there\n".data(using: .utf8)!)
    exit(5)
}
let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
print("the press: \(result == .success ? "went through" : "failed (\(result.rawValue))")")
