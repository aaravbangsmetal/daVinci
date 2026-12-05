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
        VStack(alignment: .leading, spacing: 4) {
            Text("daVinci ~ preview")
                .foregroundStyle(color(palette.foreground))
            Text("$ make check")
                .foregroundStyle(color(palette.ansi[10]))
            Text("build ok · 3.2s")
                .foregroundStyle(color(palette.ansi[14]))
            HStack(spacing: 3) {
                ForEach(0..<8, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color(palette.ansi[index]))
                        .frame(height: 6)
                }
            }
            .padding(.top, 2)
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color(palette.background))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.primary.opacity(0.12))
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(variant == .dark ? "Midnight" : "Daylight") theme preview"
        )
    }

    private func color(_ value: RGBAColor) -> Color {
        Color(
            .sRGB,
            red: Double(value.red),
            green: Double(value.green),
            blue: Double(value.blue),
            opacity: Double(value.alpha)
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
}
