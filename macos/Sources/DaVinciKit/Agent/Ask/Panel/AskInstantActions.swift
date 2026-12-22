import AppKit

/// The preview's immediate fallback for typed or spoken commands that exactly
/// name a catalog action ("split right", "bigger font" is left to P20.1's full
/// matcher). It reads the live `ShortcutAction` catalog, never a word list,
/// and runs through the same action path as the menu.
@MainActor
enum AskInstantActions {
    static func normalize(_ text: String) -> String {
        var value = text.lowercased()
        for filler in ["please", "can you", "could you"] {
            value = value.replacingOccurrences(of: filler, with: " ")
        }
        let scalars = value.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(scalars)
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
    }

    static func match(_ text: String) -> ShortcutAction? {
        let needle = normalize(text)
        guard !needle.isEmpty else { return nil }
        for action in ShortcutAction.allCases {
            let title = normalize(action.title)
            let identifier = normalize(action.rawValue.replacingOccurrences(of: "-", with: " "))
            if needle == title || needle == identifier {
                return action
            }
        }
        return nil
    }

    /// Runs `text` when it names an action that can run right now. Returns the
    /// action that ran, or nil so the request continues to the brain.
    @discardableResult
    static func run(_ text: String) -> ShortcutAction? {
        guard let action = match(text) else { return nil }
        let window = AgentWindowRegistry.shared.targetWindow(forPane: nil)
        let session = window.flatMap { AgentWindowRegistry.shared.session(for: $0) }
        guard AgentActionCatalog.isAvailable(action, session: session, window: window) else {
            return nil
        }
        guard AgentActionCatalog.invoke(action, session: session, window: window) else {
            return nil
        }
        return action
    }
}
