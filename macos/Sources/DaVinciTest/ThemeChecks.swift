import AppKit
import DaVinciKit

@MainActor
private final class ThemeSource: @unchecked Sendable {
    var theme: SystemTheme = .light
}

@MainActor
enum ThemeChecks {
    static func run(_ check: (String, Bool) -> Void) {
        check(
            "dark appearance maps to the dark theme",
            SystemTheme(appearance: NSAppearance(named: .darkAqua)) == .dark
        )
        check(
            "light appearance maps to the light theme",
            SystemTheme(appearance: NSAppearance(named: .aqua)) == .light
        )
        check(
            "high-contrast dark appearance maps to the dark theme",
            SystemTheme(appearance: NSAppearance(named: .accessibilityHighContrastDarkAqua)) == .dark
        )
        check(
            "an absent appearance defaults to light",
            SystemTheme(appearance: nil) == .light
        )

        let started = SystemThemeController { .light }
        started.start()
        started.stop()
        check("start and stop leave the current theme intact", started.theme == .light)

        let source = ThemeSource()
        let controller = SystemThemeController { source.theme }
        var changes: [SystemTheme] = []
        controller.onChange = { changes.append($0) }
        check("controller starts from the provider", controller.theme == .light)

        source.theme = .dark
        check("refresh reports a changed provider", controller.refresh())
        check("one change reports one theme", changes == [.dark])
        check("refresh ignores the same provider answer", !controller.refresh())
        check("a duplicate refresh reports nothing", changes == [.dark])

        source.theme = .light
        check("a real switch reports the new theme", controller.refresh())
        check("each real switch reports exactly once", changes == [.dark, .light])

        check("the controller retains the last reported theme", controller.theme == .light)
    }
}
