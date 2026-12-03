import AppKit

/// Pasteboard codec for pane drags and file drops.
///
/// A pane drag carries a private type with a versioned, delimiter-separated
/// body. Pasteboard contents are untrusted, so the body length is bounded and
/// every identifier is re-validated; malformed data is ignored rather than
/// partially applied. File drops use the standard `public.file-url` type so
/// the Finder can drive them.
@MainActor
public enum DragPasteboard {
    public static let paneType = NSPasteboard.PasteboardType("com.davinci.pane")

    /// Drag source and destination register these types to receive pane
    /// moves and Finder file drops.
    public static var readableTypes: [NSPasteboard.PasteboardType] {
        [paneType, .fileURL]
    }

    private static let prefix = "davinci-pane/1/"
    private static let separator: Character = "\u{1F}"
    private static let maxEncodedBytes = 256

    /// Put a pane drag on the pasteboard.
    @discardableResult
    public static func write(pane drag: PaneDrag, to pasteboard: NSPasteboard) -> Bool {
        let body = [
            drag.pane.uuidString,
            drag.sourceTab.uuidString,
            drag.sourceWindow.uuidString,
        ].joined(separator: String(separator))
        pasteboard.clearContents()
        return pasteboard.setString(prefix + body, forType: paneType)
    }

    /// Read a pane drag, or nil when the data is missing or malformed.
    public static func readPane(from pasteboard: NSPasteboard) -> PaneDrag? {
        guard let string = pasteboard.string(forType: paneType),
              string.utf8.count <= maxEncodedBytes,
              string.hasPrefix(prefix)
        else { return nil }

        let fields = string.dropFirst(prefix.count)
            .split(separator: separator, omittingEmptySubsequences: false)
        guard fields.count == 3,
              let pane = UUID(uuidString: String(fields[0])),
              let tab = UUID(uuidString: String(fields[1])),
              let window = UUID(uuidString: String(fields[2]))
        else { return nil }
        return PaneDrag(pane: pane, sourceTab: tab, sourceWindow: window)
    }

    /// Put local files on the pasteboard as Finder-compatible file URLs.
    @discardableResult
    public static func write(files urls: [URL], to pasteboard: NSPasteboard) -> Bool {
        let fileURLs = urls.filter(\.isFileURL)
        guard !fileURLs.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects(fileURLs.map { $0 as NSURL })
    }

    /// Local file URLs from the pasteboard. Other URL schemes are dropped.
    public static func readFiles(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
        ]
        guard let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) else {
            return []
        }
        return objects.compactMap { object in
            guard let url = object as? NSURL else { return nil }
            return url as URL
        }
    }

    /// The strongest payload the pasteboard carries: a pane drag first, then
    /// local files.
    public static func payload(from pasteboard: NSPasteboard) -> DragPayload? {
        if let pane = readPane(from: pasteboard) { return .pane(pane) }
        let files = readFiles(from: pasteboard)
        guard !files.isEmpty else { return nil }
        return .files(files)
    }
}
