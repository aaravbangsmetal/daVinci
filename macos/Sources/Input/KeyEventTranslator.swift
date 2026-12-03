import AppKit

/// Where a key down should go. Application shortcuts are left to AppKit, text
/// keys go through the input method, and terminal keys become key events.
public enum TerminalKeyRoute: Equatable, Sendable {
    case application
    case direct
    case interpret
}

/// Converts AppKit key events into the daemon's key wire shape without reading
/// terminal state. The daemon applies the authoritative modes.
public struct TerminalKeyTranslator: Sendable {
    public var optionAsAlt: OptionAsAlt

    public init(optionAsAlt: OptionAsAlt = .none) {
        self.optionAsAlt = optionAsAlt
    }

    public func route(for event: NSEvent, hasMarkedText: Bool) -> TerminalKeyRoute {
        if event.modifierFlags.contains(.command) {
            return .application
        }
        // Candidate navigation and commit keys belong to the input method while
        // a composition is active.
        if hasMarkedText {
            return .interpret
        }
        if event.modifierFlags.contains(.control) {
            return .direct
        }
        if event.modifierFlags.contains(.option),
           optionAsAlt.includes(
               right: TerminalPhysicalKeyMap.optionIsRight(
                   keyCode: event.keyCode,
                   flags: event.modifierFlags
               )
           ) {
            return .direct
        }
        let key = TerminalPhysicalKeyMap.ghosttyKey(forVirtualKey: event.keyCode)
        if TerminalPhysicalKeyMap.isModifierKey(key) {
            return .direct
        }
        if TerminalPhysicalKeyMap.isTextKey(key) {
            return .interpret
        }
        return .direct
    }

    public func modifiers(for event: NSEvent) -> TerminalModifiers {
        let flags = event.modifierFlags
        var mods: TerminalModifiers = []
        if flags.contains(.shift) {
            mods.insert(.shift)
            if TerminalPhysicalKeyMap.shiftIsRight(keyCode: event.keyCode, flags: flags) {
                mods.insert(.shiftRight)
            }
        }
        if flags.contains(.control) {
            mods.insert(.control)
            if TerminalPhysicalKeyMap.controlIsRight(keyCode: event.keyCode, flags: flags) {
                mods.insert(.controlRight)
            }
        }
        if flags.contains(.option) {
            mods.insert(.option)
            if TerminalPhysicalKeyMap.optionIsRight(keyCode: event.keyCode, flags: flags) {
                mods.insert(.optionRight)
            }
        }
        if flags.contains(.command) {
            mods.insert(.command)
            if TerminalPhysicalKeyMap.commandIsRight(keyCode: event.keyCode, flags: flags) {
                mods.insert(.commandRight)
            }
        }
        if flags.contains(.capsLock) {
            mods.insert(.capsLock)
        }
        return mods
    }

    public func translate(
        _ event: NSEvent,
        action: TerminalKeyAction? = nil,
        text textOverride: String? = nil
    ) -> TerminalKeyEvent {
        let resolvedAction = action ?? (event.isARepeat ? .keyRepeat : .press)
        let mods = modifiers(for: event)
        let key = TerminalPhysicalKeyMap.ghosttyKey(forVirtualKey: event.keyCode)
        // AppKit forbids asking a flags-changed event for characters.
        let hasText = resolvedAction != .release && event.type != .flagsChanged
        let unshifted = hasText ? unshiftedScalar(for: event) : 0
        let text: String
        if !hasText {
            text = ""
        } else if let textOverride {
            text = textOverride
        } else {
            text = sanitizedKeyText(event.charactersIgnoringModifiers ?? event.characters)
        }
        return TerminalKeyEvent(
            action: resolvedAction,
            flags: 0,
            mods: mods,
            consumedMods: consumedModifiers(mods: mods, unshifted: unshifted, text: text),
            key: key,
            unshifted: unshifted,
            text: text
        )
    }

    /// Decide whether committed text is a plain key press or a composition
    /// result. Composition and text that no key produced are sent as literal
    /// text so the daemon does not guess at a physical key.
    public func emission(
        forInsertedText text: String,
        event: NSEvent?,
        hadMarkedText: Bool,
        action: TerminalKeyAction? = nil
    ) -> TerminalInputEvent {
        guard let event, !text.isEmpty, !hadMarkedText else {
            return .text(text)
        }
        let mods = modifiers(for: event)
        if mods.intersection([.command, .control, .option]) != [] {
            return .text(text)
        }
        let key = TerminalPhysicalKeyMap.ghosttyKey(forVirtualKey: event.keyCode)
        guard TerminalPhysicalKeyMap.isTextKey(key) else { return .text(text) }
        guard event.characters == text else { return .text(text) }
        guard isSafeKeyText(text) else { return .text(text) }
        return .key(translate(event, action: action, text: text))
    }

    private func unshiftedScalar(for event: NSEvent) -> UInt32 {
        let raw = event.characters(byApplyingModifiers: [])
        return sanitizedKeyText(raw).unicodeScalars.first?.value ?? 0
    }

    private func sanitizedKeyText(_ string: String?) -> String {
        guard let string else { return "" }
        var scalars = String.UnicodeScalarView()
        for scalar in string.unicodeScalars {
            // C0 controls, DEL and the macOS function-key private range never
            // belong in key text; the daemon rejects them.
            if scalar.value < 0x20 || scalar.value == 0x7F { continue }
            if (0xF700...0xF8FF).contains(scalar.value) { continue }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    private func isSafeKeyText(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 65_535 && sanitizedKeyText(text) == text
    }

    private func consumedModifiers(
        mods: TerminalModifiers,
        unshifted: UInt32,
        text: String
    ) -> TerminalModifiers {
        guard mods.contains(.shift), unshifted != 0 else { return [] }
        guard let first = text.unicodeScalars.first?.value else { return [] }
        return first == unshifted ? [] : .shift
    }
}
