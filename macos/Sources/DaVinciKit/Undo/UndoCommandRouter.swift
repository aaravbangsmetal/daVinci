import AppKit

/// Who owns Command-Z for the current first responder.
public enum UndoRoute: Equatable, Sendable {
    /// A text editor or text field keeps its own undo stack.
    case textField
    /// Nothing text-like is focused, so undo restores the last close.
    case workspace
}

/// Separates normal text-field undo from workspace close undo.
///
/// Text fields and their field editors are system `NSTextView`s. Letting the
/// responder chain handle Command-Z there preserves typing, selection and IME
/// undo; only a non-text responder falls through to the closing list.
@MainActor
public enum UndoCommandRouter {
    public static func route(for firstResponder: NSResponder?) -> UndoRoute {
        guard let firstResponder else { return .workspace }
        if firstResponder is NSText || firstResponder is NSTextField {
            return .textField
        }
        return .workspace
    }

    public static func keepsTextUndo(_ firstResponder: NSResponder?) -> Bool {
        route(for: firstResponder) == .textField
    }
}
