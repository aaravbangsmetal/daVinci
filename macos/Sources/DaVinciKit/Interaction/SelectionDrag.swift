import AppKit

/// What a dragged terminal selection offers a drop destination.
///
/// The payload is the selected text as one plain string and nothing else. No
/// file, file promise or URL is written, so no source file exists for a
/// destination to read: Finder makes its own text clipping, and a text field
/// inserts the string. Selected text is untrusted terminal output and is
/// never logged.
@MainActor
public enum SelectionDrag {
    /// The preview shows the head of a long selection so a large drag does not
    /// paint a window-sized image.
    public static let previewMaxLines = 8
    public static let previewMaxColumns = 80

    /// One dragging item whose writer is the selected text, or nil when there
    /// is nothing to drag. `point` is where the pointer is in the source
    /// view's coordinates; the preview hangs from it.
    public static func draggingItem(for text: String, at point: NSPoint) -> NSDraggingItem? {
        guard !text.isEmpty else { return nil }
        let item = NSDraggingItem(pasteboardWriter: text as NSString)
        let image = previewImage(for: text)
        let frame = NSRect(
            x: point.x,
            y: point.y - image.size.height,
            width: image.size.width,
            height: image.size.height
        )
        item.setDraggingFrame(frame, contents: image)
        return item
    }

    /// The text a preview shows: at most `previewMaxLines` lines of at most
    /// `previewMaxColumns` characters, with an ellipsis where it was cut.
    public static func previewText(for text: String) -> String {
        let ellipsis = "\u{2026}"
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var shown = lines.prefix(previewMaxLines).map { line -> String in
            line.count > previewMaxColumns
                ? String(line.prefix(previewMaxColumns - 1)) + ellipsis
                : String(line)
        }
        if lines.count > previewMaxLines {
            shown.append(ellipsis)
        }
        return shown.joined(separator: "\n")
    }

    /// The drag image: the preview text in the terminal text style over the
    /// system selection colour, so it reads as the highlighted text lifted
    /// out of the pane.
    public static func previewImage(for text: String) -> NSImage {
        let attributed = NSAttributedString(
            string: previewText(for: text),
            attributes: [
                .font: DesignTokens.Font.mono,
                .foregroundColor: NSColor.labelColor,
            ]
        )
        let padding = DesignTokens.Space.s
        let bounds = attributed.boundingRect(
            with: NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            ),
            options: [.usesLineFragmentOrigin]
        )
        let size = NSSize(
            width: ceil(bounds.width) + 2 * padding,
            height: ceil(bounds.height) + 2 * padding
        )
        return NSImage(size: size, flipped: false) { rect in
            NSColor.selectedTextBackgroundColor.setFill()
            rect.fill()
            attributed.draw(
                with: rect.insetBy(dx: padding, dy: padding),
                options: [.usesLineFragmentOrigin]
            )
            return true
        }
    }
}
