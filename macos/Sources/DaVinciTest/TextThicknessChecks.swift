import AppKit
import CoreText
@testable import DaVinciKit
import Foundation
import TerminalView

/// `terminal.font.thickness`: the config key, the Settings model and control,
/// the Weight footnote read from the font, and the live CoreText rendering.
@MainActor
enum TextThicknessChecks {
    static func run(_ check: (String, Bool) -> Void) {
        configChecks(check)
        modelChecks(check)
        weightChecks(check)
        liveRenderChecks(check)
    }

    private static func configChecks(_ check: (String, Bool) -> Void) {
        check(
            "thickness: the range and default are the documented ones",
            TerminalFontThickness.minimumPercent == 60
                && TerminalFontThickness.maximumPercent == 140
                && TerminalFontThickness.neutralPercent == 100
                && TerminalFontThickness.defaultPercent == 85
                && AppConfig.default.terminalFontThickness == 85
        )
        check(
            "thickness: the default config file documents the key without activating it",
            ConfigLoader.defaultFile.contains("# terminal.font.thickness = 85")
                && (try? ConfigLoader.parse(Data(ConfigLoader.defaultFile.utf8)))
                    == AppConfig.default
        )
        let parsed = try? ConfigLoader.parse(Data("terminal.font.thickness = 110\n".utf8))
        check(
            "thickness: the key round-trips",
            parsed?.terminalFontThickness == 110
        )
        let low = try? ConfigLoader.parse(Data("terminal.font.thickness = 20\n".utf8))
        let high = try? ConfigLoader.parse(Data("terminal.font.thickness = 400\n".utf8))
        check(
            "thickness: values below 60 and above 140 clamp to the bounds",
            low?.terminalFontThickness == 60 && high?.terminalFontThickness == 140
        )
        let bad = try? ConfigLoader.parse(Data("# line 1\nterminal.font.thickness = thick\n".utf8))
        let missing = try? ConfigLoader.parse(Data("terminal.font.thickness =\n".utf8))
        check(
            "thickness: a non-number is rejected with the usual config error",
            bad == nil && missing == nil
        )
        do {
            _ = try ConfigLoader.parse(Data("# line 1\nterminal.font.thickness = thick\n".utf8))
            check("thickness: a non-number names its line and key", false)
        } catch let error as ConfigError {
            check(
                "thickness: a non-number names its line and key",
                error.line == 2
                    && error.description.contains("terminal.font.thickness")
                    && error.description.contains("60 through 140")
            )
        } catch {
            check("thickness: a non-number names its line and key", false)
        }
    }

    private static func modelChecks(_ check: (String, Bool) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-thickness-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(ConfigFile.fileName)
        _ = ConfigWriter.write([], to: url)

        let model = SettingsModel(url: url, config: .default)
        model.fontThickness = 115
        model.commitFontThickness()
        check("thickness: the model saves the key", waitUntil(2) { !model.isSaving })
        let saved = (try? Data(contentsOf: url)).flatMap { try? ConfigLoader.parse($0) }
        check(
            "thickness: the slider value lands in config.toml",
            saved?.terminalFontThickness == 115
        )

        model.fontThickness = 10
        model.commitFontThickness()
        check("thickness: a model value below 60 clamps", waitUntil(2) { !model.isSaving })
        let lowSaved = (try? Data(contentsOf: url)).flatMap { try? ConfigLoader.parse($0) }
        check(
            "thickness: the clamped low value is written",
            model.fontThickness == 60 && lowSaved?.terminalFontThickness == 60
        )

        model.fontThickness = 300
        model.commitFontThickness()
        check("thickness: a model value above 140 clamps", waitUntil(2) { !model.isSaving })
        let highSaved = (try? Data(contentsOf: url)).flatMap { try? ConfigLoader.parse($0) }
        check(
            "thickness: the clamped high value is written",
            model.fontThickness == 140 && highSaved?.terminalFontThickness == 140
        )

        model.resetFontThickness()
        check("thickness: reset saves the default", waitUntil(2) { !model.isSaving })
        let resetSaved = (try? Data(contentsOf: url)).flatMap { try? ConfigLoader.parse($0) }
        check(
            "thickness: reset restores the default",
            model.fontThickness == Double(TerminalFontThickness.defaultPercent)
                && resetSaved?.terminalFontThickness
                    == Double(TerminalFontThickness.defaultPercent)
        )

        var external = AppConfig.default
        external.terminalFontThickness = 130
        model.applyExternal(external)
        check(
            "thickness: an external config edit reaches the model",
            model.fontThickness == 130
        )

        let pane = (try? String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("DaVinciKit/Settings/SettingsTerminalPane.swift"),
            encoding: .utf8
        )) ?? ""
        check(
            "thickness: the Terminal pane has a native slider with ticks and a reset",
            pane.contains("TerminalThicknessSlider")
                && pane.contains("NSSlider(")
                && pane.contains("numberOfTickMarks")
                && pane.contains("commitFontThickness()")
                && pane.contains("resetFontThickness()")
                && pane.contains("TerminalWeightNote.text(for:")
        )
        check(
            "thickness: the pane is searchable and the control is registered",
            SettingsView.controls(in: "terminal").contains("fontThickness")
                && SettingsView.matches("thickness", section: "terminal")
        )
    }

    private static func weightChecks(_ check: (String, Bool) -> Void) {
        let menlo = TerminalFont(family: "Menlo", size: 12)
        let menloWeights = TerminalFontFaces.weights(in: menlo.faces, italic: false)
        check(
            "thickness: Menlo offers exactly its own faces' weights",
            menloWeights == [400, 700]
        )
        let system = TerminalFont(family: "", size: 12)
        let systemWeights = TerminalFontFaces.weights(in: system.faces, italic: false)
        let lightFaces = system.faces.filter {
            !$0.italic && $0.weight < TerminalFontFaces.normalWeight
        }
        check(
            "thickness: SF Mono lists its Light face",
            systemWeights.contains(300)
                && lightFaces.contains {
                    $0.styleName.localizedCaseInsensitiveContains("light")
                }
        )
        let menloNote = TerminalWeightNote.text(for: menlo)
        let expectedList = ListFormatter.localizedString(
            byJoining: ["Regular", "Bold"]
        )
        check(
            "thickness: the Menlo footnote names the family and its faces from the font",
            menloNote == "Menlo ships \(expectedList). Use Thickness for lighter text."
        )
        check(
            "thickness: a family with a lighter face needs no footnote",
            TerminalWeightNote.text(for: system) == nil
        )
    }

    private static func liveRenderChecks(_ check: (String, Bool) -> Void) {
        let text = "The quick brown fox 0123456789"
        let scale: CGFloat = 2
        let metrics = TerminalMetrics(
            font: TerminalFont(family: "Menlo", size: 12),
            displayScale: scale
        )
        let frame = TerminalFrame(
            columns: text.count,
            rows: 1,
            screenRows: [TerminalRow(text: text)]
        )
        let bounds = NSRect(
            x: 0,
            y: 0,
            width: CGFloat(text.count) * metrics.cellWidth,
            height: metrics.cellHeight
        )
        let renderer = CoreTextTerminalRenderer(
            font: TerminalFont(
                family: "Menlo",
                size: 12,
                thicknessPercent: TerminalFontThickness.neutralPercent
            ),
            palette: .reference,
            displayScale: scale
        )
        let view = TerminalView(
            frame: bounds,
            renderer: renderer,
            imageCache: TerminalImageCache(byteBudget: 0)
        )
        let source = StaticFrameSource(frame: frame)
        view.frameSource = source
        view.isRenderVisible = true
        view.windowIsKeyOverride = true

        func ink(at thickness: CGFloat) -> Double? {
            view.apply(
                font: TerminalFont(
                    family: "Menlo",
                    size: 12,
                    thicknessPercent: thickness
                )
            )
            let width = max(1, Int(bounds.width * scale))
            let height = max(1, Int(bounds.height * scale))
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
                ?? CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
            let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) else { return false }
                context.setShouldAntialias(true)
                context.setShouldSmoothFonts(false)
                context.setAllowsFontSubpixelPositioning(false)
                context.setAllowsFontSubpixelQuantization(false)
                context.scaleBy(x: scale, y: scale)
                view.renderer.draw(frame, in: context, bounds: bounds)
                return true
            }
            guard drawn else { return nil }
            let background = Double(renderer.palette.background.green)
            let foreground = Double(renderer.palette.foreground.green)
            let span = foreground - background
            var total = 0.0
            for pixel in 0..<(width * height) {
                let green = Double(pixels[pixel * 4 + 1]) / 255
                total += min(1, max(0, (green - background) / span))
            }
            return total
        }

        guard let neutral = ink(at: TerminalFontThickness.neutralPercent),
              let thinner = ink(at: TerminalFontThickness.minimumPercent),
              let defaultInk = ink(at: TerminalFontThickness.defaultPercent),
              let thicker = ink(at: TerminalFontThickness.maximumPercent)
        else {
            check("thickness: the live view renders at every thickness", false)
            return
        }
        print(
            String(
                format: "thickness: live ink 60 %.1f, default %.1f, 100 %.1f, 140 %.1f",
                thinner,
                defaultInk,
                neutral,
                thicker
            )
        )
        check(
            "thickness: the live view draws 60 lighter than 100 and 140 heavier",
            thinner < neutral * 0.8 && thicker > neutral * 1.2
        )
        let drop = (neutral - defaultInk) / neutral
        print(String(format: "thickness: live default ink drop %.1f%%", drop * 100))
        check(
            "thickness: the live default draws 12 to 18 percent less ink",
            drop >= 0.12 && drop <= 0.18
        )
        check(
            "thickness: applying a font updates the renderer live",
            view.renderer.font.thicknessPercent == TerminalFontThickness.maximumPercent
        )
    }

    private static func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }
}

@MainActor
private final class StaticFrameSource: TerminalFrameSource {
    let frame: TerminalFrame?

    init(frame: TerminalFrame?) {
        self.frame = frame
    }

    func acquireFrame() -> TerminalFrame? { frame }

    func releaseFrame() {}
}
