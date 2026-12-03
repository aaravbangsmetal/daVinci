import Foundation

public struct PaneAccessibilityID: Hashable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// A pane's accessible name. VoiceOver hears the position in the pane list
/// first, so a reader always knows how many panes exist and where they are.
public struct PaneAccessibilityLabel: Equatable, Sendable {
    public var title: String
    public var detail: String?
    public var status: String?
    public var isTerminal: Bool

    public init(
        title: String,
        detail: String? = nil,
        status: String? = nil,
        isTerminal: Bool = true
    ) {
        self.title = title
        self.detail = detail
        self.status = status
        self.isTerminal = isTerminal
    }

    public func spoken(index: Int, total: Int) -> String {
        var parts: [String] = []
        let kind = isTerminal ? "Terminal" : "Browser"
        parts.append("\(kind) \(index) of \(total)")
        if !title.isEmpty {
            parts.append(title)
        }
        if let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
            parts.append(detail)
        }
        if let status = status?.trimmingCharacters(in: .whitespacesAndNewlines), !status.isEmpty {
            parts.append(status)
        }
        return parts.joined(separator: ", ")
    }
}

public struct PaneAccessibilityEntry: Equatable, Sendable {
    public let id: PaneAccessibilityID
    public var label: PaneAccessibilityLabel

    public init(id: PaneAccessibilityID, label: PaneAccessibilityLabel) {
        self.id = id
        self.label = label
    }
}

public struct PaneAccessibilityFocus: Equatable, Sendable {
    public let id: PaneAccessibilityID
    public let index: Int
    public let total: Int
    public let spokenLabel: String
    public let announcement: AccessibilityAnnouncement

    public init(
        id: PaneAccessibilityID,
        index: Int,
        total: Int,
        spokenLabel: String,
        announcement: AccessibilityAnnouncement
    ) {
        self.id = id
        self.index = index
        self.total = total
        self.spokenLabel = spokenLabel
        self.announcement = announcement
    }
}

/// Keyboard focus order over the panes the daemon exposes. Moving past either
/// end wraps, matching a stable list rather than a tree with hidden edges.
public struct PaneAccessibilityRegistry: Equatable, Sendable {
    public private(set) var entries: [PaneAccessibilityEntry]
    public private(set) var focused: PaneAccessibilityID?

    public init(
        entries: [PaneAccessibilityEntry] = [],
        focused: PaneAccessibilityID? = nil
    ) {
        self.entries = entries
        self.focused = focused.flatMap { id in
            entries.contains(where: { $0.id == id }) ? id : nil
        }
    }

    public var total: Int { entries.count }

    public var focusedIndex: Int? {
        guard let focused else { return nil }
        return entries.firstIndex { $0.id == focused }
    }

    public mutating func setEntries(_ entries: [PaneAccessibilityEntry]) {
        self.entries = entries
        if let focused, !entries.contains(where: { $0.id == focused }) {
            self.focused = nil
        }
    }

    @discardableResult
    public mutating func focus(_ id: PaneAccessibilityID) -> PaneAccessibilityFocus? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        focused = id
        return makeFocus(at: index)
    }

    @discardableResult
    public mutating func moveNext() -> PaneAccessibilityFocus? {
        guard !entries.isEmpty else { return nil }
        let next = ((focusedIndex ?? -1) + 1) % entries.count
        focused = entries[next].id
        return makeFocus(at: next)
    }

    @discardableResult
    public mutating func movePrevious() -> PaneAccessibilityFocus? {
        guard !entries.isEmpty else { return nil }
        let current = focusedIndex ?? 0
        let previous = (current - 1 + entries.count) % entries.count
        focused = entries[previous].id
        return makeFocus(at: previous)
    }

    public func spokenLabel(at index: Int) -> String? {
        guard entries.indices.contains(index) else { return nil }
        return entries[index].label.spoken(index: index + 1, total: entries.count)
    }

    private func makeFocus(at index: Int) -> PaneAccessibilityFocus {
        let entry = entries[index]
        let spoken = entry.label.spoken(index: index + 1, total: entries.count)
        return PaneAccessibilityFocus(
            id: entry.id,
            index: index,
            total: entries.count,
            spokenLabel: spoken,
            announcement: AccessibilityAnnouncement(
                text: spoken,
                priority: .high,
                key: "pane-focus"
            )
        )
    }
}

/// The roles and help text a pane's container and terminal surface advertise.
/// Kept separate from AppKit so the wording is testable without a window.
public struct PaneAccessibilityDescriptor: Equatable, Sendable {
    public let id: PaneAccessibilityID
    public let index: Int
    public let total: Int
    public let label: PaneAccessibilityLabel

    public init(
        id: PaneAccessibilityID,
        index: Int,
        total: Int,
        label: PaneAccessibilityLabel
    ) {
        self.id = id
        self.index = index
        self.total = total
        self.label = label
    }

    public var spokenLabel: String {
        label.spoken(index: index + 1, total: total)
    }

    public var containerHelp: String {
        "Contains a \(label.isTerminal ? "terminal" : "web") pane. Move between panes to change focus."
    }

    public var textAreaHelp: String {
        label.isTerminal
            ? "Terminal output. Type to send a command to the program."
            : "Web page. Type into the page when it has focus."
    }
}
