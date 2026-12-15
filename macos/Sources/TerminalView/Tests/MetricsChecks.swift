import AppKit
import CoreText
import Foundation

@MainActor
enum MetricsChecks {
    static func run(_ check: (String, Bool, String) -> Void) {
        for family in ["", "SF Mono", "Menlo", "Monaco", "Courier New"] {
            let font = TerminalFont(family: family, size: 13)
            let label = family.isEmpty ? "system" : family
            check(
                "metrics: \(label) resolves a monospaced face",
                CTFontGetSymbolicTraits(font.regular).contains(.traitMonoSpace),
                CTFontCopyPostScriptName(font.regular) as String
            )
            let zero = advanceOfZero(font.regular)
            for scale in [CGFloat(1), 2] {
                let metrics = TerminalMetrics(font: font, displayScale: scale)
                check(
                    "metrics: \(label) cell width rounds the advance to \(scale)x pixels",
                    metrics.cellWidth * scale == (metrics.cellWidth * scale).rounded()
                        && abs(metrics.cellWidth - zero) <= 0.5 / scale + 0.001,
                    "cell \(metrics.cellWidth) advance \(zero) scale \(scale)"
                )
                for bold in [false, true] {
                    let face = font.face(TerminalFont.role(bold: bold, italic: false))
                    for letter in ["i", "M", "W", "@"] {
                        let width = Self.advance(of: letter, in: face)
                        check(
                            "metrics: \(label) \(letter) fits one cell at \(scale)x (bold \(bold))",
                            width <= metrics.cellWidth + 1 / scale + 0.001,
                            "glyph \(width) cell \(metrics.cellWidth)"
                        )
                    }
                }
                let line = metrics.ascent + metrics.descent + metrics.leading
                check(
                    "metrics: \(label) row height rounds the line to \(scale)x pixels",
                    metrics.cellHeight * scale == (metrics.cellHeight * scale).rounded()
                        && abs(metrics.cellHeight - line) <= 0.5 / scale + 0.001,
                    "cell \(metrics.cellHeight) line \(line)"
                )
            }
        }

        let system = TerminalFont()
        check(
            "metrics: default face is the 12 pt system monospaced font",
            CTFontGetSize(system.regular) == 12
                && CTFontGetSymbolicTraits(system.regular).contains(.traitMonoSpace),
            "\(CTFontGetSize(system.regular))"
        )
        // The native body size: a 7.42 pt advance rounds to 7 pt at 1x and
        // 7.5 pt at 2x; the 14.13 pt line rounds to one 14 pt row at both.
        let oneX = TerminalMetrics(font: system, displayScale: 1)
        let systemMetrics = TerminalMetrics(font: system, displayScale: 2)
        check(
            "metrics: the 12 pt system face is a 7 x 14 pt cell at 1x",
            oneX.cellWidth == 7 && oneX.cellHeight == 14,
            "\(oneX.cellWidth) x \(oneX.cellHeight)"
        )
        check(
            "metrics: the 12 pt system face is a 7.5 x 14 pt cell at 2x",
            systemMetrics.cellWidth == 7.5 && systemMetrics.cellHeight == 14,
            "\(systemMetrics.cellWidth) x \(systemMetrics.cellHeight)"
        )
        for scale in [CGFloat(1), 2] {
            let metrics = TerminalMetrics(font: system, displayScale: scale)
            let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
            let baseline = metrics.baselineY(2, in: bounds)
            check(
                "metrics: the baseline snaps to \(scale)x device pixels",
                baseline * scale == (baseline * scale).rounded(),
                "baseline \(baseline)"
            )
        }
        // `terminal.font.lineHeight` changes the row, not the advance.
        let tight = TerminalFont(family: "Menlo", size: 13, lineHeightPercent: -20)
        let normal = TerminalFont(family: "Menlo", size: 13)
        let open = TerminalFont(family: "Menlo", size: 13, lineHeightPercent: 50)
        let tightCell = TerminalMetrics(font: tight, displayScale: 2).cellHeight
        let normalCell = TerminalMetrics(font: normal, displayScale: 2).cellHeight
        let openCell = TerminalMetrics(font: open, displayScale: 2).cellHeight
        check(
            "metrics: line height scales the row and leaves the column",
            tightCell < normalCell && normalCell < openCell
                && TerminalMetrics(font: tight, displayScale: 2).cellWidth
                    == TerminalMetrics(font: normal, displayScale: 2).cellWidth,
            "\(tightCell) \(normalCell) \(openCell)"
        )
        check(
            "metrics: line height clamps to its documented bounds",
            TerminalFont(lineHeightPercent: -100).lineHeightPercent
                == TerminalLineHeight.minimumPercent
                && TerminalFont(lineHeightPercent: 400).lineHeightPercent
                    == TerminalLineHeight.maximumPercent
                && TerminalLineHeight.clamped(.nan) == 0,
            "clamp"
        )
        let narrow = TerminalFont(family: "Menlo", size: 13, cellWidthPercent: -10)
        let wide = TerminalFont(family: "Menlo", size: 13, cellWidthPercent: 25)
        let narrowWidth = TerminalMetrics(font: narrow, displayScale: 2).cellWidth
        let normalWidth = TerminalMetrics(font: normal, displayScale: 2).cellWidth
        let wideWidth = TerminalMetrics(font: wide, displayScale: 2).cellWidth
        check(
            "metrics: cell width scales the column and leaves the row",
            narrowWidth < normalWidth && normalWidth < wideWidth
                && TerminalMetrics(font: wide, displayScale: 2).cellHeight
                    == TerminalMetrics(font: normal, displayScale: 2).cellHeight,
            "\(narrowWidth) \(normalWidth) \(wideWidth)"
        )
        check(
            "metrics: cell width clamps to its documented bounds",
            TerminalFont(cellWidthPercent: -50).cellWidthPercent
                == TerminalCellWidth.minimumPercent
                && TerminalFont(cellWidthPercent: 100).cellWidthPercent
                    == TerminalCellWidth.maximumPercent
                && TerminalCellWidth.clamped(.nan) == 0,
            "clamp"
        )

        let proportional = TerminalFont(family: "Helvetica", size: 13)
        check(
            "metrics: a proportional family falls back to the monospaced system face",
            CTFontGetSymbolicTraits(proportional.regular).contains(.traitMonoSpace),
            CTFontCopyPostScriptName(proportional.regular) as String
        )
        let missing = TerminalFont(family: "No Such Family", size: 13)
        check(
            "metrics: a missing family falls back to the monospaced system face",
            CTFontGetSymbolicTraits(missing.regular).contains(.traitMonoSpace),
            CTFontCopyPostScriptName(missing.regular) as String
        )

        for scale in [CGFloat(1), 2] {
            let metrics = TerminalMetrics(font: system, displayScale: scale)
            let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
            let upper = metrics.cellRect(column: 3, row: 1, in: bounds)
            let lower = metrics.cellRect(column: 3, row: 2, in: bounds)
            let next = metrics.cellRect(column: 4, row: 1, in: bounds)
            check(
                "metrics: rows share an edge with no gap at \(scale)x",
                lower.maxY == upper.minY,
                "\(lower) \(upper)"
            )
            check(
                "metrics: columns share an edge with no gap at \(scale)x",
                upper.maxX == next.minX,
                "\(upper) \(next)"
            )
        }

        let scaled = CoreTextTerminalRenderer(displayScale: 1)
        check(
            "metrics: a renderer measures at its backing scale",
            scaled.metrics.cellWidth == TerminalMetrics(font: system, displayScale: 1).cellWidth,
            "\(scaled.metrics.cellWidth)"
        )
        check(
            "metrics: a backing change re-measures the grid once",
            scaled.setDisplayScale(2)
                && scaled.displayScale == 2
                && !scaled.setDisplayScale(2),
            "\(scaled.displayScale)"
        )
    }

    private static func advanceOfZero(_ font: CTFont) -> CGFloat {
        advance(of: "0", in: font)
    }

    private static func advance(of letter: String, in font: CTFont) -> CGFloat {
        var character = Array(letter.utf16)[0]
        var glyph = CGGlyph(0)
        _ = CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
        var size = CGSize.zero
        _ = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &size, 1)
        return size.width
    }
}
