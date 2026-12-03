import Foundation

/// Speech priority mirroring `NSAccessibilityPriorityLevel`. A focus move must
/// be heard before background output, but both stay rate-limited so a burst of
/// terminal activity cannot drown the reader.
public enum AccessibilityAnnouncementPriority: Int, Comparable, Sendable {
    case low = 10
    case medium = 50
    case high = 90

    public static func < (
        lhs: AccessibilityAnnouncementPriority,
        rhs: AccessibilityAnnouncementPriority
    ) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Text safe to hand to a speech synthesizer.
///
/// Terminal output is untrusted: it can contain control characters, newlines
/// and megabytes of text. Announcements are collapsed to one bounded line so a
/// program cannot flood VoiceOver or make it read a prompt twice.
public enum AccessibilityAnnouncementText {
    public static let maxCharacters = 240

    public static func sanitized(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if scalar.properties.generalCategory == .control {
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
        }
        let collapsed = String(scalars)
            .split(whereSeparator: { $0 == " " || $0 == "\u{00A0}" })
            .joined(separator: " ")
        guard collapsed.count > maxCharacters else { return collapsed }
        return String(collapsed.prefix(maxCharacters)) + "..."
    }
}

public struct AccessibilityAnnouncement: Equatable, Sendable {
    public let text: String
    public let priority: AccessibilityAnnouncementPriority
    /// Identifies the producer so repeated updates replace each other instead
    /// of queueing a backlog of stale speech.
    public let key: String?

    public init(
        text: String,
        priority: AccessibilityAnnouncementPriority = .medium,
        key: String? = nil
    ) {
        self.text = AccessibilityAnnouncementText.sanitized(text)
        self.priority = priority
        self.key = key
    }

    public var isEmpty: Bool { text.isEmpty }
}

/// Coalesces announcements to at most one delivery per interval.
///
/// Time is passed in so the policy is deterministic in tests and so the app can
/// drive it from its monotonic clock. The newest announcement wins; a higher
/// priority replaces a pending lower one.
public struct AccessibilityAnnouncementLimiter: Equatable, Sendable {
    public let minimumInterval: TimeInterval

    private var lastDelivery: TimeInterval?
    private var pending: (announcement: AccessibilityAnnouncement, at: TimeInterval)?

    public init(minimumInterval: TimeInterval = 0.5) {
        self.minimumInterval = max(0, minimumInterval)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.minimumInterval == rhs.minimumInterval
            && lhs.lastDelivery == rhs.lastDelivery
            && lhs.pending?.announcement == rhs.pending?.announcement
            && lhs.pending?.at == rhs.pending?.at
    }

    public var pendingAnnouncement: AccessibilityAnnouncement? {
        pending?.announcement
    }

    /// When the pending announcement becomes eligible, or nil when nothing is
    /// pending. Used to schedule a flush without polling.
    public var nextDeadline: TimeInterval? {
        guard pending != nil, let lastDelivery else { return nil }
        return lastDelivery + minimumInterval
    }

    /// Returns an announcement to speak now, or nil when it was coalesced into
    /// the pending slot.
    public mutating func offer(
        _ announcement: AccessibilityAnnouncement,
        at now: TimeInterval
    ) -> AccessibilityAnnouncement? {
        guard !announcement.isEmpty else { return nil }

        if let lastDelivery, now - lastDelivery < minimumInterval {
            merge(announcement, at: now)
            return nil
        }
        lastDelivery = now
        pending = nil
        return announcement
    }

    /// Returns the pending announcement once the interval has elapsed.
    public mutating func takePending(at now: TimeInterval) -> AccessibilityAnnouncement? {
        guard let pending else { return nil }
        if let lastDelivery, now - lastDelivery < minimumInterval {
            return nil
        }
        self.pending = nil
        lastDelivery = now
        return pending.announcement
    }

    public mutating func reset() {
        lastDelivery = nil
        pending = nil
    }

    private mutating func merge(_ announcement: AccessibilityAnnouncement, at now: TimeInterval) {
        guard let current = pending else {
            pending = (announcement, now)
            return
        }
        if announcement.priority > current.announcement.priority {
            pending = (announcement, now)
            return
        }
        if announcement.priority == current.announcement.priority {
            pending = (announcement, now)
        }
    }
}
