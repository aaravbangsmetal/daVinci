import AppKit
import SwiftUI

/// One activity state's glyph: the native Settings list squircle, a 24 pt
/// continuous tile with a vertical system-colour gradient and a white SF
/// Symbol at about 60% of the tile. The gradient is two tones of the same
/// system colour, so it follows every appearance and accessibility setting.
struct SettingsActivityGlyph: View {
    let state: ActivityState

    var body: some View {
        RoundedRectangle(
            cornerRadius: DesignTokens.SettingsNotifications.stateGlyphRadius,
            style: .continuous
        )
        .fill(
            LinearGradient(
                colors: [
                    Color(nsColor: tone.blended(
                        withFraction: DesignTokens.SettingsNotifications.stateGlyphLift,
                        of: .white
                    ) ?? tone),
                    Color(nsColor: tone.blended(
                        withFraction: DesignTokens.SettingsNotifications.stateGlyphLift,
                        of: .black
                    ) ?? tone),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .frame(
            width: DesignTokens.SettingsNotifications.stateGlyph,
            height: DesignTokens.SettingsNotifications.stateGlyph
        )
        .overlay {
            Image(systemName: state.symbol)
                .font(.system(
                    size: DesignTokens.SettingsNotifications.stateSymbol,
                    weight: .regular
                ))
                .foregroundStyle(.white)
        }
        .accessibilityHidden(true)
    }

    private var tone: NSColor {
        switch state {
        case .working: DesignTokens.Color.settingsTileBlue
        case .needsAttention: DesignTokens.Color.settingsTileOrange
        case .failed: DesignTokens.Color.settingsTileRed
        case .done: DesignTokens.Color.settingsTileGreen
        }
    }
}
