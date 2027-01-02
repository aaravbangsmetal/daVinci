import AppKit
@testable import DaVinciKit
import Foundation

@MainActor
enum RenameSheetChecks {
    static func run(_ check: (String, Bool) -> Void) {
        layoutChecks(check)
        emptyChecks(check)
        validationChecks(check)
        sheetChecks(check)
        panelChecks(check)
        panelRefusalChecks(check)
        longFieldChecks(check)
    }

    /// A key window for the field editor without a sheet or a visible frame.
    private static func hostWindow(for controller: NSViewController) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.layoutSubtreeIfNeeded()
        return window
    }

    private static func layoutChecks(_ check: (String, Bool) -> Void) {
        var confirmed: [String] = []
        let sheet = RenameSheetViewController(initialName: "orion") { name in
            confirmed.append(name)
            return nil
        }
        let window = hostWindow(for: sheet)
        defer { window.orderOut(nil) }

        check(
            "rename: the field starts with the current name",
            sheet.nameFieldForChecks.stringValue == "orion"
        )
        check(
            "rename: the buttons read Cancel and Rename",
            sheet.cancelTitleForChecks == "Cancel"
                && sheet.confirmTitleForChecks == "Rename"
        )
        check(
            "rename: Rename is the default Return button",
            sheet.confirmButtonForChecks.keyEquivalent == "\r"
        )
        check(
            "rename: Cancel takes Escape",
            sheet.cancelButtonForChecks.keyEquivalent == "\u{1b}"
        )
        let cancel = sheet.cancelButtonForChecks
        let confirm = sheet.confirmButtonForChecks
        let cancelFrame = cancel.convert(cancel.bounds, to: sheet.view)
        let confirmFrame = confirm.convert(confirm.bounds, to: sheet.view)
        check(
            "rename: Cancel sits left of Rename, right-aligned",
            cancelFrame.midX < confirmFrame.midX
                && confirmFrame.maxX <= sheet.view.bounds.maxX
                && sheet.view.bounds.maxX - confirmFrame.maxX <= 20.5
        )
        check(
            "rename: the sheet is not empty before a name is typed",
            confirmed.isEmpty
        )
    }

    private static func emptyChecks(_ check: (String, Bool) -> Void) {
        var confirmed: [String] = []
        let sheet = RenameSheetViewController(initialName: "orion") { name in
            confirmed.append(name)
            return nil
        }
        let window = hostWindow(for: sheet)
        defer { window.orderOut(nil) }

        sheet.focusNameForChecks()
        check(
            "rename: the current name starts selected",
            sheet.selectedNameForChecks == "orion"
        )

        sheet.nameFieldForChecks.stringValue = "   "
        sheet.confirmPressed(nil)
        check(
            "rename: an empty name is refused",
            confirmed.isEmpty && sheet.errorTextForChecks == "Type a name."
        )
        check(
            "rename: a refused empty name keeps the field focused",
            window.firstResponder === sheet.nameFieldForChecks.currentEditor()
                && sheet.selectedNameForChecks == "   "
        )
        sheet.view.layoutSubtreeIfNeeded()
        let confirm = sheet.confirmButtonForChecks
        check(
            "rename: a refused name keeps the buttons inside the sheet",
            sheet.view.bounds.contains(confirm.convert(confirm.bounds, to: sheet.view))
        )

        sheet.nameFieldForChecks.stringValue = "lyra"
        sheet.confirmPressed(nil)
        check(
            "rename: a valid name is confirmed once",
            confirmed == ["lyra"]
        )
    }

    private static func validationChecks(_ check: (String, Bool) -> Void) {
        var confirmed: [String] = []
        let sheet = RenameSheetViewController(initialName: "orion") { name in
            confirmed.append(name)
            return name == "taken" ? "That name is already in use." : nil
        }
        let window = hostWindow(for: sheet)
        defer { window.orderOut(nil) }

        sheet.nameFieldForChecks.stringValue = "taken"
        sheet.confirmPressed(nil)
        check(
            "rename: a refused name shows the reason and stays open",
            confirmed == ["taken"]
                && sheet.errorTextForChecks == "That name is already in use."
        )

        sheet.nameFieldForChecks.stringValue = "vega"
        sheet.confirmPressed(nil)
        check(
            "rename: the second valid name is accepted",
            confirmed == ["taken", "vega"]
        )
    }

    private static func sheetChecks(_ check: (String, Bool) -> Void) {
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let sheet = RenameSheetViewController(initialName: "andromeda") { _ in nil }
        sheet.present(in: parent, title: "Rename Session")
        sheet.view.layoutSubtreeIfNeeded()
        let prompt = sheet.view.window

        check(
            "rename: presenting attaches one glass prompt to the window",
            parent.childWindows?.count == 1 && parent.childWindows?.first === prompt
        )
        check(
            "rename: the prompt is a borderless clear panel",
            prompt.map {
                !$0.styleMask.contains(.titled) && !$0.isOpaque && $0.backgroundColor == .clear
            } == true
        )
        check(
            "rename: the prompt shows its title",
            sheet.titleForChecks == "Rename Session" && prompt?.title == "Rename Session"
        )
        check(
            "rename: the prompt is narrower than the list modal",
            abs(sheet.view.frame.width - DesignTokens.Modal.promptWidth) <= 0.5
                && DesignTokens.Modal.promptWidth < DesignTokens.Modal.width
        )
        if let prompt {
            let centre = NSPoint(x: prompt.frame.midX, y: prompt.frame.midY)
            let content = parent.contentLayoutRect
            check(
                "rename: the prompt is centred on its window",
                abs(centre.x - parent.frame.midX) <= 1
                    && abs(centre.y - (parent.frame.minY + content.midY)) <= 1
            )
        }
        let field = sheet.nameFieldForChecks
        check(
            "rename: the field draws no bezel or background of its own",
            !field.isBordered && !field.drawsBackground
                && sheet.fieldFillForChecks.fillColor == DesignTokens.Fill.field
        )
        check(
            "rename: presentation selects the current name",
            sheet.selectedNameForChecks == "andromeda"
        )
        sheet.cancelPressed(nil)
        check(
            "rename: Cancel closes the prompt",
            parent.childWindows?.isEmpty != false && prompt?.isVisible != true
        )
    }

    private static func panelParent() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 160, width: 900, height: 600),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.makeKeyAndOrderFront(nil)
        return window
    }

    // A background launch can deliver the field editor after present returns.
    // Observe the panel's own focus request without selecting text for it.
    private static func waitForPanelEditor(_ panel: RenameSessionPanel) -> Bool {
        guard let window = panel.window else {
            print("rename focus: presentation did not create a panel window")
            return false
        }
        if !window.isKeyWindow { window.makeKey() }
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        while true {
            let editor = panel.fieldForChecks.currentEditor()
            let focused = editor.map { window.firstResponder === $0 } ?? false
            if window.isVisible && focused { return true }

            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else {
                print(
                    "rename focus: timed out (visible \(window.isVisible), key \(window.isKeyWindow), "
                        + "editor \(editor != nil), focused \(focused), active \(NSApp.isActive))"
                )
                return false
            }
            RunLoop.main.run(until: Date().addingTimeInterval(min(0.01, remaining)))
        }
    }

    private static func panelChecks(_ check: (String, Bool) -> Void) {
        let parent = panelParent()
        var confirmed: [String] = []
        let panel = RenameSessionPanel(currentName: "orion") { name in
            confirmed.append(name)
            return nil
        }
        panel.present(from: parent)
        check("rename panel: the field editor receives focus after presentation", waitForPanelEditor(panel))
        let prompt = panel.window
        defer {
            panel.dismiss()
            parent.orderOut(nil)
        }

        check(
            "rename panel: it is the glass modal",
            prompt.map {
                $0.styleMask == [.borderless]
                    && !$0.isOpaque
                    && $0.backgroundColor == .clear
                    && $0.hasShadow
                    && $0.level == .floating
                    && $0.hidesOnDeactivate
                    && $0.collectionBehavior.contains(.fullScreenAuxiliary)
            } == true
                && panel.contentView != nil
                && abs(panel.outerCornerRadius - (panel.fieldFillForChecks.bounds.height / 2
                    + panel.contentInset)) < 0.5
        )
        check(
            "rename panel: it opens as a floating panel, not a sheet",
            parent.attachedSheet == nil && parent.childWindows?.isEmpty != false
        )

        let hostWidth = DesignTokens.QuickConnect.width
        let size = prompt?.frame.size ?? .zero
        check(
            "rename panel: it is three quarters of the host panel's width",
            abs(size.width - hostWidth * 0.75) <= 0.5
        )
        check(
            "rename panel: its width stays between 70 and 80 percent of the host panel",
            size.width >= hostWidth * 0.7 && size.width <= hostWidth * 0.8
        )
        check(
            "rename panel: its height is the field, one row and the inset",
            abs(
                size.height
                    - (DesignTokens.Height.modalField + DesignTokens.Height.modalRow
                        + 3 * DesignTokens.Space.m)
            ) <= 0.5
        )
        if let prompt {
            let expected = QuickConnectPanel.origin(for: prompt.frame.size, below: parent)
            check(
                "rename panel: it opens at the host panel's origin",
                abs(prompt.frame.minX - expected.x) <= 1
                    && abs(prompt.frame.minY - expected.y) <= 1
            )
            check(
                "rename panel: it is not centred on the window",
                abs(prompt.frame.midY - (parent.frame.minY + parent.contentLayoutRect.midY)) > 1
            )
        }

        check(
            "rename panel: the field holds the current name",
            panel.fieldForChecks.stringValue == "orion"
        )
        check(
            "rename panel: the current name starts selected with focus in the field",
            panel.selectedNameForChecks == "orion"
                && prompt?.firstResponder === panel.fieldForChecks.currentEditor()
        )
        check(
            "rename panel: the field shows a pencil where the host panel has its magnifier",
            panel.fieldGlyphForChecks != nil
                && RenameSessionPanel.fieldGlyphSymbolName == "pencil"
        )
        check(
            "rename panel: the field and the row carry VoiceOver labels",
            panel.fieldForChecks.accessibilityLabel() == "Session name"
        )
        check(
            "rename panel: an unchanged name leaves the row hidden",
            panel.rowTitleForChecks == nil
                && panel.hintForChecks == nil
                && panel.activateSelected() == nil
                && confirmed.isEmpty
                && prompt?.isVisible == true
        )

        panel.enter("")
        check(
            "rename panel: an empty field shows the hint and no row",
            panel.hintForChecks == RenameSessionPanel.emptyHint
                && panel.rowTitleForChecks == nil
                && panel.hintAlignmentForChecks == .center
        )
        check(
            "rename panel: Return on an empty name does nothing",
            panel.activateSelected() == nil && confirmed.isEmpty && prompt?.isVisible == true
        )

        panel.enter("lyra")
        check(
            "rename panel: typing a new name shows the recommendation row",
            panel.rowTitleForChecks == "Rename session to \"lyra\"" && panel.hintForChecks == nil
        )
        check(
            "rename panel: the row's VoiceOver label names the rename",
            panel.rowLabelForChecks == "Rename session to \"lyra\""
        )
        check(
            "rename panel: activating the row renames once",
            panel.activateSelected() == "lyra" && confirmed == ["lyra"]
        )
        check(
            "rename panel: activating closes the panel",
            prompt?.isVisible != true
        )
    }

    private static func panelRefusalChecks(_ check: (String, Bool) -> Void) {
        let parent = panelParent()
        var confirmed: [String] = []
        let panel = RenameSessionPanel(currentName: "orion") { name in
            confirmed.append(name)
            return name == "taken" ? "That name is already in use." : nil
        }
        panel.present(from: parent)
        check("rename refusal: the field editor receives focus", waitForPanelEditor(panel))
        let prompt = panel.window
        defer {
            panel.dismiss()
            parent.orderOut(nil)
        }

        panel.enter("taken")
        check(
            "rename panel: a typed name shows its recommendation before it is accepted",
            panel.rowTitleForChecks == "Rename session to \"taken\""
        )
        check(
            "rename panel: a refused name keeps the panel open with the reason",
            panel.activateSelected() == nil
                && confirmed == ["taken"]
                && panel.rowTitleForChecks == nil
                && panel.hintForChecks == "That name is already in use."
                && prompt?.isVisible == true
        )
        panel.enter("vega")
        check(
            "rename panel: typing again clears the refusal and offers the new name",
            panel.rowTitleForChecks == "Rename session to \"vega\"" && panel.hintForChecks == nil
        )
        check(
            "rename panel: the corrected name is accepted",
            panel.activateSelected() == "vega" && confirmed == ["taken", "vega"]
        )
    }

    /// A long value must scroll with the caret in every glass modal field, as
    /// the find bar does, instead of clipping at the field's edge. The panels
    /// share `BorderlessSearchField`, so the field carries the check.
    private static func longFieldChecks(_ check: (String, Bool) -> Void) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 80),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let field = BorderlessSearchField(frame: NSRect(x: 10, y: 20, width: 200, height: 24))
        window.contentView?.addSubview(field)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        defer { window.orderOut(nil) }

        check(
            "glass field: the cell scrolls on one line instead of wrapping",
            field.cell?.isScrollable == true
                && field.cell?.wraps == false
                && field.cell?.usesSingleLineMode == true
        )
        guard let editor = field.currentEditor() as? NSTextView else {
            check("glass field: a long value has a field editor", false)
            return
        }
        for _ in 0..<12 {
            editor.insertText(
                "long-value-",
                replacementRange: NSRange(
                    location: (editor.string as NSString).length,
                    length: 0
                )
            )
        }
        window.displayIfNeeded()
        check(
            "glass field: a long value scrolls with the caret",
            editor.superview?.bounds.minX ?? 0 > 0
        )
    }
}

// MARK: - Design evidence

extension RenameSheetChecks {
    /// The light/dark evidence for the rename panel: both glass modals side by
    /// side at 2×, so the rename panel's width reads against the host panel's.
    /// The offscreen material cannot show glass, so the two content stacks are
    /// drawn on the window background exactly as `renderQuickConnect` does.
    static func renderPanelBesideHost(appearance: DesignRenderChecks.Appearance) -> Shot? {
        let host = QuickConnectPanel(savedMachines: [])
        host.enter("andromeda")
        let rename = RenameSessionPanel(currentName: "andromeda") { _ in nil }
        rename.enter("lyra")
        guard let hostContent = host.contentView, let renameContent = rename.contentView else {
            return nil
        }
        let hostSize = hostContent.fittingSize
        let renameSize = renameContent.fittingSize
        let gap = DesignTokens.Space.m
        let width = hostSize.width + gap + renameSize.width
        let height = max(hostSize.height, renameSize.height)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.appearance = appearance.appearance
        container.wantsLayer = true
        appearance.appearance.performAsCurrentDrawingAppearance {
            container.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        let panels: [(content: NSView, size: NSSize, x: CGFloat)] = [
            (hostContent, hostSize, 0),
            (renameContent, renameSize, hostSize.width + gap),
        ]
        for panel in panels {
            panel.content.removeFromSuperview()
            panel.content.translatesAutoresizingMaskIntoConstraints = true
            panel.content.frame = NSRect(origin: .zero, size: panel.size)
            panel.content.frame.origin.x = panel.x
            panel.content.frame.origin.y = height - panel.size.height
            container.addSubview(panel.content)
        }
        return DesignRenderChecks.snapshot(container, appearance: appearance)
    }
}
