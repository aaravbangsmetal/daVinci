import Foundation

/// The local app endpoint on `app.sock`. P19.1 implements the listener,
/// connections and frames; the skeleton gives the app one place to start it.
@MainActor
public enum AppEndpoint {
    public static func start() {}

    public static func stop() {}
}
