import CoreGraphics
import Foundation

/// A glyph mask page is single-channel coverage. Color glyphs such as emoji
/// need four channels, so they live on their own BGRA pages and never mix with
/// masks.
public enum AtlasFormat: String, Codable, Hashable, Sendable {
    case r8
    case bgra

    public var bytesPerPixel: Int {
        switch self {
        case .r8: return 1
        case .bgra: return 4
        }
    }
}

/// The atlas cache key. A glyph is only reusable when every input that changes
/// its bitmap agrees: the resolved face, the glyph index, the backing scale and
/// the requested style. Scale is stored in thousandths so the key stays a
/// stable, hashable integer rather than a floating-point value.
public struct GlyphKey: Hashable, Sendable {
    public let font: String
    public let glyph: CGGlyph
    public let scale: Int
    public let style: FontStyle

    public init(font: String, glyph: CGGlyph, scale: Int, style: FontStyle) {
        self.font = font
        self.glyph = glyph
        self.scale = max(1, scale)
        self.style = style
    }

    public init(font: String, glyph: CGGlyph, scale: CGFloat, style: FontStyle) {
        self.init(
            font: font,
            glyph: glyph,
            scale: max(1, Int((scale * 1000).rounded())),
            style: style
        )
    }

    public var scaleValue: CGFloat { CGFloat(scale) / 1000 }
}

/// One rasterized glyph image. `pixels` is tightly packed: one byte per pixel
/// for `.r8`, four bytes per pixel BGRA for `.bgra`. Bearings are device-pixel
/// offsets from the pen origin to the image's top-left in a y-down layout.
public struct GlyphBitmap: Sendable {
    public let format: AtlasFormat
    public let width: Int
    public let height: Int
    public let bearingX: Int
    public let bearingY: Int
    public let pixels: [UInt8]

    public init(
        format: AtlasFormat,
        width: Int,
        height: Int,
        bearingX: Int = 0,
        bearingY: Int = 0,
        pixels: [UInt8]
    ) {
        self.format = format
        self.width = width
        self.height = height
        self.bearingX = bearingX
        self.bearingY = bearingY
        self.pixels = pixels
    }

    public var bytesPerRow: Int { width * format.bytesPerPixel }

    public var isValid: Bool {
        width > 0
            && height > 0
            && pixels.count == width * height * format.bytesPerPixel
    }
}

public protocol GlyphRasterizing: AnyObject {
    func rasterize(_ key: GlyphKey) -> GlyphBitmap?
}

/// Where a glyph lives in the atlas. Page dimensions are reported as of this
/// lookup, so a page that grew after an earlier lookup still yields correct
/// texture coordinates.
public struct AtlasEntry: Equatable, Sendable {
    public let key: GlyphKey
    public let pageID: Int
    public let format: AtlasFormat
    public let pageWidth: Int
    public let pageHeight: Int
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
    public let bearingX: Int
    public let bearingY: Int

    public var u0: Float { Float(x) / Float(pageWidth) }
    public var v0: Float { Float(y) / Float(pageHeight) }
    public var u1: Float { Float(x + width) / Float(pageWidth) }
    public var v1: Float { Float(y + height) / Float(pageHeight) }
}

public struct AtlasPageInfo: Equatable, Sendable {
    public let id: Int
    public let format: AtlasFormat
    public let width: Int
    public let height: Int
    public let glyphCount: Int

    public var byteCount: Int { width * height * format.bytesPerPixel }
    public var isMaximumSize: Bool { width >= GlyphAtlas.maximumPageSize }
}

/// A copy of one glyph's pixels plus its placement. Tests and the upload path
/// use this to prove the atlas returns the image that was requested.
public struct AtlasGlyphSnapshot: Equatable, Sendable {
    public let entry: AtlasEntry
    public let pixels: [UInt8]
}

/// A copy of one whole page. `revision` changes whenever the page's pixels
/// change, so a GPU upload can skip a page that is already current. The
/// renderer reads this instead of reaching into the atlas cache.
public struct AtlasPageSnapshot: Sendable {
    public let id: Int
    public let format: AtlasFormat
    public let width: Int
    public let height: Int
    public let revision: UInt64
    public let pixels: [UInt8]

    public var byteCount: Int { width * height * format.bytesPerPixel }
}

/// A bounded CPU glyph atlas.
///
/// Pages are square and start at `initialPageSize` (2048). A full page grows
/// once to `maxPageSize` (4096) before another page is added. Rectangles are
/// placed on shelves: the first shelf with enough horizontal room and height,
/// otherwise a new shelf below the existing ones. Every glyph gets a transparent
/// padding border so linear sampling cannot pull in a neighbour's pixels.
///
/// The whole atlas is capped at `maxBytes`. When an addition would exceed the
/// cap, whole pages are evicted least-recently-used first. Evicted keys are
/// dropped from the cache, so a later lookup rasterizes them again instead of
/// returning coordinates into a recycled texture. A request that cannot fit
/// even one page returns nil and leaves the atlas unchanged.
public final class GlyphAtlas {
    public static let minimumPageSize = 2048
    public static let maximumPageSize = 4096
    public static let defaultMaxBytes = 64 * 1024 * 1024

    public let initialPageSize: Int
    public let maxPageSize: Int
    public let maxBytes: Int
    public let padding: Int

    private let rasterizer: GlyphRasterizing
    private var pages: [Int: Page] = [:]
    private var nextPageID = 1
    private var lastUsedTick: UInt64 = 0
    private var cache: [GlyphKey: Placement] = [:]

    public private(set) var rasterizeCount = 0
    public private(set) var evictionCount = 0
    public private(set) var pageGrowthCount = 0

    public init(
        rasterizer: GlyphRasterizing,
        initialPageSize: Int = GlyphAtlas.minimumPageSize,
        maxPageSize: Int = GlyphAtlas.maximumPageSize,
        maxBytes: Int = GlyphAtlas.defaultMaxBytes,
        padding: Int = 1
    ) {
        let initial = max(1, initialPageSize)
        self.rasterizer = rasterizer
        self.initialPageSize = initial
        self.maxPageSize = max(initial, maxPageSize)
        self.maxBytes = max(0, maxBytes)
        self.padding = max(0, padding)
    }

    public var totalBytes: Int {
        pages.values.reduce(0) { $0 + $1.byteCount }
    }

    public var pageCount: Int { pages.count }

    public var cachedGlyphCount: Int { cache.count }

    public func pageInfos() -> [AtlasPageInfo] {
        pages.values
            .sorted { $0.id < $1.id }
            .map {
                AtlasPageInfo(
                    id: $0.id,
                    format: $0.format,
                    width: $0.width,
                    height: $0.height,
                    glyphCount: $0.keys.count
                )
            }
    }

    /// Live page IDs in creation order. The GPU upload uses this to drop
    /// textures whose page was evicted.
    public func pageIDs() -> [Int] {
        pages.keys.sorted()
    }

    public func pageRevision(id: Int) -> UInt64? {
        pages[id]?.revision
    }

    public func pageInfo(id: Int) -> AtlasPageInfo? {
        guard let page = pages[id] else { return nil }
        return AtlasPageInfo(
            id: page.id,
            format: page.format,
            width: page.width,
            height: page.height,
            glyphCount: page.keys.count
        )
    }

    /// Copy one page out for upload. Returns nil once the page has been
    /// evicted; a later lookup re-rasterizes into a new page.
    public func pageSnapshot(id: Int) -> AtlasPageSnapshot? {
        guard let page = pages[id] else { return nil }
        return AtlasPageSnapshot(
            id: page.id,
            format: page.format,
            width: page.width,
            height: page.height,
            revision: page.revision,
            pixels: page.pixels
        )
    }

    /// Whether the key currently has a live placement. Does not count as use.
    public func contains(_ key: GlyphKey) -> Bool {
        guard let placement = cache[key] else { return false }
        return pages[placement.pageID] != nil
    }

    public func entry(for key: GlyphKey) -> AtlasEntry? {
        if let placement = cache[key], let page = pages[placement.pageID] {
            touch(page)
            return makeEntry(key: key, placement: placement, page: page)
        }
        if cache[key] != nil {
            cache.removeValue(forKey: key)
        }

        guard let bitmap = rasterizer.rasterize(key) else { return nil }
        rasterizeCount += 1
        return place(key: key, bitmap: bitmap)
    }

    /// Copies the glyph's pixels out of the live page, re-rasterizing first if
    /// the page was evicted. The returned image always belongs to `key`.
    public func glyph(for key: GlyphKey) -> AtlasGlyphSnapshot? {
        guard let entry = entry(for: key), let page = pages[entry.pageID] else {
            return nil
        }
        let bytesPerPixel = page.format.bytesPerPixel
        let pageRow = page.width * bytesPerPixel
        let glyphRow = entry.width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: entry.width * entry.height * bytesPerPixel)
        for row in 0..<entry.height {
            let source = (entry.y + row) * pageRow + entry.x * bytesPerPixel
            let destination = row * glyphRow
            pixels.replaceSubrange(
                destination..<(destination + glyphRow),
                with: page.pixels[source..<(source + glyphRow)]
            )
        }
        return AtlasGlyphSnapshot(entry: entry, pixels: pixels)
    }

    // MARK: - Placement

    private func place(key: GlyphKey, bitmap: GlyphBitmap) -> AtlasEntry? {
        guard bitmap.isValid else { return nil }
        let cellWidth = bitmap.width + padding * 2
        let cellHeight = bitmap.height + padding * 2
        guard cellWidth <= maxPageSize, cellHeight <= maxPageSize else { return nil }

        if let page = bestPage(
            format: bitmap.format,
            cellWidth: cellWidth,
            cellHeight: cellHeight
        ) {
            touch(page)
            guard let cell = page.place(cellWidth: cellWidth, cellHeight: cellHeight) else {
                return nil
            }
            return commit(key: key, bitmap: bitmap, page: page, cell: cell)
        }

        if let growTarget = growthTarget(
            format: bitmap.format,
            cellWidth: cellWidth,
            cellHeight: cellHeight
        ) {
            let grownBytes = maxPageSize * maxPageSize * bitmap.format.bytesPerPixel
            let extra = grownBytes - growTarget.byteCount
            if reserve(extra, excluding: [growTarget.id]) {
                growTarget.grow(to: maxPageSize)
                pageGrowthCount += 1
                touch(growTarget)
                guard let cell = growTarget.place(
                    cellWidth: cellWidth,
                    cellHeight: cellHeight
                ) else {
                    return nil
                }
                return commit(key: key, bitmap: bitmap, page: growTarget, cell: cell)
            }
        }

        // A glyph can be larger than the starting page even though it still
        // fits the maximum. Open such a page at full size directly instead of
        // creating one it cannot be placed on.
        let fitsInitial = cellWidth <= initialPageSize && cellHeight <= initialPageSize
        let newPageSize = fitsInitial ? initialPageSize : maxPageSize
        let pageBytes = newPageSize * newPageSize * bitmap.format.bytesPerPixel
        guard reserve(pageBytes, excluding: []) else { return nil }
        let page = Page(
            id: nextPageID,
            format: bitmap.format,
            width: newPageSize,
            height: newPageSize
        )
        nextPageID += 1
        pages[page.id] = page
        touch(page)
        guard let cell = page.place(cellWidth: cellWidth, cellHeight: cellHeight) else {
            pages.removeValue(forKey: page.id)
            return nil
        }
        return commit(key: key, bitmap: bitmap, page: page, cell: cell)
    }

    private func bestPage(
        format: AtlasFormat,
        cellWidth: Int,
        cellHeight: Int
    ) -> Page? {
        var best: Page?
        for page in pages.values
        where page.format == format && page.canPlace(cellWidth: cellWidth, cellHeight: cellHeight) {
            if best == nil || page.lastUsed > best!.lastUsed {
                best = page
            }
        }
        return best
    }

    private func growthTarget(
        format: AtlasFormat,
        cellWidth: Int,
        cellHeight: Int
    ) -> Page? {
        var best: Page?
        for page in pages.values
        where page.format == format
            && page.width < maxPageSize
            && page.canPlaceAfterGrowing(
                to: maxPageSize,
                cellWidth: cellWidth,
                cellHeight: cellHeight
            ) {
            if best == nil || page.lastUsed > best!.lastUsed {
                best = page
            }
        }
        return best
    }

    private func commit(
        key: GlyphKey,
        bitmap: GlyphBitmap,
        page: Page,
        cell: (x: Int, y: Int)
    ) -> AtlasEntry {
        let x = cell.x + padding
        let y = cell.y + padding
        page.write(bitmap: bitmap, x: x, y: y)
        page.keys.insert(key)
        let placement = Placement(
            pageID: page.id,
            x: x,
            y: y,
            width: bitmap.width,
            height: bitmap.height,
            bearingX: bitmap.bearingX,
            bearingY: bitmap.bearingY
        )
        cache[key] = placement
        return makeEntry(key: key, placement: placement, page: page)
    }

    private func makeEntry(
        key: GlyphKey,
        placement: Placement,
        page: Page
    ) -> AtlasEntry {
        AtlasEntry(
            key: key,
            pageID: page.id,
            format: page.format,
            pageWidth: page.width,
            pageHeight: page.height,
            x: placement.x,
            y: placement.y,
            width: placement.width,
            height: placement.height,
            bearingX: placement.bearingX,
            bearingY: placement.bearingY
        )
    }

    // MARK: - Budget

    /// Frees least-recently-used pages until `required` more bytes fit, without
    /// touching the excluded pages. Checks feasibility before evicting so a
    /// rejected request leaves every live page and cached key in place.
    private func reserve(_ required: Int, excluding: Set<Int>) -> Bool {
        guard required >= 0 else { return true }
        if totalBytes + required <= maxBytes { return true }

        let freeable = pages.values
            .filter { !excluding.contains($0.id) }
            .reduce(0) { $0 + $1.byteCount }
        guard totalBytes - freeable + required <= maxBytes else { return false }

        while totalBytes + required > maxBytes {
            let candidates = pages.values.filter { !excluding.contains($0.id) }
            guard let victim = candidates.min(by: { lhs, rhs in
                if lhs.lastUsed == rhs.lastUsed { return lhs.id < rhs.id }
                return lhs.lastUsed < rhs.lastUsed
            }) else {
                return false
            }
            evict(victim)
        }
        return true
    }

    private func evict(_ page: Page) {
        for key in page.keys {
            cache.removeValue(forKey: key)
        }
        pages.removeValue(forKey: page.id)
        evictionCount += 1
    }

    private func touch(_ page: Page) {
        lastUsedTick += 1
        page.lastUsed = lastUsedTick
    }

    // MARK: - Internal types

    private struct Placement {
        let pageID: Int
        let x: Int
        let y: Int
        let width: Int
        let height: Int
        let bearingX: Int
        let bearingY: Int
    }

    private final class Page {
        struct Shelf {
            var y: Int
            var height: Int
            var x: Int
        }

        let id: Int
        let format: AtlasFormat
        var width: Int
        var height: Int
        var pixels: [UInt8]
        var shelves: [Shelf] = []
        var nextShelfY = 0
        var lastUsed: UInt64 = 0
        var revision: UInt64 = 1
        var keys: Set<GlyphKey> = []

        init(id: Int, format: AtlasFormat, width: Int, height: Int) {
            self.id = id
            self.format = format
            self.width = width
            self.height = height
            self.pixels = [UInt8](
                repeating: 0,
                count: width * height * format.bytesPerPixel
            )
        }

        var byteCount: Int { width * height * format.bytesPerPixel }

        func canPlace(cellWidth: Int, cellHeight: Int) -> Bool {
            canPlace(
                toWidth: width,
                height: height,
                cellWidth: cellWidth,
                cellHeight: cellHeight
            )
        }

        func canPlaceAfterGrowing(
            to size: Int,
            cellWidth: Int,
            cellHeight: Int
        ) -> Bool {
            canPlace(
                toWidth: size,
                height: size,
                cellWidth: cellWidth,
                cellHeight: cellHeight
            )
        }

        private func canPlace(
            toWidth: Int,
            height: Int,
            cellWidth: Int,
            cellHeight: Int
        ) -> Bool {
            guard cellWidth <= toWidth else { return false }
            for shelf in shelves
            where shelf.height >= cellHeight && shelf.x + cellWidth <= toWidth {
                return true
            }
            return nextShelfY + cellHeight <= height
        }

        func place(cellWidth: Int, cellHeight: Int) -> (x: Int, y: Int)? {
            guard cellWidth <= width else { return nil }
            for index in shelves.indices
            where shelves[index].height >= cellHeight
                && shelves[index].x + cellWidth <= width {
                let x = shelves[index].x
                let y = shelves[index].y
                shelves[index].x += cellWidth
                return (x, y)
            }
            guard nextShelfY + cellHeight <= height else { return nil }
            let y = nextShelfY
            shelves.append(Shelf(y: y, height: cellHeight, x: cellWidth))
            nextShelfY += cellHeight
            return (0, y)
        }

        func grow(to size: Int) {
            guard size > width else { return }
            let bytesPerPixel = format.bytesPerPixel
            var grown = [UInt8](repeating: 0, count: size * size * bytesPerPixel)
            let oldRow = width * bytesPerPixel
            let newRow = size * bytesPerPixel
            for row in 0..<height {
                let source = row * oldRow
                let destination = row * newRow
                grown.replaceSubrange(
                    destination..<(destination + oldRow),
                    with: pixels[source..<(source + oldRow)]
                )
            }
            pixels = grown
            width = size
            height = size
            revision &+= 1
        }

        func write(bitmap: GlyphBitmap, x: Int, y: Int) {
            let bytesPerPixel = format.bytesPerPixel
            let pageRow = width * bytesPerPixel
            let glyphRow = bitmap.width * bytesPerPixel
            for row in 0..<bitmap.height {
                let source = row * glyphRow
                let destination = (y + row) * pageRow + x * bytesPerPixel
                pixels.replaceSubrange(
                    destination..<(destination + glyphRow),
                    with: bitmap.pixels[source..<(source + glyphRow)]
                )
            }
            revision &+= 1
        }
    }
}
