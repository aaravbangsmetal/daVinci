import AppKit

/// Posts an announcement. Kept as a protocol so the rate-limiting bridge is
/// exercised without speaking through the system during tests.
@MainActor
public protocol AccessibilityAnnouncer: AnyObject {
    func announce(_ announcement: AccessibilityAnnouncement)
}

@MainActor
public final class SystemAccessibilityAnnouncer: AccessibilityAnnouncer {
    private let elementProvider: @MainActor () -> Any?

    public init(elementProvider: @escaping @MainActor () -> Any? = { NSApp }) {
        self.elementProvider = elementProvider
    }

    public func announce(_ announcement: AccessibilityAnnouncement) {
        guard !announcement.isEmpty, let element = elementProvider() else { return }
        let info: [NSAccessibility.NotificationUserInfoKey: Any] = [
            .announcement: announcement.text,
            .priority: announcement.priority.rawValue,
        ]
        NSAccessibility.post(
            element: element,
            notification: .announcementRequested,
            userInfo: info
        )
    }
}

@MainActor
public protocol AccessibilityAnnouncementScheduler: AnyObject {
    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    )
}

/// The app schedules pending speech on the main queue. Tests substitute a
/// manual scheduler so a coalesced announcement can be flushed without waiting.
@MainActor
public final class MainQueueAccessibilityAnnouncementScheduler: AccessibilityAnnouncementScheduler {
    public init() {}

    public func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay)) {
            MainActor.assumeIsolated {
                action()
            }
        }
    }
}

/// Applies a pane's role and label to an AppKit view. A pane is a group whose
/// position and name are spoken; its terminal surface is a separate text area.
@MainActor
public enum PaneAccessibilityApplier {
    public static func applyContainer(
        _ descriptor: PaneAccessibilityDescriptor,
        to view: NSView
    ) {
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        view.setAccessibilityLabel(descriptor.spokenLabel)
        view.setAccessibilityValue(descriptor.label.status ?? "")
        view.setAccessibilityHelp(descriptor.containerHelp)
    }

    public static func applyTextArea(
        _ descriptor: PaneAccessibilityDescriptor,
        to view: NSView
    ) {
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.textArea)
        view.setAccessibilityLabel(descriptor.spokenLabel)
        view.setAccessibilityHelp(descriptor.textAreaHelp)
    }
}

/// Connects terminal content to the AppKit accessibility surface VoiceOver
/// reads.
///
/// It owns no terminal state: the pane supplies the same lines, cursor and
/// selection the renderer draws. Updates re-project the bounded text, refresh
/// value and ranges, and announce only what the rate limiter allows.
@MainActor
public final class TerminalAccessibilityBridge {
    public let view: NSView
    public private(set) var text: AccessibleTerminalText
    public private(set) var options: AccessibilityDisplayOptions
    public private(set) var limiter: AccessibilityAnnouncementLimiter

    public var label: String {
        didSet { apply() }
    }
    public var help: String {
        didSet { apply() }
    }

    private let announcer: any AccessibilityAnnouncer
    private let scheduler: any AccessibilityAnnouncementScheduler
    private let clock: @MainActor @Sendable () -> TimeInterval
    private var flushScheduled = false

    public init(
        view: NSView,
        label: String = "Terminal output",
        help: String = "Terminal output. Type to send a command to the program.",
        text: AccessibleTerminalText = .empty,
        options: AccessibilityDisplayOptions = .standard,
        minimumAnnouncementInterval: TimeInterval = 0.5,
        announcer: (any AccessibilityAnnouncer)? = nil,
        scheduler: (any AccessibilityAnnouncementScheduler)? = nil,
        clock: @escaping @MainActor @Sendable () -> TimeInterval = {
            ProcessInfo.processInfo.systemUptime
        }
    ) {
        self.view = view
        self.label = label
        self.help = help
        self.text = text
        self.options = options
        self.limiter = AccessibilityAnnouncementLimiter(
            minimumInterval: minimumAnnouncementInterval
        )
        self.announcer = announcer ?? SystemAccessibilityAnnouncer()
        self.scheduler = scheduler ?? MainQueueAccessibilityAnnouncementScheduler()
        self.clock = clock
        apply()
    }

    /// Update the model and push the accessibility attributes. The caller
    /// passes the same selection and cursor it draws.
    public func update(
        lines: [TerminalLine],
        cursor: AccessibleCursor?,
        selection: SelectionModel,
        maxLines: Int = 2_000
    ) {
        let previous = text
        text = AccessibleTerminalText(
            lines: lines,
            cursor: cursor,
            selection: selection,
            maxLines: maxLines
        )
        apply()

        if previous.text != text.text {
            NSAccessibility.post(element: view, notification: .valueChanged)
        }
        if previous.selectionRange != text.selectionRange
            || previous.cursorOffset != text.cursorOffset {
            NSAccessibility.post(element: view, notification: .selectedTextChanged)
        }
    }

    public func setOptions(_ options: AccessibilityDisplayOptions) {
        guard options != self.options else { return }
        self.options = options
    }

    /// Offer an announcement. Returns true when it was spoken immediately; a
    /// false return means it is pending until the next allowed slot.
    @discardableResult
    public func announce(
        _ text: String,
        priority: AccessibilityAnnouncementPriority = .medium,
        key: String? = nil
    ) -> Bool {
        let announcement = AccessibilityAnnouncement(
            text: text,
            priority: priority,
            key: key
        )
        return offer(announcement)
    }

    /// Announce a pane focus change, which always goes through the same
    /// limiter so rapid movement cannot queue stale pane names.
    @discardableResult
    public func announceFocus(_ focus: PaneAccessibilityFocus) -> Bool {
        offer(focus.announcement)
    }

    public func flushPendingAnnouncements() {
        flushScheduled = false
        if let announcement = limiter.takePending(at: clock()) {
            announcer.announce(announcement)
        }
    }

    /// Apply the current text, cursor and selection to the view.
    public func apply() {
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.textArea)
        view.setAccessibilityLabel(label)
        view.setAccessibilityValue(text.text)
        view.setAccessibilityHelp(help)
        view.setAccessibilityEnabled(true)

        if let range = text.selectionRange {
            view.setAccessibilitySelectedTextRange(range)
            view.setAccessibilitySelectedText(text.selectedText ?? "")
        } else if let cursor = text.cursorOffset {
            view.setAccessibilitySelectedTextRange(NSRange(location: cursor, length: 0))
            view.setAccessibilitySelectedText("")
        } else {
            view.setAccessibilitySelectedTextRange(NSRange(location: 0, length: 0))
            view.setAccessibilitySelectedText("")
        }

        if let cursor = text.cursorOffset, let line = text.lineNumber(at: cursor) {
            view.setAccessibilityInsertionPointLineNumber(line)
        }
    }

    private func offer(_ announcement: AccessibilityAnnouncement) -> Bool {
        guard !announcement.isEmpty else { return false }
        let now = clock()
        if let immediate = limiter.offer(announcement, at: now) {
            announcer.announce(immediate)
            return true
        }
        schedulePendingFlush(at: now)
        return false
    }

    private func schedulePendingFlush(at now: TimeInterval) {
        guard !flushScheduled, let deadline = limiter.nextDeadline else { return }
        flushScheduled = true
        scheduler.schedule(after: max(0, deadline - now)) { [weak self] in
            self?.flushPendingAnnouncements()
        }
    }
}
