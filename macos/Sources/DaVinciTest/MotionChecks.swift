import AppKit
@testable import DaVinciKit
@testable import Workspace

/// Structural motion: the spring is the one token, Reduce Motion keeps a
/// cross-fade, and `--motion-shots` writes a five-frame sequence for the PR.
@MainActor
enum MotionChecks {
    static func run(_ check: (String, Bool) -> Void) {
        check(
            "motion: the structural spring is one token with no bounce",
            DesignTokens.Motion.structural.duration == 0.24
                && WorkspaceChrome.fallback.structuralDuration == 0.24
                && WorkspaceChrome.fallback.cardCloseScale == DesignTokens.Motion.cardCloseScale
        )
        check(
            "motion: the closing card keeps a small contract",
            DesignTokens.Motion.cardCloseScale > 0.9
                && DesignTokens.Motion.cardCloseScale < 1
        )
        if CommandLine.arguments.contains("--motion-shots") {
            writeFrames(arguments: CommandLine.arguments)
        }
    }

    private static func writeFrames(arguments: [String]) {
        let out: URL
        if let index = arguments.firstIndex(of: "--out"), arguments.indices.contains(index + 1) {
            out = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        } else {
            out = URL(fileURLWithPath: ".context/motion-shots", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        WorkspaceChrome.installDesignTokens()
        for dark in [true, false] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            render(action: .split, dark: dark, appearance: appearance, out: out)
            render(action: .close, dark: dark, appearance: appearance, out: out)
        }
    }

    private enum Action {
        case split
        case close
    }

    private static func render(
        action: Action,
        dark: Bool,
        appearance: NSAppearance?,
        out: URL
    ) {
        let a = WorkspaceID(high: 0, low: 1)
        let b = WorkspaceID(high: 0, low: 2)
        let c = WorkspaceID(high: 0, low: 3)
        let d = WorkspaceID(high: 0, low: 4)
        var layout = SplitLayout(pane: a)
        _ = try? layout.split(a, direction: .right, newPane: b, splitID: WorkspaceID(high: 0, low: 101))
        _ = try? layout.split(a, direction: .down, newPane: c, splitID: WorkspaceID(high: 0, low: 102))
        try? layout.focus(a)

        let size = NSSize(width: 1_000, height: 620)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        let workspace = SplitWorkspaceView(
            frame: NSRect(origin: .zero, size: size),
            splitLayout: layout
        )
        workspace.appearance = appearance
        workspace.isAutomaticResizeDraining = false
        workspace.cardStyle = .standard
        workspace.paneMaterial = .paper
        let titles: [WorkspaceID: String] = [a: "alpha", b: "beta", c: "gamma"]
        workspace.headerProvider = { WorkspacePaneHeader(title: titles[$0] ?? "pane") }
        for pane in layout.paneIDs {
            let body = NSView()
            workspace.setContentView(body, for: pane)
        }
        window.contentView = workspace
        workspace.layoutSubtreeIfNeeded()

        switch action {
        case .split:
            _ = try? workspace.splitPane(b, direction: .right, newPane: d, splitID: WorkspaceID(high: 0, low: 103))
        case .close:
            try? workspace.closePane(c)
        }
        workspace.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()

        let name = action == .split ? "split" : "close"
        for (index, progress) in [CGFloat(0), 0.25, 0.5, 0.75, 1].enumerated() {
            _ = workspace.setStructuralMotionProgressForCheck(progress)
            guard let data = snapshot(workspace, appearance: appearance, progress: progress) else { continue }
            let url = out.appendingPathComponent(
                "\(name)-\(dark ? "dark" : "light")-\(index).png"
            )
            try? data.write(to: url)
        }
        window.contentView = nil
        window.close()
    }

    /// Compose one frame from the frozen card layers. Rendering the workspace
    /// root would lay the slots out again; drawing each card's layer at its
    /// interpolated rect keeps the animation geometry and clips the card's
    /// final content exactly as the running animation does.
    private static func snapshot(
        _ workspace: SplitWorkspaceView,
        appearance: NSAppearance?,
        progress: CGFloat
    ) -> Data? {
        let scale: CGFloat = 2
        let width = Int(workspace.bounds.width * scale)
        let height = Int(workspace.bounds.height * scale)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        let draw = {
            let gap = DesignTokens.Surface.window.usingColorSpace(.sRGB) ?? .windowBackgroundColor
            context.setFillColor(gap.cgColor)
            context.fill(CGRect(origin: .zero, size: workspace.bounds.size))
            let t = 1 - pow(1 - min(max(progress, 0), 1), 3)
            var drawn: [WorkspaceID] = []
            for (pane, motion) in workspace.lastStructuralMotions {
                guard let card = workspace.structuralCardForCheck(pane),
                      let layer = card.layer else { continue }
                let rect = NSRect(
                    x: motion.from.minX + (motion.to.minX - motion.from.minX) * t,
                    y: motion.from.minY + (motion.to.minY - motion.from.minY) * t,
                    width: motion.from.width + (motion.to.width - motion.from.width) * t,
                    height: motion.from.height + (motion.to.height - motion.from.height) * t
                )
                let alpha = motion.fadesIn ? t : 1
                context.saveGState()
                context.setAlpha(alpha)
                context.translateBy(x: rect.minX, y: rect.minY)
                layer.render(in: context)
                context.restoreGState()
                drawn.append(pane)
            }
            for placement in workspace.panePlacements() where !drawn.contains(placement.pane) {
                guard let card = workspace.paneCard(placement.pane),
                      let layer = card.layer else { continue }
                let rect = card.convert(card.bounds, to: workspace)
                context.saveGState()
                context.translateBy(x: rect.minX, y: rect.minY)
                layer.render(in: context)
                context.restoreGState()
            }
        }
        if let appearance {
            appearance.performAsCurrentDrawingAppearance(draw)
        } else {
            draw()
        }
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
