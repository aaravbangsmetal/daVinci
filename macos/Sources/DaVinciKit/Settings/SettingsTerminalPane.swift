import AppKit
import Combine
import CoreText
import SwiftUI
import TerminalView

/// Terminal: the face, style, size, weight and line height with a live
/// preview, the colours, the cursor and the behaviour settings. Every row
/// reads and writes a config key the terminal applies live.
struct TerminalPane: View {
    @ObservedObject var model: SettingsModel
    var query = ""

    @State private var installedFamilies: [String] = []

    private var filter: SettingsSearchFilter {
        SettingsSearchFilter(query: query, pane: .terminal)
    }

    private var showsFamily: Bool { filter.shows(.fontFamily) }
    private var showsStyle: Bool { filter.shows(.fontStyle) }
    private var showsSize: Bool { filter.shows(.fontSize) }
    private var showsLineHeight: Bool { filter.shows(.fontLineHeight) }
    private var showsAdvancedFont: Bool { filter.shows(.advancedFont) }
    private var showsTypography: Bool {
        showsFamily || showsStyle || showsSize || showsLineHeight || showsAdvancedFont
    }
    private var showsColor: Bool { filter.shows(.cursorColor) }
    private var showsContrast: Bool { filter.shows(.minimumContrast) }
    private var showsP3: Bool { filter.shows(.displayP3) }
    private var showsExtendedPalette: Bool { filter.shows(.extendedPalette) }
    private var showsColors: Bool {
        showsColor || showsContrast || showsP3 || showsExtendedPalette
    }
    private var showsCursorStyle: Bool { filter.shows(.cursorStyle) }
    private var showsBlink: Bool { filter.shows(.cursorBlink) }
    private var showsForce: Bool { filter.shows(.cursorForceStyle) }
    private var showsCursor: Bool { showsCursorStyle || showsBlink || showsForce }
    private var showsPointer: Bool { filter.shows(.hidePointerWhileTyping) }
    private var showsCopy: Bool { filter.shows(.copyOnSelect) }
    private var showsHistory: Bool { filter.shows(.saveHistory) }
    private var showsBehaviour: Bool { showsPointer || showsCopy || showsHistory }

    var body: some View {
        SettingsForm(model: model) {
            if showsTypography {
                SettingsSection("Typography") {
                    if showsFamily {
                        SettingsControlRow(title: "Terminal font") {
                            Picker("Terminal font", selection: familyBinding) {
                                ForEach(fontChoices) { choice in
                                    if choice.isExtra {
                                        Divider()
                                    }
                                    Text(choice.name).tag(choice.family)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    if showsStyle || showsSize || showsLineHeight {
                        terminalColumns
                            .settingsRowChrome()
                    }
                    TerminalPreview(
                        family: model.fontFamily,
                        style: model.fontStyle,
                        size: model.fontSize,
                        weight: model.fontWeight,
                        lineHeight: model.fontLineHeight,
                        cellWidth: model.fontCellWidth,
                        ligatures: model.fontLigatures
                    )
                    .settingsRowChrome()
                    if showsAdvancedFont {
                        SettingsNavigationRow(
                            "Advanced font settings",
                            detail: "Ligatures, cell width and fallback font."
                        ) {
                            AdvancedFontSettingsPage(
                                model: model,
                                installedFamilies: installedFamilies
                            )
                        }
                    }
                }
            }

            if showsColors {
                SettingsSection("Colors") {
                    if showsContrast {
                        SettingsToggle(
                            model: model,
                            flag: .minimumContrast,
                            title: "Improve text contrast",
                            detail: "Lift unreadable text toward legibility against its own cell."
                        )
                    }
                    if showsP3 {
                        SettingsToggle(
                            model: model,
                            flag: .displayP3,
                            title: "Use Display P3 colour space",
                            detail: "Read theme and program colours as wide-gamut Display P3."
                        )
                    }
                    if showsExtendedPalette {
                        SettingsControlRow(
                            title: "Extended palette",
                            detail: "Use the standard 256-colour cube or harmonize it with the active theme."
                        ) {
                            Picker("Extended palette", selection: extendedPaletteBinding) {
                                ForEach(ExtendedPaletteMode.allCases, id: \.self) { mode in
                                    Text(mode.settingsTitle).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    if showsColor {
                        SettingsControlRow(title: "Cursor colour") {
                            Picker("Cursor colour", selection: cursorColorBinding) {
                                Text("Text").tag(CursorColorMode.text)
                                Text("Accent").tag(CursorColorMode.accent)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                }
            }

            if showsCursor {
                SettingsSection("Cursor") {
                    CursorPreview(
                        family: model.fontFamily,
                        fontStyle: model.fontStyle,
                        size: model.fontSize,
                        weight: model.fontWeight,
                        lineHeight: model.fontLineHeight,
                        cellWidth: model.fontCellWidth,
                        ligatures: model.fontLigatures,
                        cursorColor: model.cursorColor,
                        style: model.cursorStyle,
                        speed: model.cursorBlinkSpeed
                    )
                    if showsCursorStyle {
                        SettingsControlRow(title: "Cursor style") {
                            Picker("Cursor style", selection: cursorStyleBinding) {
                                ForEach(TerminalCursorStyle.allCases, id: \.self) { style in
                                    Text(style.title).tag(style)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    if showsBlink {
                        SettingsControlRow(title: "Blink speed") {
                            Picker("Blink speed", selection: blinkSpeedBinding) {
                                ForEach(TerminalCursorBlinkSpeed.allCases, id: \.self) { speed in
                                    Text(speed.title).tag(speed)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    if showsForce {
                        SettingsToggle(
                            model: model,
                            flag: .forceCursorStyle,
                            title: "Force style",
                            detail: "Ignore a program's request to change the cursor shape."
                        )
                    }
                }
            }

            if showsBehaviour {
                SettingsSection("Behaviour") {
                    if showsPointer {
                        SettingsToggle(
                            model: model,
                            flag: .hideMouseWhileTyping,
                            title: "Hide pointer while typing",
                            detail: "Move the mouse to show it again."
                        )
                    }
                    if showsCopy {
                        SettingsToggle(
                            model: model,
                            flag: .copyOnSelect,
                            title: "Copy on selection",
                            detail: "Put selected text on the clipboard when you release the mouse."
                        )
                    }
                    if showsHistory {
                        SettingsToggleRow(
                            isOn: Binding(
                                get: { model.historySave },
                                set: { model.historySave = $0; model.commitHistorySave() }
                            ),
                            title: "Save terminal history",
                            detail: "Restores screen and scrollback after relaunch."
                        )
                    }
                } footer: {
                    if showsHistory {
                        SettingsFooterNote(
                            "History can hold anything printed on screen. Private windows never save."
                        )
                    }
                }
            }

            if filter.filtersControls,
               !showsTypography, !showsColors, !showsCursor, !showsBehaviour {
                SettingsNoMatches(query: query)
            }
        }
        // Each visit reads the installed family names, which is cheap, and
        // rescans only when they changed while the pane was closed.
        .task {
            installedFamilies = await MonospacedFamilies.refreshIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: TerminalFontSet.didChange)) { _ in
            Task {
                installedFamilies = await MonospacedFamilies.refreshIfNeeded()
            }
        }
    }

    /// The four typography columns: a 13 pt secondary label above a native
    /// control, each column on one shared centre line and separated by a
    /// hairline divider. Font style is the borderless pop-up on a filled box;
    /// each value sits in one filled field with a small stepper inside and its
    /// unit outside.
    private var terminalColumns: some View {
        HStack(alignment: .top, spacing: DesignTokens.SettingsTerminal.columnGap) {
            if showsStyle {
                column("Font style", width: DesignTokens.SettingsTerminal.styleWidth) {
                    TerminalStylePopUp(
                        titles: terminalFont.faces.map(\.styleName),
                        values: terminalFont.faces.map(\.postScriptName),
                        selection: styleBinding
                    )
                    .modifier(PopUpBox())
                }
            }
            if showsStyle && (showsSize || showsLineHeight) {
                columnDivider
            }
            if showsSize {
                column("Font size", width: DesignTokens.SettingsTerminal.sizeWidth) {
                    TerminalStylePopUp(
                        titles: sizeChoices.map { "\($0) pt" },
                        values: sizeChoices.map(String.init),
                        selection: sizePopupBinding
                    )
                    .modifier(PopUpBox())
                }
            }
            if showsSize {
                columnDivider
            }
            column("Weight", width: DesignTokens.SettingsTerminal.weightWidth) {
                TerminalStylePopUp(
                    titles: weightChoices.map(String.init),
                    values: weightChoices.map(String.init),
                    selection: weightBinding
                )
                .modifier(PopUpBox())
                .accessibilityLabel("Weight")
            }
            if showsLineHeight {
                columnDivider
            }
            if showsLineHeight {
                column("Line height", width: DesignTokens.SettingsTerminal.lineHeightWidth) {
                    TerminalStylePopUp(
                        titles: lineHeightChoices.map { "\($0)%" },
                        values: lineHeightChoices.map(String.init),
                        selection: lineHeightPopupBinding
                    )
                    .modifier(PopUpBox())
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var columnDivider: some View {
        Divider()
            .frame(maxHeight: .infinity)
    }

    private func column<Content: View>(
        _ title: String,
        width: CGFloat,
        @ViewBuilder control: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.SettingsTerminal.columnLabelGap) {
            Text(title)
                .font(.body)
                .foregroundStyle(.secondary)
            control()
                .frame(height: DesignTokens.SettingsTerminal.controlHeight)
        }
        .frame(width: width, alignment: .leading)
    }

    private var fontChoices: [TerminalFontChoice] {
        TerminalFontCatalog.choices(
            installed: installedFamilies,
            current: model.fontFamily
        )
    }

    /// The font a pane builds from the current settings. Style and Weight
    /// list what this font's family offers and show what it draws.
    private var terminalFont: TerminalFont {
        TerminalFont(
            family: model.fontFamily,
            size: CGFloat(model.fontSize),
            weight: model.fontWeight,
            face: model.fontStyle
        )
    }

    /// The weights the family offers in the drawn face's slant, plus the one
    /// drawn when a hand-edited setting names another.
    private var weightChoices: [Int] {
        let font = terminalFont
        let italic = font.regularFace?.italic ?? false
        var weights = TerminalFontFaces.weights(in: font.faces, italic: italic)
        if !weights.contains(font.cssWeight) {
            weights.append(font.cssWeight)
            weights.sort()
        }
        return weights
    }

    /// Choosing a family clears a named face that belonged to the old family
    /// and commits both keys, so the terminal applies them live.
    private var familyBinding: Binding<String> {
        Binding(
            get: { model.fontFamily },
            set: { family in
                guard family != model.fontFamily else { return }
                model.fontFamily = family
                model.fontStyle = ""
                model.fontWeight = .automatic
                model.commitFontFamily()
                model.commitFontStyle()
                model.commitFontWeight()
            }
        )
    }

    /// A face is a weight too, so choosing one hands the weight back to it.
    private var styleBinding: Binding<String> {
        Binding(
            get: { terminalFont.regularFace?.postScriptName ?? "" },
            set: { postScript in
                model.fontStyle = postScript
                model.fontWeight = .automatic
                model.commitFontStyle()
                model.commitFontWeight()
            }
        )
    }

    private var weightBinding: Binding<String> {
        Binding(
            get: { String(terminalFont.cssWeight) },
            set: { text in
                guard let weight = Int(text) else { return }
                let setting = terminalFont.setting(choosing: weight)
                model.fontStyle = setting.face
                model.fontWeight = setting.weight
                model.commitFontStyle()
                model.commitFontWeight()
            }
        )
    }

    private var cursorColorBinding: Binding<CursorColorMode> {
        Binding(get: { model.cursorColor }, set: { model.cursorColor = $0; model.commitCursorColor() })
    }

    private var extendedPaletteBinding: Binding<ExtendedPaletteMode> {
        Binding(
            get: { model.extendedPaletteMode },
            set: { model.extendedPaletteMode = $0; model.commitExtendedPaletteMode() }
        )
    }

    private var cursorStyleBinding: Binding<TerminalCursorStyle> {
        Binding(
            get: { model.cursorStyle },
            set: { model.cursorStyle = $0; model.commitCursorStyle() }
        )
    }

    private var blinkSpeedBinding: Binding<TerminalCursorBlinkSpeed> {
        Binding(
            get: { model.cursorBlinkSpeed },
            set: { model.cursorBlinkSpeed = $0; model.commitCursorBlinkSpeed() }
        )
    }

    private var sizeBinding: Binding<Double> {
        Binding(get: { model.fontSize }, set: { model.fontSize = $0; model.commitFontSize() })
    }

    private var sizeChoices: [Int] { Array(9...32) }

    private var sizePopupBinding: Binding<String> {
        Binding(
            get: { String(Int(model.fontSize.rounded())) },
            set: { if let value = Double($0) { model.fontSize = value; model.commitFontSize() } }
        )
    }

    private var lineHeightChoices: [Int] {
        let low = Int(TerminalLineHeight.minimumPercent.rounded())
        let high = Int(TerminalLineHeight.maximumPercent.rounded())
        return Array(stride(from: low, through: high, by: 5))
    }

    private var lineHeightPopupBinding: Binding<String> {
        Binding(
            get: { String(Int(model.fontLineHeight.rounded())) },
            set: { if let value = Double($0) { model.fontLineHeight = value; model.commitFontLineHeight() } }
        )
    }

    private var lineHeightBinding: Binding<Double> {
        Binding(
            get: { model.fontLineHeight },
            set: { model.fontLineHeight = $0; model.commitFontLineHeight() }
        )
    }
}

/// One font choice. The empty family is the system monospaced face, which the
/// terminal calls "SF Mono"; every other entry is a named fixed-pitch family.
public struct TerminalFontChoice: Identifiable, Equatable, Sendable {
    public let name: String
    public let family: String
    /// A configured family that is not installed, offered last so the
    /// setting is never silently replaced.
    public let isExtra: Bool

    public var id: String { family }

    public init(name: String, family: String, isExtra: Bool = false) {
        self.name = name
        self.family = family
        self.isExtra = isExtra
    }
}

/// The font menu: the system face and every installed fixed-pitch family,
/// sorted by name. A family still set in the file but not installed stays
/// selectable at the bottom.
public enum TerminalFontCatalog {
    public static let system = TerminalFontChoice(name: "SF Mono", family: "")

    @MainActor
    public static func installedChoices(current: String = "") -> [TerminalFontChoice] {
        choices(installed: MonospacedFamilies.all(), current: current)
    }

    public static func choices(
        installed: [String],
        current: String = ""
    ) -> [TerminalFontChoice] {
        // The system face and every installed fixed-pitch family, including
        // the faces the app bundles; nothing is listed that is not installed.
        var choices = [system] + Set(installed).map { TerminalFontChoice(name: $0, family: $0) }
        choices.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !current.isEmpty, !choices.contains(where: { $0.family == current }) {
            choices.append(TerminalFontChoice(name: current, family: current, isExtra: true))
        }
        return choices
    }

    /// Choices for `terminal.font.fallback`: "Automatic" (`""`) first, then
    /// every installed fixed-pitch family (including any configured extra).
    public static func fallbackChoices(
        installed: [String],
        current: String = ""
    ) -> [TerminalFontChoice] {
        var choices = Set(installed)
            .filter { !$0.isEmpty }
            .map { TerminalFontChoice(name: $0, family: $0) }
        choices.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !current.isEmpty, !choices.contains(where: { $0.family == current }) {
            choices.append(TerminalFontChoice(name: current, family: current, isExtra: true))
        }
        return [TerminalFontChoice(name: "Automatic", family: "")] + choices
    }
}

/// Pushed sub-page for advanced terminal font options: code ligatures,
/// horizontal cell width adjustment and preferred fallback font.
private struct AdvancedFontSettingsPage: View {
    @ObservedObject var model: SettingsModel
    var installedFamilies: [String]

    private var cellWidthChoices: [Int] {
        let low = Int(TerminalCellWidth.minimumPercent.rounded())
        let high = Int(TerminalCellWidth.maximumPercent.rounded())
        return Array(stride(from: low, through: high, by: 5))
    }

    private var cellWidthBinding: Binding<String> {
        Binding(
            get: { String(Int(model.fontCellWidth.rounded())) },
            set: {
                if let value = Double($0) {
                    model.fontCellWidth = value
                    model.commitFontCellWidth()
                }
            }
        )
    }

    private var fallbackChoices: [TerminalFontChoice] {
        TerminalFontCatalog.fallbackChoices(
            installed: installedFamilies,
            current: model.fontFallback
        )
    }

    private var fallbackBinding: Binding<String> {
        Binding(
            get: { model.fontFallback },
            set: {
                model.fontFallback = $0
                model.commitFontFallback()
            }
        )
    }

    var body: some View {
        SettingsForm(model: model) {
            SettingsSection("Shaping & Fallback") {
                SettingsToggle(
                    model: model,
                    flag: .fontLigatures,
                    title: "Code ligatures",
                    detail: "Combine multi-character operators such as -> and != when the font provides them."
                )
                SettingsControlRow(
                    title: "Cell width",
                    detail: "Adjust horizontal character spacing relative to the font's advance."
                ) {
                    Picker("Cell width", selection: cellWidthBinding) {
                        ForEach(cellWidthChoices, id: \.self) { percent in
                            Text("\(percent)%").tag(String(percent))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsControlRow(
                    title: "Fallback font",
                    detail: "Preferred fixed-pitch family for glyphs missing from the terminal font."
                ) {
                    Picker("Fallback font", selection: fallbackBinding) {
                        ForEach(fallbackChoices) { choice in
                            if choice.isExtra {
                                Divider()
                            }
                            Text(choice.name).tag(choice.family)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
    }
}

/// The preview paper uses the effective palette, the configured face, size
/// and line height, and our own three-line sample.
private struct TerminalPreview: View {
    let family: String
    let style: String
    let size: Double
    let weight: TerminalFontWeight
    let lineHeight: Double
    var cellWidth: Double = 0
    var ligatures: Bool = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.settingsSurface) private var surface
    @State private var themeRevision = 0

    private var palette: TerminalPalette {
        TerminalThemeSelection.palette(for: colorScheme == .dark ? .dark : .light)
    }

    /// The inset paper follows the Settings surface; only the sample text
    /// takes the terminal palette.
    @ViewBuilder private var paper: some View {
        if colorScheme == .dark {
            surface.card.brightness(-DesignTokens.SettingsTerminal.previewDarkStep)
        } else {
            Color(nsColor: .textBackgroundColor)
        }
    }

    /// The faces a pane draws with, so the preview follows Style and Weight
    /// exactly, including bold and italic picked from the family.
    private var terminalFont: TerminalFont {
        TerminalFont(family: family, size: CGFloat(size), weight: weight, face: style)
    }

    private var lineSpacing: CGFloat {
        max(0, size * DesignTokens.SettingsTerminal.previewLineHeightShare * lineHeight / 100)
    }

    private var cellTracking: CGFloat {
        CGFloat(size) * 0.6 * CGFloat(cellWidth) / 100
    }

    var body: some View {
        let faces = terminalFont
        VStack(alignment: .leading, spacing: DesignTokens.Space.xxs + lineSpacing) {
            Text("~/src/davinci main $ swift build && swift test")
            Text("src/main.swift:4: warning: 'run' is deprecated")
            HStack(spacing: 0) {
                Text("Build complete").font(Font(faces.bold))
                Text(" in 1.24 s").font(Font(faces.italic))
            }
        }
        .foregroundStyle(palette.foreground.swiftUIColor)
        .font(Font(faces.regular))
        .tracking(cellTracking)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(DesignTokens.SettingsTerminal.previewPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper)
        .clipShape(
            RoundedRectangle(
                cornerRadius: DesignTokens.SettingsTerminal.previewRadius,
                style: .continuous
            )
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: DesignTokens.SettingsTerminal.previewRadius,
                style: .continuous
            )
            .strokeBorder(
                Color(nsColor: .separatorColor)
                    .opacity(DesignTokens.SettingsTerminal.previewBorderAlpha),
                lineWidth: DesignTokens.SettingsTerminal.previewBorder
            )
        }
        .padding(.vertical, DesignTokens.SettingsTerminal.previewInset)
        .onReceive(NotificationCenter.default.publisher(for: TerminalThemeSelection.didChange)) { _ in
            themeRevision += 1
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Terminal preview")
    }
}

/// The cursor paper: one prompt line on the terminal's own cell grid with the
/// configured face and the chosen cursor shape, blinking at the chosen speed.
/// The palette is the theme selected for this appearance and the fill follows
/// the Cursor colour row, so the preview draws the cursor the pane draws.
/// Reduce Motion keeps it steady.
struct CursorPreview: View {
    let family: String
    let fontStyle: String
    let size: Double
    let weight: TerminalFontWeight
    let lineHeight: Double
    var cellWidth: Double = 0
    var ligatures: Bool = true
    let cursorColor: CursorColorMode
    let style: TerminalCursorStyle
    let speed: TerminalCursorBlinkSpeed
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.settingsSurface) private var surface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var themeRevision = 0

    /// The prompt sample is sixteen cells including the trailing space, so the
    /// cursor lands in cell sixteen on the same row, as it does after a shell
    /// prompt.
    static let prompt = "~/src/davinci $ "
    static let promptCells = 16

    /// The palette the pane resolves through: the configured theme for this
    /// appearance, not the built-in default.
    static func palette(for colorScheme: ColorScheme) -> TerminalPalette {
        TerminalThemeSelection.palette(for: colorScheme == .dark ? .dark : .light)
    }

    /// The renderer's colour rule: the theme foreground for Text, the theme
    /// cursor for Accent.
    static func resolvedCursorColor(
        _ mode: CursorColorMode,
        in palette: TerminalPalette
    ) -> RGBAColor {
        mode == .accent ? palette.cursor : palette.foreground
    }

    /// The face and cell grid a pane builds from the same settings.
    var font: TerminalFont {
        TerminalFont(
            family: family,
            size: CGFloat(min(72, max(8, size))),
            weight: weight,
            face: fontStyle,
            lineHeightPercent: CGFloat(lineHeight),
            cellWidthPercent: CGFloat(cellWidth),
            ligaturesEnabled: ligatures
        )
    }

    var metrics: TerminalMetrics {
        TerminalMetrics(font: font, displayScale: displayScale)
    }

    @ViewBuilder private var paper: some View {
        if colorScheme == .dark {
            surface.card.brightness(-DesignTokens.SettingsTerminal.previewDarkStep)
        } else {
            Color(nsColor: .textBackgroundColor)
        }
    }

    private var period: TimeInterval {
        reduceMotion ? 0 : DesignTokens.SettingsTerminal.blinkPeriod(speed)
    }

    var body: some View {
        Group {
            if period > 0 {
                TimelineView(.periodic(from: .now, by: period)) { context in
                    line(phase: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                line(phase: 0)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: TerminalThemeSelection.didChange)) { _ in
            themeRevision += 1
        }
        .padding(DesignTokens.SettingsTerminal.cursorPreviewPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper)
        .clipShape(
            RoundedRectangle(
                cornerRadius: DesignTokens.SettingsTerminal.previewRadius,
                style: .continuous
            )
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: DesignTokens.SettingsTerminal.previewRadius,
                style: .continuous
            )
            .strokeBorder(
                Color(nsColor: .separatorColor)
                    .opacity(DesignTokens.SettingsTerminal.previewBorderAlpha),
                lineWidth: DesignTokens.SettingsTerminal.previewBorder
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cursor preview, \(style.title), \(speed.title) blink")
    }

    private func line(phase: TimeInterval) -> some View {
        let visible = period <= 0 || Int(phase / period) % 2 == 0
        let metrics = self.metrics
        let font = self.font
        return Canvas { context, canvasSize in
            draw(
                in: &context,
                size: canvasSize,
                font: font,
                metrics: metrics,
                cursorVisible: visible
            )
        }
        .frame(height: metrics.cellHeight)
    }

    /// Draw one cell-grid line. The context flips to the terminal's y-up space
    /// so the shared geometry, the baseline and CoreText agree with the pane.
    private func draw(
        in context: inout GraphicsContext,
        size: CGSize,
        font: TerminalFont,
        metrics: TerminalMetrics,
        cursorVisible: Bool
    ) {
        guard size.width > 0, size.height > 0 else { return }
        let palette = Self.palette(for: colorScheme)
        let color = Self.resolvedCursorColor(cursorColor, in: palette)
        let bounds = CGRect(origin: .zero, size: size)
        let cell = metrics.cellRect(column: Self.promptCells, row: 0, in: bounds)
        let rect = TerminalCursorGeometry.rect(for: style.shape, cell: cell, metrics: metrics)
        let stroked = TerminalCursorGeometry.isStroked(style.shape)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font.regular,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                palette.foreground.cgColor,
        ]
        let attributed = NSAttributedString(string: Self.prompt, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributed as CFAttributedString)
        let baseline = metrics.baselineY(0, in: bounds)
        let fill = color.cgColor
        context.withCGContext { cg in
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            if cursorVisible {
                if stroked {
                    cg.setStrokeColor(fill)
                    cg.stroke(rect)
                } else {
                    cg.setFillColor(fill)
                    cg.fill(rect)
                }
            }
            cg.textPosition = CGPoint(x: bounds.minX, y: baseline)
            CTLineDraw(line, cg)
        }
    }
}

/// The filled box the Font style, Font size and Weight pop-ups sit on. Its
/// edge shows only under Increase Contrast.
private struct PopUpBox: ViewModifier {
    @Environment(\.settingsSurface) private var surface
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .padding(.leading, DesignTokens.SettingsTerminal.stylePopUpInset)
            .padding(.trailing, DesignTokens.SettingsTerminal.stylePopUpTrailingInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(
                    cornerRadius: DesignTokens.Radius.control,
                    style: .continuous
                )
                .fill(surface.field)
            )
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(
                        cornerRadius: DesignTokens.Radius.control,
                        style: .continuous
                    )
                    .strokeBorder(
                        Color(nsColor: .separatorColor),
                        lineWidth: DesignTokens.SettingsTerminal.fieldBorderWidth
                    )
                }
            }
    }
}

/// The Font style control: the native bordered pop-up button, so AppKit draws
/// the bezel, the pressed state and the chevron. The first item is the weight
/// fallback and writes an empty style.
private struct TerminalStylePopUp: NSViewRepresentable {
    let titles: [String]
    let values: [String]
    @Binding var selection: String

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.isBordered = false
        button.controlSize = .regular
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        // Items are added one by one and carry their value: adding titles in
        // bulk drops repeated ones, and two faces may share a style name,
        // which shifted every later choice onto the wrong face.
        let menuValues = button.itemArray.map { $0.representedObject as? String }
        if menuValues != values || button.itemTitles != titles {
            button.removeAllItems()
            for (title, value) in zip(titles, values) {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.representedObject = value
                button.menu?.addItem(item)
            }
        }
        if let index = values.firstIndex(of: selection), button.indexOfSelectedItem != index {
            button.selectItem(at: index)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<String>

        init(selection: Binding<String>) {
            self.selection = selection
        }

        @objc func changed(_ sender: NSPopUpButton) {
            guard let value = sender.selectedItem?.representedObject as? String else { return }
            selection.wrappedValue = value
        }
    }
}

/// Installed fixed-pitch families. The terminal grid needs equal advances, so
/// proportional families are not offered. The scan uses CoreText because it is
/// thread-safe and faster than the font manager; the list is cached and only
/// rescanned when the installed family set changed.
@MainActor
enum MonospacedFamilies {
    static private(set) var scanCount = 0

    private static var cache: [String]?
    private static var scannedNames: Set<String>?

    /// The synchronous answer for tests and the legacy choice list: scan on
    /// first use, then return the cache.
    static func all() -> [String] {
        if let cache { return cache }
        let names = currentFamilyNames()
        let families = scan(names)
        store(families, names)
        return families
    }

    /// Reads the installed family names off the main thread and, only when
    /// that set changed, rescans there too; otherwise the cached list returns
    /// unchanged. Fallback answers are dropped by `TerminalFontSet`.
    static func refreshIfNeeded() async -> [String] {
        let names = await Task.detached(priority: .userInitiated) {
            currentFamilyNames()
        }.value
        if let cache, scannedNames == names { return cache }
        let families = await Task.detached(priority: .userInitiated) {
            scan(names)
        }.value
        if let cache, scannedNames == names { return cache }
        store(families, names)
        return families
    }

    /// The cache decision on its own, so a check can exercise it without
    /// waiting on the thread hop. A changed set scans; an unchanged one
    /// returns the cache without touching the font manager again.
    static func refreshIfNeeded(familyNames names: Set<String>) -> [String] {
        if let cache, scannedNames == names { return cache }
        let families = scan(names)
        store(families, names)
        return families
    }

    private static func store(_ families: [String], _ names: Set<String>) {
        cache = families
        scannedNames = names
        scanCount += 1
    }

    nonisolated static func currentFamilyNames() -> Set<String> {
        let names = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        return Set(names)
    }

    nonisolated static func scan(_ names: Set<String>) -> [String] {
        names.filter { isFixedPitch(family: $0) }.sorted()
    }

    nonisolated static func isFixedPitch(family: String) -> Bool {
        guard !family.isEmpty, !family.hasPrefix(".") else { return false }
        let descriptor = CTFontDescriptorCreateWithAttributes(
            [kCTFontFamilyNameAttribute: family] as CFDictionary
        )
        let font = CTFontCreateWithFontDescriptor(descriptor, DesignTokens.Font.monoSize, nil)
        guard (CTFontCopyPostScriptName(font) as String) != "LastResort" else { return false }
        return CTFontGetSymbolicTraits(font).contains(.traitMonoSpace)
    }
}
