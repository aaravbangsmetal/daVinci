import SwiftUI
import TerminalView

/// Themes: the one appearance control, shown as three selectable preview
/// cards, then the effective palette and the two palettes daVinci ships.
struct ThemesPane: View {
    @ObservedObject var model: SettingsModel
    var query = ""

    @Environment(\.colorScheme) private var colorScheme

    private var filter: SettingsSearchFilter {
        SettingsSearchFilter(query: query, pane: .themes)
    }

    private var showsAppearance: Bool { filter.shows(.appearance) }

    private var appearanceBinding: Binding<AppearanceMode> {
        Binding(
            get: { model.appearance },
            set: { model.appearance = $0; model.commitAppearance() }
        )
    }

    private var effectiveCaption: String {
        switch model.appearance {
        case .system:
            return effectiveVariant == .dark
                ? "System appearance, currently Midnight."
                : "System appearance, currently Daylight."
        case .light:
            return "Always Daylight."
        case .dark:
            return "Always Midnight."
        }
    }

    private func variant(for mode: AppearanceMode) -> TerminalThemeVariant {
        mode == .dark ? .dark : .light
    }

    private var effectiveVariant: TerminalThemeVariant {
        ThemePreviewResolver.variant(for: model.appearance, colorScheme: colorScheme)
    }

    var body: some View {
        SettingsForm(model: model) {
            if showsAppearance {
                Section {
                    HStack(alignment: .top, spacing: DesignTokens.Space.m) {
                        ForEach(AppearanceMode.allCases, id: \.self) { mode in
                            AppearanceCard(
                                mode: mode,
                                variant: mode == .system ? effectiveVariant : variant(for: mode),
                                isSelected: model.appearance == mode
                            ) {
                                appearanceBinding.wrappedValue = mode
                            }
                        }
                    }
                } header: {
                    Text("Appearance")
                } footer: {
                    SettingsFooterNote("System follows the appearance set in macOS Settings.")
                }

                Section {
                    ThemePreview(variant: effectiveVariant)
                    Text(effectiveCaption)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Effective Palette")
                }

                Section {
                    HStack(alignment: .top, spacing: DesignTokens.Space.m) {
                        ShippedThemeCard(name: "Daylight", variant: .light)
                        ShippedThemeCard(name: "Midnight", variant: .dark)
                    }
                } header: {
                    Text("Shipped Themes")
                } footer: {
                    SettingsFooterNote(
                        "The terminal palette follows the appearance. daVinci ships these two palettes."
                    )
                }
            } else {
                SettingsNoMatches(query: query)
            }
        }
    }

}

/// One selectable appearance option: a real palette preview, its name and a
/// check mark when it is the current choice. The three cards are one control.
private struct AppearanceCard: View {
    let mode: AppearanceMode
    let variant: TerminalThemeVariant
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s) {
                ThemePreview(variant: variant)
                HStack(spacing: DesignTokens.Space.xs) {
                    Text(mode.settingsTitle)
                        .font(.body)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(DesignTokens.Space.s)
            .background(
                RoundedRectangle(
                    cornerRadius: DesignTokens.Radius.settingsCard,
                    style: .continuous
                )
                .fill(
                    isSelected
                        ? Color(nsColor: DesignTokens.Color.settingsSelection)
                        : Color(nsColor: DesignTokens.Surface.window)
                )
            )
            .overlay {
                RoundedRectangle(
                    cornerRadius: DesignTokens.Radius.settingsCard,
                    style: .continuous
                )
                .strokeBorder(
                    Color(nsColor: .separatorColor),
                    lineWidth: DesignTokens.Line.paneEdge
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(mode.settingsTitle) appearance")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// An informational card for one of the two palettes daVinci ships.
private struct ShippedThemeCard: View {
    let name: String
    let variant: TerminalThemeVariant

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s) {
            ThemePreview(variant: variant)
            Text(name)
                .font(.body)
        }
        .padding(DesignTokens.Space.s)
        .background(
            RoundedRectangle(
                cornerRadius: DesignTokens.Radius.settingsCard,
                style: .continuous
            )
            .fill(Color(nsColor: DesignTokens.Surface.window))
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: DesignTokens.Radius.settingsCard,
                style: .continuous
            )
            .strokeBorder(
                Color(nsColor: .separatorColor),
                lineWidth: DesignTokens.Line.paneEdge
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name) terminal palette")
    }
}
