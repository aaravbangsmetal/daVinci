import AppKit
import Foundation

/// How the companion flies to a target.
public enum CompanionSpeed: String, Equatable, Sendable {
    case fast
    case normal
    case off

    public init(configValue: String) {
        switch configValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "fast": self = .fast
        case "off": self = .off
        default: self = .normal
        }
    }
}

/// The four `ask.*` appearance values the overlay and cards read. They are
/// loaded from `config.toml` and applied live when the file changes.
public struct AskDisplaySettings: Equatable, Sendable {
    public var companionSpeed: CompanionSpeed
    public var companionColor: String
    public var answerTextSize: String
    public var bubbleDwell: Double

    public init(
        companionSpeed: CompanionSpeed = .normal,
        companionColor: String = "",
        answerTextSize: String = "",
        bubbleDwell: Double = 0
    ) {
        self.companionSpeed = companionSpeed
        self.companionColor = companionColor
        self.answerTextSize = answerTextSize
        self.bubbleDwell = bubbleDwell
    }

    public init(config: AppConfig) {
        self.init(
            companionSpeed: CompanionSpeed(configValue: config.ask.companionSpeed),
            companionColor: config.ask.companionColor,
            answerTextSize: config.ask.answerTextSize,
            bubbleDwell: max(0, config.ask.bubbleDwell)
        )
    }
}

/// The one live copy of the Ask appearance settings. Both the companion and
/// the answers controller observe it; a config reload updates every listener.
@MainActor
public final class AskSettingsStore {
    public static let shared = AskSettingsStore()

    public private(set) var settings: AskDisplaySettings
    private var listeners: [UUID: (AskDisplaySettings) -> Void] = [:]
    private var started = false
    private var watcher: ConfigWatcher?
    private let queue = DispatchQueue(label: "davinci.ask.settings")

    public init(settings: AskDisplaySettings = AskDisplaySettings()) {
        self.settings = settings
    }

    /// Start reading the person's config file and watching it. Tests call
    /// `override(_:)` instead so no file is touched.
    public func start() {
        guard !started else { return }
        started = true
        let url = ConfigFile.defaultURL()
        queue.async { [weak self] in
            let next = Self.loadSettings(at: url)
            DispatchQueue.main.async { [weak self] in
                self?.apply(next)
            }
        }
        let watcher = ConfigWatcher(url: url)
        watcher.onEvent = { [weak self] in
            Task { @MainActor [weak self] in
                self?.reload()
            }
        }
        watcher.start()
        self.watcher = watcher
    }

    public func reload() {
        let url = ConfigFile.defaultURL()
        queue.async { [weak self] in
            let next = Self.loadSettings(at: url)
            DispatchQueue.main.async { [weak self] in
                self?.apply(next)
            }
        }
    }

    /// Set values directly, for tests and for the Settings preview.
    public func override(_ next: AskDisplaySettings) {
        started = true
        apply(next)
    }

    @discardableResult
    public func observe(_ listener: @escaping (AskDisplaySettings) -> Void) -> UUID {
        let token = UUID()
        listeners[token] = listener
        listener(settings)
        return token
    }

    public func removeObserver(_ token: UUID) {
        listeners.removeValue(forKey: token)
    }

    private func apply(_ next: AskDisplaySettings) {
        guard next != settings else { return }
        settings = next
        for listener in listeners.values {
            listener(next)
        }
    }

    private nonisolated static func loadSettings(at url: URL) -> AskDisplaySettings {
        switch ConfigFile.load(at: url, createIfMissing: false) {
        case .success(let config): return AskDisplaySettings(config: config)
        case .failure: return AskDisplaySettings()
        }
    }
}

/// Maps the system colour names used by show steps to semantic AppKit
/// colours. `colorNames` is the single list the parser and the UI share.
@MainActor
public enum SurfaceColorPalette {
    public static var names: [String] { SurfaceColorNames.names }

    public static func color(named name: String?) -> NSColor {
        switch name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "red": return .systemRed
        case "orange": return .systemOrange
        case "yellow": return .systemYellow
        case "green": return .systemGreen
        case "mint": return .systemMint
        case "teal": return .systemTeal
        case "cyan": return .systemCyan
        case "blue": return .systemBlue
        case "indigo": return .systemIndigo
        case "purple": return .systemPurple
        case "pink": return .systemPink
        case "brown": return .systemBrown
        case "gray": return .systemGray
        default: return .controlAccentColor
        }
    }

    /// A valid override from settings, or nil so the caller keeps the accent.
    public static func configured(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty || trimmed == SurfaceColorNames.accent { return nil }
        return SurfaceColorNames.names.contains(trimmed) ? trimmed : nil
    }
}
