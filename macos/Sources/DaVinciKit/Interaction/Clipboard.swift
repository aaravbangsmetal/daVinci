import AppKit

/// App-side clipboard glue. Clipboard contents are untrusted and are never
/// logged; only the selected text crosses into the pasteboard.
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

    /// Copy the current selection. Returns nil without touching the pasteboard
    /// when nothing is selected or the endpoints left retained history.
    @discardableResult
    public static func copy(_ selection: SelectionModel, from lines: [TerminalLine]) -> String? {
        guard let text = selection.text(in: lines), !text.isEmpty else { return nil }
        setString(text)
        return text
    }
}
