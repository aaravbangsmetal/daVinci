import AppKit
import SwiftUI
import TerminalView

/// Terminal: the face, size, weight and preview, the cursor, selection and
/// history. Every row reads and writes a config key the terminal applies live.
/// Line height is absent because the renderer has no such setting.
struct TerminalPane: View {
    @ObservedObject var model: SettingsModel
    var query = ""

    private var filter: SettingsSearchFilter {
        SettingsSearchFilter(query: query, pane: .terminal)
    }

    private var showsFamily: Bool { filter.shows(.fontFamily) }
    private var showsSize: Bool { filter.shows(.fontSize) }
    private var showsTypography: Bool { showsFamily || showsSize }
    private var showsCursorColor: Bool { filter.shows(.cursorColor) }
    private var showsBlink: Bool { filter.shows(.cursorBlink) }
    private var showsPointer: Bool { filter.shows(.hidePointerWhileTyping) }
    private var showsCursor: Bool { showsCursorColor || showsBlink || showsPointer }
    private var showsCopy: Bool { filter.shows(.copyOnSelect) }
    private var showsHistory: Bool { filter.shows(.saveHistory) }

    var body: some View {
        SettingsForm(model: model) {
            if showsTypography {
                Section {
                    if showsFamily {
                        Picker("Terminal font", selection: familyBinding) {
                            ForEach(choices) { choice in
                                Text(choice.name)
                                    .font(font(for: choice.family))
                                    .tag(choice.family)
                            }
                        }
                    }
                    if showsSize {
                        LabeledContent("Font size") {
                            HStack(spacing: DesignTokens.Space.s) {
                                Text(sizeText)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Stepper("Font size", value: sizeBinding, in: 8...72, step: 1)
                                    .labelsHidden()
                            }
                        }
                        Picker("Weight", selection: weightBinding) {
                            ForEach(TerminalFontWeight.allCases, id: \.self) { weight in
                                Text(weight.title).tag(weight)
                            }
                        }
                    }
                    TerminalPreview(
                        family: model.fontFamily,
                        size: model.fontSize,
                        weight: model.fontWeight,
                        cursorColor: model.cursorColor
                    )
                } header: {
                    Text("Typography")
                }
            }

            if showsCursor {
                Section {
                    if showsCursorColor {
                        Picker("Cursor color", selection: cursorColorBinding) {
                            Text("Text Color").tag(CursorColorMode.text)
                            Text("Accent Color").tag(CursorColorMode.accent)
                        }
                    }
                    if showsBlink {
                        SettingsToggle(
                            model: model,
                            flag: .cursorBlink,
                            title: "Blink cursor",
                            detail: "The program can still ask for a steady cursor."
                        )
                    }
                    if showsPointer {
                        SettingsToggle(
                            model: model,
                            flag: .hideMouseWhileTyping,
                            title: "Hide pointer while typing",
                            detail: "Move the mouse to show it again."
                        )
                    }
                } header: {
                    Text("Cursor")
                }
            }

            if showsCopy {
                Section {
                    SettingsToggle(
                        model: model,
                        flag: .copyOnSelect,
                        title: "Copy on selection",
                        detail: "Put selected text on the clipboard when you release the mouse."
                    )
                } header: {
                    Text("Selection")
                }
            }

            if showsHistory {
                Section {
                    Toggle(isOn: Binding(
                        get: { model.historySave },
                        set: { model.historySave = $0; model.commitHistorySave() }
                    )) {
                        SettingsRowLabel(
                            "Save terminal history",
                            detail: "Restores screen and scrollback after relaunch."
                        )
                    }
                    .toggleStyle(.switch)
                } header: {
                    Text("History")
                } footer: {
                    SettingsFooterNote(
                        "History can hold anything printed on screen. Private windows never save."
                    )
                }
            }

            if filter.filtersControls,
               !showsTypography, !showsCursor, !showsCopy, !showsHistory {
                SettingsNoMatches(query: query)
            }
        }
    }

    private var choices: [TerminalFontChoice] {
        TerminalFontCatalog.installedChoices(current: model.fontFamily)
    }

    private func font(for family: String) -> Font {
        if family.isEmpty { return .system(.body, design: .monospaced) }
        return .custom(family, size: DesignTokens.Font.body.pointSize)
    }

    private var familyBinding: Binding<String> {
        Binding(get: { model.fontFamily }, set: { model.fontFamily = $0; model.commitFontFamily() })
    }

    private var cursorColorBinding: Binding<CursorColorMode> {
        Binding(get: { model.cursorColor }, set: { model.cursorColor = $0; model.commitCursorColor() })
    }

    private var sizeBinding: Binding<Double> {
        Binding(get: { model.fontSize }, set: { model.fontSize = $0; model.commitFontSize() })
    }

    private var weightBinding: Binding<TerminalFontWeight> {
        Binding(get: { model.fontWeight }, set: { model.fontWeight = $0; model.commitFontWeight() })
    }

    private var sizeText: String {
        model.fontSize.rounded() == model.fontSize
            ? "\(Int(model.fontSize)) pt"
            : String(format: "%.1f pt", model.fontSize)
    }
}

/// One font choice. The empty family is the system monospaced face, which the
/// terminal calls "SF Mono"; every other entry is an installed family drawn in
/// its own face.
public struct TerminalFontChoice: Identifiable, Equatable, Sendable {
    public let name: String
    public let family: String

    public var id: String { family }

    public init(name: String, family: String) {
        self.name = name
        self.family = family
    }
}

/// The font picker's order: the system face first, then installed fixed-pitch
/// families. A family that is still set in the file but no longer installed
/// stays selectable so the setting is not silently replaced.
public enum TerminalFontCatalog {
    public static let system = TerminalFontChoice(name: "SF Mono", family: "")

    @MainActor
    public static func installedChoices(current: String = "") -> [TerminalFontChoice] {
        choices(installed: MonospacedFamilies.all, current: current)
    }

    public static func choices(
        installed: [String],
        current: String = ""
    ) -> [TerminalFontChoice] {
        var families = installed.filter {
            !$0.isEmpty && $0 != system.name && $0 != system.family
        }
        if !current.isEmpty, !families.contains(current) {
            families.insert(current, at: 0)
        }
        return [system] + families.map { TerminalFontChoice(name: $0, family: $0) }
    }
}

/// The preview line uses the terminal palette for the effective appearance,
/// the selected face and size, and a cursor cell in the configured colour.
private extension TerminalFontWeight {
    var swiftUIWeight: Font.Weight {
        switch self {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        }
    }
}

private struct TerminalPreview: View {
    let family: String
    let size: Double
    let weight: TerminalFontWeight
    let cursorColor: CursorColorMode
    @Environment(\.colorScheme) private var colorScheme

    private var palette: TerminalPalette {
        TerminalTheme.palette(for: colorScheme == .dark ? .dark : .light)
    }

    private var font: Font {
        let base: Font = family.isEmpty
            ? .system(size: size, design: .monospaced)
            : .custom(family, size: size)
        return base.weight(weight.swiftUIWeight)
    }

    private var fill: Color {
        cursorColor == .accent ? palette.cursor.swiftUIColor : palette.foreground.swiftUIColor
    }

    var body: some View {
        HStack(spacing: 0) {
            Text("daVinci ~ $ make check")
                .foregroundStyle(palette.foreground.swiftUIColor)
            Text(" ")
                .background(fill)
        }
        .font(font)
        .lineLimit(1)
        .padding(DesignTokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.background.swiftUIColor)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Terminal preview")
    }
}

/// Installed fixed-pitch families, read once. The terminal grid needs equal
/// advances, so proportional families are not offered.
@MainActor
enum MonospacedFamilies {
    static let all: [String] = NSFontManager.shared.availableFontFamilies.filter { family in
        guard !family.hasPrefix("."),
              let font = NSFont(name: family, size: DesignTokens.Font.monoSize)
                ?? NSFontManager.shared.font(
                    withFamily: family,
                    traits: [],
                    weight: 5,
                    size: DesignTokens.Font.monoSize
                )
        else { return false }
        return font.isFixedPitch
    }
}
