import AppKit

/// A view that floats over terminals, such as a window toast, and sets its own
/// pointer. AppKit does not clip a view's cursor rectangles to the views drawn
/// above it, and a terminal re-adds its I-beam rectangle whenever its hover
/// state changes, so without this the I-beam would win over the cover.
/// Terminals leave every cover's frame out of their own cursor rectangles.
@MainActor
public protocol TerminalCursorCover: NSView {}

@MainActor
public enum TerminalCursorCovers {
    /// Ask every terminal in `window` to rebuild its cursor rectangles, after
    /// a cover appeared, moved, resized or went away.
    public static func invalidate(in window: NSWindow) {
        guard let root = window.contentView else { return }
        var pending: [NSView] = [root]
        while let view = pending.popLast() {
            if view is TerminalView {
                window.invalidateCursorRects(for: view)
                continue
            }
            pending.append(contentsOf: view.subviews)
        }
    }

    /// The visible covers' frames in `view`'s coordinates.
    static func frames(over view: NSView) -> [CGRect] {
        guard let root = view.window?.contentView else { return [] }
        var frames: [CGRect] = []
        var pending: [NSView] = [root]
        while let candidate = pending.popLast() {
            if candidate === view || candidate.isHiddenOrHasHiddenAncestor { continue }
            if candidate is TerminalCursorCover {
                frames.append(candidate.convert(candidate.bounds, to: view))
                continue
            }
            pending.append(contentsOf: candidate.subviews)
        }
        return frames
    }

    /// `rect` minus every rectangle in `holes`, as non-overlapping pieces.
    static func subtract(_ holes: [CGRect], from rect: CGRect) -> [CGRect] {
        var pieces = [rect]
        for hole in holes where !hole.isEmpty {
            pieces = pieces.flatMap { piece -> [CGRect] in
                let cut = piece.intersection(hole)
                guard !cut.isNull, !cut.isEmpty else { return [piece] }
                return [
                    CGRect(x: piece.minX, y: piece.minY, width: piece.width, height: cut.minY - piece.minY),
                    CGRect(x: piece.minX, y: cut.maxY, width: piece.width, height: piece.maxY - cut.maxY),
                    CGRect(x: piece.minX, y: cut.minY, width: cut.minX - piece.minX, height: cut.height),
                    CGRect(x: cut.maxX, y: cut.minY, width: piece.maxX - cut.maxX, height: cut.height),
                ].filter { $0.width > 0 && $0.height > 0 }
            }
        }
        return pieces
    }
}
