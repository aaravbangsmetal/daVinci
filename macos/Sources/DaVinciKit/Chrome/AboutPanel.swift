import AppKit

/// The About panel's content. Values come from the bundle when the app runs
/// from a built bundle and fall back to the client version during `swift run`,
/// so the panel is never blank or wrong about which build is open.
@MainActor
public enum AboutPanel {
    public static let applicationName = "daVinci"

    public static func buildNumber(bundle: Bundle = .main) -> String {
        guard let value = bundle.infoDictionary?["CFBundleVersion"] as? String,
              !value.isEmpty
        else { return "development" }
        return value
    }

    public static func version(clientVersion: String, bundle: Bundle = .main) -> String {
        if let value = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
           !value.isEmpty,
           value != "0.0.0"
        {
            return value
        }
        return clientVersion
    }

    public static func credits() -> NSAttributedString {
        let text = """
        A macOS terminal multiplexer. Sessions live in a small background \
        daemon, so they keep running while a window is hidden or the app is busy.

        Original interface and palette. MIT licensed.
        """
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineSpacing = 2
        return NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
        )
    }

    public static func options(
        clientVersion: String,
        bundle: Bundle = .main
    ) -> [NSApplication.AboutPanelOptionKey: Any] {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: applicationName,
            .applicationVersion: version(clientVersion: clientVersion, bundle: bundle),
            .version: "Build \(buildNumber(bundle: bundle))",
            .credits: credits(),
        ]
        if let icon = AppIcon.image(bundle: bundle) ?? AppIcon.placeholder() {
            options[.applicationIcon] = icon
        }
        return options
    }
}

/// Finds the original app icon in a built bundle, and draws a small original
/// placeholder when the executable runs outside one. The placeholder is a
/// rounded ink tile with a coral prompt mark; it shares no artwork or layout
/// with another terminal.
@MainActor
public enum AppIcon {
    public static func image(bundle: Bundle = .main) -> NSImage? {
        guard let url = bundle.url(forResource: "davinci", withExtension: "icns")
            ?? bundle.url(forResource: "davinci", withExtension: "png")
        else { return nil }
        return NSImage(contentsOf: url)
    }

    /// Set the dock icon when the process is not a packaged bundle.
    public static func install(bundle: Bundle = .main) {
        if let icon = image(bundle: bundle) ?? placeholder() {
            NSApplication.shared.applicationIconImage = icon
        }
    }

    public static func placeholder(size: CGFloat = 512) -> NSImage? {
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        defer { image.unlockFocus() }

        let bounds = NSRect(x: 0, y: 0, width: size, height: size)
        let radius = size * 0.22
        let tile = NSBezierPath(roundedRect: bounds.insetBy(dx: size * 0.04, dy: size * 0.04),
                                xRadius: radius, yRadius: radius)
        NSColor(srgbRed: 0x12 / 255, green: 0x16 / 255, blue: 0x1B / 255, alpha: 1).setFill()
        tile.fill()

        let paper = NSColor(srgbRed: 0xE6 / 255, green: 0xE9 / 255, blue: 0xEC / 255, alpha: 1)
        let prompt = NSColor(srgbRed: 0x7F / 255, green: 0xD1 / 255, blue: 0xC1 / 255, alpha: 1)

        // A coral chevron and one paper rule, drawn procedurally.
        let chevron = NSBezierPath()
        let left = size * 0.30
        let midX = size * 0.45
        let right = size * 0.60
        let top = size * 0.64
        let bottom = size * 0.36
        chevron.move(to: NSPoint(x: left, y: top))
        chevron.line(to: NSPoint(x: midX, y: size * 0.50))
        chevron.line(to: NSPoint(x: left, y: bottom))
        chevron.lineWidth = size * 0.055
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        prompt.setStroke()
        chevron.stroke()

        let rule = NSBezierPath()
        rule.move(to: NSPoint(x: right - size * 0.04, y: size * 0.50))
        rule.line(to: NSPoint(x: size * 0.78, y: size * 0.50))
        rule.lineWidth = size * 0.055
        rule.lineCapStyle = .round
        paper.setStroke()
        rule.stroke()

        return image
    }
}
