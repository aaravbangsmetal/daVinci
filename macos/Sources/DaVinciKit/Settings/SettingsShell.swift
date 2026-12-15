import AppKit
import SwiftUI

/// The icon style the system advertises to its own setting tiles.
///
/// macOS has no public API for the Icon & widget style. System Settings
/// records it in the global `AppleIconAppearanceTheme` default, so the
/// sidebar reads that key and follows the same look. A missing key, or any
/// value the system does not use, falls back to the colour style.
enum SettingsIconStyle: String, Equatable {
    case colour
    case dark

    static let defaultsKey = "AppleIconAppearanceTheme"
    /// A test-only override for the offscreen renders. It never writes the
    /// user's defaults.
    static let overrideVariable = "DAVINCI_ICON_STYLE"

    static func resolve(
        theme: String?,
        windowIsDark: Bool,
        override: String? = nil
    ) -> SettingsIconStyle {
        if let override, let style = SettingsIconStyle(rawValue: override) {
            return style
        }
        guard let theme else { return .colour }
        if theme.hasSuffix("Dark") { return .dark }
        if theme.contains("Automatic") { return windowIsDark ? .dark : .colour }
        return .colour
    }

    static func current(windowIsDark: Bool) -> SettingsIconStyle {
        resolve(
            theme: UserDefaults.standard.string(forKey: defaultsKey),
            windowIsDark: windowIsDark,
            override: ProcessInfo.processInfo.environment[overrideVariable]
        )
    }
}

private struct SettingsIconStyleKey: EnvironmentKey {
    static let defaultValue = SettingsIconStyle.colour
}

extension EnvironmentValues {
    /// The icon style every sidebar tile follows. `SettingsView` refreshes it
    /// when the window becomes active, its appearance changes or the system
    /// posts an interface-theme change.
    var settingsIconStyle: SettingsIconStyle {
        get { self[SettingsIconStyleKey.self] }
        set { self[SettingsIconStyleKey.self] = newValue }
    }
}

/// The Settings sidebar: the native search field, the live Server status row
/// and the tiled pane rows in four groups. The column keeps the behind-window
/// sidebar material and overlays the tone derived from the terminal palette,
/// so it reads as the dark native sidebar over a dark desktop.
struct SettingsSidebar: View {
    @Binding var selection: SettingsPane?
    let groups: [[SettingsPane]]
    let showsStatus: Bool
    @ObservedObject var daemon: DaemonStatusModel

    /// The search text. The sidebar renders the field only when a caller
    /// supplies the binding, which keeps the offscreen row fixtures simple.
    var search: Binding<String>?
    var onSubmit: () -> Void = {}

    @State private var searchFocusRequests = 0
    @FocusState private var focused: Bool
    @Environment(\.settingsSurface) private var surface

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if search != nil {
                    searchRow
                        .padding(.horizontal, DesignTokens.Settings.searchInset)
                        .padding(.top, DesignTokens.Settings.searchTop)
                }
                if showsStatus {
                    statusRow
                        .padding(.horizontal, DesignTokens.Settings.selectionInset)
                        .padding(.top, DesignTokens.Settings.searchToStatus)
                }
                ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                    VStack(spacing: 0) {
                        ForEach(group) { pane in
                            row(for: pane)
                        }
                    }
                    .padding(.horizontal, DesignTokens.Settings.selectionInset)
                    .padding(
                        .top,
                        index == 0
                            ? DesignTokens.Settings.statusToGroup
                            : DesignTokens.Settings.groupGap
                    )
                }
            }
            .padding(.bottom, DesignTokens.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .ignoresSafeArea(.container, edges: .top)
        .background {
            ZStack {
                SidebarMaterial()
                surface.sidebarOverlay
            }
            .ignoresSafeArea()
        }
        .focusable()
        .focused($focused)
        .onMoveCommand(perform: moveSelection)
        // The focus effect belongs to the column's own focusable view, so it
        // has to be disabled after focusable() or the system draws its ring
        // down both edges of the sidebar.
        .focusEffectDisabled()
        // One 0.5 pt line in the system separator source, at the alpha that
        // lands on the in-card row dividers' measured tone. The old line used
        // the full separator tone and read twice as bright as the cards.
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .opacity(
                    surface.dark
                        ? DesignTokens.Settings.settingsDividerAlphaDark
                        : DesignTokens.Settings.settingsDividerAlphaLight
                )
                .frame(width: DesignTokens.Line.settingsSeparator)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
        .accessibilityLabel("Settings sections")
        .background {
            Button("Search Settings") {
                searchFocusRequests += 1
            }
            .keyboardShortcut("f", modifiers: .command)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    private var searchRow: some View {
        Group {
            if let search {
                SettingsSearchField(
                    text: search,
                    focusRequests: searchFocusRequests,
                    onSubmit: onSubmit
                )
            }
        }
        .frame(width: DesignTokens.Settings.searchWidth)
    }

    /// The live daemon row. It uses daVinci's own app icon and the daemon's
    /// live state; selecting it opens the Server pane, so Server is not
    /// repeated in the groups below.
    private var statusRow: some View {
        Button {
            selection = .server
            focused = true
        } label: {
            HStack(spacing: DesignTokens.Settings.statusTextGap) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(
                        width: DesignTokens.Size.settingsStatusTile,
                        height: DesignTokens.Size.settingsStatusTile
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                    Text(SettingsPane.server.title)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(daemon.sidebarState.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, statusInset)
            .frame(height: DesignTokens.Settings.statusRowHeight)
            .background(statusBackground(selected: selection == .server))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.Settings.selectionRadius))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityAddTraits(selection == .server ? .isSelected : [])
    }

    private func row(for pane: SettingsPane) -> some View {
        Button {
            selection = pane
            focused = true
        } label: {
            SettingsSidebarRow(
                pane: pane,
                isSelected: selection == pane
            )
        }
        .buttonStyle(.plain)
        .focusable(false)
        // The boundary check reads a row's title from AXTitle or AXValue;
        // SwiftUI puts a Button's content label in AXDescription, so repeat
        // the title as the value as well.
        .accessibilityValue(pane.title)
        .accessibilityAddTraits(selection == pane ? .isSelected : [])
    }

    /// The status row's fill is taller than a group row's: an equal 5 pt gap
    /// above, below and to the left of the 28 pt app icon, as the owner's
    /// rule asks.
    private func statusBackground(selected: Bool) -> some View {
        RoundedRectangle(
            cornerRadius: DesignTokens.Settings.selectionRadius,
            style: .continuous
        )
        .fill(selected ? surface.selection : Color.clear)
        .frame(height: DesignTokens.Settings.statusSelectionHeight)
    }

    /// The selection order for the arrow keys: the status row, then each
    /// group in the order shown.
    private var visiblePanes: [SettingsPane] {
        (showsStatus ? [SettingsPane.statusPane] : []) + groups.flatMap { $0 }
    }

    /// The status row's app icon sits at 15 pt from the sidebar edge; the row
    /// fill starts at the 10 pt selection inset.
    private var statusInset: CGFloat {
        DesignTokens.Settings.statusLeading - DesignTokens.Settings.selectionInset
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        if let next = SettingsSidebarNavigation.next(
            after: selection,
            in: visiblePanes,
            direction: direction
        ) {
            selection = next
        }
    }
}

/// The native search field. Its rounded bezel is the capsule the window
/// measures: one magnifier, a centred placeholder and the caret inside the
/// field. The field owns its fill and focus look, so no shape sits behind it.
///
/// The large control size is applied on the SwiftUI side as well as to the
/// AppKit field, because SwiftUI propagates its environment size to a hosted
/// AppKit control and would otherwise shrink the large bezel back to the
/// regular 24 pt height.
///
/// AppKit exposes no public search-field height: `controlSize` is the only
/// size knob, so the large bezel's own height is the contract. The measured
/// capsule runs shorter than the target's 27.5 pt fill, and
/// `Settings.searchFieldHeight` is the layout frame around the native
/// bezel, not the bezel itself.
struct SettingsSearchField: View {
    @Binding var text: String
    var focusRequests: Int
    var onSubmit: () -> Void
    var placeholder = "Search Settings"
    /// The Shortcuts filter draws the measured 1 pt edge and the graphite
    /// editing ring. The sidebar search keeps the borderless native capsule.
    var showsFilterChrome = false
    @State private var isEditing = false

    var body: some View {
        SearchFieldRepresentable(
            text: $text,
            focusRequests: focusRequests,
            onSubmit: onSubmit,
            placeholder: placeholder,
            showsFilterChrome: showsFilterChrome,
            isEditing: $isEditing
        )
        .controlSize(.large)
        .frame(height: DesignTokens.Settings.searchFieldHeight)
        .overlay {
            if showsFilterChrome {
                Capsule(style: .continuous)
                    .strokeBorder(
                        Color(nsColor: DesignTokens.Settings.filterEdgeColour),
                        lineWidth: DesignTokens.Settings.filterEdge
                    )
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if showsFilterChrome, isEditing {
                Capsule(style: .continuous)
                    .inset(by: -DesignTokens.Settings.filterFocusRing)
                    .strokeBorder(
                        Color(nsColor: DesignTokens.Settings.controlTint)
                            .opacity(DesignTokens.Settings.filterFocusRingAlpha),
                        lineWidth: DesignTokens.Settings.filterFocusRing
                    )
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct SearchFieldRepresentable: NSViewRepresentable {
    @Binding var text: String
    var focusRequests: Int
    var onSubmit: () -> Void
    var placeholder: String
    var showsFilterChrome: Bool
    @Binding var isEditing: Bool

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.font = DesignTokens.Font.body
        field.isBordered = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.controlSize = .large
        field.cell?.controlSize = .large
        field.focusRingType = .none
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.drawsBackground = true
        let fill = surfaceFill(for: field)
        field.backgroundColor = fill
        if let cell = field.cell as? NSSearchFieldCell {
            cell.drawsBackground = true
            cell.backgroundColor = fill
        }
        field.delegate = context.coordinator
        field.setAccessibilityLabel(placeholder)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != text {
            field.stringValue = text
        }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
            field.setAccessibilityLabel(placeholder)
        }
        let fill = surfaceFill(for: field)
        field.backgroundColor = fill
        (field.cell as? NSSearchFieldCell)?.backgroundColor = fill
        context.coordinator.onSubmit = onSubmit
        guard context.coordinator.focusRequests != focusRequests else { return }
        context.coordinator.focusRequests = focusRequests
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
        }
    }

    /// The field paints the native bezel over the derived surface tone, so the
    /// sidebar search stays the quiet #202020 capsule and the filter matches
    /// the field tone in both appearances.
    private func surfaceFill(for field: NSSearchField) -> NSColor {
        let dark = field.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return DesignTokens.Settings.Surface.resolve(
            showsFilterChrome ? .field : .searchField,
            dark: dark
        )
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            onSubmit: onSubmit,
            focusRequests: focusRequests,
            isEditing: $isEditing
        )
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let text: Binding<String>
        var onSubmit: () -> Void
        var focusRequests: Int
        let isEditing: Binding<Bool>

        init(
            text: Binding<String>,
            onSubmit: @escaping () -> Void,
            focusRequests: Int,
            isEditing: Binding<Bool>
        ) {
            self.text = text
            self.onSubmit = onSubmit
            self.focusRequests = focusRequests
            self.isEditing = isEditing
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            isEditing.wrappedValue = true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            isEditing.wrappedValue = false
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            onSubmit()
            return true
        }
    }
}

/// One sidebar row: a 20 pt gradient tile and the title. The row draws the one
/// rounded selection fill; the title is semibold when selected.
struct SettingsSidebarRow: View {
    let pane: SettingsPane
    var isSelected = false
    @Environment(\.settingsSurface) private var surface

    /// The 20 pt tile starts 16 pt from the sidebar edge, measured from the
    /// selection fill's 10 pt inset.
    private var inset: CGFloat {
        DesignTokens.Settings.rowTextLeading
            - DesignTokens.Settings.rowTileGap
            - DesignTokens.Size.settingsTile
            - DesignTokens.Settings.selectionInset
    }

    var body: some View {
        HStack(spacing: DesignTokens.Settings.rowTileGap) {
            SettingsSymbolTile(
                pane: pane,
                side: DesignTokens.Size.settingsTile,
                symbolSize: DesignTokens.Settings.tileSymbol
            )
            Text(pane.title)
                .font(.body)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, inset)
        .frame(height: DesignTokens.Height.settingsRow)
        .background {
            RoundedRectangle(
                cornerRadius: DesignTokens.Settings.selectionRadius,
                style: .continuous
            )
            .fill(isSelected ? surface.selection : Color.clear)
            .frame(height: DesignTokens.Settings.selectionHeight)
        }
        .contentShape(RoundedRectangle(cornerRadius: DesignTokens.Settings.selectionRadius))
    }
}

/// The rounded-square symbol tile. The set follows the system's Icon &
/// widget style: a colour tile is one smooth system-colour ramp with a white
/// filled glyph, and a dark tile is the near-black squircle with the family
/// colour's glyph, as System Settings draws its own sidebar in each style.
struct SettingsSymbolTile: View {
    let pane: SettingsPane
    let side: CGFloat
    let symbolSize: CGFloat
    @Environment(\.settingsIconStyle) private var iconStyle

    private var shape: RoundedRectangle {
        RoundedRectangle(
            cornerRadius: DesignTokens.Settings.tileRadius,
            style: .continuous
        )
    }

    var body: some View {
        shape
            .fill(Color(nsColor: fillColour))
            .overlay { ramp }
            .overlay { hairline }
            .overlay { glyph }
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }

    private var fillColour: NSColor {
        if pane == .terminal {
            return DesignTokens.Settings.tileDarkTop
        }
        switch iconStyle {
        case .colour: return pane.tileTint
        case .dark: return DesignTokens.Settings.tileDarkTop
        }
    }

    private var ramp: some View {
        LinearGradient(
            colors: rampColours,
            startPoint: .top,
            endPoint: .bottom
        )
        .clipShape(shape)
    }

    private var rampColours: [Color] {
        if pane == .terminal {
            return [
                Color(nsColor: DesignTokens.Settings.tileDarkTop),
                Color(nsColor: DesignTokens.Settings.tileDarkBottom),
            ]
        }
        switch iconStyle {
        case .colour:
            return [
                Color(nsColor: DesignTokens.Settings.tileTop(pane.tileTint)),
                Color(nsColor: DesignTokens.Settings.tileBottom(pane.tileTint)),
            ]
        case .dark:
            return [
                Color(nsColor: DesignTokens.Settings.tileDarkTop),
                Color(nsColor: DesignTokens.Settings.tileDarkBottom),
            ]
        }
    }

    private var hairline: some View {
        Group {
            switch iconStyle {
            case .colour:
                shape.strokeBorder(
                    Color.white.opacity(DesignTokens.Settings.tileStrokeAlpha),
                    lineWidth: DesignTokens.Settings.tileStroke
                )
            case .dark:
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(DesignTokens.Settings.tileDarkRimTop),
                            .white.opacity(DesignTokens.Settings.tileDarkRimBottom),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: DesignTokens.Settings.tileStroke
                )
            }
        }
    }

    @ViewBuilder private var glyph: some View {
        if let symbol = pane.symbol {
            Image(systemName: symbol)
                .symbolRenderingMode(.monochrome)
                .font(
                    .system(
                        size: symbolSize * pane.tileSymbolScale,
                        weight: .regular
                    )
                )
                .foregroundStyle(Color(nsColor: glyphColour))
                .offset(
                    x: pane.tileSymbolOffset.width,
                    y: pane.tileSymbolOffset.height
                )
        } else {
            // The tile is the screen: a light prompt at its upper left, as the
            // macOS Terminal icon draws one, set in the system monospaced face.
            Text(">_")
                .font(
                    .system(
                        size: symbolSize * pane.tileSymbolScale,
                        weight: .semibold,
                        design: .monospaced
                    )
                )
                .foregroundStyle(Color(nsColor: glyphColour))
                .frame(
                    maxWidth: .infinity,
                    maxHeight: .infinity,
                    alignment: .topLeading
                )
                .padding(.leading, DesignTokens.Settings.tilePromptLeading)
                .padding(.top, DesignTokens.Settings.tilePromptTop)
                .offset(
                    x: pane.tileSymbolOffset.width,
                    y: pane.tileSymbolOffset.height
                )
        }
    }

    private var glyphColour: NSColor {
        switch iconStyle {
        case .colour:
            DesignTokens.Color.settingsTileSymbol
        case .dark:
            switch pane.tileStyle {
            case .grey: DesignTokens.Settings.tileDarkGreyGlyph
            case .system(let colour): DesignTokens.Settings.tileDarkGlyph(colour)
            case .graphite: DesignTokens.Settings.tileDarkGraphiteGlyph
            }
        }
    }
}

/// The arrow-key order for the sidebar: the status row first, then every group
/// in the order shown. Up at the first row and Down at the last keep the
/// selection where it is; Left and Right are not navigation here.
enum SettingsSidebarNavigation {
    static func next(
        after selection: SettingsPane?,
        in panes: [SettingsPane],
        direction: MoveCommandDirection
    ) -> SettingsPane? {
        guard direction == .up || direction == .down, !panes.isEmpty else {
            return nil
        }
        let current = selection.flatMap { panes.firstIndex(of: $0) } ?? -1
        let next = direction == .down ? current + 1 : current - 1
        guard panes.indices.contains(next) else { return nil }
        return panes[next]
    }
}
