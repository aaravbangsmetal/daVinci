import AppKit
import CoreGraphics
import CoreText
import Foundation

/// Measures the CoreText terminal path against AppKit's own text drawing at
/// the same size and scale. Both images count ink the same way: the mean
/// non-background intensity over the whole bitmap. A gap of 3% or more means
/// the two disagree about smoothing and the terminal path must follow AppKit.
@MainActor
enum StrokeChecks {
    static func run(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ condition: Bool) {
            report(name, condition, "")
        }

        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String) {
            report(name, condition, detail())
        }

        let text = "The quick brown fox 0123456789 {}[]"
        let scale: CGFloat = 2
        let palette = TerminalPalette(
            foreground: RGBAColor(red: 1, green: 1, blue: 1),
            background: RGBAColor(red: 0, green: 0, blue: 0),
            cursor: RGBAColor(red: 1, green: 1, blue: 1),
            cursorText: RGBAColor(red: 0, green: 0, blue: 0),
            ansi: TerminalPalette.reference.ansi
        )
        let renderer = CoreTextTerminalRenderer(
            font: TerminalFont(size: 13),
            palette: palette,
            displayScale: scale
        )
        let metrics = renderer.metrics
        let columns = text.count + 2
        let rows = 2
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(columns) * metrics.cellWidth,
            height: CGFloat(rows) * metrics.cellHeight
        )
        let pixelWidth = Int((bounds.width * scale).rounded(.up))
        let pixelHeight = Int((bounds.height * scale).rounded(.up))
        guard let terminalImage = bitmap(width: pixelWidth, height: pixelHeight) else {
            check("stroke: the terminal bitmap exists", false)
            return
        }
        let frame = TerminalFrame(
            columns: columns,
            rows: rows,
            screenRows: [
                TerminalRow(text: text),
                TerminalRow.blank(columns: columns),
            ]
        )
        terminalImage.context.saveGState()
        terminalImage.context.scaleBy(x: scale, y: scale)
        renderer.draw(frame, in: terminalImage.context, bounds: bounds)
        terminalImage.context.restoreGState()

        guard let appKitImage = bitmap(width: pixelWidth, height: pixelHeight) else {
            check("stroke: the AppKit bitmap exists", false)
            return
        }
        appKitImage.context.saveGState()
        appKitImage.context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(
            cgContext: appKitImage.context,
            flipped: false
        )
        let font = TerminalFont(size: 13).regular as NSFont
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
        ]
        NSAttributedString(string: text, attributes: attributes).draw(
            in: CGRect(
                x: 0,
                y: metrics.baselineY(0, in: bounds) - metrics.ascent,
                width: bounds.width,
                height: metrics.cellHeight
            )
        )
        NSGraphicsContext.restoreGraphicsState()
        appKitImage.context.restoreGState()

        let terminalInk = meanInk(terminalImage.rep)
        let appKitInk = meanInk(appKitImage.rep)
        check(
            "stroke: both images contain ink",
            terminalInk > 0.0001 && appKitInk > 0.0001,
            "terminal \(terminalInk), appkit \(appKitInk)"
        )
        let difference = abs(terminalInk - appKitInk) / max(terminalInk, appKitInk)
        print(
            String(
                format: "stroke: CoreText %.5f vs AppKit %.5f ink, %.2f%% apart",
                terminalInk,
                appKitInk,
                difference * 100
            )
        )
        check(
            "stroke: CoreText and AppKit ink agree within 3%",
            difference < 0.03,
            String(format: "%.2f%% apart", difference * 100)
        )
    }

    private struct Bitmap {
        var rep: NSBitmapImageRep
        var graphics: NSGraphicsContext

        var context: CGContext { graphics.cgContext }
    }

    private static func bitmap(width: Int, height: Int) -> Bitmap? {
        let width = max(1, width)
        let height = max(1, height)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        graphics.cgContext.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        graphics.cgContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return Bitmap(rep: rep, graphics: graphics)
    }

    private static func meanInk(_ rep: NSBitmapImageRep) -> Double {
        guard let data = rep.bitmapData else { return 0 }
        let samples = rep.samplesPerPixel
        var total = 0.0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                let offset = y * rep.bytesPerRow + x * samples
                total += (Double(data[offset])
                    + Double(data[offset + 1])
                    + Double(data[offset + 2])) / (3 * 255)
            }
        }
        return total / Double(rep.pixelsWide * rep.pixelsHigh)
    }
}
