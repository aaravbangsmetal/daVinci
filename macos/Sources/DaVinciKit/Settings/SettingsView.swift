import AppKit
import SwiftUI
import TerminalView

/// The settings window is a thin sheet over `SettingsModel`; all validation
/// and merging lives in the model and `ConfigWriter`. SwiftUI is used only
/// here, as the architecture allows for settings and secondary views.
public struct SettingsView: View {
    @ObservedObject private var model: SettingsModel
    @FocusState private var fontFamilyFocused: Bool

    public init(model: SettingsModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: appearanceBinding) {
                    ForEach(AppearanceMode.allCases, id: \.self) { mode in
                        Text(mode.settingsTitle).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                ThemePreview(
                    variant: ThemePreviewResolver.variant(for: model.appearance)
                )
                    .frame(height: 104)
                Text("Follow the system or pin daVinci to one appearance. The preview uses the same palette as the terminal.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Window") {
                Toggle("Restore window size and position", isOn: restoreBinding)
                Text(
                    "The daemon keeps the sessions; this preference only remembers "
                        + "where the app drew the window and whether it was full screen."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("Terminal Font") {
                TextField("Family", text: $model.fontFamily)
                    .focused($fontFamilyFocused)
                    .onSubmit { model.commitFontFamily() }
                    .onChange(of: fontFamilyFocused) { _, focused in
                        if !focused { model.commitFontFamily() }
                    }
                HStack {
                    Text("Size")
                    Spacer()
                    Text(sizeText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Stepper("", value: fontSizeBinding, in: 8...72, step: 0.5)
                        .labelsHidden()
                }
                Text("Leave the family empty to use the built-in fixed-pitch face.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("History") {
                Toggle("Save terminal history", isOn: historyBinding)
                Text(
                    "Saved history can contain secrets printed on screen. "
                        + "A private window never saves. Turning this off removes "
                        + "saved history the next time a pane is saved."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("Shortcuts") {
                ForEach(ShortcutAction.allCases) { action in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(action.title)
                            Text(action.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        TextField(
                            "none",
                            text: shortcutBinding(for: action)
                        )
                        .frame(width: 150)
                        .multilineTextAlignment(.trailing)
                        .onSubmit { model.commitShortcut(action) }
                        Button {
                            model.resetShortcut(action)
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        .buttonStyle(.borderless)
                        .help("Restore the current binding")
                    }
                }
                Text(
                    "Write modifiers and a key, for example cmd+shift+d, or "
                        + "\"none\" to free the chord. Conflicts name both actions."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if let error = model.saveError ?? model.externalError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .accessibilityLabel("Settings error: \(error)")
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, minHeight: 560)
    }

    private var appearanceBinding: Binding<AppearanceMode> {
        Binding(
            get: { model.appearance },
            set: {
                model.appearance = $0
                model.commitAppearance()
            }
        )
    }

    private var fontSizeBinding: Binding<Double> {
        Binding(
            get: { model.fontSize },
            set: {
                model.fontSize = $0
                model.commitFontSize()
            }
        )
    }

    private var restoreBinding: Binding<Bool> {
        Binding(
            get: { model.restoreWindowFrames },
            set: {
                model.restoreWindowFrames = $0
                model.commitRestoreWindowFrames()
            }
        )
    }

    private var historyBinding: Binding<Bool> {
        Binding(
            get: { model.historySave },
            set: {
                model.historySave = $0
                model.commitHistorySave()
            }
        )
    }

    private func shortcutBinding(for action: ShortcutAction) -> Binding<String> {
        Binding(
            get: { model.shortcutText[action] ?? "none" },
            set: { model.shortcutText[action] = $0 }
        )
    }

    private var sizeText: String {
        model.fontSize.rounded() == model.fontSize
            ? "\(Int(model.fontSize)) pt"
            : String(format: "%.1f pt", model.fontSize)
    }
}

extension AppearanceMode {
    var settingsTitle: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}
