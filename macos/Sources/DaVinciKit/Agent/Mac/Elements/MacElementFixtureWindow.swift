import AppKit
import Foundation

/// The P21.2 target window: a text field, a button, a sheet with a second
/// button, and a secure field. It is shown by the checks only when a window
/// server and an Accessibility grant are available, and P21.6 extends the
/// same fixture with a canvas and a list.
@MainActor
public final class MacElementFixtureWindow {
    public let window: NSWindow
    public let nameField: NSTextField
    public let secureField: NSSecureTextField
    public let sendButton: NSButton
    public let sheet: NSWindow
    public let sheetButton: NSButton
    public private(set) var sendCount = 0

    public init() {
        let contentRect = NSRect(x: 0, y: 0, width: 360, height: 200)
        window = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Fixture"

        let content = NSView(frame: contentRect)
        nameField = NSTextField(frame: NSRect(x: 20, y: 140, width: 220, height: 24))
        nameField.identifier = NSUserInterfaceItemIdentifier("name-field")
        nameField.placeholderString = "Name"
        secureField = NSSecureTextField(frame: NSRect(x: 20, y: 100, width: 220, height: 24))
        secureField.identifier = NSUserInterfaceItemIdentifier("password-field")
        secureField.placeholderString = "Password"
        secureField.stringValue = "fixture-secret-value"
        sendButton = NSButton(frame: NSRect(x: 20, y: 40, width: 100, height: 32))
        sendButton.title = "Send"
        sendButton.bezelStyle = .rounded
        content.addSubview(nameField)
        content.addSubview(secureField)
        content.addSubview(sendButton)
        window.contentView = content

        let sheetRect = NSRect(x: 0, y: 0, width: 280, height: 120)
        sheet = NSWindow(
            contentRect: sheetRect,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheet.title = "Confirm"
        let sheetContent = NSView(frame: sheetRect)
        sheetButton = NSButton(frame: NSRect(x: 20, y: 40, width: 120, height: 32))
        sheetButton.title = "Confirm"
        sheetButton.bezelStyle = .rounded
        sheetContent.addSubview(sheetButton)
        sheet.contentView = sheetContent
        sendButton.target = self
        sendButton.action = #selector(sendPressed)
        sheetButton.target = self
        sheetButton.action = #selector(confirmPressed)
    }

    public func show() {
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    public func showSheet() {
        window.beginSheet(sheet)
    }

    public func dismissSheet() {
        window.endSheet(sheet)
        sheet.orderOut(nil)
    }

    public func close() {
        dismissSheet()
        window.orderOut(nil)
    }

    @objc private func sendPressed() {
        sendCount += 1
    }

    @objc private func confirmPressed() {
        sendCount += 1
    }
}
