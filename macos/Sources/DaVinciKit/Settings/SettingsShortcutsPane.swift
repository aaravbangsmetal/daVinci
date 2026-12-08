import AppKit
import SwiftUI

/// Shortcuts: grouped rows with a recorder for each real command. This file is
/// the placeholder home of the pane until the catalogue work rebuilds it.
struct ShortcutsPane: View {
    @ObservedObject var model: SettingsModel
    let query: String

    var body: some View {
        SettingsForm(model: model) {
            if visibleGroups.isEmpty {
                Section {
                    SettingsNoMatches(query: query)
                }
            } else {
                ForEach(visibleGroups) { entry in
                    Section {
                        ForEach(entry.actions) { action in
                            row(action)
                        }
                    } header: {
                        Text(entry.group.rawValue)
                    } footer: {
                        if entry.group == visibleGroups.first?.group {
                            SettingsFooterNote(
                                "Click a key combination and press a new one. Escape cancels; Delete leaves the action unbound so programs receive the keys."
                            )
                        }
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Restore All Defaults") { model.restoreAllDefaultShortcuts() }
                        .disabled(!model.hasCustomShortcuts)
                    Button("Show Config File in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([model.fileURL])
                    }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .menuIndicator(.hidden)
            }
        }
    }

    private func row(_ action: ShortcutAction) -> some View {
        LabeledContent(action.title) {
            HStack(spacing: DesignTokens.Space.s) {
                if model.currentShortcut(for: action) != model.defaultShortcut(for: action) {
                    Button {
                        model.restoreDefaultShortcut(action)
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless)
                    .help("Restore the default")
                    .accessibilityLabel("Restore default for \(action.title)")
                }
                ShortcutRecorder(
                    title: action.title,
                    binding: model.currentShortcut(for: action)
                ) { binding in
                    model.setShortcut(action, to: binding)
                }
                .fixedSize()
            }
        }
        .help(action.detail)
    }

    private struct GroupActions: Identifiable {
        let group: ShortcutAction.Group
        let actions: [ShortcutAction]

        var id: String { group.id }
    }

    private var visibleGroups: [GroupActions] {
        ShortcutAction.Group.allCases.compactMap { group in
            let actions = group.actions.filter {
                ShortcutFilter.matches(
                    query,
                    action: $0,
                    binding: model.currentShortcut(for: $0)
                )
            }
            return actions.isEmpty ? nil : GroupActions(group: group, actions: actions)
        }
    }
}

/// The one filter for shortcut rows. The window's search field and the sidebar
/// both use it, so a search for a key shows the matching actions.
public enum ShortcutFilter {
    public static func matches(
        _ query: String,
        action: ShortcutAction,
        binding: ShortcutBinding?
    ) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        let fields = [
            action.title, action.detail, action.rawValue,
            binding?.description ?? "", binding?.display ?? "",
        ]
        return fields.contains { $0.localizedCaseInsensitiveContains(needle) }
    }

    @MainActor
    public static func matches(_ query: String, model: SettingsModel) -> Bool {
        ShortcutAction.allCases.contains {
            matches(query, action: $0, binding: model.currentShortcut(for: $0))
        }
    }
}
