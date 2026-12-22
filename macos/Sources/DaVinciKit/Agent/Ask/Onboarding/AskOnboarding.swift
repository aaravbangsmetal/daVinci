import AppKit
import Foundation

/// Where an Ask card sends the person to open Settings. The Settings window
/// opens on the Ask daVinci page.
@MainActor
public enum AskSettingsOpener {
    public static func open() {
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.showAskSettings(nil)
        } else {
            NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: nil)
        }
    }
}

/// The routes the first-run "Pick a brain" card can offer. Only routes
/// available on this Mac are listed.
public enum AskBrainRoute: String, CaseIterable, Sendable {
    case codex
    case claude
    case apiKey
    case local

    public var title: String {
        switch self {
        case .codex: "ChatGPT plan"
        case .claude: "Claude through Claude Code"
        case .apiKey: "API key"
        case .local: "Local server"
        }
    }

    public var detail: String {
        switch self {
        case .codex: "Uses your installed, signed-in Codex."
        case .claude: "Dictates into your own Claude Code session."
        case .apiKey: "Stored in this Mac's Keychain."
        case .local: "A model server on this Mac."
        }
    }

    public var brainValue: String {
        switch self {
        case .codex: "codex"
        case .claude: "claude"
        case .apiKey: "openai"
        case .local: "local"
        }
    }
}

/// Finds the installed programs the routes use. A program is found by its
/// own name; no path is written into chrome.
public enum AskBinaryFinder {
    public static func locate(
        _ name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> String? {
        var folders = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
        if let path = environment["PATH"] {
            folders.append(contentsOf: path.split(separator: ":").map(String.init).filter {
                $0.hasPrefix("/")
            })
        }
        for folder in folders {
            let candidate = (folder as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}

/// Which brain routes this Mac can offer right now.
public enum AskBrainRoutes {
    public static func available(
        config: AskConfig,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> [AskBrainRoute] {
        var routes: [AskBrainRoute] = []
        if AskBinaryFinder.locate("codex", environment: environment, home: home) != nil {
            routes.append(.codex)
        }
        if AskBinaryFinder.locate("claude", environment: environment, home: home) != nil {
            routes.append(.claude)
        }
        routes.append(.apiKey)
        if let url = try? SpeechEndpoint.url(
            config.baseURL.isEmpty ? config.voiceServerURL : config.baseURL,
            loopbackOnly: true
        ) {
            _ = url
            routes.append(.local)
        }
        return routes
    }

    public static func requiresRoute(config: AskConfig) -> Bool {
        config.brain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Input-source switching entries in the system's symbolic hot keys. The
/// talk key must never silently take one of them.
public enum AskTalkKeyClash {
    public static let entryTitles: [(id: String, title: String)] = [
        ("60", "Select the previous input source"),
        ("61", "Select next source in Input menu"),
    ]

    /// Returns the system shortcut's name when `binding` matches an enabled
    /// input-source shortcut, otherwise nil.
    public static func match(
        binding: ShortcutBinding,
        defaults: UserDefaults? = UserDefaults(suiteName: "com.apple.symbolichotkeys")
    ) -> String? {
        guard let entries = defaults?.dictionary(forKey: "AppleSymbolicHotKeys") else {
            return nil
        }
        let code = CGFloat(binding.key.keyCode)
        let flags = CGFloat(cocoaModifiers(binding.modifiers))
        for (id, title) in entryTitles {
            guard let entry = entries[id] as? [String: Any],
                  (entry["enabled"] as? Bool) == true,
                  let value = entry["value"] as? [String: Any],
                  let parameters = value["parameters"] as? [Any],
                  parameters.count >= 3,
                  let keyCode = (parameters[1] as? NSNumber)?.doubleValue,
                  let modifierFlags = (parameters[2] as? NSNumber)?.doubleValue
            else { continue }
            let systemFlags = UInt32(modifierFlags) & 0x001E_0000
            if keyCode == Double(code), UInt32(flags) != 0, systemFlags == UInt32(flags) {
                return title
            }
        }
        return nil
    }

    static func cocoaModifiers(_ modifiers: ShortcutModifiers) -> UInt32 {
        var value: UInt32 = 0
        if modifiers.contains(.shift) { value |= 1 << 17 }
        if modifiers.contains(.control) { value |= 1 << 18 }
        if modifiers.contains(.option) { value |= 1 << 19 }
        if modifiers.contains(.command) { value |= 1 << 20 }
        return value
    }
}
