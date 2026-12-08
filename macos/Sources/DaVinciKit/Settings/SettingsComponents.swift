import AppKit
import SwiftUI

/// The grouped content every Settings pane uses. The window supplies the
/// background material; the form only draws the rounded cards. A save or file
/// error is repeated at the bottom so a rejected edit is never silent.
struct SettingsForm<Content: View>: View {
    @ObservedObject var model: SettingsModel
    @ViewBuilder var content: Content

    var body: some View {
        Form {
            content
            if let error = model.saveError ?? model.externalError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .accessibilityLabel("Settings error: \(error)")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
    }
}

/// A row title with an optional one-line explanation beneath it.
struct SettingsRowLabel: View {
    let title: String
    let detail: String?

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
            Text(title)
                .font(.body)
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A note under a card, in the secondary caption style.
struct SettingsFooterNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A system switch bound to one of the plain on/off settings.
struct SettingsToggle: View {
    @ObservedObject var model: SettingsModel
    let flag: BoolSetting
    let title: String
    var detail: String?

    var body: some View {
        Toggle(isOn: Binding(
            get: { model[keyPath: flag.model] },
            set: { model[keyPath: flag.model] = $0; model.commit(flag) }
        )) {
            SettingsRowLabel(title, detail: detail)
        }
        .toggleStyle(.switch)
    }
}

/// A one-line label with a trailing system control, the native settings row.
struct SettingsControlRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var control: Control

    var body: some View {
        LabeledContent {
            control
        } label: {
            SettingsRowLabel(title, detail: detail)
        }
    }
}

/// An empty state: a 28 pt symbol, a title, one caption and at most one
/// capsule button.
struct SettingsEmptyState: View {
    let symbol: String
    let title: String
    let caption: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: DesignTokens.Space.m) {
            Image(systemName: symbol)
                .font(.system(size: DesignTokens.Icon.emptyState))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            Text(caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignTokens.Space.xxxl)
    }
}

/// Filters the visible controls with the sidebar search field. When the query
/// matches at least one control in the pane, only matching rows stay; a query
/// that matches only the pane title leaves the pane intact.
struct SettingsSearchFilter {
    let query: String
    let pane: SettingsPane

    init(query: String, pane: SettingsPane) {
        self.query = query
        self.pane = pane
    }

    private var needle: String {
        query.trimmingCharacters(in: .whitespaces)
    }

    var isActive: Bool { !needle.isEmpty }

    /// True when the query names a control in this pane, so rows can filter.
    var filtersControls: Bool {
        guard isActive else { return false }
        return pane.controls.contains { $0.matches(needle) }
    }

    func shows(_ control: SettingsControl) -> Bool {
        guard filtersControls else { return true }
        return control.matches(needle)
    }

    /// A row that has no single config control, such as the update check.
    func showsRow(_ keywords: [String]) -> Bool {
        guard filtersControls else { return true }
        return keywords.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

extension SettingsControl {
    /// The search field matches the row's label and its synonyms.
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return ([rawValue] + keywords).contains {
            $0.localizedCaseInsensitiveContains(needle)
        }
    }
}

/// A quiet line for a pane whose controls were all filtered out.
struct SettingsNoMatches: View {
    let query: String

    var body: some View {
        Text("No settings match \u{201C}\(query.trimmingCharacters(in: .whitespaces))\u{201D}.")
            .foregroundStyle(.secondary)
    }
}
