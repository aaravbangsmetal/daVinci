import AppKit
import ApplicationServices
import AVFoundation
import Foundation

public enum MacPermissionKind: String, CaseIterable, Identifiable, Sendable {
    case screenRecording
    case accessibility
    case microphone

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .screenRecording: "Screen Recording"
        case .accessibility: "Accessibility"
        case .microphone: "Microphone"
        }
    }

    /// One line saying why daVinci asks, shown in the row.
    public var reason: String {
        switch self {
        case .screenRecording: "Sees the app it is helping you with, and nothing else."
        case .accessibility: "Reads and acts on the app's controls."
        case .microphone: "Hears a request only while the talk key is held."
        }
    }

    /// The System Settings pane for this permission.
    public var settingsURL: URL? {
        let text: String
        switch self {
        case .screenRecording:
            text = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .accessibility:
            text = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .microphone:
            text = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        }
        return URL(string: text)
    }
}

public enum MacPermissionState: String, Equatable, Sendable {
    case granted
    case denied
    case notDetermined

    public var label: String {
        switch self {
        case .granted: "Allowed"
        case .denied: "Off"
        case .notDetermined: "Not asked"
        }
    }
}

/// Reads and requests the three Whole-Mac permissions. Tests substitute a
/// fake so the rows and gating run without system prompts.
public protocol MacPermissionProbing: Sendable {
    func state(of kind: MacPermissionKind) -> MacPermissionState
    func request(_ kind: MacPermissionKind) async -> MacPermissionState
}

public struct SystemMacPermissionProbe: MacPermissionProbing {
    public init() {}

    public func state(of kind: MacPermissionKind) -> MacPermissionState {
        switch kind {
        case .screenRecording:
            CGPreflightScreenCaptureAccess() ? .granted : .denied
        case .accessibility:
            AXIsProcessTrusted() ? .granted : .denied
        case .microphone:
            Self.state(from: AVCaptureDevice.authorizationStatus(for: .audio))
        }
    }

    public func request(_ kind: MacPermissionKind) async -> MacPermissionState {
        switch kind {
        case .screenRecording:
            guard !CGPreflightScreenCaptureAccess() else { return .granted }
            let granted = await Task.detached { CGRequestScreenCaptureAccess() }.value
            return granted ? .granted : .denied
        case .accessibility:
            guard !AXIsProcessTrusted() else { return .granted }
            // The public option key; the imported global is not Sendable.
            let trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            return trusted ? .granted : .denied
        case .microphone:
            let current = state(of: .microphone)
            guard current == .notDetermined else { return current }
            guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
                // Without the usage string macOS terminates the process on a
                // microphone request, so report the current state instead.
                return current
            }
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            return granted ? .granted : .denied
        }
    }

    private static func state(from status: AVAuthorizationStatus) -> MacPermissionState {
        switch status {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }
}

/// The state behind Settings › Ask › Permissions. Nothing is requested until
/// the person turns Whole Mac on; rows only read state and open System
/// Settings otherwise.
@MainActor
public final class MacPermissionsModel: ObservableObject {
    @Published public private(set) var states: [MacPermissionKind: MacPermissionState] = [:]

    private let probe: any MacPermissionProbing
    private let openURL: @MainActor (URL) -> Void

    public init(
        probe: any MacPermissionProbing = SystemMacPermissionProbe(),
        openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.probe = probe
        self.openURL = openURL
    }

    public var wholeMacEnabled: Bool {
        MacPermissionsConfig.wholeMacEnabled()
    }

    public func state(for kind: MacPermissionKind) -> MacPermissionState {
        states[kind] ?? probe.state(of: kind)
    }

    public func refresh() {
        var next: [MacPermissionKind: MacPermissionState] = [:]
        for kind in MacPermissionKind.allCases {
            next[kind] = probe.state(of: kind)
        }
        states = next
    }

    /// Called when Whole Mac turns on. Before that it asks for nothing.
    public func requestMissingIfEnabled(wholeMac: Bool) async {
        guard wholeMac else { return }
        for kind in MacPermissionKind.allCases where probe.state(of: kind) == .notDetermined {
            _ = await probe.request(kind)
        }
        refresh()
    }

    public func openSystemSettings(for kind: MacPermissionKind) {
        guard let url = kind.settingsURL else { return }
        openURL(url)
    }
}

/// Reads whether Whole Mac is on from the config file. The Ask pane owns the
/// `ask.wholeMac` setting; this default reader keeps the permissions model
/// honest when it is used on its own.
public enum MacPermissionsConfig {
    public static let wholeMacKey = "ask.wholeMac"

    public static var configURL: URL {
        if let override = ProcessInfo.processInfo.environment["DAVINCI_CONFIG"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let profile = ProcessInfo.processInfo.environment["DAVINCI_PROFILE"].flatMap { $0.isEmpty ? nil : $0 }
        let folder = profile.map { "daVinci \($0)" } ?? "daVinci"
        return base.appendingPathComponent(folder).appendingPathComponent("config")
    }

    /// The value of `ask.wholeMac`: `off`, `background` or `drive`.
    public static func wholeMacMode() -> String {
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else { return "off" }
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let range = trimmed.range(of: "=") else { continue }
            let key = trimmed[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            guard key == wholeMacKey else { continue }
            return trimmed[range.upperBound...]
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                .lowercased()
        }
        return "off"
    }

    public static func wholeMacEnabled() -> Bool {
        let value = wholeMacMode()
        return value == "on" || value == "background" || value == "drive" || value == "true" || value == "1"
    }

    public static func driveEnabled() -> Bool {
        wholeMacMode() == "drive"
    }
}
