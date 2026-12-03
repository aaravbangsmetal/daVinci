import Foundation

/// The bounded closing list behind undo.
///
/// Each scope has at most one record, matching the daemon's retention. A
/// later close in the same scope replaces the older record and returns it so
/// the host can terminate only that older content. Expiry is checked against
/// a caller-supplied monotonic time, which keeps tests deterministic and a
/// wall-clock jump from ending a live program early.
public struct UndoCloseStore: Sendable {
    public struct Recorded: Equatable, Sendable {
        public let item: ClosedItem
        public let replaced: ClosedItem?
    }

    private var byScope: [CloseScope: ClosedItem] = [:]
    private var nextSequence: UInt64 = 1

    public init() {}

    public var count: Int { byScope.count }

    /// Records a close and returns the record to show. A same-scope close
    /// evicts the previous record, which the caller must discard.
    public mutating func record(
        scope: CloseScope,
        id: UUID,
        title: String = "",
        at now: TimeInterval
    ) -> Recorded {
        let item = ClosedItem(
            id: id,
            scope: scope,
            title: title,
            sequence: nextSequence,
            closedAt: now
        )
        nextSequence &+= 1
        let replaced = byScope.updateValue(item, forKey: scope)
        return Recorded(item: item, replaced: replaced)
    }

    /// Removes every record whose grace has ended. Returns them in the order
    /// they were found so the caller can terminate each one.
    public mutating func purgeExpired(at now: TimeInterval) -> [ClosedItem] {
        var expired: [ClosedItem] = []
        for (scope, item) in byScope where item.isExpired(at: now) {
            expired.append(item)
            byScope.removeValue(forKey: scope)
        }
        return expired
    }

    /// The record undo would restore next: the most recent unexpired close.
    public func nextRestorable(at now: TimeInterval) -> ClosedItem? {
        var found: ClosedItem?
        for item in byScope.values where !item.isExpired(at: now) {
            if found == nil || item.sequence > found!.sequence {
                found = item
            }
        }
        return found
    }

    /// Removes and returns the next restorable record, or nil when none is
    /// left. Does not purge other expired records; callers purge first.
    public mutating func removeNextRestorable(at now: TimeInterval) -> ClosedItem? {
        guard let item = nextRestorable(at: now) else { return nil }
        byScope.removeValue(forKey: item.scope)
        return item
    }

    public mutating func removeAll() -> [ClosedItem] {
        defer { byScope.removeAll() }
        return Array(byScope.values)
    }
}
