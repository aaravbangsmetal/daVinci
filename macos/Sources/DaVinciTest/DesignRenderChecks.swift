import AppKit
@testable import DaVinciKit
@testable import Workspace

/// `davinci-app-test --design`: renders the real chrome views offscreen at 2×,
/// writes PNGs and asserts the pixel rules in `docs/design.md` section 6.
///
/// Screen Recording is not needed: every view is drawn through its own layer
/// tree into an sRGB bitmap, so the pixels are the token values themselves.
@MainActor
enum DesignRenderChecks {
    static let scale: CGFloat = 2

    /// Runs the checks and returns the number of failures.
    static func run(arguments: [String]) -> Int {
        let out = outputDirectory(arguments)
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        } catch {
            print("FAIL: cannot create \(out.path): \(error.localizedDescription)")
            return 1
        }
        print("design: writing PNGs to \(out.path)")
        WorkspaceChrome.installDesignTokens()

        var failures = 0
        func report(_ name: String, _ problems: [String]) {
            if problems.isEmpty {
                print("ok: \(name)")
            } else {
                for problem in problems { print("FAIL: \(name): \(problem)") }
                failures += 1
            }
        }

        // `--broken-strip` renders a 0 pt strip through the real assertions,
        // to show what a regression looks like. It always fails.
        let broken = arguments.contains("--broken-strip")

        for appearance in Appearance.allCases {
            for width in [900, 1470] as [CGFloat] {
                let shot = renderStrip(width: width, height: broken ? 0 : 52, appearance: appearance)
                save(shot, "tabstrip-\(Int(width))-\(appearance.name)", in: out)
                report("tab strip \(Int(width)) \(appearance.name) draws tabs", bandProblems(shot, appearance))
                report("tab strip \(Int(width)) \(appearance.name) tab is 28 pt", tabHeightProblems(shot, appearance))
                report(
                    "tab strip \(Int(width)) \(appearance.name) has no accent chrome",
                    accentProblems(shot, allowed: selectedMarkRect)
                )
            }

            for focused in [true, false] {
                let state = focused ? "focused" : "unfocused"
                let shot = renderPane(focused: focused, appearance: appearance)
                save(shot, "pane-\(state)-\(appearance.name)", in: out)
                report("pane \(state) \(appearance.name) edge is recessed", edgeProblems(shot, appearance))
                if !focused {
                    report(
                        "pane unfocused \(appearance.name) fill is paneDimmed",
                        dimmedProblems(shot, appearance)
                    )
                }
                report("pane \(state) \(appearance.name) has no accent chrome", accentProblems(shot, allowed: nil))
            }

            if let shot = renderPalette(appearance: appearance) {
                save(shot, "palette-\(appearance.name)", in: out)
                report("palette \(appearance.name) has no accent chrome", accentProblems(shot, allowed: nil))
            } else {
                print("skip: palette \(appearance.name): content could not be instantiated")
            }
        }

        if NSClassFromString("NSGlassEffectView") != nil {
            let palette = FinderPanelController()
            if let content = palette.window?.contentView {
                content.frame = NSRect(
                    x: 0,
                    y: 0,
                    width: DesignTokens.Palette.width,
                    height: DesignTokens.Palette.height
                )
                content.layoutSubtreeIfNeeded()
                if let glass = firstGlass(in: content) {
                    let inner = (glass.value(forKey: "contentView") as? NSView)?.frame ?? .zero
                    print(
                        "design: glass \(NSStringFromClass(type(of: glass))) "
                            + "frame \(glass.frame) content \(inner)"
                    )
                    report("palette uses the system glass view", [])
                } else {
                    report(
                        "palette uses the system glass view",
                        ["no NSGlassEffectView in the palette hierarchy"]
                    )
                }
            } else {
                report("palette uses the system glass view", ["no palette content view"])
            }
        }

        if !broken {
            // The assertions must reject a strip that drew nothing, and say where.
            let shot = renderStrip(width: 900, height: 0, appearance: .dark)
            let problems = bandProblems(shot, .dark) + tabHeightProblems(shot, .dark)
            let named = problems.contains { $0.contains("px (") && $0.contains("#") }
            report(
                "a 0 pt tab strip fails with a pixel and coordinate",
                named ? [] : ["got \(problems)"]
            )
        }
        return failures
    }

    private static func firstGlass(in view: NSView) -> NSView? {
        if NSStringFromClass(type(of: view)) == "NSGlassEffectView" { return view }
        for subview in view.subviews {
            if let glass = firstGlass(in: subview) { return glass }
        }
        return nil
    }

    private static func outputDirectory(_ arguments: [String]) -> URL {
        if let index = arguments.firstIndex(of: "--out"), arguments.indices.contains(index + 1) {
            return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        }
        return URL(fileURLWithPath: ".context/design-shots/current", isDirectory: true)
    }

    // MARK: Appearance

    enum Appearance: CaseIterable {
        case dark, light

        var name: String { self == .dark ? "dark" : "light" }
        var appearance: NSAppearance {
            NSAppearance(named: self == .dark ? .darkAqua : .aqua)!
        }

        func resolve(_ color: NSColor) -> RGB {
            var rgb = RGB(0, 0, 0)
            appearance.performAsCurrentDrawingAppearance {
                let c = color.usingColorSpace(.sRGB) ?? .black
                rgb = RGB(
                    Int((c.redComponent * 255).rounded()),
                    Int((c.greenComponent * 255).rounded()),
                    Int((c.blueComponent * 255).rounded())
                )
            }
            return rgb
        }
    }

    // MARK: Rendering

    /// The strip on the title-bar band. The band is `frame`, standing in for
    /// the toolbar material, so "non-background" means the strip drew.
    private static let selectedMarkRect = NSRect(x: 8, y: 18, width: 16, height: 16)

    static func renderStrip(width: CGFloat, height: CGFloat, appearance: Appearance) -> Shot {
        let band = NSRect(x: 0, y: 0, width: width, height: 52)
        let container = backdrop(band, appearance: appearance)
        let strip = TabStripView(frame: NSRect(x: 0, y: (52 - height) / 2, width: width, height: height))
        container.addSubview(strip)
        strip.reload(
            items: [
                TabStripItem(id: TabID(), title: "zsh"),
                TabStripItem(id: TabID(), title: "vim notes.md"),
            ],
            selectedIndex: 0
        )
        return snapshot(container, appearance: appearance)
    }

    static func renderPane(focused: Bool, appearance: Appearance) -> Shot {
        let size = NSRect(x: 0, y: 0, width: 600, height: 400)
        let container = backdrop(size, appearance: appearance)
        let card = WorkspacePaneCardView(
            pane: WorkspaceID(high: 0, low: 1),
            style: WorkspacePaneCardStyle.standard
        )
        card.frame = size
        container.addSubview(card)
        card.apply(header: WorkspacePaneHeader(title: "zsh", subtitle: "~/src"), zoomed: false)
        card.setFocus(focused, showsFocus: true, animated: false)
        return snapshot(container, appearance: appearance)
    }

    /// The palette's content view, taken from a panel that is never shown.
    static func renderPalette(appearance: Appearance) -> Shot? {
        let controller = FinderPanelController()
        guard let content = controller.window?.contentView else { return nil }
        content.removeFromSuperview()
        let size = NSRect(x: 0, y: 0, width: DesignTokens.Palette.width, height: DesignTokens.Palette.height)
        let container = backdrop(size, appearance: appearance)
        content.frame = size
        container.addSubview(content)
        return snapshot(container, appearance: appearance)
    }

    private static func backdrop(_ rect: NSRect, appearance: Appearance) -> NSView {
        let view = NSView(frame: rect)
        view.appearance = appearance.appearance
        view.wantsLayer = true
        appearance.appearance.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = DesignTokens.Surface.frame.cgColor
        }
        return view
    }

    private static func snapshot(_ view: NSView, appearance: Appearance) -> Shot {
        // AppKit attaches subview layers only inside a window. The window is
        // never ordered on screen, so no Screen Recording is involved.
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.appearance
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        let width = Int(view.bounds.width * scale)
        let height = Int(view.bounds.height * scale)
        var shot = Shot(width: width, height: height, appearance: appearance)
        guard let layer = view.layer else { return shot }
        prepare(layer)
        shot.pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            // Row 0 of the buffer is the top, matching the flipped views.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            if !view.isFlipped {
                context.translateBy(x: 0, y: view.bounds.height)
                context.scaleBy(x: 1, y: -1)
            }
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            appearance.appearance.performAsCurrentDrawingAppearance {
                layer.render(in: context)
            }
            NSGraphicsContext.current = previous
        }
        return shot
    }

    /// Without a window nothing has drawn yet; draw every layer at 2×.
    private static func prepare(_ layer: CALayer) {
        layer.contentsScale = scale
        layer.setNeedsDisplay()
        layer.displayIfNeeded()
        for sublayer in layer.sublayers ?? [] { prepare(sublayer) }
    }

    private static func save(_ shot: Shot, _ name: String, in directory: URL) {
        let url = directory.appendingPathComponent("\(name).png")
        guard let image = shot.cgImage else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: CGFloat(shot.width) / scale, height: CGFloat(shot.height) / scale)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        do {
            try data.write(to: url)
            print("design: \(url.path)")
        } catch {
            print("design: cannot write \(url.path): \(error.localizedDescription)")
        }
    }

    // MARK: Assertions

    /// At least 400 device pixels of the band differ from the band colour.
    static func bandProblems(_ shot: Shot, _ appearance: Appearance) -> [String] {
        let background = appearance.resolve(DesignTokens.Surface.frame)
        var count = 0
        for y in 0..<shot.height {
            for x in 0..<shot.width where shot[x, y].distance(to: background) > 2 {
                count += 1
            }
        }
        guard count < 400 else { return [] }
        let x = Int(selectedMarkRect.midX * scale)
        let y = shot.height / 2
        return [
            "\(count) non-background pixels in the band, want >= 400; "
                + "px (\(x), \(y)) is \(shot[x, y].hex), band is \(background.hex)",
        ]
    }

    /// Height of the selected fill in a column left of the first mark, where
    /// the fill has no corner and nothing is drawn over it.
    static func tabHeightProblems(_ shot: Shot, _ appearance: Appearance) -> [String] {
        let raised = appearance.resolve(DesignTokens.Surface.raised)
        let x = Int(7 * scale)
        var rows = 0
        for y in 0..<shot.height where shot[x, y].distance(to: raised) <= 2 {
            rows += 1
        }
        let points = CGFloat(rows) / scale
        let want = DesignTokens.Height.tab
        guard abs(points - want) > 1 else { return [] }
        let y = shot.height / 2
        return [
            "selected fill is \(points) pt tall in column px x=\(x), want \(want) ± 1; "
                + "px (\(x), \(y)) is \(shot[x, y].hex), want raised \(raised.hex)",
        ]
    }

    /// The pane edge is darker than the pane fill (a recess, not an outline),
    /// and in dark mode no edge pixel is brighter than #3A3A3A.
    static func edgeProblems(_ shot: Shot, _ appearance: Appearance) -> [String] {
        var problems: [String] = []
        let midY = shot.height / 2
        let fillPoint = (Int(40 * scale), midY)
        let fill = shot[fillPoint.0, fillPoint.1]
        // Straight runs of the outer device pixel on all four sides.
        let corner = Int((DesignTokens.Radius.pane + 2) * scale)
        var edge: [(Int, Int)] = []
        for y in corner..<(shot.height - corner) {
            edge.append((0, y))
            edge.append((shot.width - 1, y))
        }
        for x in corner..<(shot.width - corner) {
            edge.append((x, 0))
            edge.append((x, shot.height - 1))
        }
        if let (x, y) = edge.first(where: { shot[$0.0, $0.1].luminance >= fill.luminance }) {
            problems.append(
                "edge px (\(x), \(y)) is \(shot[x, y].hex), not darker than the fill "
                    + "\(fill.hex) at px (\(fillPoint.0), \(fillPoint.1))"
            )
        }
        if appearance == .dark, let (x, y) = edge.first(where: { shot[$0.0, $0.1].maxChannel > 0x3A }) {
            problems.append("edge px (\(x), \(y)) is \(shot[x, y].hex), brighter than #3A3A3A")
        }
        return problems
    }

    /// The unfocused pane body reads as the `paneDimmed` token, ± 2.
    static func dimmedProblems(_ shot: Shot, _ appearance: Appearance) -> [String] {
        let want = appearance.resolve(DesignTokens.Surface.paneDimmed)
        let x = shot.width / 2
        let y = shot.height / 2
        let got = shot[x, y]
        guard got.distance(to: want) > 2 else { return [] }
        return ["px (\(x), \(y)) is \(got.hex), want paneDimmed \(want.hex) ± 2"]
    }

    /// Chrome is monochrome: no saturated pixel outside `allowed`, which is
    /// the selected program mark in points.
    static func accentProblems(_ shot: Shot, allowed: NSRect?) -> [String] {
        let exempt = allowed.map {
            NSRect(x: $0.minX * scale, y: $0.minY * scale, width: $0.width * scale, height: $0.height * scale)
        }
        var count = 0
        var first: (Int, Int)?
        for y in 0..<shot.height {
            for x in 0..<shot.width where shot[x, y].isSaturated {
                if let exempt, exempt.contains(NSPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) { continue }
                count += 1
                if first == nil { first = (x, y) }
            }
        }
        guard let (x, y) = first else { return [] }
        return ["\(count) saturated pixels; first at px (\(x), \(y)) is \(shot[x, y].hex)"]
    }
}

// MARK: Pixels

struct RGB: Equatable {
    var r: Int, g: Int, b: Int

    init(_ r: Int, _ g: Int, _ b: Int) {
        self.r = r
        self.g = g
        self.b = b
    }

    var hex: String { String(format: "#%02X%02X%02X", r, g, b) }
    var maxChannel: Int { max(r, g, b) }
    var luminance: Double { 0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b) }

    func distance(to other: RGB) -> Int {
        max(abs(r - other.r), abs(g - other.g), abs(b - other.b))
    }

    /// An accent-like colour: clearly chromatic and not near black.
    var isSaturated: Bool {
        let high = maxChannel
        let low = min(r, g, b)
        guard high > 48 else { return false }
        return Double(high - low) / Double(high) > 0.35
    }
}

struct Shot {
    let width: Int
    let height: Int
    let appearance: DesignRenderChecks.Appearance
    var pixels: [UInt8]

    init(width: Int, height: Int, appearance: DesignRenderChecks.Appearance) {
        self.width = width
        self.height = height
        self.appearance = appearance
        pixels = [UInt8](repeating: 0, count: max(0, width * height * 4))
    }

    /// Un-premultiplied sRGB at device pixel (x, y), top-left origin.
    subscript(x: Int, y: Int) -> RGB {
        guard x >= 0, y >= 0, x < width, y < height else { return RGB(0, 0, 0) }
        let i = (y * width + x) * 4
        let a = Int(pixels[i + 3])
        guard a > 0 else { return RGB(0, 0, 0) }
        func channel(_ v: UInt8) -> Int { min(255, (Int(v) * 255 + a / 2) / a) }
        return RGB(channel(pixels[i]), channel(pixels[i + 1]), channel(pixels[i + 2]))
    }

    var cgImage: CGImage? {
        guard width > 0, height > 0 else { return nil }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}
