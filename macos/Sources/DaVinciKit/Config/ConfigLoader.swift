import Foundation
import TerminalView

/// Parses the flat TOML subset that make up `config.toml`: `key = value`
/// lines, `#` comments, quoted strings, booleans and finite numbers. Anything
/// else is rejected with its line so a typo cannot silently do nothing.
public enum ConfigLoader {
    public static let maxBytes = 64 * 1024
    public static let maxFontFamilyBytes = 128

    /// The `config.toml` format generation. The file has no version field, so
    /// this constant is the contract: changing a setting's meaning or removing
    /// an active key increments it and updates `docs/beta.md`. The beta pins
    /// version 1; the first public release freezes it.
    public static let schemaVersion = 1

    /// Written when the file is absent. Every line a user can change is
    /// commented with the reason it exists, and the file as written produces
    /// exactly `AppConfig.default`.
    public static let defaultFile = """
    # daVinci configuration
    #
    # Every setting is optional. Delete this file to restore all defaults.
    # A line that cannot be used is reported with its line number; the last
    # good values stay in effect until the file is fixed.

    # daVinci's own windows and menus. "system" follows macOS (default).
    # "light" or "dark" pins the app because some users keep one appearance.
    appearance = "system"

    # Restore each window's size and position from the last run (default true).
    # Set false when moving between display arrangements and fresh placement
    # is preferable to an old frame.
    window.restoreFrames = true

    # The terminal font family (default "Menlo"). An empty string selects
    # SF Mono, the macOS system monospaced face, so the system choice stays
    # available without a font validation step on a clean install.
    terminal.font.family = "Menlo"

    # Terminal font size in points, from 8 through 72 (default 12). The bound
    # keeps text readable and keeps metrics inside the renderer's budgets.
    terminal.font.size = 12

    # Terminal font weight: "light", "regular" (default) or "medium". Bold
    # text uses the next heavier face.
    # terminal.font.weight = "regular"

    # Save terminal text between runs so a pane can restore its screen and
    # scrollback (default true). Saved history can contain secrets that were
    # printed on screen, so turn this off to keep a session out of the
    # history directory. A private window never saves regardless of this
    # setting, and turning it off leaves no new files behind.
    history.save = true

    # Open a window when daVinci starts (default true). Set false to start
    # with sessions running in the background; File > New Window opens one.
    window.showOnLaunch = true

    # Copy text to the clipboard as soon as a mouse selection ends
    # (default false), for people used to X11-style selection.
    terminal.copyOnSelect = false

    # Dim panes that do not have keyboard focus when two or more are visible
    # (default true). A focused pane is never dimmed.
    # pane.dimInactive = true

    # Draw pane paper as "glass" over the window material (default) or as
    # opaque "paper". Reduce Transparency always uses paper. An old
    # pane.translucent line is still read: true means glass, false means paper.
    # pane.material = "glass"

    # Show the pane header controls on the focused pane and on hover
    # ("focused", default) or on every pane ("always").
    # pane.headerControls = "focused"

    # Terminal cursor colour: "text" uses the terminal text colour (default);
    # "accent" uses the system accent colour.
    # terminal.cursor.color = "text"

    # Blink the cursor by default (default true). Programs can still change
    # the cursor shape and blink.
    # terminal.cursor.blink = true

    # Hide the pointer while typing until the mouse moves (default true).
    # terminal.mouse.hideWhileTyping = true

    # Show diagnostics in Settings > Developer (default false).
    developer.mode = false

    # Shortcuts are named actions, not key positions from one keyboard layout.
    # Write modifiers and the key that a US keyboard prints there; the binding
    # follows the physical key on every layout. Each action can be rebound once.
    # Conflicting chords are rejected with both action names, and "none" frees
    # a chord so the program receives it again. Settings > Shortcuts lists
    # every action.
    #
    # shortcut.finder = "cmd+k"
    # shortcut.settings = "cmd+,"
    # shortcut.help = "cmd+shift+/"
    # shortcut.check-for-updates = "none"
    # shortcut.new-window = "cmd+shift+n"
    # shortcut.close-window = "cmd+w"
    # shortcut.minimize-window = "cmd+m"
    # shortcut.toggle-full-screen = "cmd+ctrl+f"
    # shortcut.new-tab = "cmd+n"
    # shortcut.close-session = "cmd+shift+w"
    # shortcut.rename-session = "none"
    # shortcut.next-tab = "ctrl+tab"
    # shortcut.previous-tab = "ctrl+shift+tab"
    # shortcut.go-to-directory = "cmd+shift+o"
    # shortcut.add-remote-host = "none"
    # shortcut.split-right = "cmd+d"
    # shortcut.split-down = "cmd+shift+d"
    # shortcut.close-pane = "cmd+opt+w"
    # shortcut.reopen-closed-pane = "cmd+shift+t"
    # shortcut.zoom-pane = "cmd+shift+return"
    # shortcut.equalize-panes = "cmd+ctrl+="
    # shortcut.focus-left = "cmd+opt+left"
    # shortcut.focus-right = "cmd+opt+right"
    # shortcut.focus-up = "cmd+opt+up"
    # shortcut.focus-down = "cmd+opt+down"
    # shortcut.focus-next-pane = "cmd+]"
    # shortcut.focus-previous-pane = "cmd+["
    # shortcut.resize-pane-left = "cmd+ctrl+left"
    # shortcut.resize-pane-right = "cmd+ctrl+right"
    # shortcut.resize-pane-up = "cmd+ctrl+up"
    # shortcut.resize-pane-down = "cmd+ctrl+down"
    # shortcut.find = "cmd+f"
    # shortcut.find-next = "cmd+g"
    # shortcut.find-previous = "cmd+shift+g"
    # shortcut.use-selection-for-find = "cmd+e"
    # shortcut.increase-font-size = "cmd+="
    # shortcut.decrease-font-size = "cmd+-"
    # shortcut.reset-font-size = "cmd+0"
    # shortcut.about = "none"
    # shortcut.show-main-window = "none"
    # shortcut.hide = "cmd+h"
    # shortcut.hide-others = "cmd+opt+h"
    # shortcut.show-all = "none"
    # shortcut.quit = "cmd+q"
    # shortcut.zoom-window = "none"
    # shortcut.bring-all-to-front = "none"
    # shortcut.next-window = "cmd+`"
    # shortcut.previous-window = "cmd+shift+`"
    # shortcut.minimize-all-windows = "none"
    # shortcut.first-session = "none"
    # shortcut.last-session = "none"
    # shortcut.open-session-1 = "cmd+1"
    # shortcut.open-session-2 = "cmd+2"
    # shortcut.open-session-3 = "cmd+3"
    # shortcut.open-session-4 = "cmd+4"
    # shortcut.open-session-5 = "cmd+5"
    # shortcut.open-session-6 = "cmd+6"
    # shortcut.open-session-7 = "cmd+7"
    # shortcut.open-session-8 = "cmd+8"
    # shortcut.open-session-9 = "cmd+9"
    # shortcut.split-left = "none"
    # shortcut.split-up = "none"
    # shortcut.toggle-dim-inactive-panes = "none"
    # shortcut.toggle-glass-panes = "none"
    # shortcut.toggle-pane-header-controls = "none"
    # shortcut.copy = "cmd+c"
    # shortcut.paste = "cmd+v"
    # shortcut.select-all = "cmd+a"
    # shortcut.scroll-to-top = "cmd+up"
    # shortcut.scroll-to-bottom = "cmd+down"
    # shortcut.scroll-page-up = "opt+page-up"
    # shortcut.scroll-page-down = "opt+page-down"
    # shortcut.settings-general = "none"
    # shortcut.settings-interface = "none"
    # shortcut.settings-themes = "none"
    # shortcut.settings-terminal = "none"
    # shortcut.settings-shortcuts = "none"
    # shortcut.settings-notifications = "none"
    # shortcut.settings-remote-hosts = "none"
    # shortcut.settings-developer = "none"
    # shortcut.keyboard-shortcuts = "none"
    # shortcut.diagnostics = "none"

    """ + "\n"

    public static func parse(_ data: Data) throws -> AppConfig {
        guard data.count <= maxBytes else {
            throw ConfigError(line: 1, reason: "file is larger than \(maxBytes) bytes")
        }
        guard var text = String(data: data, encoding: .utf8) else {
            throw ConfigError(line: 1, reason: "file is not valid UTF-8")
        }
        // A byte-order mark is not part of the first setting's name. Some
        // editors add one, so accept it instead of reporting line 1 forever.
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }

        var config = AppConfig.default
        var shortcuts = ShortcutRegistry.defaults
        var seen = Set<String>()
        var sawPaneMaterial = false
        // Swift treats CRLF as one grapheme cluster, so split after making the
        // line endings uniform. Counting stays correct for error line numbers.
        let normalized =
            text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)

        for (offset, rawLine) in lines.enumerated() {
            let lineNumber = offset + 1
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }

            guard let equals = line.firstIndex(of: "=") else {
                throw ConfigError(line: lineNumber, reason: "expected key = value")
            }
            let key = String(line[..<equals]).trimmingCharacters(in: .whitespaces)
            guard isValidKey(key) else {
                throw ConfigError(line: lineNumber, reason: "invalid setting name")
            }
            guard seen.insert(key).inserted else {
                throw ConfigError(line: lineNumber, reason: "duplicate setting \"\(key)\"")
            }

            let rawValue = String(line[line.index(after: equals)...])
            let value = stripComment(rawValue).trimmingCharacters(in: .whitespaces)

            switch key {
            case "appearance":
                let name = try string(value, key: key, line: lineNumber)
                guard let mode = AppearanceMode(rawValue: name) else {
                    throw ConfigError(
                        line: lineNumber,
                        reason: "appearance must be \"system\", \"light\" or \"dark\""
                    )
                }
                config.appearance = mode

            case "window.restoreFrames":
                config.restoreWindowFrames = try boolean(value, key: key, line: lineNumber)

            case "terminal.font.family":
                let family = try string(value, key: key, line: lineNumber)
                guard family.utf8.count <= maxFontFamilyBytes else {
                    throw ConfigError(
                        line: lineNumber,
                        reason: "terminal.font.family is longer than \(maxFontFamilyBytes) bytes"
                    )
                }
                guard !family.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
                else {
                    throw ConfigError(
                        line: lineNumber,
                        reason: "terminal.font.family contains a control character"
                    )
                }
                config.terminalFontFamily = family

            case "terminal.font.size":
                guard let size = Double(value), size.isFinite, (8.0...72.0).contains(size) else {
                    throw ConfigError(
                        line: lineNumber,
                        reason: "terminal.font.size must be a number from 8 through 72"
                    )
                }
                config.terminalFontSize = size

            case "terminal.font.weight":
                let name = try string(value, key: key, line: lineNumber)
                guard let weight = TerminalFontWeight(rawValue: name) else {
                    throw ConfigError(
                        line: lineNumber,
                        reason: "terminal.font.weight must be \"light\", \"regular\" or \"medium\""
                    )
                }
                config.terminalFontWeight = weight

            case "history.save":
                config.historySave = try boolean(value, key: key, line: lineNumber)

            case "window.showOnLaunch":
                config.showWindowOnLaunch = try boolean(value, key: key, line: lineNumber)

            case "terminal.copyOnSelect":
                config.copyOnSelect = try boolean(value, key: key, line: lineNumber)

            case "pane.dimInactive":
                config.paneDimInactive = try boolean(value, key: key, line: lineNumber)

            case "pane.material":
                let name = try string(value, key: key, line: lineNumber)
                guard let material = PaneMaterial(rawValue: name) else {
                    throw ConfigError(
                        line: lineNumber,
                        reason: "pane.material must be \"glass\" or \"paper\""
                    )
                }
                config.paneMaterial = material
                sawPaneMaterial = true

            case "pane.headerControls":
                let name = try string(value, key: key, line: lineNumber)
                guard let mode = PaneHeaderControls(rawValue: name) else {
                    throw ConfigError(
                        line: lineNumber,
                        reason: "pane.headerControls must be \"focused\" or \"always\""
                    )
                }
                config.paneHeaderControls = mode

            case "pane.translucent":
                // The pre-v2 key. An explicit pane.material line always wins,
                // in either order; existing files keep their meaning.
                let translucent = try boolean(value, key: key, line: lineNumber)
                if !sawPaneMaterial {
                    config.paneMaterial = translucent ? .glass : .paper
                }

            case "terminal.cursor.color":
                let name = try string(value, key: key, line: lineNumber)
                guard let mode = CursorColorMode(rawValue: name) else {
                    throw ConfigError(
                        line: lineNumber,
                        reason: "terminal.cursor.color must be \"text\" or \"accent\""
                    )
                }
                config.cursorColor = mode

            case "terminal.cursor.blink":
                config.cursorBlink = try boolean(value, key: key, line: lineNumber)

            case "terminal.mouse.hideWhileTyping":
                config.hideMouseWhileTyping = try boolean(value, key: key, line: lineNumber)

            case "developer.mode":
                config.developerMode = try boolean(value, key: key, line: lineNumber)

            default:
                guard key.hasPrefix("shortcut.") else {
                    throw ConfigError(line: lineNumber, reason: "unknown setting \"\(key)\"")
                }
                let name = String(key.dropFirst("shortcut.".count))
                guard let action = ShortcutAction(rawValue: name) else {
                    throw ConfigError(line: lineNumber, reason: "unknown action \"\(name)\"")
                }
                let binding: ShortcutBinding?
                do {
                    binding = try ShortcutFile.binding(from: value)
                } catch let error as ShortcutBindingError {
                    throw ConfigError(
                        line: lineNumber,
                        reason: "shortcut.\(name) \(error.description)"
                    )
                }
                let load = shortcuts.applying([
                    ShortcutOverride(line: lineNumber, action: action, binding: binding)
                ])
                if let error = load.errors.first {
                    throw ConfigError(line: lineNumber, reason: error.reason)
                }
                shortcuts = load.registry
            }
        }

        config.shortcuts = shortcuts
        return config
    }

    private static func isValidKey(_ key: String) -> Bool {
        let segments = key.split(separator: ".", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return false }
        for segment in segments {
            guard !segment.isEmpty else { return false }
            for scalar in segment.unicodeScalars {
                let value = scalar.value
                let isAllowed =
                    (value >= 0x41 && value <= 0x5A)
                    || (value >= 0x61 && value <= 0x7A)
                    || (value >= 0x30 && value <= 0x39)
                    || value == 0x5F
                    || value == 0x2D
                if !isAllowed { return false }
            }
        }
        return true
    }

    private static func boolean(_ value: String, key: String, line: Int) throws -> Bool {
        switch value {
        case "true": return true
        case "false": return false
        default:
            throw ConfigError(line: line, reason: "\(key) must be true or false")
        }
    }

    private static func string(_ value: String, key: String, line: Int) throws -> String {
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else {
            throw ConfigError(line: line, reason: "\(key) must be a quoted string")
        }

        var result = ""
        var escaped = false
        for character in value.dropFirst().dropLast() {
            if escaped {
                switch character {
                case "\\": result.append("\\")
                case "\"": result.append("\"")
                default:
                    throw ConfigError(
                        line: line,
                        reason: "\(key) has an unsupported escape sequence"
                    )
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                throw ConfigError(line: line, reason: "\(key) has an unescaped quote")
            } else {
                result.append(character)
            }
        }
        guard !escaped else {
            throw ConfigError(line: line, reason: "\(key) ends with an incomplete escape")
        }
        return result
    }

    private static func stripComment(_ value: String) -> String {
        var inString = false
        var escaped = false
        for (offset, character) in value.enumerated() {
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "#" {
                return String(value.prefix(offset))
            }
        }
        return value
    }
}
