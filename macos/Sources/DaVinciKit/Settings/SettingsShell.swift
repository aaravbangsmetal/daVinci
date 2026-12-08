import AppKit
import SwiftUI

/// The sidebar: a search field above a list of pane rows. The search filters
/// the groups as the user types; the detail pane filters its own controls.
struct SettingsSidebar: View {
    @Binding var selection: SettingsPane?
    @Binding var query: String
    let groups: [[SettingsPane]]

    @State private var hovered: SettingsPane?

    var body: some View {
        VStack(spacing: 0) {
            SettingsSearchField(text: $query) {
                if let first = groups.first?.first {
                    selection = first
                }
            }
            .padding(.horizontal, DesignTokens.Space.m)
                .padding(.top, DesignTokens.Space.m)
                .padding(.bottom, DesignTokens.Space.s)

            List(selection: $selection) {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    Section {
                        ForEach(group) { pane in
                            SettingsSidebarRow(pane: pane)
                                .tag(pane)
                                .listRowBackground(background(for: pane))
                                .onHover { hovering in
                                    if hovering {
                                        hovered = pane
                                    } else if hovered == pane {
                                        hovered = nil
                                    }
                                }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .tint(Color(nsColor: DesignTokens.Color.settingsSelection))
        }
        .accessibilityLabel("Settings sections")
    }

    private func background(for pane: SettingsPane) -> some View {
        let fill: Color
        if selection == pane {
            fill = Color(nsColor: DesignTokens.Color.settingsSelection)
        } else if hovered == pane {
            fill = Color(nsColor: DesignTokens.Fill.hover)
        } else {
            fill = .clear
        }
        return RoundedRectangle(
            cornerRadius: DesignTokens.Radius.control,
            style: .continuous
        )
        .fill(fill)
        .padding(.horizontal, DesignTokens.Space.xs)
        .padding(.vertical, DesignTokens.Space.xxs)
    }
}

/// One sidebar row: a category-tinted rounded symbol tile and the title.
struct SettingsSidebarRow: View {
    let pane: SettingsPane

    var body: some View {
        HStack(spacing: DesignTokens.Space.m) {
            SettingsSymbolTile(pane: pane)
            Text(pane.title)
                .font(.body)
                .lineLimit(1)
        }
        .padding(.vertical, DesignTokens.Space.xxs)
        .accessibilityElement(children: .combine)
    }
}

/// The 28 pt rounded-square symbol tile. Its colour is the only tinted chrome
/// in the window; the symbol stays legible on it in every appearance.
struct SettingsSymbolTile: View {
    let pane: SettingsPane

    var body: some View {
        RoundedRectangle(
            cornerRadius: DesignTokens.Radius.control,
            style: .continuous
        )
        .fill(Color(nsColor: pane.tileColor))
        .frame(width: DesignTokens.Size.settingsTile, height: DesignTokens.Size.settingsTile)
        .overlay {
            Image(systemName: pane.symbol)
                .font(.system(size: DesignTokens.Icon.sidebar, weight: .semibold))
                .foregroundStyle(Color(nsColor: .alternateSelectedControlTextColor))
        }
        .accessibilityHidden(true)
    }
}

/// A standard search field with its magnifier, placed at the top of the
/// sidebar instead of the toolbar so there is one row above the list.
struct SettingsSearchField: NSViewRepresentable {
    @Binding var text: String
    var onSubmit: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search"
        field.setAccessibilityLabel("Search settings")
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onSubmit = onSubmit
        if field.stringValue != text {
            field.stringValue = text
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var onSubmit: () -> Void

        init(text: Binding<String>, onSubmit: @escaping () -> Void) {
            self.text = text
            self.onSubmit = onSubmit
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }

        @objc func submit() {
            onSubmit()
        }
    }
}

/// The detail area's header: Back and Forward at the leading edge, then the
/// pane title. Content scrolls below it.
struct SettingsDetailHeader: View {
    let pane: SettingsPane
    let canGoBack: Bool
    let canGoForward: Bool
    let goBack: () -> Void
    let goForward: () -> Void

    var body: some View {
        HStack(spacing: DesignTokens.Space.m) {
            ControlGroup {
                Button(action: goBack) {
                    Label("Back", systemImage: "chevron.backward")
                }
                .disabled(!canGoBack)
                .help("Back")
                Button(action: goForward) {
                    Label("Forward", systemImage: "chevron.forward")
                }
                .disabled(!canGoForward)
                .help("Forward")
            }
            .controlGroupStyle(.navigation)
            .fixedSize()

            Text(pane.title)
                .font(.system(.title2).weight(.semibold))
                .lineLimit(1)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, DesignTokens.Space.xl)
        .padding(.top, DesignTokens.Space.l)
        .padding(.bottom, DesignTokens.Space.s)
    }
}
