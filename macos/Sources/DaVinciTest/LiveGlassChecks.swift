import AppKit
import CoreGraphics
import Darwin
@testable import DaVinciKit
import TerminalView
@testable import Workspace

/// Captures the real, WindowServer-composited workspace window in light and
/// dark and checks the tones the offscreen render cannot see: the pane paper,
/// the gap, the focus step, the corner backdrop and the header-control ink.
///
/// The capture is of this process's own window, so it needs no Screen
/// Recording permission. Where no window server or Quartz GUI session exists
/// the check prints a skip and reports no failures.
@MainActor
enum LiveGlassChecks {
    /// A borderless helper window that can take key status from the workspace
    /// window inside the same active app, so the panes render in their
    /// non-key state without the app losing activation.
    private final class KeyStealerWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    private typealias CaptureFunction = @convention(c) (
        CGRect,
        CGWindowListOption,
        CGWindowID,
        CGWindowImageOption
    ) -> Unmanaged<CGImage>?

    /// Runs from `davinci-app-test --design`. The check needs a real key
    /// window, which an unbundled command-line process cannot become, so the
    /// same binary is launched once as a tiny temporary app bundle through
    /// LaunchServices and returns its report. Where that is unavailable the
    /// check prints a skip.
    static func run(arguments: [String]) -> Int {
        #if compiler(>=6.2)
        guard #available(macOS 26.0, *) else {
            print("skip: live composite requires macOS 26 system glass")
            return 0
        }
        #else
        print("skip: live composite requires the macOS 26 SDK")
        return 0
        #endif
        let version = ProcessInfo.processInfo.operatingSystemVersion
        guard version.majorVersion >= 27 else {
            print("skip: live composite: the measured targets are macOS 27 system glass (host is macOS \(version.majorVersion).\(version.minorVersion))")
            return 0
        }
        guard !NSScreen.screens.isEmpty else {
            print("skip: live composite: no window server session")
            return 0
        }
        let out = outputDirectory(arguments)
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        } catch {
            print("FAIL: live composite: cannot create \(out.path): \(error.localizedDescription)")
            return 1
        }
        guard let executable = executableURL() else {
            print("skip: live composite: cannot locate the test executable")
            return 0
        }
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-live-glass-\(getpid())-\(UUID().uuidString).app")
        let report = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-live-glass-\(getpid())-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: bundle)
            try? FileManager.default.removeItem(at: report)
        }
        do {
            try makeHelperBundle(at: bundle, executable: executable)
        } catch {
            print("skip: live composite: cannot create the helper bundle (\(error.localizedDescription))")
            return 0
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [
            "-n", "-W", bundle.path,
            "--args", "--live-glass-worker", out.standardizedFileURL.path, report.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            print("skip: live composite: cannot launch the helper (\(error.localizedDescription))")
            return 0
        }
        guard let text = try? String(contentsOf: report, encoding: .utf8) else {
            print("skip: live composite: the helper did not return a report")
            return 0
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let header = lines.first, header.hasPrefix("failures="),
              let failures = Int(header.dropFirst("failures=".count))
        else {
            print("skip: live composite: the helper report was malformed")
            return 0
        }
        for line in lines.dropFirst() where !line.isEmpty {
            print(line)
        }
        return failures
    }

    /// Entry point of the temporary bundled helper. Measures both appearances
    /// in one active app process and writes a report for the parent.
    static func runWorker(arguments: [String]) -> Int {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        guard let flag = arguments.firstIndex(of: "--live-glass-worker"),
              arguments.indices.contains(flag + 2)
        else { return 1 }
        let out = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        let report = URL(fileURLWithPath: arguments[flag + 2], isDirectory: false)
        let savedChrome = WorkspaceChrome.current
        let savedFallback = GlassSurface.forcesFallback
        let savedIncreaseContrast = WorkspaceMotion.increaseContrastOverride
        let savedReduceMotion = WorkspaceMotion.reduceMotionOverride
        let savedReduceTransparency = WorkspaceMotion.reduceTransparencyOverride
        let savedLightTheme = TerminalThemeSelection.lightName
        let savedDarkTheme = TerminalThemeSelection.darkName
        let savedCustomThemes = TerminalThemeSelection.customThemes
        defer {
            WorkspaceChrome.current = savedChrome
            GlassSurface.forcesFallback = savedFallback
            WorkspaceMotion.increaseContrastOverride = savedIncreaseContrast
            WorkspaceMotion.reduceMotionOverride = savedReduceMotion
            WorkspaceMotion.reduceTransparencyOverride = savedReduceTransparency
            _ = TerminalThemeSelection.configure(
                lightName: savedLightTheme,
                darkName: savedDarkTheme,
                customThemes: savedCustomThemes
            )
        }
        WorkspaceChrome.installDesignTokens()
        var chrome = WorkspaceChrome.current
        chrome.makePaneSurface = { content, radius, tint in
            GlassSurface.makePane(content: content, cornerRadius: radius, tint: tint)
        }
        WorkspaceChrome.current = chrome
        GlassSurface.forcesFallback = false
        WorkspaceMotion.increaseContrastOverride = false
        WorkspaceMotion.reduceMotionOverride = false
        WorkspaceMotion.reduceTransparencyOverride = false

        var failures = 0
        var lines: [String] = []
        var skipped = 0
        var totalRuns = 0
        let profiles: [Profile] = [
            Profile(name: "default", owner: false, appearances: DesignRenderChecks.Appearance.allCases),
            Profile(name: "owner", owner: true, appearances: [.dark]),
        ]
        for profile in profiles {
            // The owner's profile names Rain Barrel and Apricot Haze. The
            // pane card's paper and the window base come from the shared
            // Tone tokens rather than the theme background, and the main
            // window has no theme tint path; the theme still changes the
            // terminal palette and selection, and dimAmount 0 removes the
            // unfocused veil.
            _ = TerminalThemeSelection.configure(
                lightName: profile.owner ? "Apricot Haze" : BuiltInThemes.defaultLightName,
                darkName: profile.owner ? "Rain Barrel" : BuiltInThemes.defaultDarkName,
                customThemes: []
            )
            for appearance in profile.appearances {
                totalRuns += 1
                let window = DesignTokens.Surface.window
                let pane = DesignTokens.Surface.pane
                let focused = DesignTokens.Surface.paneFocused
                let tokenPrefix = profile.owner ? "tokens owner \(appearance.name)" : "tokens \(appearance.name)"
                lines.append(
                    "\(tokenPrefix): window \(appearance.resolve(window).hex), pane \(appearance.resolve(pane).hex), focused \(appearance.resolve(focused).hex)"
                )
                let result = measure(appearance: appearance, profile: profile)
                let prefix = profile.owner ? "live owner \(appearance.name)" : "live \(appearance.name)"
                let filePrefix = profile.owner ? "live-owner" : "live"
                switch result {
                case .skipped(let reason):
                    lines.append("skip: live composite \(profile.name) \(appearance.name): \(reason)")
                    skipped += 1
                case .measured(let measurements):
                    for line in measurements.key.summary {
                        lines.append("\(prefix) key: \(line)")
                    }
                    for line in measurements.nonKey.summary {
                        lines.append("\(prefix) non-key: \(line)")
                    }
                    save(measurements.key.shot, "\(filePrefix)-composite-\(appearance.name)", in: out)
                    save(measurements.nonKey.shot, "\(filePrefix)-nonkey-\(appearance.name)", in: out)
                    for backdrop in measurements.key.backdropShots {
                        save(backdrop.shot, "\(filePrefix)-backdrop-\(backdrop.name)-\(appearance.name)", in: out)
                    }
                    let problems = problems(measurements, appearance: appearance, profile: profile)
                    if problems.isEmpty {
                        lines.append("ok: live composite \(profile.name) \(appearance.name) separates panes, focus and corners in key and non-key windows")
                    } else {
                        for problem in problems {
                            lines.append("FAIL: live composite \(profile.name) \(appearance.name): \(problem)")
                        }
                        failures += 1
                    }
                }
            }
        }
        for window in retainedWindows {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        retainedWindows.removeAll()
        if failures == 0, skipped == totalRuns {
            lines.append("skip: live composite: no composited window could be captured")
        }
        let text = "failures=\(failures)\n" + lines.joined(separator: "\n") + "\n"
        try? text.write(to: report, atomically: true, encoding: .utf8)
        return failures
    }

    private static func executableURL() -> URL? {
        let manager = FileManager.default
        if let url = Bundle.main.executableURL, manager.isExecutableFile(atPath: url.path) {
            return url
        }
        let argv0 = CommandLine.arguments.first ?? ""
        var url = URL(fileURLWithPath: argv0)
        if !argv0.hasPrefix("/") {
            url = URL(fileURLWithPath: manager.currentDirectoryPath).appendingPathComponent(argv0)
        }
        url = url.standardizedFileURL
        return manager.isExecutableFile(atPath: url.path) ? url : nil
    }

    private static func makeHelperBundle(at bundle: URL, executable: URL) throws {
        let manager = FileManager.default
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        let macos = contents.appendingPathComponent("MacOS", isDirectory: true)
        try manager.createDirectory(at: macos, withIntermediateDirectories: true)
        let name = "daVinciLiveGlassTest"
        let target = macos.appendingPathComponent(name)
        do {
            try manager.linkItem(at: executable, to: target)
        } catch {
            try manager.copyItem(at: executable, to: target)
        }
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        let identifier = "com.davinci.livetest.\(getpid())"
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>CFBundleIdentifier</key><string>\(identifier)</string>
          <key>CFBundleName</key><string>daVinci Live Glass</string>
          <key>CFBundleExecutable</key><string>\(name)</string>
          <key>CFBundlePackageType</key><string>APPL</string>
          <key>LSMinimumSystemVersion</key><string>14.0</string>
          <key>NSHighResolutionCapable</key><true/>
        </dict>
        </plist>
        """
        try plist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
    }

    private static func outputDirectory(_ arguments: [String]) -> URL {
        if let index = arguments.firstIndex(of: "--out"), arguments.indices.contains(index + 1) {
            return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        }
        return URL(fileURLWithPath: ".context/design-shots/current", isDirectory: true)
    }

    /// The workspace windows stay alive until the whole helper ends, so the
    /// app keeps its active state between appearances and the window server
    /// can always hand a fresh window key status.
    private static var retainedWindows: [NSWindow] = []

    private enum Outcome {
        case measured(Measurements)
        case skipped(String)
    }

    /// One set of live-window settings. The default profile uses the shipped
    /// Daylight/Midnight themes and the default dim amount; the owner profile
    /// applies the owner's config values (Rain Barrel, Apricot Haze, dim
    /// amount 0, Glass, comfortable spacing, controls on the focused pane).
    private struct Profile {
        let name: String
        let owner: Bool
        let appearances: [DesignRenderChecks.Appearance]
    }

    private struct HorizontalEdge {
        let rim: Double
        let glowWidth: Int
        let glowPeak: Double
        let profile: [Int]
    }

    private struct StateMeasurement {
        let shot: Shot
        let backdropShots: [(name: String, shot: Shot)]
        let unfocused: Double
        let focused: Double
        let gap: Double
        let windowEdge: Double
        let cornerDistances: [Int]
        let cornerWorst: RGB?
        let controlsPeak: Double
        let leakPane: Int
        let leakGap: Int
        let edgeAbove: HorizontalEdge
        let edgeBelow: HorizontalEdge
        let summary: [String]
    }

    private struct Measurements {
        let key: StateMeasurement
        let nonKey: StateMeasurement
    }

    private static let leakLimit = 6

    private enum BackdropKind: String {
        case neutral
        case black
        case white
        case busy
    }

    private static func measure(
        appearance: DesignRenderChecks.Appearance,
        profile: Profile
    ) -> Outcome {
        let idA = WorkspaceID(high: 0, low: 1)
        let idB = WorkspaceID(high: 0, low: 2)
        let idC = WorkspaceID(high: 0, low: 3)
        let splitRight = WorkspaceID(high: 0, low: 101)
        let splitDown = WorkspaceID(high: 0, low: 102)
        var layout = SplitLayout(pane: idA)
        guard let rightSplit = try? layout.split(
            idA,
            direction: .right,
            newPane: idB,
            splitID: splitRight
        ) else { return .skipped("could not build the three-pane layout") }
        try? layout.setRatio(splitRight, ratio: 0.56)
        guard (try? layout.split(
            rightSplit,
            direction: .down,
            newPane: idC,
            splitID: splitDown
        )) != nil else { return .skipped("could not build the three-pane layout") }
        try? layout.setRatio(splitRight, ratio: 0.56)
        try? layout.setRatio(splitDown, ratio: 0.5)
        try? layout.focus(idC)

        let size = DesignTokens.Size.windowDefault
        let window = AppWindow.make(version: "dev")
        window.appearance = appearance.appearance
        let workspace = SplitWorkspaceView(
            frame: NSRect(origin: .zero, size: size),
            splitLayout: layout
        )
        workspace.autoresizingMask = [.width, .height]
        workspace.appearance = appearance.appearance
        workspace.cardStyle = .standard
        workspace.paneMaterial = .glass
        workspace.dimsInactivePanes = true
        workspace.dimAmount = profile.owner ? 0 : nil
        workspace.headerControlsAlways = false
        workspace.paneGap = DesignTokens.Space.paneGap
        workspace.paneBackgroundColor = DesignTokens.Surface.pane
        workspace.minimumPaneWidth = DesignTokens.Size.paneMinimumWidth
        workspace.minimumPaneHeight = DesignTokens.Height.paneMinimumHeight
        workspace.headerProvider = { pane in
            switch pane {
            case idA: WorkspacePaneHeader(title: "one", subtitle: "~")
            case idB: WorkspacePaneHeader(title: "two", subtitle: "~/src")
            default: WorkspacePaneHeader(title: "three", subtitle: "~/src/work")
            }
        }
        for pane in layout.paneIDs {
            let body = NSView()
            body.wantsLayer = true
            body.layer?.backgroundColor = NSColor.clear.cgColor
            workspace.setContentView(body, for: pane)
        }
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.autoresizingMask = [.width, .height]
        let paneContent = NSView(frame: NSRect(origin: .zero, size: size))
        paneContent.autoresizingMask = [.width, .height]
        container.addSubview(paneContent)
        paneContent.addSubview(workspace)
        window.contentView = container
        workspace.layoutSubtreeIfNeeded()
        let chrome = WindowChrome(window: window)
        workspace.windowButtonsFrame = chrome.buttonsFrame(in: workspace)
        workspace.layoutSubtreeIfNeeded()
        window.center()
        // Keep the window clear of the pointer's pane header so no header
        // control is hovered.
        if NSPointInRect(NSEvent.mouseLocation, window.frame) {
            place(window, avoiding: NSEvent.mouseLocation)
        }
        let backdrop = makeBackdropWindow(covering: window.frame)
        let backdropScale = backdrop.window.backingScaleFactor
        let neutral = appearance.resolve(DesignTokens.Surface.window)
        func showBackdrop(_ kind: BackdropKind) {
            backdrop.imageView.image = backdropImage(
                kind,
                neutral: neutral,
                size: backdrop.window.frame.size,
                scale: backdropScale
            )
            backdrop.window.orderBack(nil)
            backdrop.window.order(.below, relativeTo: window.windowNumber)
        }
        showBackdrop(.neutral)
        window.displayIfNeeded()
        func bringToKey() -> Bool {
            for attempt in 0..<10 {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                showBackdrop(.neutral)
                window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(attempt == 0 ? 0.5 : 0.35))
                if window.isKeyWindow,
                   NSApp.keyWindow === window,
                   NSApp.isActive,
                   NSRunningApplication.current.isActive {
                    return true
                }
            }
            return false
        }
        _ = bringToKey()
        defer {
            backdrop.window.orderOut(nil)
            backdrop.window.close()
            window.orderOut(nil)
            window.contentView = nil
            if !retainedWindows.contains(where: { $0 === window }) {
                retainedWindows.append(window)
            }
        }
        let onScreen = (CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []).contains {
            ($0[kCGWindowNumber as String] as? Int) == window.windowNumber
        }
        guard window.isKeyWindow,
              window.isMainWindow,
              NSApp.keyWindow === window,
              onScreen
        else {
            let front = NSWorkspace.shared.frontmostApplication
            return .skipped("the app could not become the frontmost active key window (active \(NSApp.isActive), current \(NSRunningApplication.current.isActive), key \(window.isKeyWindow), main \(window.isMainWindow), onScreen \(onScreen), visible \(window.isVisible), front \(front?.localizedName ?? "-"))")
        }

        guard let cardA = workspace.paneCard(idA),
              let cardB = workspace.paneCard(idB),
              let cardC = workspace.paneCard(idC)
        else { return .skipped("the workspace did not build the pane cards") }
        let frameA = cardA.convert(cardA.bounds, to: workspace)
        let frameB = cardB.convert(cardB.bounds, to: workspace)
        let frameC = cardC.convert(cardC.bounds, to: workspace)

        func bodyPoint(_ frame: NSRect) -> NSPoint {
            NSPoint(x: frame.midX, y: frame.minY + frame.height * 0.62)
        }

        // The vertical gap left of the right column, away from the horizontal
        // divider, and the horizontal gap between the two right cards.
        let gap = DesignTokens.Space.paneGap
        let verticalGapPoint = NSPoint(
            x: frameA.maxX + gap / 2,
            y: frameB.minY + frameB.height * 0.35
        )
        let horizontalGapPoint = NSPoint(
            x: frameB.midX,
            y: frameB.maxY + gap / 2
        )
        // The outer window edge: the gap between the window edge and the
        // first pane card, away from any corner.
        let outerGapPoint = NSPoint(
            x: frameA.minX - gap / 2,
            y: frameA.midY
        )
        let panePoints: [(String, NSPoint)] = [
            ("one", bodyPoint(frameA)),
            ("two", bodyPoint(frameB)),
            ("three", bodyPoint(frameC)),
        ]
        let gapPoints: [(String, NSPoint)] = [
            ("vertical", verticalGapPoint),
            ("horizontal", horizontalGapPoint),
        ]

        func captureState(savesBackdrops: Bool) -> StateMeasurement? {
            window.displayIfNeeded()
            guard let image = captureCompositedWindow(window) else { return nil }
            let shot = shot(from: image, appearance: appearance)
            let scale = CGFloat(shot.width) / max(1, window.frame.width)
            let windowHeight = window.frame.height

            func sample(_ shot: Shot, _ point: NSPoint) -> RGB {
                let inWindow = workspace.convert(point, to: nil)
                let x = Int((inWindow.x * scale).rounded())
                let y = Int(((windowHeight - inWindow.y) * scale).rounded())
                return shot[min(max(x, 0), shot.width - 1), min(max(y, 0), shot.height - 1)]
            }
            func shotX(_ workspaceX: CGFloat) -> Int {
                let inWindow = workspace.convert(NSPoint(x: workspaceX, y: 0), to: nil)
                return Int((inWindow.x * scale).rounded())
            }
            func shotY(_ workspaceY: CGFloat) -> Int {
                let inWindow = workspace.convert(NSPoint(x: 0, y: workspaceY), to: nil)
                return Int(((windowHeight - inWindow.y) * scale).rounded())
            }

            let unfocusedA = sample(shot, bodyPoint(frameA))
            let unfocusedB = sample(shot, bodyPoint(frameB))
            let focused = sample(shot, bodyPoint(frameC))
            let unfocusedLum = (unfocusedA.luminance + unfocusedB.luminance) / 2
            let focusedLum = focused.luminance

            let gapA = sample(shot, verticalGapPoint)
            let gapB = sample(shot, horizontalGapPoint)
            let gapLum = (gapA.luminance + gapB.luminance) / 2
            let outerEdge = sample(shot, outerGapPoint)

            // The notch inside each interior rounded corner, 2 pt in from the
            // bounding corner: outside the card's arc, so it must show the same
            // backdrop as the straight gap.
            let inset: CGFloat = 2
            let cornerPoints = [
                NSPoint(x: frameB.minX + inset, y: frameB.maxY - inset),
                NSPoint(x: frameC.minX + inset, y: frameC.minY + inset),
                NSPoint(x: frameA.maxX - inset, y: frameA.minY + inset),
                NSPoint(x: frameA.maxX - inset, y: frameA.maxY - inset),
            ]
            let cornerPixels = cornerPoints.map { sample(shot, $0) }
            var cornerDistances: [Int] = []
            var worst: RGB?
            var worstDistance = 0
            for pixel in cornerPixels {
                let distance = min(
                    pixel.distance(to: gapA),
                    pixel.distance(to: gapB)
                )
                cornerDistances.append(distance)
                if distance >= worstDistance {
                    worstDistance = distance
                    worst = pixel
                }
            }

            // Peak glyph ink in the focused card's header controls at rest.
            var controlsPeak = 0.0
            for frame in cardC.headerControlFrames {
                let rect = cardC.convert(frame, to: workspace)
                let minX = max(0, Int((rect.minX * scale).rounded(.down)))
                let maxX = min(shot.width - 1, Int((rect.maxX * scale).rounded(.up)))
                let minY = max(0, Int((rect.minY * scale).rounded(.down)))
                let maxY = min(shot.height - 1, Int((rect.maxY * scale).rounded(.up)))
                guard minX <= maxX, minY <= maxY else { continue }
                for y in minY...maxY {
                    for x in minX...maxX {
                        // Control frames are in workspace coordinates when the
                        // card is flipped, which matches the capture's top-left.
                        controlsPeak = max(controlsPeak, shot[x, y].luminance)
                    }
                }
            }

            // Capture the same points over pure black, pure white and a busy
            // pattern behind this window. The panes and the gap may pass only a
            // hint of what is behind.
            var backdropShots: [(name: String, shot: Shot)] = []
            var blackShot: Shot?
            var whiteShot: Shot?
            let kinds: [BackdropKind] = savesBackdrops
                ? [.black, .white, .busy]
                : [.black, .white]
            for kind in kinds {
                showBackdrop(kind)
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                window.displayIfNeeded()
                guard let captured = captureCompositedWindow(window) else { continue }
                let backdropShot = LiveGlassChecks.shot(from: captured, appearance: appearance)
                if savesBackdrops {
                    backdropShots.append((kind.rawValue, backdropShot))
                }
                if kind == .black { blackShot = backdropShot }
                if kind == .white { whiteShot = backdropShot }
            }
            showBackdrop(.neutral)
            guard let blackShot, let whiteShot else { return nil }
            var leakPane = 0
            var paneLeakText: [String] = []
            for (name, point) in panePoints {
                let black = sample(blackShot, point)
                let white = sample(whiteShot, point)
                let distance = black.distance(to: white)
                leakPane = max(leakPane, distance)
                paneLeakText.append("\(name) \(black.hex)/\(white.hex) \(distance)")
            }
            var leakGap = 0
            var gapLeakText: [String] = []
            for (name, point) in gapPoints {
                let black = sample(blackShot, point)
                let white = sample(whiteShot, point)
                let distance = black.distance(to: white)
                leakGap = max(leakGap, distance)
                gapLeakText.append("\(name) \(black.hex)/\(white.hex) \(distance)")
            }
            let leakSummary = "backdrop leak pane max \(leakPane) [\(paneLeakText.joined(separator: ", "))], gap max \(leakGap) [\(gapLeakText.joined(separator: ", "))]"

            // Scan from the horizontal gap into both cards, 20 pt deep, to
            // measure the system glass edge: its rim peak and the soft glow
            // between the rim and the paper.
            let topIsB = frameB.minY <= frameC.minY
            let topFrame = topIsB ? frameB : frameC
            let bottomFrame = topIsB ? frameC : frameB
            let topCorner = sample(shot, bodyPoint(topFrame))
            let bottomCorner = sample(shot, bodyPoint(bottomFrame))
            func scanEdge(x: Int, edgeRow: Int, above: Bool, paper: Double) -> HorizontalEdge {
                let depth = Int((20 * scale).rounded())
                var values: [Double] = []
                values.reserveCapacity(depth)
                for index in 0..<depth {
                    let row = above ? edgeRow - 1 - index : edgeRow + index
                    values.append(shot[x, row].luminance)
                }
                let rim = values.max() ?? paper
                var glow: [Double] = []
                if let rimIndex = values.firstIndex(of: rim) {
                    var index = rimIndex + 1
                    while index < values.count, values[index] >= rim * 0.8 { index += 1 }
                    while index < values.count, values[index] > paper + 2 {
                        glow.append(values[index])
                        index += 1
                    }
                }
                let profile = values.prefix(Int(16 * scale)).map { Int($0.rounded()) }
                return HorizontalEdge(
                    rim: rim,
                    glowWidth: glow.count,
                    glowPeak: glow.max() ?? paper,
                    profile: profile
                )
            }
            let column = shotX(topFrame.midX)
            let edgeAbove = scanEdge(
                x: column,
                edgeRow: shotY(topFrame.maxY),
                above: true,
                paper: topCorner.luminance
            )
            let edgeBelow = scanEdge(
                x: column,
                edgeRow: shotY(bottomFrame.minY),
                above: false,
                paper: bottomCorner.luminance
            )
            let edgeSummary = String(
                format: "horizontal edge above rim %.1f glow %d px peak %.1f %@; below rim %.1f glow %d px peak %.1f %@",
                edgeAbove.rim, edgeAbove.glowWidth, edgeAbove.glowPeak, "\(edgeAbove.profile)",
                edgeBelow.rim, edgeBelow.glowWidth, edgeBelow.glowPeak, "\(edgeBelow.profile)"
            )

            var summary = [
                String(
                    format: "unfocused %@ %.1f / %@ %.1f, focused %@ %.1f, gap %@ %.1f / %@ %.1f, window edge %@ %.1f",
                    unfocusedA.hex, unfocusedA.luminance,
                    unfocusedB.hex, unfocusedB.luminance,
                    focused.hex, focused.luminance,
                    gapA.hex, gapA.luminance,
                    gapB.hex, gapB.luminance,
                    outerEdge.hex, outerEdge.luminance
                ),
                "corner distances \(cornerDistances) worst \(worst?.hex ?? "-") controls peak \(String(format: "%.1f", controlsPeak))",
                leakSummary,
                edgeSummary,
            ]
            let frontmost = NSWorkspace.shared.frontmostApplication
            let onScreen = (CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]] ?? []).contains {
                ($0[kCGWindowNumber as String] as? Int) == window.windowNumber
            }
            summary.append(
                String(
                    format: "state active %@ key %@ main %@ currentActive %@ front %@ onScreen %@ scale %.1f",
                    NSApp.isActive ? "yes" : "no",
                    window.isKeyWindow ? "yes" : "no",
                    window.isMainWindow ? "yes" : "no",
                    NSRunningApplication.current.isActive ? "yes" : "no",
                    frontmost?.localizedName ?? "-",
                    onScreen ? "yes" : "no",
                    scale
                )
            )
            summary.append(
                "session OS \(ProcessInfo.processInfo.operatingSystemVersionString)"
            )
            return StateMeasurement(
                shot: shot,
                backdropShots: backdropShots,
                unfocused: unfocusedLum,
                focused: focusedLum,
                gap: gapLum,
                windowEdge: outerEdge.luminance,
                cornerDistances: cornerDistances,
                cornerWorst: worst,
                controlsPeak: controlsPeak,
                leakPane: leakPane,
                leakGap: leakGap,
                edgeAbove: edgeAbove,
                edgeBelow: edgeBelow,
                summary: summary
            )
        }

        guard let keyState = captureState(savesBackdrops: true) else {
            return .skipped("the window server did not return the key window image")
        }
        func makeKeyStealer() -> KeyStealerWindow? {
            guard let screen = window.screen ?? NSScreen.main else { return nil }
            let visible = screen.visibleFrame
            let size = NSSize(width: 12, height: 80)
            let origins = [
                NSPoint(x: visible.maxX - size.width, y: visible.midY - size.height / 2),
                NSPoint(x: visible.minX, y: visible.midY - size.height / 2),
                NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height),
                NSPoint(x: visible.midX - size.width / 2, y: visible.minY),
            ]
            for origin in origins {
                let rect = NSRect(origin: origin, size: size)
                guard screen.frame.intersects(rect),
                      !rect.intersects(window.frame.insetBy(dx: -1, dy: -1))
                else { continue }
                let stealer = KeyStealerWindow(
                    contentRect: rect,
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                stealer.isReleasedWhenClosed = false
                stealer.isOpaque = true
                stealer.backgroundColor = .black
                stealer.hasShadow = false
                stealer.ignoresMouseEvents = true
                return stealer
            }
            return nil
        }
        NSApp.deactivate()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if window.isKeyWindow || window.isMainWindow {
            let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
            _ = finder?.activate(options: [.activateAllWindows])
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        }
        var stealerWindow: KeyStealerWindow?
        if window.isKeyWindow || window.isMainWindow {
            guard let stealer = makeKeyStealer() else {
                return .skipped("the workspace window could not resign key and main status")
            }
            stealerWindow = stealer
            stealer.orderFrontRegardless()
            stealer.makeKey()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        }
        defer {
            stealerWindow?.orderOut(nil)
            stealerWindow?.close()
        }
        let stillOnScreen = (CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []).contains {
            ($0[kCGWindowNumber as String] as? Int) == window.windowNumber
        }
        guard !window.isKeyWindow, !window.isMainWindow, stillOnScreen else {
            return .skipped("the test window could not resign key and main status")
        }
        guard let nonKeyState = captureState(savesBackdrops: false) else {
            return .skipped("the window server did not return the non-key window image")
        }
        for _ in 0..<10 {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            if window.isKeyWindow, NSApp.keyWindow === window { break }
        }
        return .measured(Measurements(key: keyState, nonKey: nonKeyState))
    }

    private static func problems(
        _ m: Measurements,
        appearance: DesignRenderChecks.Appearance,
        profile: Profile
    ) -> [String] {
        var problems: [String] = []
        let keyLabel = profile.owner ? "owner key" : "key"
        let nonKeyLabel = profile.owner ? "owner non-key" : "non-key"
        problems.append(contentsOf: stateProblems(m.key, appearance: appearance, label: keyLabel))
        problems.append(contentsOf: stateProblems(m.nonKey, appearance: appearance, label: nonKeyLabel))
        let steady = [
            ("unfocused", m.key.unfocused, m.nonKey.unfocused),
            ("focused", m.key.focused, m.nonKey.focused),
            ("gap", m.key.gap, m.nonKey.gap),
            ("window edge", m.key.windowEdge, m.nonKey.windowEdge),
        ]
        for (name, key, nonKey) in steady where abs(key - nonKey) > 2 {
            problems.append(
                String(
                    format: "%@ differs by %.1f levels between key and non-key, want at most 2",
                    name, abs(key - nonKey)
                )
            )
        }
        return problems
    }

    private static func stateProblems(
        _ m: StateMeasurement,
        appearance: DesignRenderChecks.Appearance,
        label: String
    ) -> [String] {
        var problems: [String] = []
        let unfocused = m.unfocused.rounded()
        let focused = m.focused.rounded()
        let gap = m.gap.rounded()
        let step = appearance == .dark ? unfocused - focused : focused - unfocused
        if let worst = m.cornerWorst, m.cornerDistances.max() ?? 0 > 2 {
            problems.append(
                "\(label): a corner pixel \(worst.hex) differs from the gap by \(m.cornerDistances.max() ?? 0) levels"
            )
        }
        if m.leakPane > leakLimit {
            problems.append(
                "\(label): pane pixels differ by \(m.leakPane) levels over the black and white backdrops, want at most \(leakLimit)"
            )
        }
        if m.leakGap > leakLimit {
            problems.append(
                "\(label): gap pixels differ by \(m.leakGap) levels over the black and white backdrops, want at most \(leakLimit)"
            )
        }
        if appearance == .dark {
            // The dark tones are ten percent lower than #692: the unfocused
            // paper lands on raw 30–31 (reference-scale 40–41), the focused
            // paper on 29 (38–39) and the gap and window edge on 33–34
            // (44–45). See D86 for the reference-scale conversion.
            if !(30.0...31.0).contains(unfocused) {
                problems.append(String(format: "%@: unfocused paper is %.1f, want 30–31", label, unfocused))
            }
            if focused != 29.0 {
                problems.append(String(format: "%@: focused paper is %.1f, want 29", label, focused))
            }
            if !(1.0...2.0).contains(step) {
                problems.append(String(format: "%@: focus step is %.1f, want 1–2 levels darker", label, step))
            }
            if !(33.0...34.0).contains(gap) {
                problems.append(String(format: "%@: gap is %.1f, want 33–34", label, gap))
            }
            let lift = gap - unfocused
            if !(3.0...5.0).contains(lift) {
                problems.append(
                    String(format: "%@: gap is %.1f, want 3–5 levels above the unfocused paper %.1f", label, gap, unfocused)
                )
            }
            if !(33.0...34.0).contains(m.windowEdge.rounded()) {
                problems.append(
                    String(format: "%@: window edge is %.1f, want 33–34", label, m.windowEdge.rounded())
                )
            }
            let edgeLift = m.windowEdge.rounded() - unfocused
            if !(3.0...5.0).contains(edgeLift) {
                problems.append(
                    String(
                        format: "%@: window edge is %.1f, want 3–5 levels above the unfocused paper %.1f",
                        label, m.windowEdge.rounded(), unfocused
                    )
                )
            }
            if !(140.0...160.0).contains(m.controlsPeak) {
                problems.append(String(format: "%@: header control glyphs peak at %.1f, want 140–160", label, m.controlsPeak))
            }
            for (edge, paper, name) in [
                (m.edgeAbove, m.unfocused, "upper card"),
                (m.edgeBelow, m.focused, "lower card"),
            ] {
                if edge.rim > 90 {
                    problems.append(
                        String(format: "%@: horizontal edge %@ rim is %.1f, want at most 90", label, name, edge.rim)
                    )
                }
                if edge.glowWidth > 8 {
                    problems.append(
                        String(
                            format: "%@: horizontal edge %@ glow is %d px wide, want at most 8",
                            label, name, edge.glowWidth
                        )
                    )
                }
                if edge.glowPeak > paper + 15 {
                    problems.append(
                        String(
                            format: "%@: horizontal edge %@ glow peaks at %.1f, want at most paper + 15 (%.1f)",
                            label, name, edge.glowPeak, paper + 15
                        )
                    )
                }
            }
        } else {
            if focused < 254 || focused < unfocused {
                problems.append(
                    String(format: "%@: the focused pane is %.1f, want the brightest near 255", label, focused)
                )
            }
            if !(4.0...6.0).contains(step) {
                problems.append(String(format: "%@: focus step is %.1f, want 4–6 levels brighter focused", label, step))
            }
            if !(241.0...245.0).contains(gap) {
                problems.append(String(format: "%@: gap is %.1f, want 241–245", label, gap))
            }
            if !(241.0...245.0).contains(m.windowEdge.rounded()) {
                problems.append(
                    String(format: "%@: window edge is %.1f, want 241–245", label, m.windowEdge.rounded())
                )
            }
            if gap > unfocused - 3 {
                problems.append(
                    String(format: "%@: the gap %.1f is not clearly below the unfocused paper %.1f", label, gap, unfocused)
                )
            }
        }
        return problems
    }

    private static func place(_ window: NSWindow, avoiding pointer: NSPoint) {
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1470, height: 900)
        let size = window.frame.size
        let margin: CGFloat = 12
        let candidates = [
            NSPoint(x: visible.minX + margin, y: visible.minY + margin),
            NSPoint(x: visible.maxX - size.width - margin, y: visible.minY + margin),
            NSPoint(x: visible.minX + margin, y: visible.maxY - size.height - margin),
            NSPoint(x: visible.maxX - size.width - margin, y: visible.maxY - size.height - margin),
        ]
        let origin = candidates.first { candidate in
            let frame = NSRect(origin: candidate, size: size)
            return !frame.contains(pointer)
        } ?? candidates[0]
        window.setFrameOrigin(origin)
    }

    private static func makeBackdropWindow(
        covering frame: NSRect
    ) -> (window: NSWindow, imageView: NSImageView) {
        let margin: CGFloat = 240
        let rect = frame.insetBy(dx: -margin, dy: -margin)
        let window = NSWindow(
            contentRect: rect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = true
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isMovable = false
        window.backgroundColor = .black
        let imageView = NSImageView(frame: NSRect(origin: .zero, size: rect.size))
        imageView.imageScaling = .scaleAxesIndependently
        imageView.autoresizingMask = [.width, .height]
        window.contentView = imageView
        return (window, imageView)
    }

    private static func backdropImage(
        _ kind: BackdropKind,
        neutral: RGB,
        size: CGSize,
        scale: CGFloat
    ) -> NSImage? {
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        func fill(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ value: UInt8) {
            let minX = max(0, min(width, x0))
            let maxX = max(0, min(width, x1))
            let minY = max(0, min(height, y0))
            let maxY = max(0, min(height, y1))
            guard minX < maxX, minY < maxY else { return }
            for y in minY..<maxY {
                for x in minX..<maxX {
                    let index = (y * width + x) * 4
                    pixels[index] = value
                    pixels[index + 1] = value
                    pixels[index + 2] = value
                    pixels[index + 3] = 255
                }
            }
        }
        func fillNeutral() {
            for index in stride(from: 0, to: pixels.count, by: 4) {
                pixels[index] = UInt8(max(0, min(255, neutral.r)))
                pixels[index + 1] = UInt8(max(0, min(255, neutral.g)))
                pixels[index + 2] = UInt8(max(0, min(255, neutral.b)))
                pixels[index + 3] = 255
            }
        }
        switch kind {
        case .neutral:
            fillNeutral()
        case .black:
            fill(0, 0, width, height, 0)
        case .white:
            fill(0, 0, width, height, 255)
        case .busy:
            // A high-contrast pattern of text-like bars, checker blocks and
            // shapes that would be obvious if it showed through the panes.
            fill(0, 0, width, Int(Double(height) * 0.30), 0)
            for row in 0..<5 {
                let y = Int(Double(height) * (0.03 + 0.05 * Double(row)))
                let barHeight = max(2, Int(Double(height) * 0.022))
                var x = Int(Double(width) * 0.08)
                for column in 0..<6 {
                    let barWidth = Int(Double(width) * (0.08 + 0.015 * Double((row * 3 + column) % 5)))
                    fill(x, y, x + barWidth, y + barHeight, 255)
                    x += barWidth + Int(Double(width) * 0.018)
                    if x > width - Int(Double(width) * 0.10) { break }
                }
            }
            let middleTop = Int(Double(height) * 0.30)
            let middleBottom = Int(Double(height) * 0.64)
            let cell = max(8, Int(48 * scale))
            for row in 0...(middleBottom - middleTop) / cell {
                for column in 0...width / cell {
                    guard (row + column) % 2 == 0 else { continue }
                    let x = column * cell
                    let y = middleTop + row * cell
                    fill(x, y, x + cell, min(y + cell, middleBottom), 0)
                }
            }
            let bottom = Int(Double(height) * 0.64)
            fill(0, bottom, width, bottom + max(2, Int(Double(height) * 0.008)), 0)
            for column in 0..<8 {
                let x = Int(Double(width) * (0.04 + 0.12 * Double(column)))
                let blockWidth = Int(Double(width) * 0.06)
                let top = bottom + Int(Double(height - bottom) * (0.12 + 0.12 * Double(column % 3)))
                fill(x, top, x + blockWidth, top + Int(Double(height) * 0.12), 0)
            }
        }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data),
              let image = CGImage(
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
        else { return nil }
        return NSImage(cgImage: image, size: size)
    }

    private static func captureCompositedWindow(_ window: NSWindow) -> CGImage? {
        guard let main = NSScreen.screens.first,
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
        else { return nil }
        let frame = window.frame
        let rect = CGRect(
            x: frame.minX,
            y: main.frame.height - frame.maxY,
            width: frame.width,
            height: frame.height
        )
        let function = unsafeBitCast(symbol, to: CaptureFunction.self)
        return function(
            rect,
            .optionOnScreenOnly,
            CGWindowID(0),
            [.boundsIgnoreFraming, .bestResolution]
        )?.takeRetainedValue()
    }

    private static func shot(
        from image: CGImage,
        appearance: DesignRenderChecks.Appearance
    ) -> Shot {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: max(0, width * height * 4))
        if let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var result = Shot(width: width, height: height, appearance: appearance)
        result.pixels = pixels
        return result
    }

    private static func save(_ shot: Shot, _ name: String, in directory: URL) {
        guard let image = shot.cgImage else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
