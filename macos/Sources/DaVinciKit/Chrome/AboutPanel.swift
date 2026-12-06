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
        return options
    }
}
