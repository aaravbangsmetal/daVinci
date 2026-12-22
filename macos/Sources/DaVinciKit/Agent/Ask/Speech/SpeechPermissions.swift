import AVFoundation
import Foundation
import Speech

/// Ask's microphone and speech-recognition permission prompts. Nothing is
/// requested until the person turns the microphone on or starts a request.
public enum SpeechPermissions {
    public static func microphoneAuthorized() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public static func speechAuthorized() -> Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    public static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        @unknown default:
            return false
        }
    }

    public static func requestSpeech() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        @unknown default:
            return false
        }
    }

    /// macOS 26's `SpeechTranscriber` asks for nothing beyond the microphone;
    /// `SFSpeechRecognizer` on macOS 14–25 also needs speech authorization.
    public static func needsSpeechAuthorization(for kind: SpeechEngineKind) -> Bool {
        guard kind == .apple else { return false }
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return false }
        #endif
        return true
    }

    /// Requests what `kind` needs, in order. Returns nil when allowed, or a
    /// sentence saying which permission is off.
    public static func request(for kind: SpeechEngineKind) async -> String? {
        guard await requestMicrophone() else {
            return "Microphone access is off. Turn it on in System Settings › Privacy & Security › Microphone."
        }
        if needsSpeechAuthorization(for: kind), !(await requestSpeech()) {
            return "Speech recognition is off. Turn it on in System Settings › Privacy & Security › Speech Recognition."
        }
        return nil
    }

    /// The System Settings page for the microphone permission.
    public static var microphoneSettingsURL: URL? {
        MacPermissionKind.microphone.settingsURL
    }
}
