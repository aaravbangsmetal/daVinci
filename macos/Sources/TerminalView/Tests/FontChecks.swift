import AppKit
import CoreText
import Foundation

/// The terminal face contract: an empty family is the macOS standard
/// monospaced face, and a named installed monospaced family wins. The settings
/// picker stores "SF Mono" for the system face, so that spelling must select
/// the same face as the empty string.
@MainActor
enum FontChecks {
    static func run(_ check: (String, Bool, String) -> Void) {
        let size = TerminalFont.defaultSize
        // The system monospaced face, asked for independently of the code
        // under test: the body text style with the monospaced design.
        let base = NSFont.preferredFont(forTextStyle: .body)
        let descriptor = base.fontDescriptor.withDesign(.monospaced) ?? base.fontDescriptor
        guard let system = NSFont(descriptor: descriptor, size: size) else {
            check("font: the system monospaced face exists", false, "")
            return
        }
        let systemFamily = familyName(of: system)

        for family in ["", TerminalFont.systemFamilyName] {
            let font = TerminalFont(family: family, size: size)
            let regular = font.regular
            check(
                "font: \"\(family)\" resolves to the system monospaced family",
                familyName(of: regular) == systemFamily,
                "got \(familyName(of: regular)), want \(systemFamily)"
            )
            check(
                "font: \"\(family)\" is monospaced",
                CTFontGetSymbolicTraits(regular).contains(.traitMonoSpace),
                "traits \(CTFontGetSymbolicTraits(regular).rawValue)"
            )
            check(
                "font: \"\(family)\" keeps the asked size",
                abs(CTFontGetSize(regular) - size) < 0.01,
                "got \(CTFontGetSize(regular))"
            )
            check(
                "font: \"\(family)\" gives every glyph one advance",
                advancesAreEqual(regular),
                "advances differ"
            )
            check(
                "font: \"\(family)\" has every role",
                CTFontGetSize(font.bold) > 0
                    && CTFontGetSize(font.italic) > 0
                    && CTFontGetSize(font.boldItalic) > 0,
                "roles are not all resolved"
            )
        }

        let menlo = TerminalFont(family: "Menlo", size: size)
        check(
            "font: a named installed family wins",
            familyName(of: menlo.regular) == "Menlo",
            "got \(familyName(of: menlo.regular))"
        )
        check(
            "font: the named family is monospaced",
            CTFontGetSymbolicTraits(menlo.regular).contains(.traitMonoSpace),
            "traits \(CTFontGetSymbolicTraits(menlo.regular).rawValue)"
        )

        // A proportional face would break cell metrics, so it falls back to
        // the system face rather than spreading glyphs across fixed cells.
        let proportional = TerminalFont(family: "Helvetica", size: size)
        check(
            "font: a proportional family falls back to the system face",
            familyName(of: proportional.regular) == systemFamily,
            "got \(familyName(of: proportional.regular))"
        )

        // A missing family must not leave an unresolved descriptor.
        let missing = TerminalFont(family: "No Such Terminal Face 12345", size: size)
        check(
            "font: a missing family falls back to the system face",
            familyName(of: missing.regular) == systemFamily,
            "got \(familyName(of: missing.regular))"
        )
    }

    private static func familyName(of font: CTFont) -> String {
        CTFontCopyFamilyName(font) as String
    }

    /// A monospaced face reports the same advance for different glyphs. The
    /// cell grid assumes that, so a proportional fallback would overlap text.
    private static func advancesAreEqual(_ font: CTFont) -> Bool {
        var characters = Array("ilMW0".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count) else {
            return false
        }
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        _ = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advances, glyphs.count)
        guard let first = advances.first else { return false }
        return advances.allSatisfy { abs($0.width - first.width) < 0.001 }
    }
}
