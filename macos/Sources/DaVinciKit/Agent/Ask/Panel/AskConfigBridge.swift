import Foundation

/// Reads and writes the `ask.*` keys through the same loader and writer the
/// Settings window and the config endpoint use. Writes run off the main actor
/// and the config watcher applies them live.
@MainActor
public enum AskConfigBridge {
    public static var current: AppConfig {
        AgentWindowRegistry.shared.configuration()
    }

    public static var url: URL { ConfigFile.defaultURL() }

    private static let writer = ConfigWriteService()

    nonisolated public static func load(at url: URL = ConfigFile.defaultURL()) -> AppConfig {
        switch ConfigFile.load(at: url, createIfMissing: false) {
        case .success(let config): return config
        case .failure: return .default
        }
    }

    public static func write(
        _ edits: [ConfigEdit],
        to url: URL = ConfigFile.defaultURL(),
        completion: (@MainActor (String?) -> Void)? = nil
    ) {
        guard !edits.isEmpty else {
            completion?(nil)
            return
        }
        writer.write(edits, to: url) { result in
            Task { @MainActor in
                switch result {
                case .success:
                    AgentWindowRegistry.shared.reloadConfiguration()
                    completion?(nil)
                case .failure(let error):
                    completion?(error.description)
                }
            }
        }
    }
}
