import AppKit
import TerminalView

/// App-side clipboard glue. Clipboard contents are untrusted and are never
/// logged; only validated text representations cross into the pasteboard.
@MainActor
public enum Clipboard {
    public static func string() -> String? {
        NSPasteboard.general.string(forType: .string)
    }

    @discardableResult
    public static func setString(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Apply a validated terminal clipboard write (OSC 52 or Kitty clipboard)
    /// to `pasteboard`. Unsupported locations, file promises, and malformed
    /// UTF-8 are refused without altering the existing pasteboard.
    @discardableResult
    public static func apply(
        _ write: TerminalClipboardWrite,
        to pasteboard: NSPasteboard = .general
    ) -> Bool {
        guard let action = write.action else { return false }
        switch action {
        case .clear:
            pasteboard.clearContents()
            return true
        case let .write(plainText, html):
            pasteboard.clearContents()
            var wrote = false
            if let plainText {
                wrote = pasteboard.setString(plainText, forType: .string) || wrote
            }
            if let html {
                wrote = pasteboard.setString(html, forType: .html) || wrote
            }
            return wrote
        }
    }

    /// Copy the current selection. Returns nil without touching the pasteboard
    /// when nothing is selected or the endpoints left retained history.
    @discardableResult
    public static func copy(_ selection: SelectionModel, from lines: [TerminalLine]) -> String? {
        guard let text = selection.text(in: lines), !text.isEmpty else { return nil }
        setString(text)
        return text
    }
}
