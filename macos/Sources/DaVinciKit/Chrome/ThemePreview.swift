import AppKit
import SwiftUI
import TerminalView

/// A compact preview of the active palette. It draws the same colour values
/// the terminal uses, so the settings window shows a real theme rather than a
/// generic swatch. The sample text is original.
public struct ThemePreview: View {
    public let variant: TerminalThemeVariant

    public init(variant: TerminalThemeVariant) {
        self.variant = variant
    }

    private var palette: TerminalPalette {
        TerminalTheme.palette(for: variant)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.xs) {
            Text("daVinci ~ preview")
                .foregroundStyle(palette.foreground.swiftUIColor)
            Text("$ make check")
                .foregroundStyle(palette.ansi[10].swiftUIColor)
            Text("build ok · 3.2s")
                .foregroundStyle(palette.ansi[14].swiftUIColor)
            HStack(spacing: DesignTokens.Space.xxs) {
                ForEach(0..<8, id: \.self) { index in
                    RoundedRectangle(
                        cornerRadius: DesignTokens.Radius.capsule(height: DesignTokens.Space.s),
                        style: .continuous
                    )
                    .fill(palette.ansi[index].swiftUIColor)
                    .frame(height: DesignTokens.Space.s)
                }
            }
            .padding(.top, DesignTokens.Space.xxs)
        }
        .font(.system(.subheadline, design: .monospaced))
        .padding(DesignTokens.Space.panePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.background.swiftUIColor)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                .strokeBorder(
                    Color(nsColor: .separatorColor),
                    lineWidth: DesignTokens.Line.paneEdge
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(variant == .dark ? "Midnight" : "Daylight") theme preview"
        )
    }
}

extension RGBAColor {
    /// The SwiftUI colour for a terminal palette entry. The palette already
    /// resolved the system colours for the appearance it was built for.
    var swiftUIColor: Color {
        Color(
            .sRGB,
            red: Double(red),
            green: Double(green),
            blue: Double(blue),
            opacity: Double(alpha)
        )
    }
}

/// Resolves the preview variant from the settings selection. A pinned theme
/// shows itself; `system` follows the app's current effective appearance so the
/// preview matches the window the user is looking at.
@MainActor
public enum ThemePreviewResolver {
    public static func variant(
        for appearance: AppearanceMode,
        appAppearance: NSAppearance? = NSApp?.effectiveAppearance
    ) -> TerminalThemeVariant {
        switch appearance {
        case .dark:
            return .dark
        case .light:
            return .light
        case .system:
            let match = appAppearance?.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? .dark : .light
        }
    }

    /// The same answer for SwiftUI views, which know the effective colour
    /// scheme without asking AppKit.
    public static func variant(
        for appearance: AppearanceMode,
        colorScheme: ColorScheme
    ) -> TerminalThemeVariant {
        switch appearance {
        case .dark:
            return .dark
        case .light:
            return .light
        case .system:
            return colorScheme == .dark ? .dark : .light
        }
    }
}
