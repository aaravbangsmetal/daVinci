import AppKit
import Foundation

/// The active binding for every named action. A registry is a value: the app
/// replaces it atomically when the settings file reloads, so a half-applied
/// edit is never visible to the next key event.
public struct ShortcutRegistry: Equatable, Sendable {
    public private(set) var bindings: [ShortcutAction: ShortcutBinding]

    public init(bindings: [ShortcutAction: ShortcutBinding]) {
        self.bindings = bindings
    }

    public static let defaults = ShortcutRegistry(
        bindings: Dictionary(
            uniqueKeysWithValues: ShortcutAction.allCases.compactMap { action in
                action.defaultBinding.map { (action, $0) }
            }
        )
    )

    public func binding(for action: ShortcutAction) -> ShortcutBinding? {
        bindings[action]
    }

    /// The action bound to exactly this chord, if any. Conflicting
    /// configurations are rejected before they reach the registry, so this is
    /// never ambiguous.
    public func action(for binding: ShortcutBinding) -> ShortcutAction? {
        bindings.first { $0.value == binding }?.key
    }

    public func action(for event: NSEvent) -> ShortcutAction? {
        guard let binding = ShortcutBinding(event: event) else { return nil }
        return action(for: binding)
    }
}

/// One `shortcut.<action>` line from the settings file, already parsed far
/// enough to keep its line number. `binding == nil` means the user unbound it.
public struct ShortcutOverride: Equatable, Sendable {
    public let line: Int
    public let action: ShortcutAction
    public let binding: ShortcutBinding?

    public init(line: Int, action: ShortcutAction, binding: ShortcutBinding?) {
        self.line = line
        self.action = action
        self.binding = binding
    }
}

/// A rejected shortcut line. The line and reason are shown to the user; the
/// old registry stays in effect.
public struct ShortcutConfigError: Error, Equatable, Sendable, CustomStringConvertible {
    public let line: Int
    public let reason: String

    public init(line: Int, reason: String) {
        self.line = line
        self.reason = reason
    }

    public var description: String {
        "line \(line): \(reason)"
    }
}

/// The result of applying a whole settings file. `errors` may be non-empty
/// while `registry` still holds every line that was valid, including the last
/// good value for a rejected action.
public struct ShortcutRegistryLoad: Equatable, Sendable {
    public let registry: ShortcutRegistry
    public let errors: [ShortcutConfigError]

    public init(registry: ShortcutRegistry, errors: [ShortcutConfigError]) {
        self.registry = registry
        self.errors = errors
    }
}

extension ShortcutRegistry {
    /// Apply overrides in file order. An override that collides with a
    /// different action is rejected with both names, so the user can see what
    /// to unbind. Unbinding first is the way to move a chord between actions.
    public func applying(_ overrides: [ShortcutOverride]) -> ShortcutRegistryLoad {
        var next = self
        var errors: [ShortcutConfigError] = []

        // Command-T was available to user bindings before grouped tabs.
        // Preserve an existing assignment unless the user also binds New Tab.
        if !overrides.contains(where: { $0.action == .newSessionTab }),
           let chord = ShortcutAction.newSessionTab.defaultBinding,
           next.binding(for: .newSessionTab) == chord,
           overrides.contains(where: { $0.binding == chord }) {
            next.bindings[.newSessionTab] = nil
        }
        for override in overrides {
            guard let binding = override.binding else {
                next.bindings[override.action] = nil
                continue
            }

            if let existing = next.action(for: binding), existing != override.action {
                errors.append(
                    ShortcutConfigError(
                        line: override.line,
                        reason:
                            "\(override.action.title) (\(binding.display)) "
                            + "conflicts with \(existing.title) (\(binding.display))"
                    )
                )
                continue
            }

            next.bindings[override.action] = binding
        }

        return ShortcutRegistryLoad(registry: next, errors: errors)
    }
}
