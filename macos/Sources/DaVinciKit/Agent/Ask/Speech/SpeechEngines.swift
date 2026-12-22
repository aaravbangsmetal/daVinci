import Foundation

/// The speech-to-text engines Ask can use. `ask.voice.engine` names one; an
/// empty value keeps Apple's on-device recognizer.
public enum SpeechEngineKind: String, CaseIterable, Sendable {
    case apple
    case local
    case cloud

    /// The Settings picker's label for the engine.
    public var title: String {
        switch self {
        case .apple: "Apple, on this Mac"
        case .local: "Local speech server"
        case .cloud: "Cloud speech with a key"
        }
    }

    /// True when audio leaves this Mac for the engine's service.
    public var leavesMac: Bool { self == .cloud }

    /// The Settings footnote for the engine.
    public var note: String {
        switch self {
        case .apple: "Recognition runs on this Mac."
        case .local: "Audio goes only to the loopback server you name."
        case .cloud: "Your voice leaves this Mac for the server you name."
        }
    }
}

public enum SpeechEngineError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidURL
    case missingKey
    case unsupportedLanguage
    case microphoneDenied
    case speechDenied
    case audio(String)
    case server(Int)
    case serverUnavailable
    case emptyTranscript
    case encoding
    case cancelled

    public var description: String {
        switch self {
        case .invalidURL: "the speech server URL is not valid for this engine"
        case .missingKey: "this speech engine needs a key in the Keychain"
        case .unsupportedLanguage: "speech recognition does not support this language on this Mac"
        case .microphoneDenied: "microphone access is off in System Settings"
        case .speechDenied: "speech recognition access is off in System Settings"
        case .audio(let reason): "audio input failed: \(reason)"
        case .server(let status): "the speech server answered \(status)"
        case .serverUnavailable: "the speech server did not answer"
        case .emptyTranscript: "no words were recognized"
        case .encoding: "the audio could not be encoded"
        case .cancelled: "recognition was cancelled"
        }
    }
}

/// A speech engine that reports a live input level from 0 through 1 for the
/// level meter beside the transcript. Every built-in engine reports one.
public protocol SpeechEngineLevelReporting: SpeechEngine {
    var onLevel: (@Sendable (Float) -> Void)? { get set }
}

/// An engine whose language asset can be installed ahead of the first request,
/// such as Apple's on-device model. Progress is a fraction from 0 through 1.
public protocol SpeechEnginePreparing: SpeechEngine {
    func prepare(progress: (@Sendable (Double) -> Void)?) async throws
}

/// An engine that can transcribe one WAV file offline. The live path uses the
/// microphone; this is the fixture path the checks and benchmarks share.
public protocol SpeechFileRecognizing: SpeechEngine {
    func transcribe(
        fileURL: URL,
        hints: [String],
        partial: @escaping @Sendable (String) -> Void
    ) async throws -> String
}

/// The Keychain account under `AskKeychain.defaultService` that holds a cloud
/// speech key.
public enum SpeechKeychainKey {
    public static let account = "speech"
}

/// The engine `ask.voice.engine` selects and the bounds each server route
/// accepts. Local servers must be loopback; cloud servers must be HTTPS.
public enum SpeechEngineFactory {
    public static func kind(for config: AskConfig) -> SpeechEngineKind {
        switch config.voiceEngine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "local", "local-server", "server": .local
        case "cloud": .cloud
        default: .apple
        }
    }

    public static func language(for config: AskConfig) -> String {
        let chosen = config.voiceLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        return chosen.isEmpty ? Locale.current.identifier : chosen
    }

    /// Builds the configured engine. A cloud engine reads its key from the
    /// Keychain; pass `cloudKey` in tests or to replace the key just saved.
    public static func make(
        config: AskConfig,
        cloudKey: String? = nil,
        transport: SpeechHTTPTransport = URLSessionSpeechTransport()
    ) throws -> any SpeechEngine {
        let language = language(for: config)
        switch kind(for: config) {
        case .apple:
            return AppleSpeechEngine(language: language)
        case .local:
            let url = try SpeechEndpoint.url(config.voiceServerURL, loopbackOnly: true)
            return OpenAISpeechEngine(
                kind: .local,
                baseURL: url,
                apiKey: nil,
                language: language,
                transport: transport
            )
        case .cloud:
            let url = try SpeechEndpoint.url(config.voiceServerURL, loopbackOnly: false)
            let stored = try AskKeychain.read(provider: SpeechKeychainKey.account)
            let key = (cloudKey ?? stored)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !key.isEmpty else { throw SpeechEngineError.missingKey }
            return OpenAISpeechEngine(
                kind: .cloud,
                baseURL: url,
                apiKey: key,
                language: language,
                transport: transport
            )
        }
    }
}

/// One shot for an audio converter's input block. The block runs on the
/// audio thread and may be asked for input more than once per conversion, so
/// the first call supplies the buffer and every later call ends the stream.
final class SpeechOnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !used else { return false }
        used = true
        return true
    }
}

/// Validates and completes a speech server URL.
public enum SpeechEndpoint {
    public static func url(_ text: String, loopbackOnly: Bool) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty
        else { throw SpeechEngineError.invalidURL }
        if loopbackOnly {
            guard scheme == "http" || scheme == "https" else {
                throw SpeechEngineError.invalidURL
            }
            guard isLoopback(host) else { throw SpeechEngineError.invalidURL }
        } else {
            guard scheme == "https" else { throw SpeechEngineError.invalidURL }
        }
        return url
    }

    public static func isLoopback(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "localhost" || lower == "127.0.0.1" || lower == "::1"
            || lower == "[::1]"
    }

    /// The OpenAI-compatible transcription endpoint under a base URL. A base
    /// URL that already names `/v1` keeps it; any other path is a prefix.
    public static func transcriptionURL(base: URL) -> URL {
        var url = base
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix("v1") {
            url.appendPathComponent("audio")
            url.appendPathComponent("transcriptions")
        } else {
            url.appendPathComponent("v1")
            url.appendPathComponent("audio")
            url.appendPathComponent("transcriptions")
        }
        return url
    }
}
