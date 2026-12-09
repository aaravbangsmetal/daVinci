import AppKit
import SwiftUI

/// The sidebar: the Server status row first, then the pane groups. The search
/// field comes from `.searchable(placement: .sidebar)` in `SettingsView`, so
/// this view draws only the rows. A Button per row keeps the row pressable for
/// the accessibility tree. The List draws no native selection, so the row draws
/// the one grey fill and the arrow keys move it.
struct SettingsSidebar: View {
    @Binding var selection: SettingsPane?
    let groups: [[SettingsPane]]
    let showsStatus: Bool
    @ObservedObject var daemon: DaemonStatusModel

    @State private var hovered: SettingsPane?
    @FocusState private var focused: Bool

    var body: some View {
        List {
            if showsStatus {
                Section {
                    statusRow
                }
            }
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                Section {
                    ForEach(group) { pane in
                        row(for: pane)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .focusEffectDisabled()
        .focusable()
        .focused($focused)
        .onMoveCommand(perform: moveSelection)
        .accessibilityLabel("Settings sections")
    }

    /// The live daemon row. Selecting it opens the Server pane, so Server is
    /// not repeated in the groups below.
    private var statusRow: some View {
        Button {
            selection = .server
            focused = true
        } label: {
            SettingsStatusRow(
                status: daemon.sidebarState,
                isSelected: selection == .server
            )
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel("\(SettingsPane.server.title), \(daemon.sidebarState.label)")
        .accessibilityAddTraits(selection == .server ? .isSelected : [])
        .listRowInsets(rowInsets)
        .onHover { hovering in
            if hovering {
                hovered = .server
            } else if hovered == .server {
                hovered = nil
            }
        }
    }

    private func row(for pane: SettingsPane) -> some View {
        Button {
            selection = pane
            focused = true
        } label: {
            SettingsSidebarRow(
                pane: pane,
                isSelected: selection == pane,
                showsHover: hovered == pane && selection != pane
            )
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(selection == pane ? .isSelected : [])
        .listRowInsets(rowInsets)
        .onHover { hovering in
            if hovering {
                hovered = pane
            } else if hovered == pane {
                hovered = nil
            }
        }
    }

    /// The selection order for the arrow keys: the status row, then each
    /// group in the order shown.
    private var visiblePanes: [SettingsPane] {
        (showsStatus ? [SettingsPane.statusPane] : []) + groups.flatMap { $0 }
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

    private var rowInsets: EdgeInsets {
        EdgeInsets(
            top: 0,
            leading: DesignTokens.Space.m,
            bottom: 0,
            trailing: DesignTokens.Space.m
        )
    }
}

/// One sidebar row: a category-tinted rounded symbol tile and the title.
struct SettingsSidebarRow: View {
    let pane: SettingsPane
    var isSelected = false
    var showsHover = false

    var body: some View {
        HStack(spacing: DesignTokens.Space.m) {
            SettingsSymbolTile(
                pane: pane,
                side: DesignTokens.Size.settingsTile,
                symbolSize: DesignTokens.Icon.settingsTile
            )
            Text(pane.title)
                .font(.body)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: DesignTokens.Height.settingsRow)
        .padding(.horizontal, DesignTokens.Space.s)
        .background(rowBackground)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// One rounded fill for the selection and a quiet hover fill otherwise.
    /// There is never an accent fill, border or second highlight.
    @ViewBuilder private var rowBackground: some View {
        RoundedRectangle(
            cornerRadius: DesignTokens.Radius.control,
            style: .continuous
        )
        .fill(backgroundColor)
    }

    private var backgroundColor: Color {
        if isSelected {
            return Color(nsColor: DesignTokens.Color.settingsSelection)
        }
        if showsHover {
            return Color(nsColor: DesignTokens.Fill.hover)
        }
        return .clear
    }
}

/// The first sidebar row: the Server tile, its title and the live daemon
/// state. The state is read from the same `DaemonStatusModel` the Server pane
/// shows, so the row never uses a fixed label.
struct SettingsStatusRow: View {
    let status: DaemonSidebarState
    var isSelected = false

    var body: some View {
        HStack(spacing: DesignTokens.Space.m) {
            SettingsSymbolTile(
                pane: .server,
                side: DesignTokens.Size.settingsStatusTile,
                symbolSize: DesignTokens.Icon.sidebar
            )
            VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                Text(SettingsPane.server.title)
                    .font(.body)
                Text(status.label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, DesignTokens.Space.xs)
        .padding(.horizontal, DesignTokens.Space.s)
        .background {
            RoundedRectangle(
                cornerRadius: DesignTokens.Radius.control,
                style: .continuous
            )
            .fill(
                isSelected
                    ? Color(nsColor: DesignTokens.Color.settingsSelection)
                    : .clear
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(SettingsPane.server.title), \(status.label)")
    }
}

/// The rounded-square symbol tile. Its colour is the only tinted chrome in the
/// window; the symbol stays legible on it in every appearance.
struct SettingsSymbolTile: View {
    let pane: SettingsPane
    let side: CGFloat
    let symbolSize: CGFloat

    var body: some View {
        RoundedRectangle(
            cornerRadius: DesignTokens.Radius.control,
            style: .continuous
        )
        .fill(Color(nsColor: pane.tileColor))
        .frame(width: side, height: side)
        .overlay {
            Image(systemName: pane.symbol)
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(Color(nsColor: .alternateSelectedControlTextColor))
        }
        .accessibilityHidden(true)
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
