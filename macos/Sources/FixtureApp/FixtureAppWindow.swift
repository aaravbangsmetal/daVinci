import AppKit
import CoreGraphics
import DaVinciKit
import Foundation

/// The visible half of the fixture app: a form, a search field, a list, a
/// canvas, a confirmation sheet and a secure field. It is built only from
/// AppKit's own views, so design-lint stays clean.
@MainActor
public final class FixtureAppWindow: NSObject, NSTextFieldDelegate {
    public let model: FixtureAppModel
    public let window: NSWindow
    public let sheet: NSWindow
    public let nameField = NSTextField()
    public let searchField = NSTextField()
    public let messageField = NSTextField()
    public let secureField = NSSecureTextField()
    public let submitButton = NSButton()
    public let openSheetButton = NSButton()
    public let sendButton = NSButton()
    public let doneButton = NSButton()
    public let listScrollView = NSScrollView()
    public let listStack = NSStackView()
    public let canvasView = NSView()
    public let statusLabel = NSTextField(labelWithString: "")

    private var squareViews: [NSView] = []

    public init(model: FixtureAppModel = FixtureAppModel()) {
        self.model = model
        let frame = model.windowFrame
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: frame.width, height: frame.height),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Fixture"
        window.setFrameOrigin(frame.origin)

        sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 140),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheet.title = "Confirm"
        super.init()
        build()
        sync()
    }

    private func build() {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: model.windowFrame.width, height: model.windowFrame.height))
        window.contentView = content

        configureField(nameField, frame: NSRect(x: 20, y: 360, width: 220, height: 24), placeholder: "Name", tag: 1)
        configureField(searchField, frame: NSRect(x: 20, y: 320, width: 220, height: 24), placeholder: "Search", tag: 2)
        configureField(messageField, frame: NSRect(x: 20, y: 160, width: 220, height: 60), placeholder: "Message", tag: 3)
        secureField.frame = NSRect(x: 20, y: 240, width: 220, height: 24)
        secureField.placeholderString = "Password"
        secureField.tag = 4
        secureField.delegate = self
        content.addSubview(nameField)
        content.addSubview(searchField)
        content.addSubview(messageField)
        content.addSubview(secureField)

        configureButton(submitButton, title: "Submit", frame: NSRect(x: 260, y: 360, width: 100, height: 32), action: #selector(submitPressed))
        configureButton(openSheetButton, title: "Open Sheet", frame: NSRect(x: 260, y: 320, width: 120, height: 32), action: #selector(openSheetPressed))
        configureButton(sendButton, title: "Send", frame: NSRect(x: 20, y: 280, width: 100, height: 32), action: #selector(sendPressed))
        content.addSubview(submitButton)
        content.addSubview(openSheetButton)
        content.addSubview(sendButton)

        listScrollView.frame = NSRect(x: 20, y: 120, width: 220, height: 100)
        listScrollView.hasVerticalScroller = true
        listScrollView.drawsBackground = false
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 4
        for item in model.listItems {
            listStack.addArrangedSubview(NSTextField(labelWithString: item))
        }
        listStack.frame = NSRect(x: 0, y: 0, width: 200, height: CGFloat(model.listItems.count) * 24)
        listScrollView.documentView = listStack
        content.addSubview(listScrollView)

        canvasView.frame = NSRect(x: 260, y: 110, width: 220, height: 190)
        canvasView.wantsLayer = true
        content.addSubview(canvasView)

        statusLabel.frame = NSRect(x: 20, y: 60, width: 400, height: 20)
        content.addSubview(statusLabel)

        let sheetContent = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 140))
        sheet.contentView = sheetContent
        configureButton(doneButton, title: "Done", frame: NSRect(x: 90, y: 40, width: 100, height: 32), action: #selector(donePressed))
        sheetContent.addSubview(doneButton)
    }

    private func configureField(_ field: NSTextField, frame: NSRect, placeholder: String, tag: Int) {
        field.frame = frame
        field.placeholderString = placeholder
        field.tag = tag
        field.delegate = self
    }

    private func configureButton(_ button: NSButton, title: String, frame: NSRect, action: Selector) {
        button.title = title
        button.frame = frame
        button.bezelStyle = .rounded
        button.target = self
        button.action = action
    }

    // MARK: Showing

    public func show() {
        window.setFrameOrigin(model.windowFrame.origin)
        window.makeKeyAndOrderFront(nil)
        sync()
    }

    public func close() {
        if window.attachedSheet != nil {
            window.endSheet(sheet)
            sheet.orderOut(nil)
        }
        window.orderOut(nil)
    }

    public func sync() {
        nameField.stringValue = model.fieldValue(.name)
        searchField.stringValue = model.fieldValue(.search)
        messageField.stringValue = model.fieldValue(.message)
        statusLabel.stringValue =
            "submitted \(model.submitCount) sent \(model.sendCount) sheet \(model.isSheetOpen ? "open" : "closed")"
        if let clip = listScrollView.contentView as NSClipView? {
            let maxOffset = max(0, listStack.frame.height - listScrollView.contentSize.height)
            clip.scroll(to: NSPoint(x: 0, y: min(max(0, model.listOffset), maxOffset)))
            listScrollView.reflectScrolledClipView(clip)
        }
        if model.isSheetOpen {
            if window.attachedSheet == nil {
                window.beginSheet(sheet)
            }
        } else if window.attachedSheet != nil {
            window.endSheet(sheet)
            sheet.orderOut(nil)
        }
        for view in squareViews {
            view.removeFromSuperview()
        }
        squareViews.removeAll()
        let origin = model.windowFrame.origin
        let canvasOrigin = CGPoint(x: canvasView.frame.minX, y: canvasView.frame.minY)
        for rect in model.drawnSquares {
            let local = CGRect(
                x: rect.minX - origin.x - canvasOrigin.x,
                y: rect.minY - origin.y - canvasOrigin.y,
                width: rect.width,
                height: rect.height
            )
            let box = NSBox(frame: local)
            box.boxType = .custom
            box.borderWidth = 1
            box.borderColor = .controlAccentColor
            box.fillColor = .quaternarySystemFill
            canvasView.addSubview(box)
            squareViews.append(box)
        }
    }

    // MARK: Actions

    @objc private func submitPressed() {
        _ = model.performPress(named: "Submit")
        sync()
    }

    @objc private func openSheetPressed() {
        _ = model.performPress(named: "Open Sheet")
        sync()
    }

    @objc private func sendPressed() {
        _ = model.performPress(named: "Send")
        sync()
    }

    @objc private func donePressed() {
        _ = model.performPress(named: "Done")
        sync()
    }

    public func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        switch field.tag {
        case 1: _ = model.setField(.name, value: field.stringValue)
        case 2: _ = model.setField(.search, value: field.stringValue)
        case 3: _ = model.setField(.message, value: field.stringValue)
        default: break
        }
    }
}
