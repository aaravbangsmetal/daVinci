import CoreText
import Foundation

/// Installed faces for clusters that neither the terminal face nor CoreText's
/// system cascade can draw. macOS routes no private-use codepoint, and few
/// symbol codepoints, to a third-party face, so CoreText answers LastResort
/// (a boxed question mark) even when an installed font covers the character.
/// The lookup asks the font registry which installed faces cover the cluster
/// in front of it, so it names no family and no codepoint.
public enum TerminalFallbackFonts {
    /// A run attribute marking text drawn from an installed fallback face.
    /// The renderer fits those glyphs into their cells, because the face was
    /// not chosen for the grid and may be wider than a cell.
    public static let runAttribute = NSAttributedString.Key("davinci.installedFallback")

    /// Re-shapes `attributed` when any glyph run in `line` fell to
    /// LastResort, drawing each such cluster from an installed face that
    /// covers it. The common case, a line with no LastResort run, returns the
    /// same line without touching the string.
    public static func resolvingLastResort(
        in attributed: NSMutableAttributedString,
        line: CTLine,
        preferredFamily: String = ""
    ) -> CTLine {
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return line }
        let text = attributed.string as NSString
        var changed = false
        for run in runs {
            guard let font = font(of: run), isLastResort(font) else { continue }
            let range = CTRunGetStringRange(run)
            guard range.location != kCFNotFound, range.length > 0 else { continue }
            var location = range.location
            let end = range.location + range.length
            while location < end {
                let cluster = text.rangeOfComposedCharacterSequence(at: location)
                defer { location = max(location + 1, NSMaxRange(cluster)) }
                guard let face = face(
                    covering: text.substring(with: cluster),
                    size: CTFontGetSize(font),
                    like: attributed.attribute(
                        NSAttributedString.Key(kCTFontAttributeName as String),
                        at: cluster.location,
                        effectiveRange: nil
                    ).flatMap(asFont),
                    preferredFamily: preferredFamily
                ) else { continue }
                attributed.addAttributes(
                    [
                        NSAttributedString.Key(kCTFontAttributeName as String): face,
                        runAttribute: true,
                    ],
                    range: cluster
                )
                changed = true
            }
        }
        guard changed else { return line }
        return CTLineCreateWithAttributedString(attributed as CFAttributedString)
    }

    /// An installed face that covers `cluster` at `size`, carrying the bold
    /// and italic traits of `primary` when the face has them, or nil when no
    /// installed face covers it.
    public static func face(
        covering cluster: String,
        size: CGFloat,
        like primary: CTFont? = nil,
        preferredFamily: String = ""
    ) -> CTFont? {
        guard let name = postScriptName(covering: cluster, preferredFamily: preferredFamily) else {
            return nil
        }
        let plain = CTFontCreateWithName(name as CFString, size, nil)
        guard let primary else { return plain }
        let wanted = CTFontGetSymbolicTraits(primary)
            .intersection([.traitBold, .traitItalic])
        guard !wanted.isEmpty else { return plain }
        return CTFontCreateCopyWithSymbolicTraits(plain, size, nil, wanted, wanted) ?? plain
    }

    /// The PostScript name of the installed face that covers `cluster`,
    /// preferring `preferredFamily` when set and covering the cluster.
    /// Answers, including "none", are cached per cluster until the font set
    /// changes, so a cluster costs one lookup per process.
    public static func postScriptName(
        covering cluster: String,
        preferredFamily: String = ""
    ) -> String? {
        if !preferredFamily.isEmpty,
           let preferred = preferredPostScriptName(covering: cluster, family: preferredFamily) {
            return preferred
        }
        lock.lock()
        if let answer = answers[cluster] {
            lock.unlock()
            return answer
        }
        let known = knownFaces
        lock.unlock()

        let resolved = resolve(cluster, known: known)

        lock.lock()
        defer { lock.unlock() }
        if answers.count >= maxAnswers { answers.removeAll(keepingCapacity: true) }
        answers[cluster] = .some(resolved.name)
        if let found = resolved.found,
           !knownFaces.contains(where: { $0.face.postScriptName == found.face.postScriptName }) {
            knownFaces.append(found)
            knownFaces.sort { ranks($0.face, before: $1.face) }
        }
        return resolved.name
    }

    /// How many cluster answers are cached, for the font-set checks.
    static var cachedAnswerCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return answers.count
    }

    /// Drops every cached answer so the next lookup sees a changed font set.
    public static func invalidate() {
        lock.lock()
        answers.removeAll()
        knownFaces.removeAll()
        lock.unlock()
    }

    /// Ranks installed faces that cover a cluster. Monospaced wins, then a
    /// face that is neither bold nor italic, then the first PostScript name so
    /// the choice is stable.
    static func choose(from faces: [TerminalFallbackFace]) -> TerminalFallbackFace? {
        faces
            .filter { $0.postScriptName != lastResortName }
            .min { ranks($0, before: $1) }
    }

    /// The scalars a face must cover to draw `cluster`. Variation selectors,
    /// joiners and combining marks are left to CoreText, which draws them
    /// with the base or drops them; requiring them would reject every icon
    /// face for an icon followed by a presentation selector.
    static func requiredScalars(of cluster: String) -> [Unicode.Scalar] {
        let all = Array(cluster.unicodeScalars)
        let required = all.filter { scalar in
            if scalar.properties.isVariationSelector { return false }
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .enclosingMark, .format, .control:
                return false
            default:
                return true
            }
        }
        return required.isEmpty ? all : required
    }

    // MARK: - Lookup

    private struct KnownFace {
        let face: TerminalFallbackFace
        let font: CTFont
    }

    private static func ranks(_ lhs: TerminalFallbackFace, before rhs: TerminalFallbackFace) -> Bool {
        if lhs.monospaced != rhs.monospaced { return lhs.monospaced }
        let lhsPlain = !lhs.bold && !lhs.italic
        let rhsPlain = !rhs.bold && !rhs.italic
        if lhsPlain != rhsPlain { return lhsPlain }
        return lhs.postScriptName < rhs.postScriptName
    }

    private static func preferredPostScriptName(
        covering cluster: String,
        family: String
    ) -> String? {
        let scalars = requiredScalars(of: cluster)
        guard !scalars.isEmpty else { return nil }
        let units = Array(String(String.UnicodeScalarView(scalars)).utf16)
        let faces = TerminalFontFaces.faces(family: family)
        for face in faces where !face.italic {
            let font = CTFontCreateWithName(face.postScriptName as CFString, referenceSize, nil)
            if covers(font, units) {
                return face.postScriptName
            }
        }
        for face in faces where face.italic {
            let font = CTFontCreateWithName(face.postScriptName as CFString, referenceSize, nil)
            if covers(font, units) {
                return face.postScriptName
            }
        }
        return nil
    }

    private static func resolve(
        _ cluster: String,
        known: [KnownFace]
    ) -> (name: String?, found: KnownFace?) {
        let scalars = requiredScalars(of: cluster)
        guard !scalars.isEmpty else { return (nil, nil) }
        let units = Array(String(String.UnicodeScalarView(scalars)).utf16)

        // A face that answered before covers most clusters that follow: a
        // symbol font holds thousands of icons. Only monospaced ones are
        // reused, so a proportional face found for one rare symbol cannot
        // shadow a monospaced face the registry would rank above it.
        for entry in known where entry.face.monospaced && covers(entry.font, units) {
            return (entry.face.postScriptName, nil)
        }

        let characters = CFCharacterSetCreateWithCharactersInString(
            nil,
            String(String.UnicodeScalarView(scalars)) as CFString
        )
        let query = CTFontDescriptorCreateWithAttributes(
            [kCTFontCharacterSetAttribute: characters] as CFDictionary
        )
        let matches = CTFontDescriptorCreateMatchingFontDescriptors(query, nil)
            as? [CTFontDescriptor] ?? []
        let faces = matches.compactMap(describe)
        guard let chosen = choose(from: faces) else { return (nil, nil) }
        // A descriptor answered by a character-set query is bound to that
        // set: a font made from it reports glyph 0 for every other codepoint.
        // Keep the name and build an unrestricted font from it.
        let font = CTFontCreateWithName(chosen.postScriptName as CFString, referenceSize, nil)
        guard covers(font, units) else { return (nil, nil) }
        return (chosen.postScriptName, KnownFace(face: chosen, font: font))
    }

    private static func describe(_ descriptor: CTFontDescriptor) -> TerminalFallbackFace? {
        let font = CTFontCreateWithFontDescriptor(descriptor, referenceSize, nil)
        let name = CTFontCopyPostScriptName(font) as String
        guard name != lastResortName, !name.hasPrefix(".") else { return nil }
        let traits = CTFontGetSymbolicTraits(font)
        return TerminalFallbackFace(
            postScriptName: name,
            family: CTFontCopyFamilyName(font) as String,
            monospaced: traits.contains(.traitMonoSpace),
            bold: traits.contains(.traitBold),
            italic: traits.contains(.traitItalic)
        )
    }

    private static func covers(_ font: CTFont, _ units: [UniChar]) -> Bool {
        guard !units.isEmpty else { return false }
        var characters = units
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(font, &characters, &glyphs, units.count)
    }

    private static func isLastResort(_ font: CTFont) -> Bool {
        (CTFontCopyPostScriptName(font) as String) == lastResortName
    }

    private static func font(of run: CTRun) -> CTFont? {
        let attributes = CTRunGetAttributes(run) as NSDictionary
        return attributes[kCTFontAttributeName as String].flatMap(asFont)
    }

    private static func asFont(_ value: Any) -> CTFont? {
        let object = value as CFTypeRef
        guard CFGetTypeID(object) == CTFontGetTypeID() else { return nil }
        return unsafeDowncast(object, to: CTFont.self)
    }

    private static let lastResortName = "LastResort"
    /// Coverage does not depend on size; one size keeps the reused fonts small.
    private static let referenceSize: CGFloat = 12
    /// Distinct clusters a session draws from fallback stay far below this;
    /// a flood of distinct ones only costs a re-lookup after the reset.
    private static let maxAnswers = 4096
    private static let lock = NSLock()
    // The lock guards both caches; CTFont is immutable.
    nonisolated(unsafe) private static var answers: [String: String?] = [:]
    nonisolated(unsafe) private static var knownFaces: [KnownFace] = []
}

/// The facts the fallback ranking needs about one installed face. Pure so it
/// can be tested with fixtures.
struct TerminalFallbackFace: Equatable, Sendable {
    let postScriptName: String
    let family: String
    let monospaced: Bool
    let bold: Bool
    let italic: Bool
}
