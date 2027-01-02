import Foundation

/// Bounded retained rows for selection, copy and find. A frame only carries
/// the viewport, so the pane folds each snapshot into this cache by stable
/// line identity. A selection then keeps its text after output pushes the
/// selected rows off screen, while eviction still bounds memory.
public struct TerminalRetainedContent: Sendable {
    public private(set) var lines: [TerminalLine]
    public let maxLines: Int
    private var idsAreUnique: Bool

    public init(maxLines: Int = 20_000, lines: [TerminalLine] = []) {
        self.maxLines = max(1, maxLines)
        let bounded = Array(lines.suffix(self.maxLines))
        self.lines = bounded
        self.idsAreUnique = Set(bounded.lazy.map(\.id)).count == bounded.count
    }

    /// Fold a newer viewport snapshot into retained order. Overlapping rows
    /// refresh their text; a viewport that scrolled back prepends the older
    /// rows; a viewport that scrolled forward keeps the older prefix. With no
    /// overlap the snapshot replaces the cache.
    @discardableResult
    public mutating func merge(_ incoming: [TerminalLine]) -> Bool {
        guard !incoming.isEmpty else { return false }

        // Typing usually changes content in the same visible rows, without
        // changing their IDs. If they are the retained suffix, update only
        // those rows instead of rebuilding the entire scrollback. Duplicate
        // IDs must use the general merge's first-anchor semantics.
        if idsAreUnique, incoming.count <= lines.count {
            let start = lines.count - incoming.count
            if incoming.indices.allSatisfy({ lines[start + $0].id == incoming[$0].id }) {
                var changed = false
                for index in incoming.indices where lines[start + index] != incoming[index] {
                    lines[start + index] = incoming[index]
                    changed = true
                }
                return changed
            }
        }

        var incomingIDs: [LineID: Bool] = [:]
        incomingIDs.reserveCapacity(incoming.count)
        for line in incoming {
            incomingIDs[line.id] = true
        }

        let merged: [TerminalLine]
        if let anchor = lines.firstIndex(where: { incomingIDs[$0.id] != nil }) {
            // The incoming IDs and retained IDs outside that set are disjoint.
            // Uniqueness is preserved when both inputs are unique.
            idsAreUnique = idsAreUnique && incomingIDs.count == incoming.count
            var result = Array(lines[..<anchor])
            result.append(contentsOf: incoming)
            for line in lines[(anchor + 1)...] where incomingIDs[line.id] == nil {
                result.append(line)
            }
            merged = result
        } else {
            idsAreUnique = incomingIDs.count == incoming.count
            merged = incoming
        }

        let bounded = merged.count > maxLines
            ? Array(merged.suffix(maxLines))
            : merged
        guard bounded != lines else { return false }
        lines = bounded
        return true
    }

    public mutating func removeAll() {
        lines.removeAll(keepingCapacity: true)
        idsAreUnique = true
    }

    public func text(for selection: SelectionModel) -> String? {
        selection.text(in: lines)
    }
}
