import AppKit

/// The "Add SSH Host…" sheet: host, user, port and an optional identity key
/// chosen with the standard open panel. Add stays disabled until the fields
/// form a destination the SSH transport accepts.
@MainActor
public final class AddSSHHostSheet: NSObject, NSTextFieldDelegate {
    private let panel: NSPanel
    private let hostField = NSTextField()
    private let userField = NSTextField()
    private let portField = NSTextField()
    private let identityField = NSTextField()
    private let addButton = NSButton(title: "Add", target: nil, action: nil)
    private var completion: ((SavedMachine?) -> Void)?
    private static var active: AddSSHHostSheet?

    /// Shows the sheet on `window`, or as a modal panel without one.
    public static func present(on window: NSWindow?, completion: @escaping (SavedMachine?) -> Void) {
        let sheet = AddSSHHostSheet()
        sheet.completion = completion
        active = sheet
        if let window {
            window.beginSheet(sheet.panel)
        } else {
            sheet.panel.center()
            sheet.panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Exposed for tests: the value the current fields would save.
    public var pendingMachine: SavedMachine? {
        SavedMachine.make(
            address: hostField.stringValue,
            user: userField.stringValue,
            port: portField.stringValue,
            identityFile: identityField.stringValue
        )
    }

    override init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 250),
            styleMask: [.titled, .docModalWindow],
            backing: .buffered,
            defer: true
        )
        super.init()
        build()
    }

    private func build() {
        let title = NSTextField(labelWithString: "Add SSH Host")
        title.font = .systemFont(ofSize: NSFont.systemFontSize + 1, weight: .semibold)
        let subtitle = NSTextField(wrappingLabelWithString:
            "daVinci connects with the system ssh client. The host needs Remote Login enabled.")
        subtitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        subtitle.textColor = .secondaryLabelColor

        configure(hostField, placeholder: "server.example.com", label: "Host")
        configure(userField, placeholder: NSUserName(), label: "User")
        configure(portField, placeholder: "22", label: "Port")
        configure(identityField, placeholder: "Use SSH config and agent", label: "Identity file")
        portField.widthAnchor.constraint(equalToConstant: 72).isActive = true

        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseIdentity))
        choose.bezelStyle = .push
        choose.controlSize = .regular
        let identityRow = NSStackView(views: [identityField, choose])
        identityRow.spacing = 8

        let grid = NSGridView(views: [
            [label("Host:"), hostField],
            [label("User:"), userField],
            [label("Port:"), portField],
            [label("Identity File:"), identityRow],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        hostField.widthAnchor.constraint(equalToConstant: 280).isActive = true
        userField.widthAnchor.constraint(equalToConstant: 280).isActive = true

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        addButton.target = self
        addButton.action = #selector(add)
        addButton.keyEquivalent = "\r"
        addButton.isEnabled = false
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, addButton])
        buttons.spacing = 12
        cancel.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        addButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true

        let header = NSStackView(views: [title, subtitle])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 4

        let stack = NSStackView(views: [header, grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.setCustomSpacing(20, after: grid)
        stack.translatesAutoresizingMaskIntoConstraints = false
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            buttons.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 20),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -20),
            subtitle.widthAnchor.constraint(equalTo: grid.widthAnchor),
        ])
        panel.contentView = content
        panel.initialFirstResponder = hostField
        panel.setContentSize(content.fittingSize)
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.alignment = .right
        return field
    }

    private func configure(_ field: NSTextField, placeholder: String, label: String) {
        field.placeholderString = placeholder
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.setAccessibilityLabel(label)
        field.lineBreakMode = .byTruncatingMiddle
        field.usesSingleLineMode = true
    }

    public func controlTextDidChange(_ notification: Notification) {
        addButton.isEnabled = pendingMachine != nil
    }

    @objc private func chooseIdentity() {
        let open = NSOpenPanel()
        open.title = "Choose an Identity File"
        open.prompt = "Choose"
        open.canChooseFiles = true
        open.canChooseDirectories = false
        open.allowsMultipleSelection = false
        open.showsHiddenFiles = true
        open.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh")
        open.beginSheetModal(for: panel) { [weak self] response in
            guard response == .OK, let url = open.url, let self else { return }
            let home = NSHomeDirectory()
            let path = url.path
            self.identityField.stringValue = path.hasPrefix(home + "/")
                ? "~" + path.dropFirst(home.count)
                : path
            self.addButton.isEnabled = self.pendingMachine != nil
        }
    }

    @objc private func cancel() { finish(nil) }

    @objc private func add() {
        guard let machine = pendingMachine else {
            NSSound.beep()
            return
        }
        finish(machine)
    }

    private func finish(_ machine: SavedMachine?) {
        if let parent = panel.sheetParent {
            parent.endSheet(panel)
        } else {
            panel.orderOut(nil)
        }
        let completion = completion
        self.completion = nil
        Self.active = nil
        completion?(machine)
    }
}
