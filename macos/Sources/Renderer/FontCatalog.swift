import CoreGraphics
import CoreText
import Foundation

/// An ordered CoreText font stack. Resolution order is fixed so the same
/// cluster always produces the same face:
///
/// 1. emoji presentation, when the cluster asks for it;
/// 2. the primary face;
/// 3. user fallback families in order;
/// 4. CoreText's system cascade;
/// 5. LastResort, reported rather than hidden.
///
/// Styles are applied to the chosen face afterwards. A real bold/italic face
/// wins; otherwise the face is returned unchanged with the synthetic flag set,
/// so the draw layer can stroke or shear it.
public final class FontCatalog {
    public let primaryFamily: String
    public let primaryPostScriptName: String
    public let size: CGFloat
    public let userFallbackFamilies: [String]
    public let maxFallbackCacheEntries: Int

    private let primaryFont: CTFont
    private let emojiFont: CTFont?
    private var cache: [CacheKey: ResolvedFace] = [:]
    private var cacheOrder: [CacheKey] = []

    public private(set) var resolutionCount = 0
    public private(set) var cacheHitCount = 0

    private struct CacheKey: Hashable {
        let cluster: String
        let style: FontStyle
    }

    public init(
        primaryFamily: String = "Menlo",
        size: CGFloat = 13,
        userFallbackFamilies: [String] = [],
        maxFallbackCache: Int = 512
    ) {
        self.primaryFamily = primaryFamily
        self.size = size
        self.userFallbackFamilies = userFallbackFamilies
        self.maxFallbackCacheEntries = max(1, maxFallbackCache)

        let primary = FontCatalog.makePrimary(family: primaryFamily, size: size)
        self.primaryFont = primary
        self.primaryPostScriptName = FontCatalog.postScriptName(primary)
        self.emojiFont = FontCatalog.makeEmojiFont(size: size)
    }

    public var cachedFaceCount: Int { cache.count }

    public func metrics(scale: CGFloat) -> FontMetrics {
        FontMetrics(font: primaryFont, scale: scale)
    }

    public func face(_ style: FontStyle) -> ResolvedFace {
        resolve("", style: style)
    }

    public func resolve(_ cluster: String, style: FontStyle = .regular) -> ResolvedFace {
        let key = CacheKey(cluster: cluster, style: style)
        if let cached = cache[key] {
            cacheHitCount += 1
            touch(key)
            return cached
        }

        resolutionCount += 1
        let (base, source) = resolveBaseFont(for: cluster)
        let face = apply(style: style, to: base, source: source)
        insert(key: key, face: face)
        return face
    }

    /// Clears the memoised cluster lookups. Useful to measure cold paths in
    /// tests without rebuilding the font stack.
    public func clearFallbackCache() {
        cache.removeAll(keepingCapacity: true)
        cacheOrder.removeAll(keepingCapacity: true)
    }

    // MARK: - Base font selection

    private func resolveBaseFont(for cluster: String) -> (CTFont, ResolvedFace.Source) {
        guard !cluster.isEmpty else { return (primaryFont, .primary) }

        if FontCatalog.looksEmoji(cluster) {
            if let emojiFont, covers(emojiFont, cluster) {
                return (emojiFont, .emoji)
            }
            let system = fallbackFont(for: cluster)
            if !isLastResort(system) {
                return (system, .emoji)
            }
        }

        if covers(primaryFont, cluster) {
            return (primaryFont, .primary)
        }

        for family in userFallbackFamilies {
            let candidate = FontCatalog.makeFont(family: family, size: size)
            guard !isLastResort(candidate) else { continue }
            if covers(candidate, cluster) {
                return (candidate, .userFallback)
            }
        }

        let system = fallbackFont(for: cluster)
        if !isLastResort(system) {
            return (system, .systemFallback)
        }
        return (system, .lastResort)
    }

    private func fallbackFont(for cluster: String) -> CTFont {
        let length = cluster.utf16.count
        return CTFontCreateForString(
            primaryFont,
            cluster as CFString,
            CFRange(location: 0, length: length)
        )
    }

    private func covers(_ font: CTFont, _ cluster: String) -> Bool {
        let length = cluster.utf16.count
        guard length > 0 else { return true }
        let candidate = CTFontCreateForString(
            font,
            cluster as CFString,
            CFRange(location: 0, length: length)
        )
        return FontCatalog.postScriptName(candidate)
            .caseInsensitiveCompare(FontCatalog.postScriptName(font)) == .orderedSame
    }

    private func isLastResort(_ font: CTFont) -> Bool {
        FontCatalog.postScriptName(font) == "LastResort"
    }

    // MARK: - Style

    private func apply(
        style: FontStyle,
        to base: CTFont,
        source: ResolvedFace.Source
    ) -> ResolvedFace {
        let baseName = FontCatalog.postScriptName(base)
        if style == .regular {
            return ResolvedFace(
                font: base,
                postScriptName: baseName,
                source: source,
                syntheticBold: false,
                syntheticItalic: false
            )
        }

        var font = base
        var name = baseName
        var syntheticBold = false
        var syntheticItalic = false

        // Apply each requested trait on its own. A family may have a real bold
        // but no italic; keep the real bold and synthesise only the italic.
        if style.isBold {
            if let bold = copy(font, trait: .traitBold) {
                font = bold
                name = FontCatalog.postScriptName(bold)
            } else {
                syntheticBold = true
            }
        }
        if style.isItalic {
            if let italic = copy(font, trait: .traitItalic) {
                font = italic
                name = FontCatalog.postScriptName(italic)
            } else {
                syntheticItalic = true
            }
        }

        return ResolvedFace(
            font: font,
            postScriptName: name,
            source: source,
            syntheticBold: syntheticBold,
            syntheticItalic: syntheticItalic
        )
    }

    private func copy(_ font: CTFont, trait: CTFontSymbolicTraits) -> CTFont? {
        let currentName = FontCatalog.postScriptName(font)
        guard let styled = CTFontCreateCopyWithSymbolicTraits(
            font,
            size,
            nil,
            trait,
            trait
        ) else { return nil }
        let styledName = FontCatalog.postScriptName(styled)
        guard styledName.caseInsensitiveCompare(currentName) != .orderedSame else {
            return nil
        }
        return styled
    }

    // MARK: - Cache

    private func insert(key: CacheKey, face: ResolvedFace) {
        if cache[key] != nil {
            cache[key] = face
            touch(key)
            return
        }
        cache[key] = face
        cacheOrder.append(key)
        while cache.count > maxFallbackCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    private func touch(_ key: CacheKey) {
        guard let index = cacheOrder.firstIndex(of: key) else { return }
        cacheOrder.remove(at: index)
        cacheOrder.append(key)
    }

    // MARK: - Font construction

    private static func makePrimary(family: String, size: CGFloat) -> CTFont {
        let direct = makeFont(family: family, size: size)
        if !isLastResort(direct) {
            return direct
        }
        if let system = CTFontCreateUIFontForLanguage(.system, size, nil) {
            return system
        }
        return CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    static func makeFont(family: String, size: CGFloat) -> CTFont {
        let named = CTFontCreateWithName(family as CFString, size, nil)
        if !isLastResort(named) {
            return named
        }
        let regular = CTFontCreateWithName("\(family)-Regular" as CFString, size, nil)
        return regular
    }

    private static func makeEmojiFont(size: CGFloat) -> CTFont? {
        for name in ["Apple Color Emoji", ".AppleColorEmojiUI", ".Apple Color Emoji UI"] {
            let font = CTFontCreateWithName(name as CFString, size, nil)
            if postScriptName(font) != "LastResort" {
                return font
            }
        }
        return nil
    }

    private static func postScriptName(_ font: CTFont) -> String {
        CTFontCopyPostScriptName(font) as String
    }

    private static func isLastResort(_ font: CTFont) -> Bool {
        postScriptName(font) == "LastResort"
    }

    static func looksEmoji(_ cluster: String) -> Bool {
        for scalar in cluster.unicodeScalars {
            if scalar.value == 0xFE0F { return true }
            if scalar.properties.isEmojiPresentation { return true }
            if scalar.properties.isEmoji && scalar.value > 0x2000 { return true }
        }
        return false
    }
}
