import Foundation

/// The one stop switch. Esc twice within a second trips it from any app;
/// tripping releases every held key and button and cancels the session.
public final class StopSwitch: @unchecked Sendable {
    public static let shared = StopSwitch()

    private init() {}

    public func trip() {
        trip(.escapeTwice)
    }

    func trip(_ reason: MacStopReason) {
        MacEventPoster.shared.releaseAll()
        MacStopCenter.shared.trip(reason)
    }

    /// Listen for a trip. The handler runs on the watcher's thread and should
    /// cancel the running work without blocking.
    @discardableResult
    public func addHandler(_ handler: @escaping @Sendable () -> Void) -> UUID {
        MacStopCenter.shared.addHandler { _ in handler() }
    }

    public func removeHandler(_ id: UUID) {
        MacStopCenter.shared.removeHandler(id)
    }
}
