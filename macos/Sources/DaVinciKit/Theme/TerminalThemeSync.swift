import AppKit
import Foundation
import TerminalView

/// The daemon's `theme.set` payload. Colours are `#rrggbb` strings; the
/// daemon-owned terminal answers OSC 4/10/11/12 from them and reports
/// `CSI ? 996 n` from `scheme`.
public struct TerminalThemeParams: Equatable, Sendable {
    public var foreground: String
    public var background: String
    public var cursor: String
    public var palette: [String]
    public var scheme: String

    public init(
        foreground: String,
        background: String,
        cursor: String,
        palette: [String],
        scheme: String
    ) {
        self.foreground = foreground
        self.background = background
        self.cursor = cursor
        self.palette = palette
        self.scheme = scheme
    }

    /// The `params` object for `theme.set`.
    public var jsonObject: [String: Any] {
        [
            "foreground": foreground,
            "background": background,
            "cursor": cursor,
            "palette": palette,
            "scheme": scheme,
        ]
    }

    /// One opaque sRGB colour as the wire's `#rrggbb`.
    public static func hex(_ color: RGBAColor) -> String {
        func channel(_ value: CGFloat) -> Int {
            Int((min(max(value, 0), 1) * 255).rounded())
        }
        return String(
            format: "#%02x%02x%02x",
            channel(color.red),
            channel(color.green),
            channel(color.blue)
        )
    }
}

/// Turns the app's resolved terminal theme into `theme.set` params.
public enum TerminalThemeResolver {
    /// The pane paper the card paints, resolved for `appearance`. The app
    /// installs `DesignTokens.Surface.pane` into the card's chrome, so this is
    /// the same token rather than a second value.
    public static func paperColor(for appearance: NSAppearance) -> RGBAColor {
        var resolved = RGBAColor(gray: 0)
        appearance.performAsCurrentDrawingAppearance {
            let paper = DesignTokens.Surface.pane
            let srgb = paper.usingColorSpace(.sRGB) ?? paper
            resolved = RGBAColor(
                red: srgb.redComponent,
                green: srgb.greenComponent,
                blue: srgb.blueComponent,
                alpha: 1
            )
        }
        return resolved
    }

    /// The theme a program should observe. A user theme that sets colours
    /// supplies its own `background`; otherwise the background is the paper
    /// the viewer actually sees under the text. `cursor` follows the cursor
    /// colour setting and `scheme` the effective appearance.
    public static func params(
        palette: TerminalPalette,
        cursor: RGBAColor? = nil,
        background: RGBAColor? = nil,
        appearance: NSAppearance,
        scheme: TerminalColorScheme? = nil
    ) -> TerminalThemeParams {
        let appearanceTheme = SystemTheme(appearance: appearance)
        let resolvedScheme = scheme
            ?? (appearanceTheme == .dark ? .dark : .light)
        return TerminalThemeParams(
            foreground: TerminalThemeParams.hex(palette.foreground),
            background: TerminalThemeParams.hex(background ?? paperColor(for: appearance)),
            cursor: TerminalThemeParams.hex(cursor ?? palette.cursor),
            palette: palette.ansi.map(TerminalThemeParams.hex),
            scheme: resolvedScheme == .dark ? "dark" : "light"
        )
    }
}

/// Coalesces theme declarations into one send per run-loop turn and drops an
/// unchanged declaration. The owner delivers it off the main thread.
@MainActor
public final class TerminalThemeSync {
    public typealias Deliver = @MainActor (TerminalThemeParams) -> Void

    private let deliver: Deliver
    private var lastDelivered: TerminalThemeParams?
    private var pending: TerminalThemeParams?
    private var scheduled = false

    public init(deliver: @escaping Deliver) {
        self.deliver = deliver
    }

    /// The params handed to `deliver` most recently.
    public var delivered: TerminalThemeParams? { lastDelivered }

    /// Queue a declaration. A forced update resends the same params, which a
    /// fresh connection needs; otherwise identical params are dropped.
    public func update(_ params: TerminalThemeParams, force: Bool = false) {
        if force {
            lastDelivered = nil
        }
        if params == lastDelivered {
            // A later declaration in the same turn can return to what the
            // daemon already has, which cancels the queued intermediate one.
            pending = nil
            return
        }
        pending = params
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.flush()
            }
        }
    }

    private func flush() {
        scheduled = false
        guard let next = pending else { return }
        pending = nil
        guard next != lastDelivered else { return }
        lastDelivered = next
        deliver(next)
    }
}
