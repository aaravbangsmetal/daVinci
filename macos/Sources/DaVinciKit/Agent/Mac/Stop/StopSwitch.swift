import Foundation

/// The one stop switch. Esc twice within a second trips it from any app;
/// P21.3 fills the handlers and the held-state release.
public final class StopSwitch: @unchecked Sendable {
    public static let shared = StopSwitch()

    private init() {}

    public func trip() {}
}
