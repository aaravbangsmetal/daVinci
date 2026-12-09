import AppKit
import DaVinciKit
import TerminalView

/// Checks the `theme.set` params the app derives from its resolved terminal
/// theme, and the coalescing that keeps a duplicate declaration off the wire.
@MainActor
enum ThemeSyncChecks {
    static func run(_ check: (String, Bool) -> Void) {
        guard let darkAppearance = NSAppearance(named: .darkAqua),
              let lightAppearance = NSAppearance(named: .aqua)
        else {
            check("theme sync: system appearances exist", false)
            return
        }

        let darkPalette = TerminalTheme.palette(for: .dark)
        let lightPalette = TerminalTheme.palette(for: .light)
        let dark = TerminalThemeResolver.params(
            palette: darkPalette,
            appearance: darkAppearance
        )
        let light = TerminalThemeResolver.params(
            palette: lightPalette,
            appearance: lightAppearance
        )

        check("theme sync: dark appearance sends the dark scheme", dark.scheme == "dark")
        check("theme sync: light appearance sends the light scheme", light.scheme == "light")
        check(
            "theme sync: dark background is the pane paper",
            dark.background == TerminalThemeParams.hex(
                TerminalThemeResolver.paperColor(for: darkAppearance)
            )
        )
        check(
            "theme sync: light background is the pane paper",
            light.background == TerminalThemeParams.hex(
                TerminalThemeResolver.paperColor(for: lightAppearance)
            )
        )
        check(
            "theme sync: foreground follows the palette",
            dark.foreground == TerminalThemeParams.hex(darkPalette.foreground)
        )
        check("theme sync: the palette has 16 entries", dark.palette.count == 16)
        check(
            "theme sync: cursor follows the accent setting",
            TerminalThemeParams.hex(darkPalette.cursor) == dark.cursor
        )

        let userBackground = RGBAColor(red: 0x20 / 255, green: 0x21 / 255, blue: 0x22 / 255)
        let userCursor = RGBAColor(red: 0x30 / 255, green: 0x31 / 255, blue: 0x32 / 255)
        let userPalette = TerminalPalette(
            foreground: RGBAColor(red: 0xD0 / 255, green: 0xD1 / 255, blue: 0xD2 / 255),
            background: RGBAColor(red: 0x10 / 255, green: 0x11 / 255, blue: 0x12 / 255),
            cursor: RGBAColor(red: 0x40 / 255, green: 0x41 / 255, blue: 0x42 / 255),
            cursorText: RGBAColor(gray: 1),
            ansi: (0..<16).map { RGBAColor(gray: CGFloat($0) / 15) }
        )
        let user = TerminalThemeResolver.params(
            palette: userPalette,
            cursor: userCursor,
            background: userBackground,
            appearance: darkAppearance
        )
        check("theme sync: a user theme keeps its own background", user.background == "#202122")
        check("theme sync: a user theme keeps its own cursor", user.cursor == "#303132")
        check(
            "theme sync: a user theme keeps its own palette",
            user.palette.first == TerminalThemeParams.hex(RGBAColor(gray: 0))
                && user.palette.last == TerminalThemeParams.hex(RGBAColor(gray: 1))
        )

        var delivered: [TerminalThemeParams] = []
        let sync = TerminalThemeSync { delivered.append($0) }
        sync.update(dark)
        pump()
        check("theme sync: one declaration sends once", delivered.count == 1)
        check("theme sync: the first send is the dark params", delivered.first == dark)

        sync.update(dark)
        pump()
        check("theme sync: identical params are not resent", delivered.count == 1)

        sync.update(light)
        sync.update(user)
        pump()
        check("theme sync: one run-loop turn coalesces to one send", delivered.count == 2)
        check("theme sync: the coalesced send keeps the last params", delivered.last == user)

        sync.update(light)
        sync.update(user)
        pump()
        check("theme sync: a same-turn return to the delivered params sends nothing", delivered.count == 2)

        sync.update(user, force: true)
        pump()
        check("theme sync: a reconnect resends the same params", delivered.count == 3)
        check("theme sync: the coalescer retains the delivered params", sync.delivered == user)
    }

    private static func pump() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
}
