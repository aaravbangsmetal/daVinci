import CoreGraphics
import CoreText
import Foundation

public enum DecorationKind: String, Equatable, Sendable {
    case underline
    case strikethrough
    /// A cell the engine marks as part of a hyperlink. P9 resolves the target;
    /// drawing only needs the same underline geometry with its own kind so a
    /// theme can distinguish it from explicit underline.
    case hyperlink
}

public struct PaintedRect: Equatable, Sendable {
    public var rect: CGRect
    public var color: RGBAColor

    public init(rect: CGRect, color: RGBAColor) {
        self.rect = rect
        self.color = color
    }
}

public struct PaintedDecoration: Equatable, Sendable {
    public var rect: CGRect
    public var color: RGBAColor
    public var kind: DecorationKind

    public init(rect: CGRect, color: RGBAColor, kind: DecorationKind) {
        self.rect = rect
        self.color = color
        self.kind = kind
    }
}

/// One inline image placement after clipping. `hasPixels` tells the draw step
/// whether the cache may have decoded content; when false it draws a
/// deliberate placeholder rather than nothing.
public struct PaintedImage: Equatable, Sendable {
    public var rect: CGRect
    public var id: UInt32
    public var layer: UInt32
    public var z: Int
    public var hasPixels: Bool

    public init(rect: CGRect, id: UInt32, layer: UInt32, z: Int, hasPixels: Bool) {
        self.rect = rect
        self.id = id
        self.layer = layer
        self.z = z
        self.hasPixels = hasPixels
    }
}

/// A contiguous styled stretch of one row. Text is already a grapheme-cluster
/// string; `cellWidth` is where the next run resumes, not a font measurement.
public struct TerminalTextRun: Equatable, Sendable {
    public var row: Int
    public var column: Int
    public var text: String
    public var attributes: CellAttributes
    public var foreground: RGBAColor
    public var font: FontRole
    public var cellWidth: Int
    public var origin: CGPoint
    public var baseline: CGFloat

    public init(
        row: Int,
        column: Int,
        text: String,
        attributes: CellAttributes,
        foreground: RGBAColor,
        font: FontRole,
        cellWidth: Int,
        origin: CGPoint,
        baseline: CGFloat
    ) {
        self.row = row
        self.column = column
        self.text = text
        self.attributes = attributes
        self.foreground = foreground
        self.font = font
        self.cellWidth = cellWidth
        self.origin = origin
        self.baseline = baseline
    }
}

public struct TerminalCursorPlan: Equatable, Sendable {
    public enum Placement: String, Codable, Equatable, Sendable {
        /// Filled behind the glyph so a block cursor can invert its text.
        case behindText = "behind-text"
        /// Drawn after the glyph so a bar, underline or outline stays sharp.
        case aboveText = "above-text"
    }

    public var row: Int
    public var column: Int
    public var shape: CursorShape
    public var rect: CGRect
    public var color: RGBAColor
    public var textColor: RGBAColor
    public var placement: Placement
    public var stroked: Bool
    public var widthCells: CGFloat
    public var heightCells: CGFloat

    public init(
        row: Int,
        column: Int,
        shape: CursorShape,
        rect: CGRect,
        color: RGBAColor,
        textColor: RGBAColor,
        placement: Placement,
        stroked: Bool,
        widthCells: CGFloat,
        heightCells: CGFloat
    ) {
        self.row = row
        self.column = column
        self.shape = shape
        self.rect = rect
        self.color = color
        self.textColor = textColor
        self.placement = placement
        self.stroked = stroked
        self.widthCells = widthCells
        self.heightCells = heightCells
    }
}

/// Everything the renderer will draw. Tests compare this plan, so style
/// mapping, wide-cell skipping, scrollback resolution and cursor geometry are
/// verified without depending on a display or a font rasterizer.
public struct TerminalRenderPlan: Equatable, Sendable {
    public var bounds: CGRect
    public var metrics: TerminalMetrics
    public var background: RGBAColor
    public var resolved: ResolvedFrame
    public var backgrounds: [PaintedRect]
    public var decorations: [PaintedDecoration]
    public var images: [PaintedImage]
    public var runs: [TerminalTextRun]
    public var cursor: TerminalCursorPlan?

    public init(
        bounds: CGRect,
        metrics: TerminalMetrics,
        background: RGBAColor,
        resolved: ResolvedFrame,
        backgrounds: [PaintedRect],
        decorations: [PaintedDecoration],
        images: [PaintedImage] = [],
        runs: [TerminalTextRun],
        cursor: TerminalCursorPlan?
    ) {
        self.bounds = bounds
        self.metrics = metrics
        self.background = background
        self.resolved = resolved
        self.backgrounds = backgrounds
        self.decorations = decorations
        self.images = images
        self.runs = runs
        self.cursor = cursor
    }

    public var textRows: [String] { resolved.textRows }
}

/// The CoreText reference renderer. It is deliberately simple: one measured
/// cell, styled runs whose glyphs are placed on the cell grid, box drawing as
/// geometry, manual decoration rectangles and a cursor plan. P8.3 must match this output, so behaviour changes here need
/// fixture updates.
@MainActor
public final class CoreTextTerminalRenderer {
    public private(set) var font: TerminalFont
    public var palette: TerminalPalette
    /// `terminal.cursor.color = "accent"`: fill the cursor with the accent
    /// instead of the foreground colour.
    public var cursorUsesAccentColor = false
    /// Plans built since the renderer was created. One frame draws one plan;
    /// the counter lets a test prove the frame is not planned twice.
    public private(set) var planBuilds = 0
    public private(set) var metrics: TerminalMetrics
    /// Backing pixels per point. Cell edges round to this grid, so a window
    /// moved to another display must report its new scale.
    public private(set) var displayScale: CGFloat

    public init(
        font: TerminalFont = TerminalFont(),
        palette: TerminalPalette = .reference,
        displayScale: CGFloat = 2
    ) {
        self.font = font
        self.palette = palette
        self.displayScale = max(1, displayScale)
        self.metrics = TerminalMetrics(font: font, displayScale: self.displayScale)
    }

    /// Replace the measured face and cell geometry. The caller invalidates the
    /// view after this, because every cached row depends on the old metrics.
    public func setFont(_ font: TerminalFont) {
        self.font = font
        self.metrics = TerminalMetrics(font: font, displayScale: displayScale)
    }

    /// Re-measure for a new backing scale. Returns true when the cell grid
    /// changed, so the caller can invalidate and report a new pane size.
    @discardableResult
    public func setDisplayScale(_ scale: CGFloat) -> Bool {
        let scale = max(1, scale)
        guard scale != displayScale else { return false }
        displayScale = scale
        metrics = TerminalMetrics(font: font, displayScale: scale)
        return true
    }

    public func plan(
        _ frame: TerminalFrame,
        in bounds: CGRect,
        showCursor: Bool = true
    ) -> TerminalRenderPlan {
        planBuilds += 1
        let resolved = frame.resolve()
        let background = palette.resolve(
            frame.defaultBackground,
            frameForeground: frame.defaultForeground,
            frameBackground: frame.defaultBackground
        )

        var plan = TerminalRenderPlan(
            bounds: bounds,
            metrics: metrics,
            background: background,
            resolved: resolved,
            backgrounds: [],
            decorations: [],
            images: [],
            runs: [],
            cursor: nil
        )

        let cursorPlan = showCursor
            ? makeCursorPlan(frame: frame, resolved: resolved, bounds: bounds)
            : nil
        plan.cursor = cursorPlan

        for (rowIndex, row) in resolved.rows.enumerated() {
            appendRow(
                row,
                rowIndex: rowIndex,
                frame: frame,
                background: background,
                cursor: cursorPlan,
                plan: &plan
            )
        }

        for image in frame.images {
            if let painted = makeImagePlan(image, frame: frame, bounds: bounds) {
                plan.images.append(painted)
            }
        }
        return plan
    }

    public func draw(
        _ frame: TerminalFrame,
        in context: CGContext,
        bounds: CGRect,
        showCursor: Bool = true,
        imageCache: TerminalImageCache? = nil
    ) {
        draw(
            plan(frame, in: bounds, showCursor: showCursor),
            in: context,
            imageCache: imageCache
        )
    }

    /// Draw a plan the caller already built. Selection bands sit behind the
    /// glyphs so the text keeps its own colour; the find highlight is drawn
    /// later by the view, above the text.
    public func draw(
        _ plan: TerminalRenderPlan,
        in context: CGContext,
        imageCache: TerminalImageCache? = nil,
        selections: [PaintedRect] = []
    ) {
        context.saveGState()
        defer { context.restoreGState() }

        context.setFillColor(plan.background.cgColor)
        context.fill(plan.bounds)

        for painted in plan.backgrounds {
            context.setFillColor(painted.color.cgColor)
            context.fill(painted.rect)
        }

        for painted in selections {
            context.setFillColor(painted.color.cgColor)
            context.fill(painted.rect)
        }

        for image in plan.images {
            if let cached = imageCache?.image(for: image.id) {
                draw(cached, in: image.rect, context: context)
            } else {
                drawImagePlaceholder(in: image.rect, context: context)
            }
        }

        if let cursor = plan.cursor, cursor.placement == .behindText {
            context.setFillColor(cursor.color.cgColor)
            context.fill(cursor.rect)
        }

        for decoration in plan.decorations {
            context.setFillColor(decoration.color.cgColor)
            context.fill(decoration.rect)
        }

        for run in plan.runs {
            draw(run, in: context)
        }

        if let cursor = plan.cursor, cursor.placement == .aboveText {
            if cursor.stroked {
                context.setStrokeColor(cursor.color.cgColor)
                context.setLineWidth(max(1, metrics.cellHeight * 0.08))
                context.stroke(cursor.rect)
            } else {
                context.setFillColor(cursor.color.cgColor)
                context.fill(cursor.rect)
            }
        }
    }

    private func appendRow(
        _ row: TerminalRow,
        rowIndex: Int,
        frame: TerminalFrame,
        background: RGBAColor,
        cursor: TerminalCursorPlan?,
        plan: inout TerminalRenderPlan
    ) {
        guard rowIndex < frame.rows else { return }
        var column = 0
        var active: TerminalTextRun?

        func flush() {
            if let run = active {
                plan.runs.append(run)
                active = nil
            }
        }

        while column < frame.columns, column < row.cells.count {
            let cell = row.cells[column]
            if cell.isContinuation {
                column += 1
                continue
            }

            let width = max(1, Int(cell.width))
            let style = resolvedStyle(cell: cell, frame: frame)
            let cellRect = metrics.cellRect(
                column: column,
                row: rowIndex,
                width: width,
                in: plan.bounds
            )

            if style.background != background {
                plan.backgrounds.append(PaintedRect(rect: cellRect, color: style.background))
            }

            if style.attributes.contains(.underline) {
                plan.decorations.append(
                    PaintedDecoration(
                        rect: CGRect(
                            x: cellRect.minX,
                            y: cellRect.minY + metrics.cellHeight * 0.08,
                            width: cellRect.width,
                            height: max(1, metrics.cellHeight * 0.06)
                        ),
                        color: style.foreground,
                        kind: .underline
                    )
                )
            } else if cell.isHyperlink, !style.attributes.contains(.hidden) {
                plan.decorations.append(
                    PaintedDecoration(
                        rect: CGRect(
                            x: cellRect.minX,
                            y: cellRect.minY + metrics.cellHeight * 0.08,
                            width: cellRect.width,
                            height: max(1, metrics.cellHeight * 0.06)
                        ),
                        color: style.foreground,
                        kind: .hyperlink
                    )
                )
            }
            if style.attributes.contains(.strikethrough) {
                plan.decorations.append(
                    PaintedDecoration(
                        rect: CGRect(
                            x: cellRect.minX,
                            y: cellRect.midY,
                            width: cellRect.width,
                            height: max(1, metrics.cellHeight * 0.05)
                        ),
                        color: style.foreground,
                        kind: .strikethrough
                    )
                )
            }

            // A blank cell needs only its background or decoration; drawing a
            // space glyph would create pointless runs and fixture noise.
            let drawable = !cell.isContinuation
                && !cell.text.isEmpty
                && cell.text != " "
                && !style.attributes.contains(.hidden)
            if drawable {
                var glyphColor = style.foreground
                if let cursor, cursor.shape == .block,
                   cursor.row == rowIndex,
                   column >= cursor.column,
                   column < cursor.column + max(1, Int(cell.width)) {
                    glyphColor = cursor.textColor
                }

                if let current = active,
                   current.foreground == glyphColor,
                   current.attributes == style.attributes,
                   current.font == style.font,
                   current.column + current.cellWidth == column {
                    active?.text += cell.text
                    active?.cellWidth += width
                } else {
                    flush()
                    active = TerminalTextRun(
                        row: rowIndex,
                        column: column,
                        text: cell.text,
                        attributes: style.attributes,
                        foreground: glyphColor,
                        font: style.font,
                        cellWidth: width,
                        origin: CGPoint(x: cellRect.minX, y: cellRect.minY),
                        baseline: metrics.baselineY(rowIndex, in: plan.bounds)
                    )
                }
            } else {
                flush()
            }
            column += width
        }
        flush()
    }

    private struct ResolvedStyle {
        var foreground: RGBAColor
        var background: RGBAColor
        var attributes: CellAttributes
        var font: FontRole
    }

    private func resolvedStyle(cell: TerminalCell, frame: TerminalFrame) -> ResolvedStyle {
        var foreground = palette.resolve(
            cell.foreground,
            frameForeground: frame.defaultForeground,
            frameBackground: frame.defaultBackground
        )
        var background = palette.resolve(
            cell.background,
            frameForeground: frame.defaultForeground,
            frameBackground: frame.defaultBackground
        )
        var attributes = cell.attributes
        if attributes.contains(.inverse) {
            swap(&foreground, &background)
            attributes.remove(.inverse)
        }
        if attributes.contains(.dim) {
            foreground = foreground.dimmed(0.65)
        }
        return ResolvedStyle(
            foreground: foreground,
            background: background,
            attributes: attributes,
            font: TerminalFont.role(
                bold: attributes.contains(.bold),
                italic: attributes.contains(.italic)
            )
        )
    }

    private func makeCursorPlan(
        frame: TerminalFrame,
        resolved: ResolvedFrame,
        bounds: CGRect
    ) -> TerminalCursorPlan? {
        guard let cursor = frame.cursor,
              cursor.visible,
              let row = resolved.cursorRow,
              cursor.column >= 0,
              cursor.column < frame.columns,
              row >= 0,
              row < frame.rows
        else { return nil }

        let cell = metrics.cellRect(column: cursor.column, row: row, in: bounds)
        let rect: CGRect
        let placement: TerminalCursorPlan.Placement
        let stroked: Bool
        let widthCells: CGFloat
        let heightCells: CGFloat

        switch cursor.shape {
        case .block:
            rect = cell
            placement = .behindText
            stroked = false
            widthCells = 1
            heightCells = 1
        case .bar:
            let width = max(1, metrics.cellWidth * 0.14)
            rect = CGRect(x: cell.minX, y: cell.minY, width: width, height: cell.height)
            placement = .aboveText
            stroked = false
            widthCells = width / metrics.cellWidth
            heightCells = 1
        case .underline:
            let height = max(1, metrics.cellHeight * 0.1)
            rect = CGRect(x: cell.minX, y: cell.minY, width: cell.width, height: height)
            placement = .aboveText
            stroked = false
            widthCells = 1
            heightCells = height / metrics.cellHeight
        case .hollowBlock:
            let insetX = max(1, metrics.cellWidth * 0.08)
            let insetY = max(1, metrics.cellHeight * 0.08)
            rect = cell.insetBy(dx: insetX, dy: insetY)
            placement = .aboveText
            stroked = true
            widthCells = 1 - (2 * insetX / metrics.cellWidth)
            heightCells = 1 - (2 * insetY / metrics.cellHeight)
        }

        let cursorColor = cursor.color.map {
            palette.resolve(
                $0,
                frameForeground: frame.defaultForeground,
                frameBackground: frame.defaultBackground
            )
        } ?? (cursorUsesAccentColor ? palette.cursor : palette.foreground)

        return TerminalCursorPlan(
            row: row,
            column: cursor.column,
            shape: cursor.shape,
            rect: rect,
            color: cursorColor,
            textColor: cursorInk(on: cursorColor),
            placement: placement,
            stroked: stroked,
            widthCells: widthCells,
            heightCells: heightCells
        )
    }

    /// A block cursor inverts the glyph beneath it to whichever of the
    /// background and foreground colours reads best on the fill. With the
    /// default foreground fill that is the background colour.
    private func cursorInk(on fill: RGBAColor) -> RGBAColor {
        ThemeContrast.ratio(palette.background, fill)
            >= ThemeContrast.ratio(palette.foreground, fill)
            ? palette.background
            : palette.foreground
    }

    /// Clip an image's cell rectangle to the visible frame. Placements outside
    /// the viewport cost nothing and cannot contribute pixels to the plan.
    private func makeImagePlan(
        _ image: TerminalImage,
        frame: TerminalFrame,
        bounds: CGRect
    ) -> PaintedImage? {
        guard image.width > 0, image.height > 0,
              image.row < frame.rows, image.row + image.height > 0,
              image.column < frame.columns, image.column + image.width > 0
        else { return nil }
        let rect = CGRect(
            x: bounds.minX + CGFloat(image.column) * metrics.cellWidth,
            y: bounds.maxY - CGFloat(image.row + image.height) * metrics.cellHeight,
            width: CGFloat(image.width) * metrics.cellWidth,
            height: CGFloat(image.height) * metrics.cellHeight
        )
        let clipped = rect.intersection(bounds)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        return PaintedImage(
            rect: clipped,
            id: image.id,
            layer: image.layer,
            z: image.z,
            hasPixels: image.data != nil
        )
    }

    private func draw(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.interpolationQuality = .high
        // The plan is y-up; CGImage draws in its own y-down pixel space, so
        // flip inside the destination rect rather than the whole context.
        context.translateBy(x: rect.minX, y: rect.minY + rect.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    }

    private func drawImagePlaceholder(in rect: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(RGBAColor(gray: 0.16, alpha: 0.9).cgColor)
        context.fill(rect)
        context.setStrokeColor(RGBAColor(gray: 0.3, alpha: 0.9).cgColor)
        context.setLineWidth(max(1, metrics.cellHeight * 0.05))
        context.stroke(rect.insetBy(dx: 1, dy: 1))
    }

    /// Draws a run one cell at a time. CoreText would lay the run out with
    /// the face's own advance, which drifts from the measured cell width and
    /// from any fallback face, so every glyph is placed at its cell's origin.
    /// Box-drawing and block characters are drawn as geometry so they join
    /// across cells whatever the font.
    private func draw(_ run: TerminalTextRun, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = .identity

        let characters = Array(run.text)
        let cells = Self.cellWidths(of: characters, total: run.cellWidth)
        let face = font.face(run.font)
        let bold = run.font == .bold || run.font == .boldItalic
        var pending = ""
        var pendingColumn = 0
        var pendingCells: [Int] = []

        func flushText() {
            guard !pending.isEmpty else { return }
            drawSnapped(
                pending,
                firstCell: pendingColumn,
                cells: pendingCells,
                run: run,
                face: face,
                context: context
            )
            pending = ""
            pendingCells = []
        }

        var cell = 0
        for (offset, character) in characters.enumerated() {
            defer { cell += cells[offset] }
            if let scalar = character.unicodeScalars.first,
               character.unicodeScalars.count == 1,
               TerminalBoxDrawing.handles(scalar) {
                flushText()
                let rect = CGRect(
                    x: run.origin.x + CGFloat(cell) * metrics.cellWidth,
                    y: run.origin.y,
                    width: CGFloat(cells[offset]) * metrics.cellWidth,
                    height: metrics.cellHeight
                )
                context.setFillColor(run.foreground.cgColor)
                TerminalBoxDrawing.draw(scalar, in: rect, context: context, bold: bold)
            } else {
                if pending.isEmpty { pendingColumn = cell }
                pending.append(character)
                pendingCells.append(cells[offset])
            }
        }
        flushText()
    }

    /// Cells per character. The engine already decided widths and the run
    /// records their sum; a run whose sum equals its character count is all
    /// narrow, which is the common case. Otherwise East Asian wide and emoji
    /// presentation characters take two cells, and any disagreement with the
    /// recorded sum falls back to an even share.
    private static func cellWidths(of characters: [Character], total: Int) -> [Int] {
        guard characters.count != total else { return Array(repeating: 1, count: characters.count) }
        let guessed = characters.map { TerminalCellWidth.of($0) }
        if guessed.reduce(0, +) == total { return guessed }
        let share = max(1, total / max(1, characters.count))
        return Array(repeating: share, count: characters.count)
    }

    private func drawSnapped(
        _ text: String,
        firstCell: Int,
        cells: [Int],
        run: TerminalTextRun,
        face: CTFont,
        context: CGContext
    ) {
        let attributes: [NSAttributedString.Key: Any] = [
            kCTFontAttributeName as NSAttributedString.Key: face,
            kCTForegroundColorAttributeName as NSAttributedString.Key: run.foreground.cgColor,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))

        // The cell each UTF-16 offset starts in, relative to the run.
        var cellForOffset: [Int] = []
        cellForOffset.reserveCapacity(text.utf16.count)
        var cell = firstCell
        for (index, character) in text.enumerated() {
            for _ in 0..<String(character).utf16.count {
                cellForOffset.append(cell)
            }
            cell += index < cells.count ? cells[index] : 1
        }
        guard !cellForOffset.isEmpty else { return }

        let cellWidth = metrics.cellWidth
        guard let glyphRuns = CTLineGetGlyphRuns(line) as? [CTRun] else { return }
        for glyphRun in glyphRuns {
            let count = CTRunGetGlyphCount(glyphRun)
            guard count > 0 else { continue }
            let range = CFRange(location: 0, length: count)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            CTRunGetGlyphs(glyphRun, range, &glyphs)
            CTRunGetStringIndices(glyphRun, range, &indices)
            CTRunGetAdvances(glyphRun, range, &advances)
            let runFont = Self.font(of: glyphRun) ?? face

            // Glyphs of one cluster (a base and its marks) keep their relative
            // advances; each cluster starts at its cell's leading edge.
            var positions = [CGPoint](repeating: .zero, count: count)
            var currentIndex = -1
            var penX: CGFloat = 0
            for glyph in 0..<count {
                let index = indices[glyph]
                if index != currentIndex {
                    currentIndex = index
                    let cell = cellForOffset[min(max(0, index), cellForOffset.count - 1)]
                    penX = run.origin.x + CGFloat(cell) * cellWidth
                }
                positions[glyph] = CGPoint(x: penX, y: run.baseline)
                penX += advances[glyph].width
            }
            // Glyph drawing paints with the context fill, not the attribute.
            context.setFillColor(run.foreground.cgColor)
            CTFontDrawGlyphs(runFont, glyphs, positions, count, context)
        }
    }

    private static func font(of glyphRun: CTRun) -> CTFont? {
        let attributes = CTRunGetAttributes(glyphRun) as NSDictionary
        guard let value = attributes[kCTFontAttributeName as String] else { return nil }
        let object = value as CFTypeRef
        guard CFGetTypeID(object) == CTFontGetTypeID() else { return nil }
        return unsafeDowncast(object, to: CTFont.self)
    }
}

/// Display width of one character in cells, used only when a run's recorded
/// width shows it holds wide characters. It follows the engine's East Asian
/// wide and emoji presentation rules for the common ranges.
enum TerminalCellWidth {
    static func of(_ character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 1 }
        if character.unicodeScalars.contains(where: { $0.value == 0xFE0F }) { return 2 }
        if scalar.properties.isEmojiPresentation { return 2 }
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF,
             0x4E00...0x9FFF, 0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF,
             0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD:
            return 2
        default:
            return 1
        }
    }
}
