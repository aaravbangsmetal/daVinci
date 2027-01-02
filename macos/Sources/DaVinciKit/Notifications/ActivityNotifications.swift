import AppKit
import Foundation
import Workspace

/// Where an in-app toast sits inside its window, and which way it slides in.
/// The six values are the native screen-corner convention; the default is the
/// bottom trailing corner, which every toast used before this setting.
public enum ToastPosition: String, CaseIterable, Identifiable, Sendable {
    case topLeading = "top-left"
    case top = "top-centre"
    case topTrailing = "top-right"
    case bottomLeading = "bottom-left"
    case bottom = "bottom-centre"
    case bottomTrailing = "bottom-right"

    public enum Horizontal: Sendable {
        case leading
        case centre
        case trailing
    }

    public var id: String { rawValue }

    /// The title a position picker and a VoiceOver label reads.
    public var title: String {
        switch self {
        case .topLeading: "Top left"
        case .top: "Top centre"
        case .topTrailing: "Top right"
        case .bottomLeading: "Bottom left"
        case .bottom: "Bottom centre"
        case .bottomTrailing: "Bottom right"
        }
    }

    /// The live sentence under the setting, for example "Shown bottom right".
    public var words: String { title.lowercased() }

    public var isTop: Bool {
        switch self {
        case .topLeading, .top, .topTrailing: true
        case .bottomLeading, .bottom, .bottomTrailing: false
        }
    }

    public var horizontal: Horizontal {
        switch self {
        case .topLeading, .bottomLeading: .leading
        case .top, .bottom: .centre
        case .topTrailing, .bottomTrailing: .trailing
        }
    }
}

/// Activity reported by the daemon through `pane.info`. Progress belongs to
/// the foreground program. Bells and child exits belong to the pane.
public enum ActivityState: String, CaseIterable, Identifiable, Sendable {
    case working
    case needsAttention = "attention"
    case failed
    case done

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .working: "Working"
        case .needsAttention: "Needs attention"
        case .failed: "Failed"
        case .done: "Done"
        }
    }

    /// What the state means, in the app's own words.
    public var detail: String {
        switch self {
        case .working: "A program reports progress in a pane."
        case .needsAttention: "A background pane rang the terminal bell."
        case .failed: "A program reported an error or the pane’s child exited unsuccessfully."
        case .done: "A program that reported progress finished."
        }
    }

    public var symbol: String {
        switch self {
        case .working: "ellipsis"
        case .needsAttention: "bell.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .done: "checkmark"
        }
    }
}

/// One channel a state can use. The session-row indicator is not here: the
/// main window has no session sidebar, so there is nothing to switch.
public enum ActivityChannel: String, CaseIterable, Sendable {
    case systemNotification
    case dockBadge
    case sound

    public var title: String {
        switch self {
        case .systemNotification: "Notifications"
        case .dockBadge: "Dock Badge"
        case .sound: "Sound"
        }
    }
}

/// The four real settings of one activity state.
public struct ActivityChannels: Equatable, Sendable {
    public var systemNotification: Bool
    public var dockBadge: Bool
    public var sound: Bool
    /// A name from the system sound folder, played through `NSSound`.
    public var soundName: String

    public init(
        systemNotification: Bool = false,
        dockBadge: Bool = false,
        sound: Bool = false,
        soundName: String = SystemSoundCatalog.defaultName
    ) {
        self.systemNotification = systemNotification
        self.dockBadge = dockBadge
        self.sound = sound
        self.soundName = soundName
    }

    public func enabled(_ channel: ActivityChannel) -> Bool {
        switch channel {
        case .systemNotification: systemNotification
        case .dockBadge: dockBadge
        case .sound: sound
        }
    }

    public mutating func set(_ channel: ActivityChannel, to value: Bool) {
        switch channel {
        case .systemNotification: systemNotification = value
        case .dockBadge: dockBadge = value
        case .sound: sound = value
        }
    }

    /// The channel titles VoiceOver and the state row read, in native order.
    public var enabledTitles: [String] {
        ActivityChannel.allCases.filter(enabled).map(\.title)
    }

    /// "Notifications, Dock Badge, and Sound", or "None".
    public var summary: String {
        let titles = enabledTitles
        return titles.isEmpty
            ? "None"
            : ListFormatter.localizedString(byJoining: titles)
    }
}

/// Everything the Notifications page owns. The values live in `config.toml`
/// under `notifications.*`; the app applies the whole value live through the
/// config store.
public struct NotificationPreferences: Equatable, Sendable {
    public var position: ToastPosition
    /// Master switches. A state's channel fires only when both the master and
    /// the state's own switch are on.
    public var systemNotifications: Bool
    public var dockBadge: Bool
    public var sounds: Bool
    /// 0 through 100, applied to `NSSound.volume` when a sound plays.
    public var volume: Int
    public var states: [ActivityState: ActivityChannels]

    /// A working indicator is already visible in the pane header, so Working's
    /// quiet channels stay off until the user asks for more; Failed uses every
    /// channel and Done keeps its sound off.
    public static let `default` = NotificationPreferences()

    public init(
        position: ToastPosition = .bottomTrailing,
        systemNotifications: Bool = true,
        dockBadge: Bool = true,
        sounds: Bool = true,
        volume: Int = 70,
        states: [ActivityState: ActivityChannels] = [:]
    ) {
        self.position = position
        self.systemNotifications = systemNotifications
        self.dockBadge = dockBadge
        self.sounds = sounds
        self.volume = NotificationPreferences.clampedVolume(volume)
        var merged: [ActivityState: ActivityChannels] = [
            .working: ActivityChannels(),
            .needsAttention: ActivityChannels(systemNotification: true, dockBadge: true),
            .failed: ActivityChannels(
                systemNotification: true,
                dockBadge: true,
                sound: true
            ),
            .done: ActivityChannels(
                systemNotification: true,
                dockBadge: true,
                sound: false
            ),
        ]
        for (state, channels) in states {
            merged[state] = channels
        }
        self.states = merged
    }

    public func channels(for state: ActivityState) -> ActivityChannels {
        states[state] ?? ActivityChannels()
    }

    public mutating func setChannels(_ channels: ActivityChannels, for state: ActivityState) {
        states[state] = channels
    }

    public mutating func setVolume(_ value: Int) {
        volume = Self.clampedVolume(value)
    }

    public static func clampedVolume(_ value: Int) -> Int {
        min(100, max(0, value))
    }
}

/// The channels that actually fire for one state, after the master switches.
public struct ActivityDelivery: OptionSet, Equatable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let systemNotification = ActivityDelivery(rawValue: 1 << 0)
    public static let dockBadge = ActivityDelivery(rawValue: 1 << 1)
    public static let sound = ActivityDelivery(rawValue: 1 << 2)
}

public enum ActivityRouting {
    /// The state's own switches gated by the master switches. It is a pure
    /// function, so the routing table is testable without a notification
    /// centre, a sound or a Dock tile.
    public static func delivery(
        for state: ActivityState,
        preferences: NotificationPreferences
    ) -> ActivityDelivery {
        let channels = preferences.channels(for: state)
        var delivery: ActivityDelivery = []
        if channels.systemNotification, preferences.systemNotifications {
            delivery.insert(.systemNotification)
        }
        if channels.dockBadge, preferences.dockBadge {
            delivery.insert(.dockBadge)
        }
        if channels.sound, preferences.sounds {
            delivery.insert(.sound)
        }
        return delivery
    }
}

/// The system's own alert sounds. The list is read from the folders macOS
/// installs them in, so it follows the running system instead of a fixed
/// table; the fallback only keeps the picker usable on a stripped system.
public enum SystemSoundCatalog {
    public static let defaultName = "Glass"

    private static let folders = [
        "/System/Library/Sounds",
        "/Library/Sounds",
    ]

    public static func names(fileManager: FileManager = .default) -> [String] {
        var found = Set<String>()
        for folder in folders {
            let contents =
                (try? fileManager.contentsOfDirectory(atPath: folder)) ?? []
            for file in contents {
                let url = URL(fileURLWithPath: file)
                guard ["aiff", "aif", "caf", "m4a", "wav"].contains(url.pathExtension.lowercased())
                else { continue }
                let name = url.deletingPathExtension().lastPathComponent
                guard !name.isEmpty else { continue }
                found.insert(name)
            }
        }
        if found.isEmpty {
            return [defaultName]
        }
        return found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// Plays one named system sound at the user's volume. It returns false when
/// the sound cannot be created, so a missing file is never a crash.
@MainActor
public final class SystemSoundPlayer {
    private var current: NSSound?

    public init() {}

    @discardableResult
    public func play(_ name: String, volume: Int) -> Bool {
        guard let sound = NSSound(named: name) else { return false }
        sound.volume = Float(NotificationPreferences.clampedVolume(volume)) / 100
        current?.stop()
        current = sound
        return sound.play()
    }

    public func stop() {
        current?.stop()
        current = nil
    }
}
